import Foundation
import OSLog

/// A single timestamped lyric line decoded from an LRC file.
struct LyricLine: Identifiable, Hashable, Sendable {
    let id: UUID
    let timestamp: TimeInterval
    let text: String

    init(id: UUID = UUID(), timestamp: TimeInterval, text: String) {
        self.id = id
        self.timestamp = timestamp
        self.text = text
    }
}

/// Resolved lyrics payload containing either synced LRC lines, plain lyrics, or both.
struct LyricsDocument: Sendable {
    let lines: [LyricLine]
    let plainLyrics: String?
    let isSynced: Bool
}

/// Fetches, caches, and binary-searches timestamped lyrics from lrclib.net.
actor LRCLIBService {
    static let shared = LRCLIBService()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "LRCLIB")
    private let session: URLSession
    private var cache: [String: LyricsDocument] = [:]

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: config)
    }

    /// Fetches synced or plain lyrics for a track from lrclib.net, caching results in memory.
    func fetchLyrics(title: String, artist: String, duration: TimeInterval) async -> LyricsDocument? {
        let cleanTitle = InnerTubeService.sanitizeTitle(title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }

        let cacheKey = "\(cleanArtist.lowercased())|\(cleanTitle.lowercased())"
        if let cached = cache[cacheKey] {
            return cached
        }

        if let exact = await queryExactGet(title: cleanTitle, artist: cleanArtist, duration: duration) {
            cache[cacheKey] = exact
            return exact
        }

        if let searched = await querySearch(title: cleanTitle, artist: cleanArtist) {
            cache[cacheKey] = searched
            return searched
        }

        return nil
    }

    /// Parses `[mm:ss.xx]` or `[mm:ss.xxx]` LRC format text into sorted LyricLine entries.
    nonisolated static func parseLRC(_ lrcText: String) -> [LyricLine] {
        guard let regex = try? NSRegularExpression(
            pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#,
            options: []
        ) else {
            return []
        }

        var parsedLines: [LyricLine] = []
        let rawLines = lrcText.components(separatedBy: .newlines)

        for rawLine in rawLines {
            let nsLine = rawLine as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: rawLine, options: [], range: fullRange)
            guard !matches.isEmpty else { continue }

            guard let lastMatch = matches.last else { continue }
            let textStart = lastMatch.range.location + lastMatch.range.length
            let lyricText = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricText.isEmpty else { continue }

            for match in matches {
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                guard let minutes = Double(minStr), let seconds = Double(secStr) else { continue }

                var fraction: Double = 0
                if match.range(at: 3).location != NSNotFound {
                    let fracStr = nsLine.substring(with: match.range(at: 3))
                    if let fracVal = Double(fracStr) {
                        fraction = fracStr.count == 3 ? fracVal / 1000.0 : fracVal / 100.0
                    }
                }

                let timestamp = max(0, minutes * 60.0 + seconds + fraction)
                parsedLines.append(LyricLine(timestamp: timestamp, text: lyricText))
            }
        }

        return parsedLines.sorted { $0.timestamp < $1.timestamp }
    }

    /// Binary-searches sorted LyricLine entries in O(log n) to locate the active line for currentTime.
    nonisolated static func activeLineIndex(in lines: [LyricLine], at currentTime: TimeInterval) -> Int? {
        guard !lines.isEmpty else { return nil }
        if currentTime < lines[0].timestamp {
            return nil
        }

        var low = 0
        var high = lines.count - 1
        var result = 0

        while low <= high {
            let mid = low + (high - low) / 2
            if lines[mid].timestamp <= currentTime + 0.15 {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        return result
    }

    // MARK: - Private Network Queries

    private func queryExactGet(title: String, artist: String, duration: TimeInterval) async -> LyricsDocument? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if duration > 1 {
            queryItems.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components?.queryItems = queryItems

        guard let url = components?.url else { return nil }

        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            let record = try JSONDecoder().decode(LRCLIBRecord.self, from: data)
            return buildDocument(from: record)
        } catch {
            logger.debug("LRCLIB exact lookup skipped: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func querySearch(title: String, artist: String) async -> LyricsDocument? {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        let query = artist.isEmpty ? title : "\(artist) \(title)"
        components?.queryItems = [URLQueryItem(name: "q", value: query)]

        guard let url = components?.url else { return nil }

        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            let records = try JSONDecoder().decode([LRCLIBRecord].self, from: data)
            if let syncedMatch = records.first(where: { ($0.syncedLyrics?.isEmpty == false) }) {
                return buildDocument(from: syncedMatch)
            }
            if let plainMatch = records.first(where: { ($0.plainLyrics?.isEmpty == false) }) {
                return buildDocument(from: plainMatch)
            }
            return nil
        } catch {
            logger.debug("LRCLIB search failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func buildDocument(from record: LRCLIBRecord) -> LyricsDocument? {
        if let synced = record.syncedLyrics, !synced.isEmpty {
            let lines = Self.parseLRC(synced)
            if !lines.isEmpty {
                return LyricsDocument(lines: lines, plainLyrics: record.plainLyrics, isSynced: true)
            }
        }
        if let plain = record.plainLyrics, !plain.isEmpty {
            return LyricsDocument(lines: [], plainLyrics: plain, isSynced: false)
        }
        return nil
    }

    private struct LRCLIBRecord: Decodable {
        let syncedLyrics: String?
        let plainLyrics: String?
    }
}

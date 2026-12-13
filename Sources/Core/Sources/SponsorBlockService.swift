import Foundation
import OSLog

/// Non-music SponsorBlock segment interval for a YouTube video ID.
struct SkipSegment: Codable, Hashable, Sendable {
    let uuid: String
    let category: String
    let startTime: TimeInterval
    let endTime: TimeInterval
}

/// Fetches and caches SponsorBlock skip segments for audio-only YouTube tracks.
actor SponsorBlockService {
    static let shared = SponsorBlockService()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "SponsorBlock")
    private let session: URLSession
    private var cache: [String: [SkipSegment]] = [:]

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: config)
    }

    /// Returns cached or freshly fetched SponsorBlock skip segments for a YouTube videoID.
    func segments(for videoID: String) async -> [SkipSegment] {
        let isEnabled = UserDefaults.standard.object(forKey: "sponsorBlockEnabled") as? Bool ?? true
        guard isEnabled, !videoID.isEmpty else {
            return []
        }

        if let cached = cache[videoID] {
            return cached
        }

        guard let encodedID = videoID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(
                string: "https://sponsor.ajay.app/api/skipSegments?videoID=\(encodedID)&categories=%5B%22sponsor%22,%22intro%22,%22outro%22,%22selfpromo%22,%22music_offtopic%22%5D"
              ) else {
            return []
        }

        do {
            let (data, response) = try await session.data(from: url)
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 404 {
                cache[videoID] = []
                return []
            }
            guard let httpResponse = response as? HTTPURLResponse,
                  (200...299).contains(httpResponse.statusCode) else {
                return []
            }

            let rawItems = try JSONDecoder().decode([RawSponsorSegment].self, from: data)
            let parsed = rawItems.compactMap { item -> SkipSegment? in
                guard item.segment.count >= 2 else { return nil }
                let start = item.segment[0]
                let end = item.segment[1]
                guard end > start else { return nil }
                return SkipSegment(
                    uuid: item.UUID,
                    category: item.category,
                    startTime: start,
                    endTime: end
                )
            }
            .sorted { $0.startTime < $1.startTime }

            cache[videoID] = parsed
            return parsed
        } catch {
            logger.debug("SponsorBlock lookup skipped for \(videoID, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    /// Clears the in-memory SponsorBlock segment cache.
    func clearCache() {
        cache.removeAll()
    }

    private struct RawSponsorSegment: Decodable {
        let segment: [Double]
        let category: String
        let UUID: String
    }
}

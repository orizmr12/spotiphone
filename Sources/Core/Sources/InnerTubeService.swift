import Foundation
import JavaScriptCore
import OSLog
import SwiftData

/// Typed error surface for pure-Swift audio-only YouTube InnerTube extraction.
enum InnerTubeError: LocalizedError, Sendable {
    case invalidURL
    case networkFailed(String)
    case invalidResponse
    case noAudioStreamFound
    case invalidPlaylistURL
    case emptyPlaylist
    case cipherEvaluationFailed
    case gvsForbidden

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid YouTube endpoint URL."
        case .networkFailed(let message):
            return "YouTube request failed: \(message)"
        case .invalidResponse:
            return "Unexpected response from YouTube InnerTube."
        case .noAudioStreamFound:
            return "No audio-only (itag 140 / audio/mp4) stream found."
        case .invalidPlaylistURL:
            return "Could not extract a valid YouTube playlist ID."
        case .emptyPlaylist:
            return "No playable tracks found in this playlist."
        case .cipherEvaluationFailed:
            return "Unable to decipher protected audio stream URL."
        case .gvsForbidden:
            return "YouTube blocked direct download (HTTP 403). Use the YouTube tab, Audius, Local Files, or set a Custom Proxy URL in Settings."
        }
    }
}

/// Decoded YouTube playlist payload ready for SwiftData insertion.
struct YouTubePlaylistImport: Sendable {
    let playlistID: String
    let title: String
    let subtitle: String?
    let tracks: [TrackSnapshot]
}

/// Pure-Swift audio-only YouTube InnerTube search, playlist importer, and itag-140 burst-to-cache resolver.
actor InnerTubeService {
    static let shared = InnerTubeService()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "InnerTube")
    private let session: URLSession

    private var cachedPlayerJS: String?
    private var cachedPlayerJSURL: String?

    private static let searchURLString = "https://www.youtube.com/youtubei/v1/search?prettyPrint=false"
    private static let browseURLString = "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"
    private static let playerURLString = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"
    private static let iosClientVersion = "20.10.4"
    private static let iosUserAgent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)
    }

    // MARK: - Title Sanitizer

    /// Strips video/quality clutter such as "(Official Music Video)", "[4K]", and "(Lyrics)" and normalizes feat./ft. spacing.
    nonisolated static func sanitizeTitle(_ rawTitle: String) -> String {
        var cleaned = rawTitle

        let clutterPatterns = [
            #"\s*[\(\[]\s*(?:official\s+)?(?:music\s+)?(?:video|audio|lyric\s+video|lyrics|visualizer|mv|hd|4k|hq|explicit|clean|remastered(?:\s+\d{4})?)\s*[\)\]]"#,
            #"\s*[\(\[]\s*official\s*[\)\]]"#
        ]

        for pattern in clutterPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
            }
        }

        if let featRegex = try? NSRegularExpression(pattern: #"\s+(?:feat\.?|ft\.?)\s+"#, options: [.caseInsensitive]) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = featRegex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ft. ")
        }

        if let spacesRegex = try? NSRegularExpression(pattern: #"\s{2,}"#, options: []) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = spacesRegex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
        }

        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 1. Search

    /// Searches YouTube via InnerTube WEB client (audio-ready music filter) and returns TrackSnapshot items.
    func searchTracks(query: String, limit: Int = 25) async throws -> [TrackSnapshot] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let payload: [String: Any] = [
            "context": webClientContext(),
            "query": trimmed,
            "params": "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D"
        ]

        let root = try await postJSON(urlString: Self.searchURLString, body: payload, userAgent: nil)
        var renderers: [[String: Any]] = []
        collectDictionaries(named: "videoRenderer", in: root, into: &renderers)

        var seenIDs = Set<String>()
        var results: [TrackSnapshot] = []
        results.reserveCapacity(min(limit, renderers.count))

        for renderer in renderers {
            guard results.count < limit,
                  let snapshot = parseVideoRenderer(renderer),
                  case .youtubeInnerTube(let videoID) = snapshot.source,
                  seenIDs.insert(videoID).inserted else {
                continue
            }
            results.append(snapshot)
        }

        return results
    }

    // MARK: - 2. Playlist Importer

    /// Extracts a normalized playlist ID (without leading VL) from a YouTube / YT Music URL or raw ID.
    nonisolated static func extractPlaylistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed),
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let listItem = components.queryItems?.first(where: { $0.name == "list" })?.value,
           !listItem.isEmpty {
            return listItem.hasPrefix("VL") ? String(listItem.dropFirst(2)) : listItem
        }

        if trimmed.hasPrefix("VL"), trimmed.count > 4 {
            return String(trimmed.dropFirst(2))
        }

        let validPrefixes = ["PL", "OLAK5uy_", "RDCLAK", "UU", "LL", "FL"]
        if validPrefixes.contains(where: { trimmed.hasPrefix($0) }),
           trimmed.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil {
            return trimmed
        }

        return nil
    }

    /// Fetches playlist title and tracks via InnerTube /youtubei/v1/browse.
    func fetchPlaylist(urlOrID: String) async throws -> YouTubePlaylistImport {
        guard let playlistID = Self.extractPlaylistID(from: urlOrID) else {
            throw InnerTubeError.invalidPlaylistURL
        }

        let payload: [String: Any] = [
            "context": webClientContext(),
            "browseId": "VL\(playlistID)"
        ]

        let root = try await postJSON(urlString: Self.browseURLString, body: payload, userAgent: nil)

        var playlistVideoRenderers: [[String: Any]] = []
        collectDictionaries(named: "playlistVideoRenderer", in: root, into: &playlistVideoRenderers)

        var seenIDs = Set<String>()
        var tracks: [TrackSnapshot] = []

        for renderer in playlistVideoRenderers {
            guard let snapshot = parseVideoRenderer(renderer),
                  case .youtubeInnerTube(let videoID) = snapshot.source,
                  seenIDs.insert(videoID).inserted else {
                continue
            }
            tracks.append(snapshot)
        }

        if tracks.isEmpty {
            var musicItems: [[String: Any]] = []
            collectDictionaries(named: "musicResponsiveListItemRenderer", in: root, into: &musicItems)
            for item in musicItems {
                guard let snapshot = parseMusicResponsiveItem(item),
                      case .youtubeInnerTube(let videoID) = snapshot.source,
                      seenIDs.insert(videoID).inserted else {
                    continue
                }
                tracks.append(snapshot)
            }
        }

        guard !tracks.isEmpty else {
            throw InnerTubeError.emptyPlaylist
        }

        let title = extractPlaylistTitle(from: root) ?? "YouTube Playlist"
        let subtitle = "\(tracks.count) tracks"

        return YouTubePlaylistImport(
            playlistID: playlistID,
            title: title,
            subtitle: subtitle,
            tracks: tracks
        )
    }

    /// Fetches a YouTube playlist and persists its tracks + ordered Playlist record in SwiftData.
    @MainActor
    static func importPlaylist(urlOrID: String, into modelContext: ModelContext) async throws -> Playlist {
        let imported = try await InnerTubeService.shared.fetchPlaylist(urlOrID: urlOrID)

        let existingTracks = (try? modelContext.fetch(FetchDescriptor<Track>())) ?? []
        var existingByVideoID: [String: Track] = [:]
        for track in existingTracks {
            if case .youtubeInnerTube(let videoID) = track.source {
                existingByVideoID[videoID] = track
            }
        }

        var playlistTracks: [Track] = []
        playlistTracks.reserveCapacity(imported.tracks.count)

        for snapshot in imported.tracks {
            guard case .youtubeInnerTube(let videoID) = snapshot.source else { continue }
            if let existing = existingByVideoID[videoID] {
                playlistTracks.append(existing)
            } else {
                let newTrack = Track(
                    id: snapshot.id,
                    title: snapshot.title,
                    artist: snapshot.artist,
                    album: snapshot.album,
                    duration: snapshot.duration,
                    source: snapshot.source,
                    artworkURL: snapshot.artworkURL
                )
                modelContext.insert(newTrack)
                existingByVideoID[videoID] = newTrack
                playlistTracks.append(newTrack)
            }
        }

        let playlist = Playlist(
            name: imported.title,
            subtitle: imported.subtitle,
            symbolName: "music.note.list",
            accentHex: "#38BDF8",
            trackOrderIDs: playlistTracks.map(\.id),
            tracks: playlistTracks
        )
        modelContext.insert(playlist)
        try modelContext.save()
        return playlist
    }

    // MARK: - 3. Audio-Only Stream Resolution (itag 140 / audio/mp4)

    /// Resolves a direct audio-only itag 140 / audio/mp4 stream URL, prioritizing any user-configured Custom Proxy URL first.
    func resolveAudioStreamURL(for videoID: String) async throws -> URL {
        // Client 1 (Priority): Optional Custom Invidious / Piped Proxy Override
        let customProxy = UserDefaults.standard.string(forKey: "customProxyURL")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !customProxy.isEmpty,
           let url = try? await resolveWithCustomProxy(baseURLString: customProxy, videoID: videoID) {
            return url
        }

        // Client 2: IOS
        if let url = try? await resolveWithIOSClient(videoID: videoID) {
            return url
        }

        // Client 3: TVHTML5_SIMPLY_EMBEDDED_PLAYER
        if let url = try? await resolveWithTVEmbeddedClient(videoID: videoID) {
            return url
        }

        throw InnerTubeError.noAudioStreamFound
    }

    // MARK: - 4. Burst-to-Cache Audio Playback

    /// Burst-downloads the audio-only itag 140 .m4a stream into StreamCacheManager and returns the local file URL.
    func fetchCachedAudioURL(for videoID: String) async throws -> URL {
        let cacheKey = "\(videoID)_140.m4a"
        if let cachedURL = await StreamCacheManager.shared.cachedFileURL(forKey: cacheKey) {
            return cachedURL
        }

        let streamURL = try await resolveAudioStreamURL(for: videoID)
        var request = URLRequest(url: streamURL)
        request.setValue(Self.iosUserAgent, forHTTPHeaderField: "User-Agent")

        let tempURL: URL
        let response: URLResponse
        do {
            (tempURL, response) = try await session.download(for: request)
        } catch {
            throw InnerTubeError.networkFailed(error.localizedDescription)
        }
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            if httpResponse.statusCode == 403 {
                throw InnerTubeError.gvsForbidden
            }
            throw InnerTubeError.networkFailed("HTTP \(httpResponse.statusCode)")
        }

        return try await StreamCacheManager.shared.storeFile(from: tempURL, forKey: cacheKey)
    }

    // MARK: - Client Implementations

    private func resolveWithIOSClient(videoID: String) async throws -> URL {
        let context: [String: Any] = [
            "client": [
                "clientName": "IOS",
                "clientVersion": Self.iosClientVersion,
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iOS",
                "osVersion": "18.3.2.22D82",
                "hl": "en",
                "gl": "US"
            ]
        ]
        let payload: [String: Any] = [
            "context": context,
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        let headers = [
            "X-YouTube-Client-Name": "5",
            "X-YouTube-Client-Version": Self.iosClientVersion
        ]
        let root = try await postJSON(
            urlString: Self.playerURLString,
            body: payload,
            userAgent: Self.iosUserAgent,
            extraHeaders: headers
        )
        return try await extractAudioOnlyFormatURL(from: root, videoID: videoID, skipNTransform: true)
    }

    private func resolveWithTVEmbeddedClient(videoID: String) async throws -> URL {
        let context: [String: Any] = [
            "client": [
                "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                "clientVersion": "2.0",
                "hl": "en",
                "gl": "US"
            ],
            "thirdParty": [
                "embedUrl": "https://www.youtube.com"
            ]
        ]
        let payload: [String: Any] = [
            "context": context,
            "videoId": videoID,
            "playbackContext": [
                "contentPlaybackContext": [
                    "signatureTimestamp": 20073
                ]
            ],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        let root = try await postJSON(urlString: Self.playerURLString, body: payload, userAgent: nil)
        return try await extractAudioOnlyFormatURL(from: root, videoID: videoID)
    }

    private func resolveWithCustomProxy(baseURLString: String, videoID: String) async throws -> URL {
        let trimmedBase = baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // Try Invidious schema: /api/v1/videos/<videoID>
        if let invidiousURL = URL(string: "\(trimmedBase)/api/v1/videos/\(videoID)") {
            if let root = try? await getJSON(url: invidiousURL),
               let adaptiveFormats = root["adaptiveFormats"] as? [[String: Any]],
               let matchedURL = selectAudioOnlyFormatURL(from: adaptiveFormats) {
                return matchedURL
            }
        }

        // Try Piped schema: /streams/<videoID>
        if let pipedURL = URL(string: "\(trimmedBase)/streams/\(videoID)") {
            if let root = try? await getJSON(url: pipedURL),
               let audioStreams = root["audioStreams"] as? [[String: Any]] {
                if let m4a = audioStreams.first(where: {
                    let mime = ($0["mimeType"] as? String ?? "").lowercased()
                    return mime.contains("audio/mp4")
                }), let urlString = m4a["url"] as? String, let parsed = URL(string: urlString) {
                    return parsed
                }
                if let first = audioStreams.first,
                   let urlString = first["url"] as? String,
                   let parsed = URL(string: urlString) {
                    return parsed
                }
            }
        }

        throw InnerTubeError.noAudioStreamFound
    }

    private func extractAudioOnlyFormatURL(
        from root: [String: Any],
        videoID: String,
        skipNTransform: Bool = false
    ) async throws -> URL {
        guard let streamingData = root["streamingData"] as? [String: Any],
              let adaptiveFormats = streamingData["adaptiveFormats"] as? [[String: Any]] else {
            throw InnerTubeError.noAudioStreamFound
        }

        // Filter strictly for audio-only itag 140 first, then audio/mp4 fallback; never video formats.
        let audioCandidates = adaptiveFormats.filter { format in
            let itag = format["itag"] as? Int
            let mimeType = (format["mimeType"] as? String ?? "").lowercased()
            let isAudioOnly = mimeType.contains("audio/") && !mimeType.contains("video/")
            return itag == 140 || (isAudioOnly && mimeType.contains("audio/mp4"))
        }

        let prioritized = audioCandidates.sorted { lhs, rhs in
            ((lhs["itag"] as? Int) == 140 ? 0 : 1) < ((rhs["itag"] as? Int) == 140 ? 0 : 1)
        }

        for format in prioritized {
            if let directURLString = format["url"] as? String,
               let directURL = URL(string: directURLString) {
                if skipNTransform {
                    return directURL
                }
                if let transformed = try? await applyNParameterTransformIfNeeded(to: directURL, videoID: videoID) {
                    return transformed
                }
                return directURL
            }

            if let cipherString = (format["signatureCipher"] as? String) ?? (format["cipher"] as? String),
               let decipheredURL = try? await decipherSignatureCipher(cipherString, videoID: videoID) {
                return decipheredURL
            }
        }

        throw InnerTubeError.noAudioStreamFound
    }

    private func selectAudioOnlyFormatURL(from adaptiveFormats: [[String: Any]]) -> URL? {
        let itag140 = adaptiveFormats.first { format in
            let itagString = format["itag"] as? String
            let itagInt = format["itag"] as? Int
            return itagInt == 140 || itagString == "140"
        }
        if let itag140,
           let urlString = itag140["url"] as? String,
           let parsed = URL(string: urlString) {
            return parsed
        }

        let mp4Audio = adaptiveFormats.first { format in
            let mime = (format["type"] as? String ?? format["mimeType"] as? String ?? "").lowercased()
            return mime.contains("audio/mp4") && !mime.contains("video/")
        }
        if let mp4Audio,
           let urlString = mp4Audio["url"] as? String,
           let parsed = URL(string: urlString) {
            return parsed
        }
        return nil
    }

    // MARK: - On-Device JavaScriptCore Cipher & Throttle Evaluator

    private func decipherSignatureCipher(_ cipherQuery: String, videoID: String) async throws -> URL {
        var components = URLComponents()
        components.percentEncodedQuery = cipherQuery
        let items = components.queryItems ?? []

        guard let rawURL = items.first(where: { $0.name == "url" })?.value,
              var urlComponents = URLComponents(string: rawURL) else {
            throw InnerTubeError.cipherEvaluationFailed
        }

        let sp = items.first(where: { $0.name == "sp" })?.value ?? "signature"
        guard let encryptedSig = items.first(where: { $0.name == "s" })?.value else {
            throw InnerTubeError.cipherEvaluationFailed
        }

        let playerJS = try await loadPlayerJavaScript(for: videoID)
        guard let decipheredSig = evaluateSignatureDecipher(encryptedSig: encryptedSig, in: playerJS) else {
            throw InnerTubeError.cipherEvaluationFailed
        }

        var queryItems = urlComponents.queryItems ?? []
        queryItems.removeAll { $0.name == sp }
        queryItems.append(URLQueryItem(name: sp, value: decipheredSig))
        urlComponents.queryItems = queryItems

        guard let finalURL = urlComponents.url else {
            throw InnerTubeError.cipherEvaluationFailed
        }
        return try await applyNParameterTransformIfNeeded(to: finalURL, videoID: videoID)
    }

    private func applyNParameterTransformIfNeeded(to url: URL, videoID: String) async throws -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var queryItems = components.queryItems,
              let nIndex = queryItems.firstIndex(where: { $0.name == "n" }),
              let nValue = queryItems[nIndex].value,
              !nValue.isEmpty else {
            return url
        }

        guard let playerJS = try? await loadPlayerJavaScript(for: videoID),
              let transformed = evaluateNTransform(nValue: nValue, in: playerJS),
              !transformed.isEmpty else {
            return url
        }

        queryItems[nIndex] = URLQueryItem(name: "n", value: transformed)
        components.queryItems = queryItems
        return components.url ?? url
    }

    private func loadPlayerJavaScript(for videoID: String) async throws -> String {
        if let cachedPlayerJS {
            return cachedPlayerJS
        }

        guard let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)") else {
            throw InnerTubeError.invalidURL
        }

        var request = URLRequest(url: watchURL)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )

        let (htmlData, _) = try await session.data(for: request)
        guard let html = String(data: htmlData, encoding: .utf8),
              let jsPath = firstMatch(pattern: #"(/s/player/[A-Za-z0-9_-]+/player_ias\.vflset/[^"']+/base\.js|/s/player/[A-Za-z0-9_-]+/base\.js)"#, in: html),
              let jsURL = URL(string: "https://www.youtube.com\(jsPath)") else {
            throw InnerTubeError.cipherEvaluationFailed
        }

        if jsURL.absoluteString == cachedPlayerJSURL, let cachedPlayerJS {
            return cachedPlayerJS
        }

        let (jsData, _) = try await session.data(from: jsURL)
        guard let jsSource = String(data: jsData, encoding: .utf8) else {
            throw InnerTubeError.cipherEvaluationFailed
        }

        cachedPlayerJSURL = jsURL.absoluteString
        cachedPlayerJS = jsSource
        return jsSource
    }

    private func evaluateSignatureDecipher(encryptedSig: String, in playerJS: String) -> String? {
        let patterns = [
            #"\b[cs]\s*&&\s*[adf]\.set\([^,]+\s*,\s*encodeURIComponent\(([a-zA-Z0-9$]+)\("#,
            #"\bm=([a-zA-Z0-9$]{2,})\(decodeURIComponent\(h\.s\)\)"#,
            #"([a-zA-Z0-9$]+)\s*=\s*function\(a\)\s*\{\s*a\s*=\s*a\.split\(""\)"#
        ]

        var funcName: String?
        for pattern in patterns {
            if let matched = firstMatch(pattern: pattern, in: playerJS) {
                funcName = matched
                break
            }
        }
        guard let funcName else { return nil }

        let escapedName = NSRegularExpression.escapedPattern(for: funcName)
        guard let funcBody = firstMatch(
            pattern: "(?:var |let |const )?\(escapedName)\\s*=\\s*function\\(a\\)\\s*\\{([^}]+)\\}",
            in: playerJS,
            group: 0
        ) else {
            return nil
        }

        var helperScript = ""
        if let helperName = firstMatch(pattern: #";([A-Za-z0-9$]{2,})\.[A-Za-z0-9$]{2,}\(a,"#, in: funcBody) {
            let escapedHelper = NSRegularExpression.escapedPattern(for: helperName)
            if let helperObj = firstMatch(
                pattern: "var \(escapedHelper)=\\{[\\s\\S]*?\\};",
                in: playerJS,
                group: 0
            ) {
                helperScript = helperObj
            }
        }

        guard let context = JSContext() else { return nil }
        context.exceptionHandler = { [logger] _, exception in
            if let message = exception?.toString() {
                logger.debug("JSCipher exception: \(message, privacy: .public)")
            }
        }

        context.evaluateScript("\(helperScript)\n\(funcBody)")
        let fnValue = context.objectForKeyedSubscript(funcName)
        let result = fnValue?.call(withArguments: [encryptedSig])
        return result?.toString()
    }

    private func evaluateNTransform(nValue: String, in playerJS: String) -> String? {
        guard let nFuncName = firstMatch(
            pattern: #"\.get\("n"\)\)&&\(b=([a-zA-Z0-9$]+)(?:\[(\d+)\])?\(b\)"#,
            in: playerJS
        ) else {
            return nil
        }

        let escapedName = NSRegularExpression.escapedPattern(for: nFuncName)
        guard let funcSource = firstMatch(
            pattern: "(?:var |let |const )?\(escapedName)\\s*=\\s*function\\(a\\)\\s*\\{[\\s\\S]{10,4000}?return a\\.join\\(\"\"\\)\\};",
            in: playerJS,
            group: 0
        ) else {
            return nil
        }

        guard let context = JSContext() else { return nil }
        context.exceptionHandler = { [logger] _, exception in
            if let message = exception?.toString() {
                logger.debug("JS n-transform exception: \(message, privacy: .public)")
            }
        }

        context.evaluateScript(funcSource)
        let fnValue = context.objectForKeyedSubscript(nFuncName)
        let result = fnValue?.call(withArguments: [nValue])
        let stringResult = result?.toString()
        return (stringResult == "undefined" || stringResult == nil) ? nil : stringResult
    }

    // MARK: - Networking & JSON Traversal Helpers

    private func webClientContext() -> [String: Any] {
        [
            "client": [
                "clientName": "WEB",
                "clientVersion": "2.20250101.00.00",
                "hl": "en",
                "gl": "US"
            ]
        ]
    }

    private func postJSON(
        urlString: String,
        body: [String: Any],
        userAgent: String?,
        extraHeaders: [String: String] = [:]
    ) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else {
            throw InnerTubeError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let userAgent {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        for (header, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            throw InnerTubeError.invalidResponse
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw InnerTubeError.networkFailed(error.localizedDescription)
        }

        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            if httpResponse.statusCode == 403 {
                throw InnerTubeError.gvsForbidden
            }
            throw InnerTubeError.networkFailed("HTTP \(httpResponse.statusCode)")
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidResponse
        }
        return json
    }

    private func getJSON(url: URL) async throws -> [String: Any] {
        let (data, response) = try await session.data(from: url)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            if httpResponse.statusCode == 403 {
                throw InnerTubeError.gvsForbidden
            }
            throw InnerTubeError.networkFailed("HTTP \(httpResponse.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidResponse
        }
        return json
    }

    private func collectDictionaries(named key: String, in node: Any, into results: inout [[String: Any]]) {
        if let dict = node as? [String: Any] {
            if let target = dict[key] as? [String: Any] {
                results.append(target)
            }
            for value in dict.values {
                collectDictionaries(named: key, in: value, into: &results)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectDictionaries(named: key, in: element, into: &results)
            }
        }
    }

    private func parseVideoRenderer(_ renderer: [String: Any]) -> TrackSnapshot? {
        guard let videoID = renderer["videoId"] as? String, !videoID.isEmpty else {
            return nil
        }

        let rawTitle = extractText(from: renderer["title"]) ?? ""
        let cleanTitle = Self.sanitizeTitle(rawTitle)
        guard !cleanTitle.isEmpty else { return nil }

        let rawArtist = extractText(from: renderer["ownerText"])
            ?? extractText(from: renderer["longBylineText"])
            ?? extractText(from: renderer["shortBylineText"])
            ?? "YouTube Audio"
        let cleanArtist = rawArtist.replacingOccurrences(of: " - Topic", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let lengthString = extractText(from: renderer["lengthText"]) ?? ""
        let durationSeconds = parseDurationString(lengthString)
            ?? Double(renderer["lengthSeconds"] as? String ?? "")
            ?? 0

        return TrackSnapshot(
            id: UUID(),
            title: cleanTitle,
            artist: cleanArtist.isEmpty ? "YouTube Audio" : cleanArtist,
            album: "YouTube Audio",
            duration: durationSeconds,
            source: .youtubeInnerTube(videoID: videoID),
            artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg",
            cachedArtworkData: nil,
            isSavedOffline: false,
            offlineRelativePath: nil,
            isFavorite: false,
            playCount: 0,
            dateAdded: Date(),
            lastPlayedAt: nil
        )
    }

    private func parseMusicResponsiveItem(_ renderer: [String: Any]) -> TrackSnapshot? {
        guard let playlistItemData = renderer["playlistItemData"] as? [String: Any],
              let videoID = playlistItemData["videoId"] as? String,
              !videoID.isEmpty,
              let flexColumns = renderer["flexColumns"] as? [[String: Any]],
              !flexColumns.isEmpty else {
            return nil
        }

        let rawTitle = extractText(from: (flexColumns.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"]) ?? ""
        let cleanTitle = Self.sanitizeTitle(rawTitle)
        guard !cleanTitle.isEmpty else { return nil }

        let artistColumn = flexColumns.count > 1
            ? (flexColumns[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"]
            : nil
        let rawArtist = extractText(from: artistColumn) ?? "YouTube Music"

        return TrackSnapshot(
            id: UUID(),
            title: cleanTitle,
            artist: rawArtist,
            album: "YouTube Music",
            duration: 0,
            source: .youtubeInnerTube(videoID: videoID),
            artworkURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg",
            cachedArtworkData: nil,
            isSavedOffline: false,
            offlineRelativePath: nil,
            isFavorite: false,
            playCount: 0,
            dateAdded: Date(),
            lastPlayedAt: nil
        )
    }

    private func extractPlaylistTitle(from root: [String: Any]) -> String? {
        if let metadata = root["metadata"] as? [String: Any],
           let playlistMeta = metadata["playlistMetadataRenderer"] as? [String: Any],
           let title = playlistMeta["title"] as? String,
           !title.isEmpty {
            return title
        }

        var headers: [[String: Any]] = []
        collectDictionaries(named: "playlistHeaderRenderer", in: root, into: &headers)
        if let header = headers.first,
           let title = extractText(from: header["title"]),
           !title.isEmpty {
            return title
        }
        return nil
    }

    private func extractText(from node: Any?) -> String? {
        guard let dict = node as? [String: Any] else { return nil }
        if let simpleText = dict["simpleText"] as? String {
            return simpleText
        }
        if let runs = dict["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private func parseDurationString(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        switch parts.count {
        case 2:
            return parts[0] * 60 + parts[1]
        case 3:
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default:
            return nil
        }
    }

    private func firstMatch(pattern: String, in text: String, group: Int = 1) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              group < match.numberOfRanges,
              let swiftRange = Range(match.range(at: group), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}

import Foundation
import OSLog

/// Typed error surface for Audius host discovery, search, and audio stream burst-loading.
enum AudiusError: LocalizedError, Sendable {
    case hostDiscoveryFailed
    case invalidURL
    case networkFailed(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .hostDiscoveryFailed:
            return "Unable to discover an available Audius discovery node."
        case .invalidURL:
            return "Invalid Audius API URL."
        case .networkFailed(let message):
            return "Audius request failed: \(message)"
        case .invalidResponse:
            return "Unexpected response from Audius."
        }
    }
}

/// Discovers Audius API nodes, searches indie tracks, and burst-downloads streams into StreamCacheManager.
actor AudiusService {
    static let shared = AudiusService()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "Audius")
    private let session: URLSession
    private var discoveredHosts: [String] = []
    private var currentHostIndex: Int = 0

    private static let appName = "Spotiphone"

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)
    }

    /// Searches Audius tracks via /v1/tracks/search and returns TrackSnapshot items.
    func searchTracks(query: String, limit: Int = 25) async throws -> [TrackSnapshot] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let encodedQuery = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            throw AudiusError.invalidURL
        }

        let host = try await activeHost(forceRefresh: false)
        let urlString = "\(host)/v1/tracks/search?query=\(encodedQuery)&app_name=\(Self.appName)&limit=\(limit)"
        guard let url = URL(string: urlString) else {
            throw AudiusError.invalidURL
        }

        let data: Data
        do {
            let (fetched, response) = try await session.data(from: url)
            if let httpResponse = response as? HTTPURLResponse,
               !(200...299).contains(httpResponse.statusCode) {
                let refreshedHost = try await rotateOrRefreshHost()
                guard let retryURL = URL(string: "\(refreshedHost)/v1/tracks/search?query=\(encodedQuery)&app_name=\(Self.appName)&limit=\(limit)") else {
                    throw AudiusError.invalidURL
                }
                let (retryData, retryResponse) = try await session.data(from: retryURL)
                if let retryHTTP = retryResponse as? HTTPURLResponse,
                   !(200...299).contains(retryHTTP.statusCode) {
                    throw AudiusError.networkFailed("HTTP \(retryHTTP.statusCode)")
                }
                data = retryData
            } else {
                data = fetched
            }
        } catch let err as AudiusError {
            throw err
        } catch {
            throw AudiusError.networkFailed(error.localizedDescription)
        }

        do {
            let decoded = try JSONDecoder().decode(AudiusSearchResponse.self, from: data)
            return decoded.data.compactMap { item -> TrackSnapshot? in
                guard !item.id.isEmpty, !item.title.isEmpty else { return nil }
                let artistName = item.user?.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return TrackSnapshot(
                    id: UUID(),
                    title: item.title,
                    artist: (artistName?.isEmpty == false ? artistName : nil) ?? "Audius Artist",
                    album: "Audius",
                    duration: TimeInterval(max(0, item.duration ?? 0)),
                    source: .audiusStream(trackID: item.id),
                    artworkURL: item.artwork?.preferredURL,
                    cachedArtworkData: nil,
                    isSavedOffline: false,
                    offlineRelativePath: nil,
                    isFavorite: false,
                    playCount: 0,
                    dateAdded: Date(),
                    lastPlayedAt: nil
                )
            }
        } catch {
            throw AudiusError.invalidResponse
        }
    }

    /// Burst-downloads an Audius track stream into StreamCacheManager and returns the local cached file URL.
    func fetchCachedAudioURL(for trackID: String) async throws -> URL {
        let cacheKey = "audius_\(trackID).m4a"
        if let cachedURL = await StreamCacheManager.shared.cachedFileURL(forKey: cacheKey) {
            return cachedURL
        }

        let host = try await activeHost(forceRefresh: false)
        guard let encodedID = trackID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let streamURL = URL(string: "\(host)/v1/tracks/\(encodedID)/stream?app_name=\(Self.appName)") else {
            throw AudiusError.invalidURL
        }

        let tempURL: URL
        let response: URLResponse
        do {
            (tempURL, response) = try await session.download(from: streamURL)
        } catch {
            throw AudiusError.networkFailed(error.localizedDescription)
        }
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            logger.debug("Audius stream failed with status \(httpResponse.statusCode, privacy: .public)")
            throw AudiusError.networkFailed("HTTP \(httpResponse.statusCode)")
        }

        return try await StreamCacheManager.shared.storeFile(from: tempURL, forKey: cacheKey)
    }

    // MARK: - Host Discovery

    private func activeHost(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, currentHostIndex < discoveredHosts.count {
            return discoveredHosts[currentHostIndex]
        }

        guard let discoveryURL = URL(string: "https://api.audius.co") else {
            throw AudiusError.invalidURL
        }

        let data: Data
        do {
            let (fetched, response) = try await session.data(from: discoveryURL)
            if let httpResponse = response as? HTTPURLResponse,
               !(200...299).contains(httpResponse.statusCode) {
                throw AudiusError.hostDiscoveryFailed
            }
            data = fetched
        } catch let err as AudiusError {
            throw err
        } catch {
            throw AudiusError.hostDiscoveryFailed
        }

        guard let decoded = try? JSONDecoder().decode(AudiusDiscoveryResponse.self, from: data) else {
            throw AudiusError.hostDiscoveryFailed
        }

        let cleaned = decoded.data
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { $0.hasPrefix("https://") }
        guard !cleaned.isEmpty else {
            throw AudiusError.hostDiscoveryFailed
        }

        discoveredHosts = cleaned.shuffled()
        currentHostIndex = 0
        return discoveredHosts[0]
    }

    private func rotateOrRefreshHost() async throws -> String {
        if currentHostIndex + 1 < discoveredHosts.count {
            currentHostIndex += 1
            return discoveredHosts[currentHostIndex]
        }
        return try await activeHost(forceRefresh: true)
    }

    // MARK: - Decodable Schemas

    private struct AudiusDiscoveryResponse: Decodable {
        let data: [String]
    }

    private struct AudiusSearchResponse: Decodable {
        let data: [AudiusTrackItem]
    }

    private struct AudiusTrackItem: Decodable {
        let id: String
        let title: String
        let duration: Int?
        let user: AudiusUser?
        let artwork: AudiusArtwork?
    }

    private struct AudiusUser: Decodable {
        let name: String
    }

    private struct AudiusArtwork: Decodable {
        let size150: String?
        let size480: String?
        let size1000: String?

        enum CodingKeys: String, CodingKey {
            case size150 = "150x150"
            case size480 = "480x480"
            case size1000 = "1000x1000"
        }

        var preferredURL: String? {
            size480 ?? size1000 ?? size150
        }
    }
}

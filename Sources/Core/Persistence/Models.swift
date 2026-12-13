import Foundation
import SwiftData

/// Identifies the origin of an audio-only track without ever referencing video playback streams.
enum TrackSource: Codable, Hashable, Sendable {
    case localFile(relativePath: String)
    case youtubeInnerTube(videoID: String)
    case audiusStream(trackID: String)

    /// Human-readable source identifier stored in PlayHistoryEvent records.
    var sourceTypeLabel: String {
        switch self {
        case .localFile:
            return "local"
        case .youtubeInnerTube:
            return "youtube"
        case .audiusStream:
            return "audius"
        }
    }

    /// Deterministic stream cache key for network-sourced audio files.
    var streamCacheKey: String? {
        switch self {
        case .localFile:
            return nil
        case .youtubeInnerTube(let videoID):
            return "\(videoID)_140.m4a"
        case .audiusStream(let trackID):
            return "audius_\(trackID).m4a"
        }
    }
}

/// Value-type, Sendable representation of a Track for safe cross-actor audio and caching operations.
struct TrackSnapshot: Codable, Hashable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var source: TrackSource
    var artworkURL: String?
    var cachedArtworkData: Data?
    var isSavedOffline: Bool
    var offlineRelativePath: String?
    var isFavorite: Bool
    var playCount: Int
    var dateAdded: Date
    var lastPlayedAt: Date?
}

/// Persistent music library track stored via SwiftData.
@Model
final class Track {
    @Attribute(.unique) var id: UUID
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    var source: TrackSource
    var artworkURL: String?
    @Attribute(.externalStorage) var cachedArtworkData: Data?
    var isSavedOffline: Bool
    var offlineRelativePath: String?
    var isFavorite: Bool
    var playCount: Int
    var dateAdded: Date
    var lastPlayedAt: Date?

    init(
        id: UUID = UUID(),
        title: String,
        artist: String,
        album: String = "",
        duration: TimeInterval = 0,
        source: TrackSource,
        artworkURL: String? = nil,
        cachedArtworkData: Data? = nil,
        isSavedOffline: Bool = false,
        offlineRelativePath: String? = nil,
        isFavorite: Bool = false,
        playCount: Int = 0,
        dateAdded: Date = Date(),
        lastPlayedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.source = source
        self.artworkURL = artworkURL
        self.cachedArtworkData = cachedArtworkData
        self.isSavedOffline = isSavedOffline
        self.offlineRelativePath = offlineRelativePath
        self.isFavorite = isFavorite
        self.playCount = playCount
        self.dateAdded = dateAdded
        self.lastPlayedAt = lastPlayedAt
    }

    /// Creates an immutable Sendable snapshot for audio engine and actor consumers.
    func snapshot() -> TrackSnapshot {
        TrackSnapshot(
            id: id,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            source: source,
            artworkURL: artworkURL,
            cachedArtworkData: cachedArtworkData,
            isSavedOffline: isSavedOffline,
            offlineRelativePath: offlineRelativePath,
            isFavorite: isFavorite,
            playCount: playCount,
            dateAdded: dateAdded,
            lastPlayedAt: lastPlayedAt
        )
    }
}

/// Persistent user playlist preserving custom drag-to-reorder sequence via trackOrderIDs.
@Model
final class Playlist {
    @Attribute(.unique) var id: UUID
    var name: String
    var subtitle: String?
    var symbolName: String
    var accentHex: String
    var createdAt: Date
    var trackOrderIDs: [UUID]
    @Relationship(deleteRule: .nullify) var tracks: [Track]

    init(
        id: UUID = UUID(),
        name: String,
        subtitle: String? = nil,
        symbolName: String = "music.note.list",
        accentHex: String = "#38BDF8",
        createdAt: Date = Date(),
        trackOrderIDs: [UUID] = [],
        tracks: [Track] = []
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.accentHex = accentHex
        self.createdAt = createdAt
        self.trackOrderIDs = trackOrderIDs.isEmpty ? tracks.map(\.id) : trackOrderIDs
        self.tracks = tracks
    }

    /// Returns tracks sorted in the user's persisted trackOrderIDs order, appending any unordered tracks at the end.
    var orderedTracks: [Track] {
        let lookup = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        var seen = Set<UUID>()
        var result: [Track] = []
        result.reserveCapacity(tracks.count)

        for id in trackOrderIDs {
            if let track = lookup[id], seen.insert(id).inserted {
                result.append(track)
            }
        }
        for track in tracks where seen.insert(track.id).inserted {
            result.append(track)
        }
        return result
    }
}

/// Listening session event logged for Heavy Rotation, Recently Played, and Wrapped Receipt analytics.
@Model
final class PlayHistoryEvent {
    @Attribute(.unique) var id: UUID
    var trackID: UUID
    var trackTitle: String
    var artistName: String
    var sourceType: String
    var playedAt: Date
    var secondsListened: TimeInterval

    init(
        id: UUID = UUID(),
        trackID: UUID,
        trackTitle: String,
        artistName: String,
        sourceType: String,
        playedAt: Date = Date(),
        secondsListened: TimeInterval
    ) {
        self.id = id
        self.trackID = trackID
        self.trackTitle = trackTitle
        self.artistName = artistName
        self.sourceType = sourceType
        self.playedAt = playedAt
        self.secondsListened = secondsListened
    }
}

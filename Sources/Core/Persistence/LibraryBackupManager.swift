import Foundation
import OSLog
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Typed error surface for JSON library backup export and restoration.
enum BackupError: LocalizedError, Sendable {
    case accessDenied
    case encodeFailed(String)
    case decodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            return "Permission denied while reading backup file."
        case .encodeFailed(let message):
            return "Failed to encode library backup: \(message)"
        case .decodeFailed(let message):
            return "Invalid library backup JSON: \(message)"
        }
    }
}

/// Complete portable JSON snapshot of Tracks, Playlists, PlayHistoryEvents, and EQ/DSP settings.
struct OLEDLibraryBackup: Codable, Sendable {
    struct BackupTrack: Codable, Sendable {
        let id: UUID
        let title: String
        let artist: String
        let album: String
        let duration: TimeInterval
        let source: TrackSource
        let artworkURL: String?
        let isFavorite: Bool
        let playCount: Int
        let dateAdded: Date
        let lastPlayedAt: Date?
    }

    struct BackupPlaylist: Codable, Sendable {
        let id: UUID
        let name: String
        let subtitle: String?
        let symbolName: String
        let accentHex: String
        let createdAt: Date
        let trackOrderIDs: [UUID]
    }

    struct BackupPlayHistoryEvent: Codable, Sendable {
        let id: UUID
        let trackID: UUID
        let trackTitle: String
        let artistName: String
        let sourceType: String
        let playedAt: Date
        let secondsListened: TimeInterval
    }

    struct BackupAudioSettings: Codable, Sendable {
        let eqBands: [EQBandConfig]
        let eqPreset: EQPreset
        let playbackRate: Float
        let pitchCents: Float
        let reverbWetDryMix: Float
        let crossfadeDuration: TimeInterval
        let isLimiterEnabled: Bool
    }

    let version: Int
    let exportedAt: Date
    let tracks: [BackupTrack]
    let playlists: [BackupPlaylist]
    let history: [BackupPlayHistoryEvent]
    let audioSettings: BackupAudioSettings
}

/// Counts of entities added during a JSON backup import.
struct BackupRestoreSummary: Sendable {
    let tracksImported: Int
    let playlistsImported: Int
    let historyEventsImported: Int
}

/// SwiftUI FileDocument wrapper enabling `.fileExporter` JSON backup creation.
struct OLEDLibraryBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    let data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Encodes and decodes full library JSON backups so tracks, playlists, history, and EQ settings survive 7-day re-signs.
actor LibraryBackupManager {
    static let shared = LibraryBackupManager()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "LibraryBackup")

    private init() {}

    /// Serializes an OLEDLibraryBackup snapshot into pretty-printed ISO-8601 JSON data.
    func encodeBackup(_ backup: OLEDLibraryBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            return try encoder.encode(backup)
        } catch {
            throw BackupError.encodeFailed(error.localizedDescription)
        }
    }

    /// Reads and decodes a security-scoped JSON backup file selected via `.fileImporter`.
    func decodeBackup(from securityScopedURL: URL) throws -> OLEDLibraryBackup {
        let accessed = securityScopedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                securityScopedURL.stopAccessingSecurityScopedResource()
            }
        }

        let data: Data
        do {
            data = try Data(contentsOf: securityScopedURL)
        } catch {
            if !accessed {
                throw BackupError.accessDenied
            }
            throw BackupError.decodeFailed(error.localizedDescription)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(OLEDLibraryBackup.self, from: data)
        } catch {
            throw BackupError.decodeFailed(error.localizedDescription)
        }
    }

    /// Builds a complete OLEDLibraryBackup snapshot on MainActor from SwiftData + AudioEngineManager.
    @MainActor
    static func buildBackup(from modelContext: ModelContext, audioEngine: AudioEngineManager) -> OLEDLibraryBackup {
        let tracks = (try? modelContext.fetch(FetchDescriptor<Track>())) ?? []
        let playlists = (try? modelContext.fetch(FetchDescriptor<Playlist>())) ?? []
        let events = (try? modelContext.fetch(FetchDescriptor<PlayHistoryEvent>())) ?? []

        let backupTracks = tracks.map {
            OLEDLibraryBackup.BackupTrack(
                id: $0.id,
                title: $0.title,
                artist: $0.artist,
                album: $0.album,
                duration: $0.duration,
                source: $0.source,
                artworkURL: $0.artworkURL,
                isFavorite: $0.isFavorite,
                playCount: $0.playCount,
                dateAdded: $0.dateAdded,
                lastPlayedAt: $0.lastPlayedAt
            )
        }

        let backupPlaylists = playlists.map {
            OLEDLibraryBackup.BackupPlaylist(
                id: $0.id,
                name: $0.name,
                subtitle: $0.subtitle,
                symbolName: $0.symbolName,
                accentHex: $0.accentHex,
                createdAt: $0.createdAt,
                trackOrderIDs: $0.trackOrderIDs
            )
        }

        let backupHistory = events.map {
            OLEDLibraryBackup.BackupPlayHistoryEvent(
                id: $0.id,
                trackID: $0.trackID,
                trackTitle: $0.trackTitle,
                artistName: $0.artistName,
                sourceType: $0.sourceType,
                playedAt: $0.playedAt,
                secondsListened: $0.secondsListened
            )
        }

        let settings = OLEDLibraryBackup.BackupAudioSettings(
            eqBands: audioEngine.eqBands,
            eqPreset: audioEngine.activeEQPreset,
            playbackRate: audioEngine.playbackRate,
            pitchCents: audioEngine.pitchCents,
            reverbWetDryMix: audioEngine.reverbWetDryMix,
            crossfadeDuration: audioEngine.crossfadeDuration,
            isLimiterEnabled: audioEngine.isLimiterEnabled
        )

        return OLEDLibraryBackup(
            version: 1,
            exportedAt: Date(),
            tracks: backupTracks,
            playlists: backupPlaylists,
            history: backupHistory,
            audioSettings: settings
        )
    }

    /// Merges an imported OLEDLibraryBackup into SwiftData and applies saved EQ/DSP settings.
    @MainActor
    static func restoreBackup(
        _ backup: OLEDLibraryBackup,
        into modelContext: ModelContext,
        audioEngine: AudioEngineManager
    ) throws -> BackupRestoreSummary {
        let existingTracks = (try? modelContext.fetch(FetchDescriptor<Track>())) ?? []
        var trackByID = Dictionary(uniqueKeysWithValues: existingTracks.map { ($0.id, $0) })
        var trackBySource: [TrackSource: Track] = [:]
        for item in existingTracks {
            trackBySource[item.source] = item
        }

        var tracksImported = 0
        for item in backup.tracks {
            if let existing = trackByID[item.id] ?? trackBySource[item.source] {
                existing.isFavorite = existing.isFavorite || item.isFavorite
                existing.playCount = max(existing.playCount, item.playCount)
                trackByID[item.id] = existing
                continue
            }

            let created = Track(
                id: item.id,
                title: item.title,
                artist: item.artist,
                album: item.album,
                duration: item.duration,
                source: item.source,
                artworkURL: item.artworkURL,
                isFavorite: item.isFavorite,
                playCount: item.playCount,
                dateAdded: item.dateAdded,
                lastPlayedAt: item.lastPlayedAt
            )
            modelContext.insert(created)
            trackByID[item.id] = created
            trackBySource[item.source] = created
            tracksImported += 1
        }

        let existingPlaylists = (try? modelContext.fetch(FetchDescriptor<Playlist>())) ?? []
        var playlistIDs = Set(existingPlaylists.map(\.id))
        var playlistsImported = 0

        for item in backup.playlists where !playlistIDs.contains(item.id) {
            let linkedTracks = item.trackOrderIDs.compactMap { trackByID[$0] }
            let playlist = Playlist(
                id: item.id,
                name: item.name,
                subtitle: item.subtitle,
                symbolName: item.symbolName,
                accentHex: item.accentHex,
                createdAt: item.createdAt,
                trackOrderIDs: item.trackOrderIDs,
                tracks: linkedTracks
            )
            modelContext.insert(playlist)
            playlistIDs.insert(item.id)
            playlistsImported += 1
        }

        let existingEvents = (try? modelContext.fetch(FetchDescriptor<PlayHistoryEvent>())) ?? []
        var eventIDs = Set(existingEvents.map(\.id))
        var historyImported = 0

        for item in backup.history where !eventIDs.contains(item.id) {
            let event = PlayHistoryEvent(
                id: item.id,
                trackID: item.trackID,
                trackTitle: item.trackTitle,
                artistName: item.artistName,
                sourceType: item.sourceType,
                playedAt: item.playedAt,
                secondsListened: item.secondsListened
            )
            modelContext.insert(event)
            eventIDs.insert(item.id)
            historyImported += 1
        }

        try modelContext.save()

        let settings = backup.audioSettings
        audioEngine.applyEQPreset(settings.eqPreset)
        for band in settings.eqBands {
            audioEngine.setEQGain(bandIndex: band.id, gainDB: band.gainDB)
        }
        audioEngine.setPlaybackRate(settings.playbackRate)
        audioEngine.setPitchCents(settings.pitchCents)
        audioEngine.setReverbWetDryMix(settings.reverbWetDryMix)
        audioEngine.setCrossfadeDuration(settings.crossfadeDuration)
        audioEngine.setLimiterEnabled(settings.isLimiterEnabled)

        return BackupRestoreSummary(
            tracksImported: tracksImported,
            playlistsImported: playlistsImported,
            historyEventsImported: historyImported
        )
    }
}

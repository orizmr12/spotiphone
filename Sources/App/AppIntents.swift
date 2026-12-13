import AppIntents
import Foundation
import SwiftData

extension Notification.Name {
    static let oledPlayerOpenDrivingMode = Notification.Name("com.local.oledplayer.openDrivingMode")
}

/// AppEntity representing a user's SwiftData Playlist for Siri & Shortcuts parameter picking.
struct PlaylistEntity: AppEntity, Sendable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Playlist")
    }

    static var defaultQuery = PlaylistEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

/// Queries SwiftData playlists for PlayNamedPlaylistIntent.
struct PlaylistEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [PlaylistEntity] {
        let idSet = Set(identifiers)
        return await MainActor.run {
            guard let context = OLEDPlayerApp.sharedModelContainer?.mainContext,
                  let playlists = try? context.fetch(FetchDescriptor<Playlist>()) else {
                return []
            }
            return playlists
                .filter { idSet.contains($0.id) }
                .map { PlaylistEntity(id: $0.id, name: $0.name) }
        }
    }

    func entities(matching string: String) async throws -> [PlaylistEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return await MainActor.run {
            guard let context = OLEDPlayerApp.sharedModelContainer?.mainContext,
                  let playlists = try? context.fetch(FetchDescriptor<Playlist>()) else {
                return []
            }
            if query.isEmpty {
                return playlists.map { PlaylistEntity(id: $0.id, name: $0.name) }
            }
            return playlists
                .filter { $0.name.localizedCaseInsensitiveContains(query) }
                .map { PlaylistEntity(id: $0.id, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [PlaylistEntity] {
        await MainActor.run {
            guard let context = OLEDPlayerApp.sharedModelContainer?.mainContext,
                  let playlists = try? context.fetch(FetchDescriptor<Playlist>()) else {
                return []
            }
            return playlists.map { PlaylistEntity(id: $0.id, name: $0.name) }
        }
    }
}

/// Toggles Play / Pause in Spotiphone (bindable to the iPhone 17 Pro Max Action Button).
struct TogglePlaybackIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Music in Spotiphone"
    static var description = IntentDescription("Play or pause the active track in Spotiphone.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            AudioEngineManager.shared.togglePlayPause()
        }
        return .result()
    }
}

/// Shuffles and starts playing the user's Favorite tracks in Spotiphone.
struct PlayFavoritesIntent: AppIntent {
    static var title: LocalizedStringResource = "Shuffle Favorites in Spotiphone"
    static var description = IntentDescription("Shuffles and plays all favorited tracks.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        let snapshots: [TrackSnapshot] = await MainActor.run {
            guard let context = OLEDPlayerApp.sharedModelContainer?.mainContext,
                  let allTracks = try? context.fetch(FetchDescriptor<Track>()) else {
                return []
            }
            return allTracks.filter(\.isFavorite).shuffled().map { $0.snapshot() }
        }

        if !snapshots.isEmpty {
            await AudioEngineManager.shared.play(tracks: snapshots, startIndex: 0)
        }
        return .result()
    }
}

/// Opens Spotiphone directly into the high-contrast Driving / Gym Mode screen.
struct OpenDrivingModeIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Driving Mode in Spotiphone"
    static var description = IntentDescription("Opens Spotiphone in high-contrast Driving Mode.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: .oledPlayerOpenDrivingMode, object: nil)
        }
        return .result()
    }
}

/// Plays a specific named SwiftData playlist via Siri or Action Button shortcut.
struct PlayNamedPlaylistIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Playlist in Spotiphone"
    static var description = IntentDescription("Plays a saved playlist in Spotiphone.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Playlist")
    var playlist: PlaylistEntity

    func perform() async throws -> some IntentResult {
        let targetID = playlist.id
        let snapshots: [TrackSnapshot] = await MainActor.run {
            guard let context = OLEDPlayerApp.sharedModelContainer?.mainContext,
                  let playlists = try? context.fetch(FetchDescriptor<Playlist>()),
                  let matched = playlists.first(where: { $0.id == targetID }) else {
                return []
            }
            return matched.orderedTracks.map { $0.snapshot() }
        }

        if !snapshots.isEmpty {
            await AudioEngineManager.shared.play(tracks: snapshots, startIndex: 0)
        }
        return .result()
    }
}

/// Exposes OLEDPlayer shortcuts for iPhone 17 Pro Max Action Button, Spotlight, and Siri.
struct OLEDPlayerShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TogglePlaybackIntent(),
            phrases: [
                "Toggle Music in \(.applicationName)",
                "Play or pause \(.applicationName)"
            ],
            shortTitle: "Toggle Music",
            systemImageName: "playpause.fill"
        )
        AppShortcut(
            intent: PlayFavoritesIntent(),
            phrases: [
                "Shuffle Favorites in \(.applicationName)",
                "Play my favorites in \(.applicationName)"
            ],
            shortTitle: "Shuffle Favorites",
            systemImageName: "heart.fill"
        )
        AppShortcut(
            intent: OpenDrivingModeIntent(),
            phrases: [
                "Start Driving Mode in \(.applicationName)",
                "Open Driving Mode in \(.applicationName)"
            ],
            shortTitle: "Driving Mode",
            systemImageName: "car.fill"
        )
        AppShortcut(
            intent: PlayNamedPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) in \(.applicationName)"
            ],
            shortTitle: "Play Playlist",
            systemImageName: "music.note.list"
        )
    }
}

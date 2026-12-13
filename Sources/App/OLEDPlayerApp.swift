import OSLog
import SwiftData
import SwiftUI

/// Application entry point for OLEDPlayer, enforcing True-Black dark appearance and SwiftData persistence.
@main
struct OLEDPlayerApp: App {
    private static let logger = Logger(subsystem: "com.local.oledplayer", category: "App")
    @MainActor static var sharedModelContainer: ModelContainer?

    private let modelContainer: ModelContainer
    @State private var audioEngine = AudioEngineManager.shared
    @State private var nowPlaying = NowPlayingManager.shared
    @State private var haptics = HapticsManager.shared

    init() {
        let schema = Schema([
            Track.self,
            Playlist.self,
            PlayHistoryEvent.self
        ])
        let persistentConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            self.modelContainer = try ModelContainer(for: schema, configurations: [persistentConfig])
        } catch {
            Self.logger.error("Failed to create persistent ModelContainer: \(error.localizedDescription, privacy: .public). Falling back to in-memory store.")
            let memoryConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            do {
                self.modelContainer = try ModelContainer(for: schema, configurations: [memoryConfig])
            } catch {
                fatalError("Unable to initialize fallback in-memory ModelContainer: \(error.localizedDescription)")
            }
        }
        Self.sharedModelContainer = self.modelContainer
    }

    var body: some Scene {
        WindowGroup {
            MainTabContainerView(audioEngine: audioEngine)
                .preferredColorScheme(.dark)
                .task {
                    haptics.prepare()
                    nowPlaying.attachAudioEngine(audioEngine)
                    PowerMonitor.shared.startMonitoring()
                    configureAudioSourceHandlers()
                    configureYouTubeWebBridge()
                    configureListeningHistoryHandler()
                    audioEngine.restoreSessionIfAvailable()
                }
        }
        .modelContainer(modelContainer)
    }

    private func configureAudioSourceHandlers() {
        audioEngine.resolveTrackURLHandler = { track in
            switch track.source {
            case .localFile(let relativePath):
                if let url = await StreamCacheManager.shared.resolveLocalURL(relativePath: relativePath) {
                    return url
                }
                throw AudioEngineError.unresolvedAudioSource(track.title)
            case .youtubeInnerTube(let videoID):
                return try await InnerTubeService.shared.fetchCachedAudioURL(for: videoID)
            case .audiusStream(let trackID):
                return try await AudiusService.shared.fetchCachedAudioURL(for: trackID)
            }
        }

        audioEngine.prefetchTrackHandler = { track in
            switch track.source {
            case .localFile:
                break
            case .youtubeInnerTube(let videoID):
                let customProxy = UserDefaults.standard.string(forKey: "customProxyURL")?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !customProxy.isEmpty {
                    _ = try? await InnerTubeService.shared.fetchCachedAudioURL(for: videoID)
                }
                _ = await SponsorBlockService.shared.segments(for: videoID)
            case .audiusStream(let trackID):
                _ = try? await AudiusService.shared.fetchCachedAudioURL(for: trackID)
            }
        }
    }

    @MainActor
    private func configureYouTubeWebBridge() {
        let controller = YouTubeWebController.shared
        controller.onStateUpdate = { [audioEngine] videoID, isPlaying, currentTime, duration in
            audioEngine.handleWebStateUpdate(
                videoID: videoID,
                isPlaying: isPlaying,
                currentTime: currentTime,
                duration: duration
            )
        }
        controller.onVideoEnded = { [audioEngine] videoID in
            audioEngine.handleWebTrackEnded(videoID: videoID)
        }
    }

    @MainActor
    private func configureListeningHistoryHandler() {
        let context = modelContainer.mainContext
        audioEngine.onTrackFinishedListening = { snapshot, secondsListened in
            let event = PlayHistoryEvent(
                trackID: snapshot.id,
                trackTitle: snapshot.title,
                artistName: snapshot.artist,
                sourceType: snapshot.source.sourceTypeLabel,
                playedAt: Date(),
                secondsListened: secondsListened
            )
            context.insert(event)

            let existingTracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
            if let track = existingTracks.first(where: { $0.id == snapshot.id || $0.source == snapshot.source }) {
                track.playCount += 1
                track.lastPlayedAt = Date()
            }

            try? context.save()
        }
    }
}

/// Root 6.9-inch iPhone 17 Pro Max shell hosting the 4 tabs, bottom-anchored MiniPlayerBar, FloatingTabDock, and NowPlayingSheet.
struct MainTabContainerView: View {
    let audioEngine: AudioEngineManager

    @Environment(\.modelContext) private var modelContext
    @State private var selectedTab: AppTab = .home
    @State private var showNowPlayingSheet = false
    @State private var showDrivingModeSheet = false

    private let accentColor = OLEDTheme.accentDefault

    var body: some View {
        ZStack(alignment: .bottom) {
            OLEDTheme.canvas.ignoresSafeArea()

            ZStack {
                Group {
                    switch selectedTab {
                    case .home:
                        HomeView(
                            audioEngine: audioEngine,
                            accentColor: accentColor,
                            onNavigateToSearch: {
                                selectedTab = .search
                            }
                        )
                    case .search:
                        SearchView(audioEngine: audioEngine, accentColor: accentColor)
                    case .youtube:
                        Color.clear
                    case .library:
                        LibraryView(audioEngine: audioEngine, accentColor: accentColor)
                    case .settings:
                        SettingsView(audioEngine: audioEngine, accentColor: accentColor)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                YouTubeWebView(
                    audioEngine: audioEngine,
                    isVisible: selectedTab == .youtube,
                    accentColor: accentColor
                )
                .opacity(selectedTab == .youtube ? 1 : 0.001)
                .allowsHitTesting(selectedTab == .youtube)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 10) {
                if let errorMessage = audioEngine.lastErrorMessage {
                    errorToastBanner(errorMessage)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if selectedTab != .youtube {
                    MiniPlayerBar(audioEngine: audioEngine, accentColor: accentColor) {
                        showNowPlayingSheet = true
                    }
                }

                FloatingTabDock(selectedTab: $selectedTab, accentColor: accentColor)
            }
            .padding(.bottom, 6)
        }
        .fullScreenCover(isPresented: $showNowPlayingSheet) {
            NowPlayingSheet(audioEngine: audioEngine, accentColor: accentColor)
        }
        .fullScreenCover(isPresented: $showDrivingModeSheet) {
            DrivingModeView(
                audioEngine: audioEngine,
                accentColor: accentColor,
                onToggleFavorite: toggleCurrentFavoriteFromShortcut
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .oledPlayerOpenDrivingMode)) { _ in
            showDrivingModeSheet = true
        }
    }

    private func toggleCurrentFavoriteFromShortcut() {
        guard var current = audioEngine.currentTrack else { return }
        current.isFavorite.toggle()
        audioEngine.currentTrack = current
        if audioEngine.queue.indices.contains(audioEngine.currentIndex) {
            audioEngine.queue[audioEngine.currentIndex].isFavorite = current.isFavorite
        }
        let stored = (try? modelContext.fetch(FetchDescriptor<Track>())) ?? []
        if let matched = stored.first(where: { $0.id == current.id || $0.source == current.source }) {
            matched.isFavorite = current.isFavorite
            try? modelContext.save()
        }
        HapticsManager.shared.selectionTick()
    }

    private func errorToastBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .lineLimit(2)
            Spacer()
            Button {
                audioEngine.lastErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(OLEDTheme.surfaceElevated)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.red.opacity(0.45), lineWidth: 0.5)
                )
        )
        .padding(.horizontal, 16)
    }
}

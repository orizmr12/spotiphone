import AVFoundation
import MediaPlayer
import OSLog
import UIKit

/// Manages AVAudioSession playback eligibility, MPRemoteCommandCenter, MPNowPlayingInfoCenter, and hardware interruptions.
@Observable
@MainActor
final class NowPlayingManager {
    static let shared = NowPlayingManager()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "NowPlaying")
    private weak var audioEngine: AudioEngineManager?
    private var commandsRegistered = false
    private var observersRegistered = false
    private var wasPlayingBeforeInterruption = false
    private var lastArtworkDataHash: Int?
    private var cachedArtwork: MPMediaItemArtwork?

    private var routeChangeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?

    private init() {}

    /// Connects the NowPlaying coordinator to AudioEngineManager, configures AVAudioSession, and wires system controls.
    func attachAudioEngine(_ engine: AudioEngineManager) {
        self.audioEngine = engine
        configureAudioSession()
        registerRemoteCommands()
        registerAudioSessionObservers()
    }

    /// Configures AVAudioSession with a non-mixable .playback category required for Dynamic Island & Lock Screen eligibility.
    func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
        } catch {
            logger.error("Failed to configure AVAudioSession category: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Activates the shared AVAudioSession prior to audio rendering.
    func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            logger.error("Failed to activate AVAudioSession: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Publishes track metadata, artwork, duration, elapsed time, and rate to Lock Screen & Dynamic Island.
    func updateNowPlaying(
        title: String,
        artist: String,
        album: String,
        duration: TimeInterval,
        elapsedTime: TimeInterval,
        playbackRate: Float,
        artworkData: Data?
    ) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: album,
            MPMediaItemPropertyPlaybackDuration: max(0, duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsedTime),
            MPNowPlayingInfoPropertyPlaybackRate: playbackRate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]

        if let artwork = resolvedArtwork(from: artworkData) {
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Clears Lock Screen and Dynamic Island Now Playing metadata.
    func clearNowPlaying() {
        lastArtworkDataHash = nil
        cachedArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Private Setup

    private func resolvedArtwork(from data: Data?) -> MPMediaItemArtwork? {
        guard let data else {
            lastArtworkDataHash = nil
            cachedArtwork = nil
            return nil
        }

        let hash = data.hashValue
        if hash == lastArtworkDataHash, let cachedArtwork {
            return cachedArtwork
        }

        guard let image = UIImage(data: data) else {
            return nil
        }

        let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        lastArtworkDataHash = hash
        cachedArtwork = artwork
        return artwork
    }

    private func registerRemoteCommands() {
        guard !commandsRegistered else { return }
        commandsRegistered = true

        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.audioEngine?.resume()
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.audioEngine?.pause()
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.audioEngine?.togglePlayPause()
            }
            return .success
        }

        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.audioEngine?.skipToNext()
            }
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.audioEngine?.skipToPrevious()
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = positionEvent.positionTime
            Task { @MainActor [weak self] in
                self?.audioEngine?.seek(to: targetTime)
            }
            return .success
        }
    }

    private func registerAudioSessionObservers() {
        guard !observersRegistered else { return }
        observersRegistered = true

        let center = NotificationCenter.default

        routeChangeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else {
                return
            }
            Task { @MainActor [weak self] in
                self?.handleRouteChange(reasonRawValue: reasonValue)
            }
        }

        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else {
                return
            }
            let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleInterruption(typeRawValue: typeValue, optionsRawValue: optionsValue)
            }
        }
    }

    private func handleRouteChange(reasonRawValue: UInt) {
        guard let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRawValue) else { return }
        if reason == .oldDeviceUnavailable {
            audioEngine?.pause()
        }
    }

    private func handleInterruption(typeRawValue: UInt, optionsRawValue: UInt?) {
        guard let type = AVAudioSession.InterruptionType(rawValue: typeRawValue) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = audioEngine?.isPlaying ?? false
            audioEngine?.pause()
        case .ended:
            defer { wasPlayingBeforeInterruption = false }
            guard let optionsRawValue else { return }
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRawValue)
            if options.contains(.shouldResume), wasPlayingBeforeInterruption {
                audioEngine?.resume()
            }
        @unknown default:
            break
        }
    }
}

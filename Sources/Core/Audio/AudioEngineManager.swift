import Accelerate
import AVFoundation
import Foundation
import OSLog

/// Typed error surface for CoreAudio engine setup, playback, and track resolution.
enum AudioEngineError: LocalizedError, Sendable {
    case unresolvedAudioSource(String)
    case audioFileOpenFailed(String)
    case engineStartFailed(String)
    case emptyQueue

    var errorDescription: String? {
        switch self {
        case .unresolvedAudioSource(let title):
            return "Audio source unavailable for \"\(title)\"."
        case .audioFileOpenFailed(let message):
            return "Unable to open audio stream: \(message)"
        case .engineStartFailed(let message):
            return "CoreAudio engine failed to start: \(message)"
        case .emptyQueue:
            return "Playback queue is empty."
        }
    }
}

/// Queue repeat behavior.
enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one
}

/// Sleep timer selection with 10-second fade-out for timed durations.
enum SleepTimerOption: Equatable, Sendable {
    case off
    case minutes(Int)
    case endOfTrack
}

/// Active player deck inside the dual-node crossfade graph.
enum Deck: Sendable {
    case a
    case b
}

/// Configuration for one of the 6 parametric equalizer bands.
struct EQBandConfig: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    let frequency: Float
    let label: String
    var gainDB: Float
}

/// Built-in 6-band EQ presets matching 60 Hz, 150 Hz, 400 Hz, 1 kHz, 2.4 kHz, and 15 kHz.
enum EQPreset: String, CaseIterable, Codable, Sendable {
    case flat = "Flat"
    case bassBoost = "Bass Boost"
    case vocalClarity = "Vocal Clarity"
    case oledLateNight = "Late Night"
    case electronic = "Electronic"
    case acoustic = "Acoustic"

    var gainsDB: [Float] {
        switch self {
        case .flat:
            return [0, 0, 0, 0, 0, 0]
        case .bassBoost:
            return [6.5, 4.5, 1.5, 0.0, 0.5, 1.5]
        case .vocalClarity:
            return [-2.0, -1.0, 1.5, 4.0, 3.5, 1.0]
        case .oledLateNight:
            return [2.5, 1.5, 0.0, 1.5, 1.0, -2.0]
        case .electronic:
            return [5.5, 3.5, -1.0, 0.5, 3.0, 4.5]
        case .acoustic:
            return [2.0, 1.5, 0.5, 1.5, 2.5, 2.0]
        }
    }
}

/// Pre-allocated, lock-protected vDSP real-time 32-band logarithmic FFT processor.
final class FFTProcessor: @unchecked Sendable {
    static let binCount = 32
    static let fftSize = 1024

    private let log2n = vDSP_Length(10)
    private let halfN = fftSize / 2
    private let fftSetup: FFTSetup?
    private let lock = NSLock()

    private var window: [Float]
    private var windowedSamples: [Float]
    private var realBuffer: [Float]
    private var imagBuffer: [Float]
    private var magnitudes: [Float]
    private var binRanges: [(Int, Int)] = []
    private var configuredSampleRate: Float = 0

    init() {
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        self.window = [Float](repeating: 0, count: Self.fftSize)
        self.windowedSamples = [Float](repeating: 0, count: Self.fftSize)
        self.realBuffer = [Float](repeating: 0, count: halfN)
        self.imagBuffer = [Float](repeating: 0, count: halfN)
        self.magnitudes = [Float](repeating: 0, count: halfN)
        vDSP_hann_window(&self.window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        rebuildLogBins(sampleRate: 44_100)
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
    }

    /// Computes 32 normalized logarithmic frequency bins (20 Hz – 16 kHz) from an AVAudioPCMBuffer.
    func process(buffer: AVAudioPCMBuffer) -> [Float] {
        guard let fftSetup,
              let channelData = buffer.floatChannelData else {
            return Array(repeating: 0, count: Self.binCount)
        }

        lock.lock()
        defer { lock.unlock() }

        let sampleRate = Float(buffer.format.sampleRate)
        if abs(sampleRate - configuredSampleRate) > 1.0 {
            rebuildLogBins(sampleRate: max(8_000, sampleRate))
        }

        let frameCount = min(Int(buffer.frameLength), Self.fftSize)
        let samples = channelData[0]

        for index in 0..<Self.fftSize {
            windowedSamples[index] = index < frameCount ? samples[index] * window[index] : 0
        }

        realBuffer.withUnsafeMutableBufferPointer { realPtr in
            imagBuffer.withUnsafeMutableBufferPointer { imagPtr in
                guard let realBase = realPtr.baseAddress,
                      let imagBase = imagPtr.baseAddress else { return }

                var splitComplex = DSPSplitComplex(realp: realBase, imagp: imagBase)

                windowedSamples.withUnsafeBufferPointer { samplePtr in
                    samplePtr.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &splitComplex, 1, vDSP_Length(halfN))
                    }
                }

                vDSP_fft_zrip(fftSetup, &splitComplex, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(halfN))
            }
        }

        var output = [Float](repeating: 0, count: Self.binCount)
        let scale = 1.0 / Float(Self.fftSize)

        for binIndex in 0..<Self.binCount {
            let (low, high) = binRanges[binIndex]
            var peak: Float = 0
            if low <= high, high < halfN {
                for fftIndex in low...high {
                    let mag = sqrtf(max(0, magnitudes[fftIndex])) * scale
                    if mag > peak {
                        peak = mag
                    }
                }
            }
            let db = 20.0 * log10f(max(peak, 1e-6))
            let normalized = (db + 64.0) / 56.0
            output[binIndex] = min(1.0, max(0.0, normalized))
        }

        return output
    }

    private func rebuildLogBins(sampleRate: Float) {
        configuredSampleRate = sampleRate
        let minFreq: Float = 20.0
        let maxFreq: Float = min(16_000.0, sampleRate * 0.48)
        let nyquistBins = Float(halfN)
        let binHz = (sampleRate * 0.5) / nyquistBins

        var ranges: [(Int, Int)] = []
        ranges.reserveCapacity(Self.binCount)

        for i in 0..<Self.binCount {
            let t0 = Float(i) / Float(Self.binCount)
            let t1 = Float(i + 1) / Float(Self.binCount)
            let f0 = minFreq * powf(maxFreq / minFreq, t0)
            let f1 = minFreq * powf(maxFreq / minFreq, t1)

            let idx0 = max(1, min(halfN - 1, Int(floorf(f0 / binHz))))
            let idx1 = max(idx0, min(halfN - 1, Int(ceilf(f1 / binHz))))
            ranges.append((idx0, idx1))
        }

        binRanges = ranges
    }
}

/// Dual-deck AVAudioEngine playback controller with equal-power crossfade, 6-band EQ, TimePitch, Reverb, Limiter, A-B loop, Sleep Timer, and 32-band vDSP FFT.
@Observable
@MainActor
final class AudioEngineManager {
    static let shared = AudioEngineManager()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "AudioEngine")

    // MARK: - Published State

    var queue: [TrackSnapshot] = []
    var currentIndex: Int = 0
    var currentTrack: TrackSnapshot?
    var isPlaying: Bool = false
    var isLoadingTrack: Bool = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0

    var isShuffled: Bool = false
    var repeatMode: RepeatMode = .off

    var crossfadeDuration: TimeInterval = 0.0
    var playbackRate: Float = 1.0
    var pitchCents: Float = 0.0
    var reverbWetDryMix: Float = 0.0
    var isLimiterEnabled: Bool = true
    var activeEQPreset: EQPreset = .flat

    var eqBands: [EQBandConfig] = [
        EQBandConfig(id: 0, frequency: 60, label: "60Hz", gainDB: 0),
        EQBandConfig(id: 1, frequency: 150, label: "150Hz", gainDB: 0),
        EQBandConfig(id: 2, frequency: 400, label: "400Hz", gainDB: 0),
        EQBandConfig(id: 3, frequency: 1000, label: "1kHz", gainDB: 0),
        EQBandConfig(id: 4, frequency: 2400, label: "2.4kHz", gainDB: 0),
        EQBandConfig(id: 5, frequency: 15000, label: "15kHz", gainDB: 0)
    ]

    var loopPointA: TimeInterval?
    var loopPointB: TimeInterval?

    var sleepTimerOption: SleepTimerOption = .off
    var sleepTimerRemaining: TimeInterval?

    var fftMagnitudes: [Float] = Array(repeating: 0, count: FFTProcessor.binCount)
    var activeSkipSegments: [SkipSegment] = []
    var isWebPlaybackActive: Bool = false
    var isVisualRenderingActive: Bool = true
    var lastErrorMessage: String?

    // MARK: - Phase 2 & Persistence Integration Hooks

    /// Async stream URL resolver populated by Phase 2 (InnerTube / Audius). Local and cached files resolve natively.
    var resolveTrackURLHandler: (@Sendable (TrackSnapshot) async throws -> URL)?

    /// Async background prefetcher invoked when playback passes 75% or <= 20s remaining.
    var prefetchTrackHandler: (@Sendable (TrackSnapshot) async -> Void)?

    /// Callback fired when a track finishes or switches so SwiftData PlayHistoryEvent records can be saved.
    var onTrackFinishedListening: (@MainActor (TrackSnapshot, TimeInterval) -> Void)?

    // MARK: - CoreAudio Graph Nodes

    private let engine = AVAudioEngine()
    private let playerA = AVAudioPlayerNode()
    private let playerB = AVAudioPlayerNode()
    private let crossfadeMixer = AVAudioMixerNode()
    private let timePitchNode = AVAudioUnitTimePitch()
    private let eqNode = AVAudioUnitEQ(numberOfBands: 6)
    private let reverbNode = AVAudioUnitReverb()
    private let limiterNode = AVAudioUnitEffect(
        audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
    )

    private let fftProcessor = FFTProcessor()

    // MARK: - Internal Playback State

    private var activeDeck: Deck = .a
    private var activeAudioFile: AVAudioFile?
    private var playbackStartFrame: AVAudioFramePosition = 0
    private var playbackGenerationID: UInt64 = 0
    private var isCrossfading: Bool = false
    private var isFFTTapInstalled: Bool = false
    private var hasTriggeredAutoCrossfadeForCurrentTrack: Bool = false
    private var prefetchedTrackID: UUID?
    private var skippedSegmentUUIDs: Set<String> = []
    private var unshuffledQueue: [TrackSnapshot] = []
    private var accumulatedListenSeconds: TimeInterval = 0
    private var lastTickTimestamp: Date?
    private var lastWebEndedVideoID: String?
    private var lastWebEndedAt: Date?
    private var lastWebNowPlayingSyncAt: Date = .distantPast

    private var progressTimer: Timer?
    private var crossfadeTimer: Timer?
    private var configChangeObserver: NSObjectProtocol?

    private enum DefaultsKey {
        static let queue = "oledplayer.session.queue"
        static let currentIndex = "oledplayer.session.currentIndex"
        static let currentTime = "oledplayer.session.currentTime"
        static let isShuffled = "oledplayer.session.isShuffled"
        static let repeatMode = "oledplayer.session.repeatMode"
        static let crossfadeDuration = "oledplayer.session.crossfadeDuration"
        static let playbackRate = "oledplayer.session.playbackRate"
        static let pitchCents = "oledplayer.session.pitchCents"
        static let reverbWetDryMix = "oledplayer.session.reverbWetDryMix"
        static let isLimiterEnabled = "oledplayer.session.isLimiterEnabled"
        static let eqBands = "oledplayer.session.eqBands"
        static let eqPreset = "oledplayer.session.eqPreset"
    }

    private init() {
        configureAudioGraph()
        loadPersistedAudioSettings()
        observeEngineConfigurationChanges()
    }

    // MARK: - Audio Graph Construction

    private func configureAudioGraph() {
        engine.attach(playerA)
        engine.attach(playerB)
        engine.attach(crossfadeMixer)
        engine.attach(timePitchNode)
        engine.attach(eqNode)
        engine.attach(reverbNode)
        engine.attach(limiterNode)

        engine.connect(playerA, to: crossfadeMixer, format: nil)
        engine.connect(playerB, to: crossfadeMixer, format: nil)
        engine.connect(crossfadeMixer, to: timePitchNode, format: nil)
        engine.connect(timePitchNode, to: eqNode, format: nil)
        engine.connect(eqNode, to: reverbNode, format: nil)
        engine.connect(reverbNode, to: limiterNode, format: nil)
        engine.connect(limiterNode, to: engine.mainMixerNode, format: nil)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)

        for (index, config) in eqBands.enumerated() where index < eqNode.bands.count {
            let band = eqNode.bands[index]
            band.filterType = .parametric
            band.frequency = config.frequency
            band.bandwidth = 1.0
            band.gain = config.gainDB
            band.bypass = false
        }

        reverbNode.loadFactoryPreset(.mediumHall)
        reverbNode.wetDryMix = reverbWetDryMix
        syncDSPBypassStates()
        engine.prepare()
    }

    private func observeEngineConfigurationChanges() {
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isPlaying, !self.engine.isRunning {
                    try? self.ensureEngineStarted()
                    self.activePlayerNode.play()
                }
            }
        }
    }

    // MARK: - Queue & Playback Control

    /// Replaces the queue and starts playing the track at startIndex.
    func play(tracks: [TrackSnapshot], startIndex: Int = 0) async {
        guard !tracks.isEmpty else {
            lastErrorMessage = AudioEngineError.emptyQueue.localizedDescription
            return
        }

        recordCurrentListenSessionIfNeeded()
        unshuffledQueue = tracks

        if isShuffled {
            let clamped = min(max(0, startIndex), tracks.count - 1)
            let chosen = tracks[clamped]
            var remaining = tracks
            remaining.remove(at: clamped)
            remaining.shuffle()
            queue = [chosen] + remaining
            currentIndex = 0
        } else {
            queue = tracks
            currentIndex = min(max(0, startIndex), tracks.count - 1)
        }

        await startCurrentIndexTrack(startOffset: 0, allowCrossfade: false)
        persistSessionState()
    }

    /// Inserts a track directly after the currently playing track.
    func enqueueNext(_ track: TrackSnapshot) {
        if queue.isEmpty {
            queue = [track]
            unshuffledQueue = [track]
            currentIndex = 0
            Task { await startCurrentIndexTrack(startOffset: 0, allowCrossfade: false) }
        } else {
            let insertIndex = min(currentIndex + 1, queue.count)
            queue.insert(track, at: insertIndex)
            unshuffledQueue.append(track)
        }
        HapticsManager.shared.swipeQueueConfirm()
        persistSessionState()
    }

    /// Appends a track to the end of the playback queue.
    func appendToQueue(_ track: TrackSnapshot) {
        if queue.isEmpty {
            queue = [track]
            unshuffledQueue = [track]
            currentIndex = 0
            Task { await startCurrentIndexTrack(startOffset: 0, allowCrossfade: false) }
        } else {
            queue.append(track)
            unshuffledQueue.append(track)
        }
        HapticsManager.shared.swipeQueueConfirm()
        persistSessionState()
    }

    /// Reorders tracks within the Up Next queue while preserving the active currentIndex.
    func moveQueueItem(from source: IndexSet, to destination: Int) {
        let activeID = currentTrack?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let activeID, let newIndex = queue.firstIndex(where: { $0.id == activeID }) {
            currentIndex = newIndex
        }
        persistSessionState()
    }

    /// Removes tracks from the queue.
    func removeQueueItem(at offsets: IndexSet) {
        let activeID = currentTrack?.id
        queue.remove(atOffsets: offsets)
        if queue.isEmpty {
            stopAndClearQueue()
            return
        }
        if let activeID, let newIndex = queue.firstIndex(where: { $0.id == activeID }) {
            currentIndex = newIndex
        } else {
            currentIndex = min(currentIndex, max(0, queue.count - 1))
        }
        persistSessionState()
    }

    /// Toggles between playing and paused states.
    func togglePlayPause() {
        HapticsManager.shared.playPauseTap()
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    /// Pauses audio rendering and persists playback timestamp.
    func pause() {
        cancelCrossfadeTimer()
        if isWebPlaybackActive {
            YouTubeWebController.shared.pause()
        } else {
            currentTime = computeLivePlaybackTime()
            activePlayerNode.pause()
            inactivePlayerNode.pause()
        }
        isPlaying = false
        lastTickTimestamp = nil
        stopProgressTimer()
        removeFFTTap()
        updateNowPlayingMetadata()
        persistSessionState()
    }

    /// Resumes audio rendering or reloads the current track if the engine has no active buffer.
    func resume() {
        guard !queue.isEmpty, currentIndex < queue.count else { return }

        if isWebPlaybackActive {
            NowPlayingManager.shared.activateAudioSession()
            YouTubeWebController.shared.play()
            isPlaying = true
            lastTickTimestamp = Date()
            updateNowPlayingMetadata()
            return
        }

        if activeAudioFile == nil {
            let resumeOffset = currentTime
            Task {
                await startCurrentIndexTrack(startOffset: resumeOffset, allowCrossfade: false)
            }
            return
        }

        do {
            NowPlayingManager.shared.activateAudioSession()
            try ensureEngineStarted()
            activePlayerNode.play()
            isPlaying = true
            lastTickTimestamp = Date()
            startProgressTimer()
            installFFTTapIfNeeded()
            updateNowPlayingMetadata()
        } catch {
            lastErrorMessage = AudioEngineError.engineStartFailed(error.localizedDescription).localizedDescription
        }
    }

    /// Skips to the next track in the queue (honoring repeatMode and crossfade).
    func skipToNext(allowCrossfade: Bool = true) async {
        guard !queue.isEmpty else { return }
        recordCurrentListenSessionIfNeeded()

        if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if repeatMode == .all {
            currentIndex = 0
        } else {
            pause()
            seek(to: 0)
            return
        }

        clearABLoop()
        await startCurrentIndexTrack(startOffset: 0, allowCrossfade: allowCrossfade && isPlaying)
        persistSessionState()
    }

    /// Restarts the current track if past 3 seconds, otherwise skips to the previous track.
    func skipToPrevious() async {
        guard !queue.isEmpty else { return }

        if currentTime > 3.0 {
            seek(to: 0)
            return
        }

        recordCurrentListenSessionIfNeeded()

        if currentIndex > 0 {
            currentIndex -= 1
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
        } else {
            seek(to: 0)
            return
        }

        clearABLoop()
        await startCurrentIndexTrack(startOffset: 0, allowCrossfade: false)
        persistSessionState()
    }

    /// Seeks sample-accurately within the active audio file or YouTube Web player.
    func seek(to targetTime: TimeInterval) {
        if isWebPlaybackActive {
            let maxTime = duration > 0 ? duration : max(targetTime, 0)
            let clamped = min(max(0, targetTime), maxTime)
            currentTime = clamped
            YouTubeWebController.shared.seek(to: clamped)
            updateNowPlayingMetadata()
            persistSessionState()
            return
        }

        guard let file = activeAudioFile else {
            currentTime = max(0, targetTime)
            return
        }

        cancelCrossfadeTimer()
        let clampedTime = min(max(0, targetTime), duration)
        let sampleRate = file.processingFormat.sampleRate
        let targetFrame = min(file.length, AVAudioFramePosition(clampedTime * sampleRate))
        let remainingFrames = AVAudioFrameCount(max(0, file.length - targetFrame))

        playbackGenerationID &+= 1
        let generation = playbackGenerationID

        let player = activePlayerNode
        player.stop()
        player.volume = 1.0
        playbackStartFrame = targetFrame
        currentTime = clampedTime
        hasTriggeredAutoCrossfadeForCurrentTrack = false

        if remainingFrames > 0 {
            player.scheduleSegment(
                file,
                startingFrame: targetFrame,
                frameCount: remainingFrames,
                at: nil,
                completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSegmentCompleted(generation: generation)
                }
            }
            if isPlaying {
                try? ensureEngineStarted()
                player.play()
            }
        } else {
            handleSegmentCompleted(generation: generation)
        }

        updateNowPlayingMetadata()
        persistSessionState()
    }

    /// Toggles shuffle mode while keeping the active track at index 0.
    func toggleShuffle() {
        HapticsManager.shared.selectionTick()
        isShuffled.toggle()
        let activeID = currentTrack?.id

        if isShuffled {
            if unshuffledQueue.isEmpty {
                unshuffledQueue = queue
            }
            if let active = currentTrack {
                var others = queue.filter { $0.id != active.id }
                others.shuffle()
                queue = [active] + others
                currentIndex = 0
            } else {
                queue.shuffle()
            }
        } else if !unshuffledQueue.isEmpty {
            queue = unshuffledQueue
            if let activeID, let idx = queue.firstIndex(where: { $0.id == activeID }) {
                currentIndex = idx
            } else {
                currentIndex = 0
            }
        }
        persistSessionState()
    }

    /// Cycles repeat mode (.off -> .all -> .one -> .off).
    func cycleRepeatMode() {
        HapticsManager.shared.selectionTick()
        switch repeatMode {
        case .off:
            repeatMode = .all
        case .all:
            repeatMode = .one
        case .one:
            repeatMode = .off
        }
        persistSessionState()
    }

    // MARK: - DSP: EQ, Speed, Pitch, Reverb, Limiter, Crossfade

    /// Updates a single EQ band gain (-12...12 dB) and fires a haptic detent when crossing 0 dB.
    func setEQGain(bandIndex: Int, gainDB: Float) {
        guard bandIndex >= 0, bandIndex < eqBands.count, bandIndex < eqNode.bands.count else { return }
        let previousGain = eqBands[bandIndex].gainDB
        let clamped = min(12.0, max(-12.0, gainDB))

        if (previousGain < -0.15 && clamped >= -0.15) || (previousGain > 0.15 && clamped <= 0.15) {
            HapticsManager.shared.eqZeroDetent()
        }

        eqBands[bandIndex].gainDB = clamped
        eqNode.bands[bandIndex].gain = clamped
        syncDSPBypassStates()
        persistAudioSettings()
    }

    /// Applies a built-in 6-band EQ preset.
    func applyEQPreset(_ preset: EQPreset) {
        HapticsManager.shared.selectionTick()
        activeEQPreset = preset
        let gains = preset.gainsDB
        for index in 0..<min(eqBands.count, gains.count) {
            eqBands[index].gainDB = gains[index]
            if index < eqNode.bands.count {
                eqNode.bands[index].gain = gains[index]
            }
        }
        syncDSPBypassStates()
        persistAudioSettings()
    }

    /// Updates playback speed (0.5x to 2.0x) and bypasses TimePitch when neutral.
    func setPlaybackRate(_ rate: Float) {
        let clamped = min(2.0, max(0.5, rate))
        playbackRate = clamped
        timePitchNode.rate = clamped
        if isWebPlaybackActive {
            YouTubeWebController.shared.setPlaybackRate(clamped)
        }
        syncDSPBypassStates()
        updateNowPlayingMetadata()
        persistAudioSettings()
    }

    /// Updates pitch shift (-600 to +600 cents) and bypasses TimePitch when neutral.
    func setPitchCents(_ cents: Float) {
        let clamped = min(600.0, max(-600.0, cents))
        pitchCents = clamped
        timePitchNode.pitch = clamped
        syncDSPBypassStates()
        persistAudioSettings()
    }

    /// Updates studio reverb wet/dry mix (0% to 60%) and bypasses Reverb when 0%.
    func setReverbWetDryMix(_ mix: Float) {
        let clamped = min(60.0, max(0.0, mix))
        reverbWetDryMix = clamped
        reverbNode.wetDryMix = clamped
        syncDSPBypassStates()
        persistAudioSettings()
    }

    /// Enables or bypasses the anti-clipping peak limiter.
    func setLimiterEnabled(_ enabled: Bool) {
        isLimiterEnabled = enabled
        syncDSPBypassStates()
        persistAudioSettings()
    }

    /// Updates equal-power crossfade duration (0.0s to 12.0s).
    func setCrossfadeDuration(_ seconds: TimeInterval) {
        crossfadeDuration = min(12.0, max(0.0, seconds))
        persistAudioSettings()
    }

    /// Updates DSP bypass flags so unused nodes consume zero idle battery.
    func syncDSPBypassStates() {
        let isTimePitchNeutral = abs(playbackRate - 1.0) < 0.001 && abs(pitchCents) < 0.5
        timePitchNode.bypass = isTimePitchNeutral
        reverbNode.bypass = reverbWetDryMix <= 0.01
        eqNode.bypass = eqBands.allSatisfy { abs($0.gainDB) < 0.01 }
        limiterNode.bypass = !isLimiterEnabled
    }

    // MARK: - A-B Loop & Sleep Timer

    /// Sets loop start marker A at the current playback position.
    func setLoopPointA() {
        HapticsManager.shared.selectionTick()
        loopPointA = currentTime
        if let b = loopPointB, b <= currentTime {
            loopPointB = nil
        }
    }

    /// Sets loop end marker B at the current playback position (if after A).
    func setLoopPointB() {
        HapticsManager.shared.selectionTick()
        guard let a = loopPointA else {
            loopPointA = 0
            loopPointB = currentTime
            return
        }
        if currentTime > a + 0.25 {
            loopPointB = currentTime
        }
    }

    /// Clears both A-B loop markers.
    func clearABLoop() {
        loopPointA = nil
        loopPointB = nil
    }

    /// Configures or cancels the sleep timer (with 10-second volume fade-out for timed countdowns).
    func setSleepTimer(_ option: SleepTimerOption) {
        HapticsManager.shared.selectionTick()
        sleepTimerOption = option
        engine.mainMixerNode.outputVolume = 1.0

        switch option {
        case .off:
            sleepTimerRemaining = nil
        case .minutes(let mins):
            sleepTimerRemaining = TimeInterval(max(1, mins) * 60)
        case .endOfTrack:
            sleepTimerRemaining = nil
        }
    }

    // MARK: - PowerMonitor / FFT Tap Gate

    /// Called by PowerMonitor when foreground visual rendering pauses/resumes (AOD, Lock, Low Power Mode).
    func setVisualRenderingActive(_ active: Bool) {
        isVisualRenderingActive = active
        if active && isPlaying {
            installFFTTapIfNeeded()
        } else {
            removeFFTTap()
        }
    }

    /// Restores the last persisted queue, index, and timestamp without auto-playing.
    func restoreSessionIfAvailable() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: DefaultsKey.queue),
           let savedQueue = try? JSONDecoder().decode([TrackSnapshot].self, from: data),
           !savedQueue.isEmpty {
            queue = savedQueue
            unshuffledQueue = savedQueue
            let savedIndex = defaults.integer(forKey: DefaultsKey.currentIndex)
            currentIndex = min(max(0, savedIndex), savedQueue.count - 1)
            currentTrack = queue[currentIndex]
            duration = queue[currentIndex].duration
            currentTime = min(max(0, defaults.double(forKey: DefaultsKey.currentTime)), duration)
            updateNowPlayingMetadata()
        }
    }

    // MARK: - Private Playback Execution

    private var activePlayerNode: AVAudioPlayerNode {
        activeDeck == .a ? playerA : playerB
    }

    private var inactivePlayerNode: AVAudioPlayerNode {
        activeDeck == .a ? playerB : playerA
    }

    private func startCurrentIndexTrack(startOffset: TimeInterval, allowCrossfade: Bool) async {
        guard currentIndex >= 0, currentIndex < queue.count else { return }
        let track = queue[currentIndex]

        cancelCrossfadeTimer()
        isLoadingTrack = true
        lastErrorMessage = nil
        currentTrack = track
        hasTriggeredAutoCrossfadeForCurrentTrack = false
        prefetchedTrackID = nil
        activeSkipSegments = []
        skippedSegmentUUIDs = []

        if case .youtubeInnerTube(let videoID) = track.source {
            Task { [weak self] in
                let segments = await SponsorBlockService.shared.segments(for: videoID)
                await MainActor.run {
                    guard let self, self.currentTrack?.id == track.id else { return }
                    self.activeSkipSegments = segments
                }
            }
        }

        defer { isLoadingTrack = false }

        if case .youtubeInnerTube(let videoID) = track.source,
           await shouldUseWebYouTubeBackend(for: track, videoID: videoID) {
            startWebPlayback(track: track, videoID: videoID, startOffset: startOffset)
            return
        }

        YouTubeWebController.shared.pause()
        isWebPlaybackActive = false

        do {
            let fileURL = try await resolveLocalOrStreamURL(for: track)
            let audioFile = try AVAudioFile(forReading: fileURL)
            let sampleRate = audioFile.processingFormat.sampleRate
            let totalDuration = sampleRate > 0 ? Double(audioFile.length) / sampleRate : track.duration

            NowPlayingManager.shared.activateAudioSession()
            try ensureEngineStarted()

            let clampedOffset = min(max(0, startOffset), totalDuration)
            let startFrame = min(audioFile.length, AVAudioFramePosition(clampedOffset * sampleRate))
            let frameCount = AVAudioFrameCount(max(0, audioFile.length - startFrame))

            playbackGenerationID &+= 1
            let generation = playbackGenerationID

            if allowCrossfade && crossfadeDuration > 0.05 && activeAudioFile != nil {
                beginEqualPowerCrossfade(
                    to: audioFile,
                    startFrame: startFrame,
                    frameCount: frameCount,
                    totalDuration: totalDuration,
                    generation: generation
                )
            } else {
                playerA.stop()
                playerB.stop()
                playerA.volume = 1.0
                playerB.volume = 1.0
                activeDeck = .a

                activeAudioFile = audioFile
                playbackStartFrame = startFrame
                duration = totalDuration
                currentTime = clampedOffset

                if frameCount > 0 {
                    playerA.scheduleSegment(
                        audioFile,
                        startingFrame: startFrame,
                        frameCount: frameCount,
                        at: nil,
                        completionCallbackType: .dataPlayedBack
                    ) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            self?.handleSegmentCompleted(generation: generation)
                        }
                    }
                    playerA.play()
                }
            }

            isPlaying = true
            accumulatedListenSeconds = 0
            lastTickTimestamp = Date()
            startProgressTimer()
            installFFTTapIfNeeded()
            updateNowPlayingMetadata()
        } catch {
            isPlaying = false
            stopProgressTimer()
            removeFFTTap()
            lastErrorMessage = error.localizedDescription
            logger.error("Failed to start track \(track.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func beginEqualPowerCrossfade(
        to incomingFile: AVAudioFile,
        startFrame: AVAudioFramePosition,
        frameCount: AVAudioFrameCount,
        totalDuration: TimeInterval,
        generation: UInt64
    ) {
        let outgoingPlayer = activePlayerNode
        let incomingDeck: Deck = (activeDeck == .a) ? .b : .a
        let incomingPlayer = (incomingDeck == .a) ? playerA : playerB

        incomingPlayer.stop()
        incomingPlayer.volume = 0.0
        outgoingPlayer.volume = 1.0

        if frameCount > 0 {
            incomingPlayer.scheduleSegment(
                incomingFile,
                startingFrame: startFrame,
                frameCount: frameCount,
                at: nil,
                completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSegmentCompleted(generation: generation)
                }
            }
            incomingPlayer.play()
        }

        activeDeck = incomingDeck
        activeAudioFile = incomingFile
        playbackStartFrame = startFrame
        duration = totalDuration
        currentTime = Double(startFrame) / max(1.0, incomingFile.processingFormat.sampleRate)
        isCrossfading = true

        let fadeDuration = max(0.1, crossfadeDuration)
        let startTime = Date()

        crossfadeTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                let elapsed = Date().timeIntervalSince(startTime)
                let t = min(1.0, max(0.0, elapsed / fadeDuration))
                outgoingPlayer.volume = Float(cos((Double.pi / 2.0) * t))
                incomingPlayer.volume = Float(sin((Double.pi / 2.0) * t))

                if t >= 1.0 {
                    timer.invalidate()
                    self.crossfadeTimer = nil
                    outgoingPlayer.stop()
                    outgoingPlayer.volume = 1.0
                    incomingPlayer.volume = 1.0
                    self.isCrossfading = false
                }
            }
        }
    }

    private func resolveLocalOrStreamURL(for track: TrackSnapshot) async throws -> URL {
        if let offlinePath = track.offlineRelativePath,
           let offlineURL = await StreamCacheManager.shared.resolveLocalURL(relativePath: offlinePath) {
            return offlineURL
        }

        if case .localFile(let relativePath) = track.source {
            if let localURL = await StreamCacheManager.shared.resolveLocalURL(relativePath: relativePath) {
                return localURL
            }
            throw AudioEngineError.unresolvedAudioSource(track.title)
        }

        if let cacheKey = track.source.streamCacheKey,
           let cachedURL = await StreamCacheManager.shared.cachedFileURL(forKey: cacheKey) {
            return cachedURL
        }

        if let resolveTrackURLHandler {
            return try await resolveTrackURLHandler(track)
        }

        throw AudioEngineError.unresolvedAudioSource(track.title)
    }

    private func handleSegmentCompleted(generation: UInt64) {
        guard generation == playbackGenerationID else { return }
        guard !isCrossfading else { return }

        if sleepTimerOption == .endOfTrack {
            sleepTimerOption = .off
            sleepTimerRemaining = nil
            engine.mainMixerNode.outputVolume = 1.0
            pause()
            seek(to: 0)
            return
        }

        if repeatMode == .one {
            seek(to: 0)
            return
        }

        Task {
            await skipToNext(allowCrossfade: false)
        }
    }

    private func ensureEngineStarted() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func computeLivePlaybackTime() -> TimeInterval {
        guard let file = activeAudioFile,
              let nodeTime = activePlayerNode.lastRenderTime,
              let playerTime = activePlayerNode.playerTime(forNodeTime: nodeTime) else {
            return currentTime
        }
        let sampleRate = max(1.0, file.processingFormat.sampleRate)
        let elapsed = Double(playbackStartFrame + playerTime.sampleTime) / sampleRate
        return min(max(0, elapsed), duration)
    }

    private func startProgressTimer() {
        stopProgressTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleProgressTick()
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func cancelCrossfadeTimer() {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        isCrossfading = false
    }

    private func shouldUseWebYouTubeBackend(for track: TrackSnapshot, videoID: String) async -> Bool {
        if let offlinePath = track.offlineRelativePath,
           await StreamCacheManager.shared.resolveLocalURL(relativePath: offlinePath) != nil {
            return false
        }
        if await StreamCacheManager.shared.cachedFileURL(forKey: "\(videoID)_140.m4a") != nil {
            return false
        }
        let customProxy = UserDefaults.standard.string(forKey: "customProxyURL")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return customProxy.isEmpty
    }

    private func startWebPlayback(track: TrackSnapshot, videoID: String, startOffset: TimeInterval) {
        cancelCrossfadeTimer()
        playbackGenerationID &+= 1
        playerA.stop()
        playerB.stop()
        activeAudioFile = nil
        stopProgressTimer()
        removeFFTTap()

        isWebPlaybackActive = true
        NowPlayingManager.shared.activateAudioSession()
        duration = max(0, track.duration)
        currentTime = min(max(0, startOffset), duration > 0 ? duration : max(0, startOffset))
        isPlaying = true
        accumulatedListenSeconds = 0
        lastTickTimestamp = Date()
        lastWebNowPlayingSyncAt = .distantPast

        YouTubeWebController.shared.loadVideo(videoID: videoID, startOffset: currentTime)
        YouTubeWebController.shared.setPlaybackRate(playbackRate)
        updateNowPlayingMetadata()
    }

    /// Updates native player UI state from the embedded m.youtube.com playback bridge.
    func handleWebStateUpdate(videoID: String, isPlaying webPlaying: Bool, currentTime webTime: TimeInterval, duration webDuration: TimeInterval) {
        guard isWebPlaybackActive,
              let track = currentTrack,
              case .youtubeInnerTube(let activeVideoID) = track.source else {
            return
        }
        guard videoID.isEmpty || videoID == activeVideoID else { return }

        if webDuration.isFinite && webDuration > 0 {
            duration = webDuration
        }
        if webTime.isFinite && webTime >= 0 {
            currentTime = duration > 0 ? min(webTime, duration) : webTime
        }

        let stateChanged = isPlaying != webPlaying
        isPlaying = webPlaying

        let now = Date()
        let delta: TimeInterval
        if webPlaying, let lastTick = lastTickTimestamp {
            delta = min(1.5, max(0, now.timeIntervalSince(lastTick)))
        } else {
            delta = 0
        }
        lastTickTimestamp = webPlaying ? now : nil

        if applyPlaybackTickEffects(deltaSeconds: delta) {
            return
        }

        if stateChanged || now.timeIntervalSince(lastWebNowPlayingSyncAt) >= 2.0 {
            lastWebNowPlayingSyncAt = now
            updateNowPlayingMetadata()
        }
    }

    /// Advances queue when the embedded m.youtube.com video ends.
    func handleWebTrackEnded(videoID: String) {
        guard isWebPlaybackActive,
              let track = currentTrack,
              case .youtubeInnerTube(let activeVideoID) = track.source,
              videoID.isEmpty || videoID == activeVideoID else {
            return
        }

        let now = Date()
        if lastWebEndedVideoID == activeVideoID,
           let lastAt = lastWebEndedAt,
           now.timeIntervalSince(lastAt) < 2.0 {
            return
        }
        lastWebEndedVideoID = activeVideoID
        lastWebEndedAt = now

        if sleepTimerOption == .endOfTrack {
            sleepTimerOption = .off
            sleepTimerRemaining = nil
            pause()
            seek(to: 0)
            return
        }

        if repeatMode == .one {
            seek(to: 0)
            resume()
            return
        }

        Task {
            await skipToNext(allowCrossfade: false)
        }
    }

    private func handleProgressTick() {
        guard isPlaying, !isWebPlaybackActive else { return }

        let now = Date()
        let delta: TimeInterval
        if let lastTick = lastTickTimestamp {
            delta = max(0, now.timeIntervalSince(lastTick))
        } else {
            delta = 0
        }
        lastTickTimestamp = now

        currentTime = computeLivePlaybackTime()
        _ = applyPlaybackTickEffects(deltaSeconds: delta)
    }

    /// Runs shared A-B Loop, SponsorBlock, smart prefetch, crossfade, and Sleep Timer logic.
    /// Returns true if an immediate seek or track transition was triggered.
    private func applyPlaybackTickEffects(deltaSeconds: TimeInterval) -> Bool {
        accumulatedListenSeconds += deltaSeconds

        // A-B Loop bounce
        if let pointA = loopPointA, let pointB = loopPointB, pointB > pointA, currentTime >= pointB {
            seek(to: pointA)
            return true
        }

        // SponsorBlock auto-skip for non-music segments
        let sponsorBlockEnabled = UserDefaults.standard.object(forKey: "sponsorBlockEnabled") as? Bool ?? true
        if sponsorBlockEnabled,
           let segment = activeSkipSegments.first(where: {
               !skippedSegmentUUIDs.contains($0.uuid) &&
               currentTime >= $0.startTime &&
               currentTime < $0.endTime - 0.35
           }) {
            skippedSegmentUUIDs.insert(segment.uuid)
            if duration > 0, segment.endTime >= duration - 0.5 {
                Task {
                    await skipToNext(allowCrossfade: true)
                }
            } else {
                seek(to: segment.endTime)
            }
            return true
        }

        // Smart Next-Track Prefetch at 75% progress or <= 20s remaining
        if duration > 0 {
            let progress = currentTime / duration
            let remaining = duration - currentTime
            if (progress >= 0.75 || remaining <= 20.0),
               let nextTrack = nextTrackCandidate(),
               nextTrack.id != prefetchedTrackID,
               let prefetchTrackHandler {
                prefetchedTrackID = nextTrack.id
                Task {
                    await prefetchTrackHandler(nextTrack)
                }
            }

            // Trigger Equal-Power Crossfade before track end (native AVAudioEngine tracks only)
            if !isWebPlaybackActive,
               crossfadeDuration > 0.05,
               !isCrossfading,
               !hasTriggeredAutoCrossfadeForCurrentTrack,
               repeatMode != .one,
               duration > crossfadeDuration + 1.0,
               remaining <= crossfadeDuration,
               nextTrackCandidate() != nil {
                hasTriggeredAutoCrossfadeForCurrentTrack = true
                Task {
                    await skipToNext(allowCrossfade: true)
                }
                return true
            }
        }

        // Timed Sleep Timer with smooth 10-second fade-out
        if case .minutes = sleepTimerOption, let remaining = sleepTimerRemaining {
            let step = deltaSeconds > 0 ? deltaSeconds : 0.05
            let updatedRemaining = max(0, remaining - step)
            sleepTimerRemaining = updatedRemaining

            if !isWebPlaybackActive && updatedRemaining <= 10.0 {
                engine.mainMixerNode.outputVolume = Float(max(0.0, updatedRemaining / 10.0))
            }

            if updatedRemaining <= 0 {
                sleepTimerOption = .off
                sleepTimerRemaining = nil
                pause()
                engine.mainMixerNode.outputVolume = 1.0
                return true
            }
        }

        return false
    }

    private func nextTrackCandidate() -> TrackSnapshot? {
        guard !queue.isEmpty else { return nil }
        if currentIndex + 1 < queue.count {
            return queue[currentIndex + 1]
        }
        if repeatMode == .all {
            return queue.first
        }
        return nil
    }

    private func stopAndClearQueue() {
        cancelCrossfadeTimer()
        playbackGenerationID &+= 1
        YouTubeWebController.shared.pause()
        isWebPlaybackActive = false
        playerA.stop()
        playerB.stop()
        activeAudioFile = nil
        queue = []
        unshuffledQueue = []
        currentIndex = 0
        currentTrack = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        stopProgressTimer()
        removeFFTTap()
        NowPlayingManager.shared.clearNowPlaying()
        persistSessionState()
    }

    private func recordCurrentListenSessionIfNeeded() {
        guard let track = currentTrack, accumulatedListenSeconds >= 2.0 else {
            accumulatedListenSeconds = 0
            return
        }
        let listened = accumulatedListenSeconds
        accumulatedListenSeconds = 0
        onTrackFinishedListening?(track, listened)
    }

    // MARK: - 32-Band vDSP FFT Tap

    private func installFFTTapIfNeeded() {
        guard isVisualRenderingActive, isPlaying, !isFFTTapInstalled else { return }
        let format = eqNode.outputFormat(forBus: 0)
        guard format.channelCount > 0 else { return }

        eqNode.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(FFTProcessor.fftSize),
            format: format
        ) { [weak self, fftProcessor] buffer, _ in
            let bins = fftProcessor.process(buffer: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isVisualRenderingActive else { return }
                self.fftMagnitudes = bins
            }
        }
        isFFTTapInstalled = true
    }

    private func removeFFTTap() {
        guard isFFTTapInstalled else { return }
        eqNode.removeTap(onBus: 0)
        isFFTTapInstalled = false
        fftMagnitudes = Array(repeating: 0, count: FFTProcessor.binCount)
    }

    // MARK: - Now Playing & Persistence

    private func updateNowPlayingMetadata() {
        guard let track = currentTrack else {
            NowPlayingManager.shared.clearNowPlaying()
            return
        }
        NowPlayingManager.shared.updateNowPlaying(
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: duration,
            elapsedTime: currentTime,
            playbackRate: isPlaying ? playbackRate : 0.0,
            artworkData: track.cachedArtworkData
        )
    }

    private func persistSessionState() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(queue) {
            defaults.set(data, forKey: DefaultsKey.queue)
        }
        defaults.set(currentIndex, forKey: DefaultsKey.currentIndex)
        defaults.set(currentTime, forKey: DefaultsKey.currentTime)
        defaults.set(isShuffled, forKey: DefaultsKey.isShuffled)
        defaults.set(repeatMode.rawValue, forKey: DefaultsKey.repeatMode)
    }

    private func persistAudioSettings() {
        let defaults = UserDefaults.standard
        defaults.set(crossfadeDuration, forKey: DefaultsKey.crossfadeDuration)
        defaults.set(playbackRate, forKey: DefaultsKey.playbackRate)
        defaults.set(pitchCents, forKey: DefaultsKey.pitchCents)
        defaults.set(reverbWetDryMix, forKey: DefaultsKey.reverbWetDryMix)
        defaults.set(isLimiterEnabled, forKey: DefaultsKey.isLimiterEnabled)
        defaults.set(activeEQPreset.rawValue, forKey: DefaultsKey.eqPreset)
        if let eqData = try? JSONEncoder().encode(eqBands) {
            defaults.set(eqData, forKey: DefaultsKey.eqBands)
        }
    }

    private func loadPersistedAudioSettings() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: DefaultsKey.crossfadeDuration) != nil {
            crossfadeDuration = min(12.0, max(0.0, defaults.double(forKey: DefaultsKey.crossfadeDuration)))
        }
        if defaults.object(forKey: DefaultsKey.playbackRate) != nil {
            let rate = defaults.float(forKey: DefaultsKey.playbackRate)
            playbackRate = min(2.0, max(0.5, rate))
            timePitchNode.rate = playbackRate
        }
        if defaults.object(forKey: DefaultsKey.pitchCents) != nil {
            let cents = defaults.float(forKey: DefaultsKey.pitchCents)
            pitchCents = min(600.0, max(-600.0, cents))
            timePitchNode.pitch = pitchCents
        }
        if defaults.object(forKey: DefaultsKey.reverbWetDryMix) != nil {
            let mix = defaults.float(forKey: DefaultsKey.reverbWetDryMix)
            reverbWetDryMix = min(60.0, max(0.0, mix))
            reverbNode.wetDryMix = reverbWetDryMix
        }
        if defaults.object(forKey: DefaultsKey.isLimiterEnabled) != nil {
            isLimiterEnabled = defaults.bool(forKey: DefaultsKey.isLimiterEnabled)
        }
        if let rawPreset = defaults.string(forKey: DefaultsKey.eqPreset),
           let preset = EQPreset(rawValue: rawPreset) {
            activeEQPreset = preset
        }
        if let eqData = defaults.data(forKey: DefaultsKey.eqBands),
           let savedBands = try? JSONDecoder().decode([EQBandConfig].self, from: eqData),
           savedBands.count == eqBands.count {
            eqBands = savedBands
            for index in 0..<savedBands.count where index < eqNode.bands.count {
                eqNode.bands[index].gain = savedBands[index].gainDB
            }
        }
        if let rawRepeat = defaults.string(forKey: DefaultsKey.repeatMode),
           let savedRepeat = RepeatMode(rawValue: rawRepeat) {
            repeatMode = savedRepeat
        }
        isShuffled = defaults.bool(forKey: DefaultsKey.isShuffled)
        syncDSPBypassStates()
    }
}

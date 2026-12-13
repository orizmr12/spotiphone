import CoreHaptics
import OSLog
import UIKit

/// Provides CoreHaptics tactile patterns with automatic UIKit feedback fallback.
@Observable
@MainActor
final class HapticsManager {
    static let shared = HapticsManager()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "Haptics")
    private var engine: CHHapticEngine?
    private var isEngineRunning = false
    private let supportsCoreHaptics: Bool

    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let selectionFeedback = UISelectionFeedbackGenerator()

    private init() {
        self.supportsCoreHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    /// Initializes and starts the CoreHaptics engine if supported on the current device.
    func prepare() {
        lightImpact.prepare()
        mediumImpact.prepare()
        selectionFeedback.prepare()

        guard supportsCoreHaptics else { return }

        if engine == nil {
            do {
                let hapticEngine = try CHHapticEngine()
                hapticEngine.isAutoShutdownEnabled = true
                hapticEngine.playsHapticsOnly = true
                hapticEngine.resetHandler = { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.isEngineRunning = false
                        self?.restartEngineIfNeeded()
                    }
                }
                hapticEngine.stoppedHandler = { [weak self] reason in
                    Task { @MainActor [weak self] in
                        self?.isEngineRunning = false
                        self?.logger.debug("CHHapticEngine stopped: \(reason.rawValue, privacy: .public)")
                    }
                }
                self.engine = hapticEngine
            } catch {
                logger.error("Failed to create CHHapticEngine: \(error.localizedDescription, privacy: .public)")
                return
            }
        }

        restartEngineIfNeeded()
    }

    /// Mechanical two-stage vinyl needle drop followed by subtle groove settle vibration.
    func vinylNeedleDrop() {
        let events: [CHHapticEvent] = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.72),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.35)
                ],
                relativeTime: 0.0
            ),
            CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.22),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.20)
                ],
                relativeTime: 0.05,
                duration: 0.14
            ),
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.30),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15)
                ],
                relativeTime: 0.19
            )
        ]

        if !playPattern(events: events) {
            mediumImpact.impactOccurred(intensity: 0.85)
        }
    }

    /// Crisp micro-detent tick fired when an EQ band slider crosses 0.0 dB.
    func eqZeroDetent() {
        let events = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.55),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
                ],
                relativeTime: 0.0
            )
        ]

        if !playPattern(events: events) {
            lightImpact.impactOccurred(intensity: 0.65)
        }
    }

    /// Crisp double-tap confirmation when swiping a track into the Up Next queue.
    func swipeQueueConfirm() {
        let events = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.50),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.65)
                ],
                relativeTime: 0.0
            ),
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.75),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.80)
                ],
                relativeTime: 0.07
            )
        ]

        if !playPattern(events: events) {
            mediumImpact.impactOccurred(intensity: 0.75)
        }
    }

    /// Tactile primary transport tap for Play/Pause buttons.
    func playPauseTap() {
        let events = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.60)
                ],
                relativeTime: 0.0
            )
        ]

        if !playPattern(events: events) {
            mediumImpact.impactOccurred(intensity: 0.70)
        }
    }

    /// Light discrete selection tick for controls and mode switches.
    func selectionTick() {
        let events = [
            CHHapticEvent(
                eventType: .hapticTransient,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.75)
                ],
                relativeTime: 0.0
            )
        ]

        if !playPattern(events: events) {
            selectionFeedback.selectionChanged()
        }
    }

    // MARK: - Private Helpers

    private func restartEngineIfNeeded() {
        guard supportsCoreHaptics, let engine, !isEngineRunning else { return }
        do {
            try engine.start()
            isEngineRunning = true
        } catch {
            logger.debug("Failed to start CHHapticEngine: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func playPattern(events: [CHHapticEvent]) -> Bool {
        guard supportsCoreHaptics else { return false }
        if engine == nil {
            prepare()
        }
        guard let engine else { return false }
        restartEngineIfNeeded()

        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            logger.debug("Haptic pattern playback fallback triggered: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

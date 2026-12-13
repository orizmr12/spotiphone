import Foundation
import OSLog
import UIKit

/// Monitors backgrounding, hardware screen lock, zero brightness, and Low Power Mode to gate GPU visuals and vDSP FFT taps.
@Observable
@MainActor
final class PowerMonitor {
    static let shared = PowerMonitor()

    private let logger = Logger(subsystem: "com.local.oledplayer", category: "PowerMonitor")
    private static let overrideDefaultsKey = "lowPowerVisualsOverride"

    var isBackgrounded: Bool = false
    var isScreenLocked: Bool = false
    var isBrightnessZero: Bool = false
    var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    var lowPowerVisualsOverride: Bool {
        didSet {
            UserDefaults.standard.set(lowPowerVisualsOverride, forKey: Self.overrideDefaultsKey)
            recomputeVisualGate()
        }
    }

    /// True only when foregrounded, unlocked, non-zero screen brightness, and not throttled by Low Power Mode.
    var isVisualRenderingActive: Bool = true

    private var isMonitoring = false
    private var observerTokens: [NSObjectProtocol] = []

    private init() {
        self.lowPowerVisualsOverride = UserDefaults.standard.bool(forKey: Self.overrideDefaultsKey)
        refreshCurrentBrightness()
        recomputeVisualGate()
    }

    /// Starts observing system lifecycle, lock state, brightness, and Low Power Mode notifications.
    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        let center = NotificationCenter.default

        observerTokens.append(
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isBackgrounded = true
                    self?.recomputeVisualGate()
                }
            }
        )

        observerTokens.append(
            center.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isBackgrounded = false
                    self?.refreshCurrentBrightness()
                    self?.recomputeVisualGate()
                }
            }
        )

        observerTokens.append(
            center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isBackgrounded = false
                    self?.isScreenLocked = false
                    self?.refreshCurrentBrightness()
                    self?.recomputeVisualGate()
                }
            }
        )

        observerTokens.append(
            center.addObserver(
                forName: UIApplication.protectedDataWillBecomeUnavailableNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenLocked = true
                    self?.recomputeVisualGate()
                }
            }
        )

        observerTokens.append(
            center.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenLocked = false
                    self?.recomputeVisualGate()
                }
            }
        )

        observerTokens.append(
            center.addObserver(
                forName: UIScreen.brightnessDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshCurrentBrightness()
                    self?.recomputeVisualGate()
                }
            }
        )

        observerTokens.append(
            center.addObserver(
                forName: Notification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                    self?.recomputeVisualGate()
                }
            }
        )

        recomputeVisualGate()
        logger.debug("PowerMonitor active (visuals=\(self.isVisualRenderingActive, privacy: .public))")
    }

    /// Updates the user override allowing visuals even when iOS Low Power Mode is enabled.
    func setLowPowerVisualsOverride(_ enabled: Bool) {
        lowPowerVisualsOverride = enabled
    }

    private func refreshCurrentBrightness() {
        let activeBrightness = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?
            .screen
            .brightness ?? 1.0
        isBrightnessZero = activeBrightness <= 0.01
    }

    private func recomputeVisualGate() {
        let lowPowerAllowsVisuals = !isLowPowerMode || lowPowerVisualsOverride
        let shouldRender = !isBackgrounded && !isScreenLocked && !isBrightnessZero && lowPowerAllowsVisuals

        isVisualRenderingActive = shouldRender
        AudioEngineManager.shared.setVisualRenderingActive(shouldRender)
        AudioEngineManager.shared.syncDSPBypassStates()
    }
}

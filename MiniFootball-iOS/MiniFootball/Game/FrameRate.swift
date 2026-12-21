import Combine
import QuartzCore
import UIKit

/// Frame-rate policy: full 120 Hz on ProMotion iPhones, a steady 60 Hz on the
/// rest, and a step down when the phone is hot or in Low Power Mode so the
/// game stays smooth instead of stuttering.
@MainActor
enum FrameRate {
    /// The display's top refresh rate (120 on ProMotion, 60 otherwise).
    static var displayMax: Int {
        let rates = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.maximumFramesPerSecond }
        return max(60, rates.max() ?? 60)
    }

    static var isProMotion: Bool { displayMax > 60 }

    /// Low Power Mode or a hot phone: favour steady frames and battery.
    static var isConstrained: Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
            || ProcessInfo.processInfo.thermalState == .serious
            || ProcessInfo.processInfo.thermalState == .critical
    }

    /// Frames per second for matches. LOW is capped at 60 on purpose.
    static var game: Int { isConstrained || Graphics.chosen == .low ? 60 : displayMax }

    /// The same policy as a display-link range, for the Metal host.
    static var gameRange: CAFrameRateRange {
        game > 60 ? CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
                  : CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
    }

    /// Small animated menu effects (pitch previews, radar).
    static var menuEffects: Double { isProMotion && !isConstrained && Graphics.chosen != .low ? 60 : 30 }

    /// The large drifting menu backdrop (slow, so fewer frames are needed).
    static var backdrop: Double { isConstrained ? 20 : 30 }

    /// Particle density for the animated pitches (1 = full).
    static var effectsScale: CGFloat { isConstrained ? 0.5 : 1 }

    /// Posted when Low Power Mode or the thermal state changes.
    static let changes = NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
        .merge(with: NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange))
        .receive(on: DispatchQueue.main)
}

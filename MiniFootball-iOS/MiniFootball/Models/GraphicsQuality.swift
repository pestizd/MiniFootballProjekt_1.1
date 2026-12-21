import SwiftUI
import UIKit

/// The player's graphics choice (Settings > Graphics).
/// Device-local: never synced through iCloud, never sent to the other phone in a Nearby match.
enum GraphicsQuality: String, CaseIterable, Codable, Identifiable, Sendable {
    case low, medium, high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    var symbol: String {
        switch self {
        case .low: "leaf.fill"
        case .medium: "circle.lefthalf.filled"
        case .high: "circle.fill"
        }
    }

    /// One line under the picker in Settings.
    var caption: String {
        switch self {
        case .low: "Lightest on the battery. Best for older devices."
        case .medium: "The classic Air Football look."
        case .high: "Metal lighting, real glow, soft shadows and shockwaves."
        }
    }

    /// UserDefaults.standard key (plain string: "low" | "medium" | "high").
    /// Also settable from the command line for testing: `-minifootball.graphics.v1 high`.
    static let storageKey = "minifootball.graphics.v1"

    /// What a fresh install starts with on this phone: HIGH on phones with 6 GB of memory or more
    /// (iPhone 12 Pro / 13 Pro, iPhone 14 and later), MEDIUM on the rest. Never LOW automatically.
    static var deviceDefault: GraphicsQuality {
        // A 6 GB phone reports about 5.6e9 bytes.
        ProcessInfo.processInfo.physicalMemory >= 5_000_000_000 ? .high : .medium
    }

    /// The stored choice, or the device default when nothing valid is stored.
    static func loadStored() -> GraphicsQuality {
        if let raw = UserDefaults.standard.string(forKey: storageKey), let stored = GraphicsQuality(rawValue: raw) {
            return stored
        }
        return deviceDefault
    }
}

/// How much of the Metal post chain runs on HIGH. The governor steps down under load or heat.
enum PostFXLevel: Int, Comparable, Sendable {
    /// Everything.
    case full = 0
    /// 3 bloom mips instead of 4, no motion streak, no film grain.
    case reduced = 1
    /// Scene rendered at 0.75 scale, 2 bloom mips, no piece shading. Shadows and lights stay.
    case minimal = 2

    static func < (lhs: PostFXLevel, rhs: PostFXLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum PitchDetail: Sendable {
    /// LOW: no vignette, no line glow, no speckles / stars / petals / scanlines.
    case reduced
    /// MEDIUM and HIGH: exactly today's drawing.
    case classic
}

enum MenuBackdropStyle: Sendable {
    /// LOW: a static gradient, no timeline.
    case still
    /// MEDIUM: today's drifting blobs.
    case classic
    /// HIGH: animated `MeshGradient`.
    case mesh
}

/// Every switch a renderer or a view needs, derived from the chosen tier and the phone's state.
/// MEDIUM values are exactly what the game does today.
struct GraphicsProfile: Equatable, Sendable {
    /// The tier the MATCH is drawn with (HIGH only while the Metal chain is running).
    var quality: GraphicsQuality
    /// The Metal post chain is hosting the scene.
    var postFX: Bool
    var maxFPS: Int
    var pitchDetail: PitchDetail
    /// Upper bound for the pitch texture's scale factor (LOW: 2).
    var pitchScaleCap: CGFloat
    /// PitchEffects (stars, embers, petals, snow, beams).
    var liveEffects: Bool
    /// Multiplier for ambient particle birth rates.
    var particleScale: CGFloat
    /// Ball trail allowed (still requires the user's "Ball trails" toggle).
    var trails: Bool
    /// Stretched soft-dot paddle glow and ball halo sprites (MEDIUM only; HIGH uses bloom and lights).
    var glowSprites: Bool
    /// Blob shadow sprites under paddles and balls (HIGH draws analytic shadows instead).
    var spriteShadows: Bool
    /// Additive blending allowed (LOW: never).
    var additive: Bool
    /// Multiplier for confetti counts.
    var confettiScale: CGFloat
    /// Wall / post spark bursts.
    var impactSparks: Bool
    /// SKShader rolling sphere for the Classic ball.
    var rollingBall: Bool
    /// Liquid Glass on the in-match HUD (LOW: flat fills).
    var hudGlass: Bool
    var menuBackdrop: MenuBackdropStyle
    /// Animated pitch previews in the menus.
    var menuOverlays: Bool
    /// Live blur transitions in the menus (splash, Kick Off).
    var menuBlur: Bool

    /// THE effective-quality rule.
    /// - `postFXActive`: the match is hosted by the Metal chain right now.
    /// - `constrained`: Low Power Mode, or thermal state serious / critical (`FrameRate.isConstrained`).
    static func resolve(chosen: GraphicsQuality, postFXActive: Bool, constrained: Bool) -> GraphicsProfile {
        // In a match, HIGH exists only while the Metal chain runs. Anything else is MEDIUM, silently.
        let matchTier: GraphicsQuality = (chosen == .high && !postFXActive) ? .medium : chosen
        // In the menus, HIGH extras are dropped while the phone is constrained.
        let menuTier: GraphicsQuality = (chosen == .high && constrained) ? .medium : chosen
        let density: CGFloat = constrained ? 0.5 : 1

        var p: GraphicsProfile
        switch matchTier {
        case .low:
            p = GraphicsProfile(quality: .low, postFX: false, maxFPS: 60, pitchDetail: .reduced, pitchScaleCap: 2,
                                liveEffects: false, particleScale: 0, trails: false, glowSprites: false,
                                spriteShadows: true, additive: false, confettiScale: 0.5, impactSparks: false,
                                rollingBall: false, hudGlass: false, menuBackdrop: .still, menuOverlays: false,
                                menuBlur: false)
        case .medium:
            p = GraphicsProfile(quality: .medium, postFX: false, maxFPS: 120, pitchDetail: .classic, pitchScaleCap: 3,
                                liveEffects: true, particleScale: density, trails: true, glowSprites: true,
                                spriteShadows: true, additive: true, confettiScale: 1, impactSparks: false,
                                rollingBall: false, hudGlass: true, menuBackdrop: .classic, menuOverlays: true,
                                menuBlur: true)
        case .high:
            p = GraphicsProfile(quality: .high, postFX: true, maxFPS: 120, pitchDetail: .classic, pitchScaleCap: 3,
                                liveEffects: true, particleScale: 1.25 * density, trails: true, glowSprites: false,
                                spriteShadows: false, additive: true, confettiScale: 1.5, impactSparks: true,
                                rollingBall: true, hudGlass: true, menuBackdrop: .classic, menuOverlays: true,
                                menuBlur: true)
        }
        switch menuTier {
        case .low:
            p.menuBackdrop = .still; p.menuOverlays = false; p.menuBlur = false
        case .medium:
            p.menuBackdrop = .classic; p.menuOverlays = true; p.menuBlur = true
        case .high:
            p.menuBackdrop = .mesh; p.menuOverlays = true; p.menuBlur = true
        }
        return p
    }
}

/// Process-wide mirror of the graphics choice for code that has no SwiftUI environment
/// (FrameRate, the scene host, the Metal chain). `AppSettings.graphics` keeps it in step.
@MainActor
enum Graphics {
    /// The user's choice. Written only by `AppSettings.graphics.didSet`.
    static var chosen: GraphicsQuality = GraphicsQuality.loadStored()

    /// Set after a Metal failure, or when the last launch died inside its first HIGH frames.
    /// HIGH then draws as MEDIUM until the next launch.
    static var postFXDisabledForSession = false

    private static let trialKey = "minifootball.postfx.inflight"
    private static var didBootstrap = false

    /// Call once at launch, before the first match. Reads the crash sentinel.
    static func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true
        if UserDefaults.standard.bool(forKey: trialKey) {
            postFXDisabledForSession = true
            UserDefaults.standard.set(false, forKey: trialKey)
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-qaFXFail") { postFXDisabledForSession = true }
        #endif
    }

    /// Should a new match try the Metal chain? (The caller must also check `PostFX.shared.isReady`.)
    static var wantsPostFX: Bool {
        chosen == .high && !postFXDisabledForSession && !FrameRate.isConstrained
    }

    /// The profile for a match (`postFXActive` = the Metal chain hosts the scene) or, with `false`, for menus.
    static func profile(postFXActive: Bool) -> GraphicsProfile {
        GraphicsProfile.resolve(chosen: chosen, postFXActive: postFXActive, constrained: FrameRate.isConstrained)
    }

    /// Menu-side switches (`menuBackdrop`, `menuOverlays`, `menuBlur`).
    static var menu: GraphicsProfile { profile(postFXActive: false) }

    /// The Metal host calls this when its first frame is about to be drawn...
    static func beginPostFXTrial() { UserDefaults.standard.set(true, forKey: trialKey) }
    /// ...and this after 120 presented frames, and again when the host goes away cleanly.
    static func endPostFXTrial() { UserDefaults.standard.set(false, forKey: trialKey) }
}

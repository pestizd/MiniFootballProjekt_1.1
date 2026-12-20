import SwiftUI
import UIKit

/// Codable colour, so team kits can be saved.
struct RGBA: Codable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    init(hex: UInt32) {
        self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    init(_ color: Color) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        self.init(Double(r).clamped(0, 1), Double(g).clamped(0, 1), Double(b).clamped(0, 1), Double(a))
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }

    /// Perceived brightness, used to pick readable text colours.
    var luminance: Double { 0.299 * r + 0.587 * g + 0.114 * b }
    var isLight: Bool { luminance > 0.62 }

    func mixed(with other: RGBA, _ t: Double) -> RGBA {
        RGBA(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t, a + (other.a - a) * t)
    }

    /// Stable, collision-free key for image caches (unlike `hashValue`).
    var cacheKey: String {
        String(format: "%.4f,%.4f,%.4f,%.4f", r, g, b, a)
    }
}

extension RGBA {
    private enum CodingKeys: String, CodingKey { case r, g, b, a }

    /// Tolerant decoding: missing or invalid components fall back to defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init((try? c.decodeIfPresent(Double.self, forKey: .r)) ?? 0,
                  (try? c.decodeIfPresent(Double.self, forKey: .g)) ?? 0,
                  (try? c.decodeIfPresent(Double.self, forKey: .b)) ?? 0,
                  (try? c.decodeIfPresent(Double.self, forKey: .a)) ?? 1)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(r, forKey: .r)
        try c.encode(g, forKey: .g)
        try c.encode(b, forKey: .b)
        try c.encode(a, forKey: .a)
    }
}

// MARK: - Teams

enum KitPattern: String, CaseIterable, Codable, Identifiable {
    case solid, ring, stripes, halves, hoops, star
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct TeamStyle: Codable, Equatable, Hashable {
    var name: String
    var primary: RGBA
    var secondary: RGBA
    var pattern: KitPattern

    static let presets: [TeamStyle] = [
        TeamStyle(name: "Royal Stripes", primary: RGBA(hex: 0x1E3A8A), secondary: RGBA(hex: 0xA50044), pattern: .stripes),
        TeamStyle(name: "White Knights", primary: RGBA(hex: 0xF5F5F7), secondary: RGBA(hex: 0xD4A017), pattern: .ring),
        TeamStyle(name: "Lime Lightning", primary: RGBA(hex: 0x9EF01A), secondary: RGBA(hex: 0x111111), pattern: .halves),
        TeamStyle(name: "Sunset FC", primary: RGBA(hex: 0xFF7A18), secondary: RGBA(hex: 0x7B2FF7), pattern: .hoops),
        TeamStyle(name: "Ocean City", primary: RGBA(hex: 0x00B4D8), secondary: RGBA(hex: 0x03045E), pattern: .ring),
        TeamStyle(name: "Ember United", primary: RGBA(hex: 0xE63946), secondary: RGBA(hex: 0x1D1D1F), pattern: .stripes),
        TeamStyle(name: "Mint Rovers", primary: RGBA(hex: 0x2EC4B6), secondary: RGBA(hex: 0xFFFFFF), pattern: .star),
        TeamStyle(name: "Shadow XI", primary: RGBA(hex: 0x1C1C1E), secondary: RGBA(hex: 0xC7C7CC), pattern: .solid),
    ]

    static let defaultHome = presets[0]
    static let defaultAway = presets[1]

    /// Longest team name the editor accepts.
    static let maxNameLength = 18

    var cacheKey: String { "\(primary.cacheKey)|\(secondary.cacheKey)|\(pattern.rawValue)" }

    /// The same kit with a non-empty, trimmed name.
    func withValidName(fallback: String) -> TeamStyle {
        var copy = self
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.name = trimmed.isEmpty ? fallback : String(trimmed.prefix(Self.maxNameLength))
        return copy
    }

    static let swatches: [RGBA] = [
        RGBA(hex: 0xE63946), RGBA(hex: 0xFF7A18), RGBA(hex: 0xFFD60A), RGBA(hex: 0x9EF01A),
        RGBA(hex: 0x2EC4B6), RGBA(hex: 0x00B4D8), RGBA(hex: 0x1E3A8A), RGBA(hex: 0x7B2FF7),
        RGBA(hex: 0xF72585), RGBA(hex: 0xA50044), RGBA(hex: 0xF5F5F7), RGBA(hex: 0x1C1C1E),
    ]
}

extension TeamStyle {
    private enum CodingKeys: String, CodingKey { case name, primary, secondary, pattern }

    /// Tolerant decoding so a kit saved by an older/newer version never resets all settings.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = TeamStyle.defaultHome
        self.init(name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? fallback.name,
                  primary: (try? c.decodeIfPresent(RGBA.self, forKey: .primary)) ?? fallback.primary,
                  secondary: (try? c.decodeIfPresent(RGBA.self, forKey: .secondary)) ?? fallback.secondary,
                  pattern: (try? c.decodeIfPresent(KitPattern.self, forKey: .pattern)) ?? fallback.pattern)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(primary, forKey: .primary)
        try c.encode(secondary, forKey: .secondary)
        try c.encode(pattern, forKey: .pattern)
    }
}

// MARK: - Pitch themes

enum PitchTheme: String, CaseIterable, Codable, Identifiable {
    case stadium, night, synthwave, ice, beach, original

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stadium: "Stadium"
        case .night: "Night Match"
        case .synthwave: "Synthwave"
        case .ice: "Ice Rink"
        case .beach: "Beach"
        case .original: "Original 2020"
        }
    }

    var symbol: String {
        switch self {
        case .stadium: "sun.max.fill"
        case .night: "moon.stars.fill"
        case .synthwave: "sparkles"
        case .ice: "snowflake"
        case .beach: "beach.umbrella.fill"
        case .original: "clock.arrow.circlepath"
        }
    }

    var palette: PitchPalette {
        switch self {
        case .stadium:
            PitchPalette(stripeA: RGBA(hex: 0x2F9E4F), stripeB: RGBA(hex: 0x27893F), line: RGBA(1, 1, 1, 0.92),
                         surround: RGBA(hex: 0x0E3B1E), glow: false, stripes: 8,
                         ambient: [RGBA(hex: 0x0B3D20), RGBA(hex: 0x14532D), RGBA(hex: 0x052E16)], accent: RGBA(hex: 0x34D399))
        case .night:
            PitchPalette(stripeA: RGBA(hex: 0x0F2A3D), stripeB: RGBA(hex: 0x0C2233), line: RGBA(hex: 0x5EEAD4),
                         surround: RGBA(hex: 0x050B14), glow: true, stripes: 8,
                         ambient: [RGBA(hex: 0x020617), RGBA(hex: 0x0C4A6E), RGBA(hex: 0x111827)], accent: RGBA(hex: 0x22D3EE))
        case .synthwave:
            PitchPalette(stripeA: RGBA(hex: 0x2A0E4A), stripeB: RGBA(hex: 0x220B3D), line: RGBA(hex: 0xFF4FD8),
                         surround: RGBA(hex: 0x12021F), glow: true, stripes: 0,
                         ambient: [RGBA(hex: 0x1E0538), RGBA(hex: 0x6D1B7B), RGBA(hex: 0x0F0A3C)], accent: RGBA(hex: 0xF472B6))
        case .ice:
            PitchPalette(stripeA: RGBA(hex: 0xEAF6FF), stripeB: RGBA(hex: 0xDDEFFC), line: RGBA(hex: 0xD62839),
                         surround: RGBA(hex: 0x9CC9E8), glow: false, stripes: 0,
                         ambient: [RGBA(hex: 0x7DD3FC), RGBA(hex: 0xE0F2FE), RGBA(hex: 0x38BDF8)], accent: RGBA(hex: 0x0EA5E9))
        case .beach:
            PitchPalette(stripeA: RGBA(hex: 0xF2D38B), stripeB: RGBA(hex: 0xEBC877), line: RGBA(hex: 0x1D4E89),
                         surround: RGBA(hex: 0x2BB3C0), glow: false, stripes: 6,
                         ambient: [RGBA(hex: 0x06B6D4), RGBA(hex: 0xFDE68A), RGBA(hex: 0xF59E0B)], accent: RGBA(hex: 0xF59E0B))
        case .original:
            PitchPalette(stripeA: RGBA(hex: 0x0B7A1E), stripeB: RGBA(hex: 0x0B7A1E), line: RGBA(1, 1, 1),
                         surround: RGBA(0, 0, 0), glow: false, stripes: 0,
                         ambient: [RGBA(hex: 0x064E12), RGBA(hex: 0x0B7A1E), RGBA(hex: 0x022C08)], accent: RGBA(hex: 0x22C55E))
        }
    }
}

struct PitchPalette: Equatable {
    var stripeA: RGBA
    var stripeB: RGBA
    var line: RGBA
    var surround: RGBA
    var glow: Bool
    /// Number of mowing stripes (0 = flat surface).
    var stripes: Int
    /// Colours used for the animated menu background.
    var ambient: [RGBA]
    var accent: RGBA
}

// MARK: - Balls

enum BallStyle: String, CaseIterable, Codable, Identifiable {
    case classic, glow, tennis, beach, pixel, fire

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: "Classic"
        case .glow: "Neon Orb"
        case .tennis: "Tennis"
        case .beach: "Beach Ball"
        case .pixel: "8-Bit"
        case .fire: "Fireball"
        }
    }

    /// Colour of the trail behind the ball.
    var trailColor: RGBA {
        switch self {
        case .classic: RGBA(1, 1, 1, 0.8)
        case .glow: RGBA(hex: 0x22D3EE)
        case .tennis: RGBA(hex: 0xD9F99D)
        case .beach: RGBA(hex: 0xFDE047)
        case .pixel: RGBA(hex: 0xA3E635)
        case .fire: RGBA(hex: 0xFB923C)
        }
    }
}

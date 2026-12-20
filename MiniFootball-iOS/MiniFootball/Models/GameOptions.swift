import SwiftUI

enum GameMode: String, CaseIterable, Codable, Identifiable {
    case classic
    case blitz
    case chaos
    case suddenDeath

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: "Classic"
        case .blitz: "Blitz"
        case .chaos: "Chaos"
        case .suddenDeath: "Sudden Death"
        }
    }

    var tagline: String {
        switch self {
        case .classic: "First to the target score wins."
        case .blitz: "Beat the clock. Tied? Golden goal."
        case .chaos: "Three balls. No breaks. Pure mayhem."
        case .suddenDeath: "One goal decides it. Every touch speeds the ball up."
        }
    }

    var symbol: String {
        switch self {
        case .classic: "soccerball"
        case .blitz: "stopwatch.fill"
        case .chaos: "circle.grid.3x3.fill"
        case .suddenDeath: "bolt.heart.fill"
        }
    }

    var gradient: [Color] {
        switch self {
        case .classic: [Color(red: 0.13, green: 0.78, blue: 0.42), Color(red: 0.05, green: 0.45, blue: 0.30)]
        case .blitz: [Color(red: 1.0, green: 0.71, blue: 0.18), Color(red: 0.95, green: 0.36, blue: 0.16)]
        case .chaos: [Color(red: 0.78, green: 0.35, blue: 1.0), Color(red: 0.32, green: 0.25, blue: 0.95)]
        case .suddenDeath: [Color(red: 1.0, green: 0.30, blue: 0.40), Color(red: 0.65, green: 0.05, blue: 0.25)]
        }
    }

    var usesGoalTarget: Bool { self == .classic || self == .chaos }
    var usesClock: Bool { self == .blitz }
}

enum Opponent: String, CaseIterable, Codable, Identifiable {
    case cpu
    case local

    var id: String { rawValue }
    var title: String { self == .cpu ? "vs CPU" : "2 Players" }
    var symbol: String { self == .cpu ? "cpu" : "person.2.fill" }
}

enum Difficulty: String, CaseIterable, Codable, Identifiable {
    case easy, medium, hard, pro

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .easy: "tortoise.fill"
        case .medium: "figure.walk"
        case .hard: "figure.run"
        case .pro: "flame.fill"
        }
    }

    /// Tuned so Medium is a fair match for a new player; Pro is the real test.
    var aiProfile: AIProfile {
        switch self {
        case .easy: AIProfile(maxSpeed: 0.55, reactionTime: 0.42, aimError: 1.9, lookAhead: 0.0, aggression: 0.05)
        case .medium: AIProfile(maxSpeed: 0.95, reactionTime: 0.24, aimError: 1.15, lookAhead: 0.04, aggression: 0.28)
        case .hard: AIProfile(maxSpeed: 1.4, reactionTime: 0.12, aimError: 0.7, lookAhead: 0.1, aggression: 0.5)
        case .pro: AIProfile(maxSpeed: 1.95, reactionTime: 0.06, aimError: 0.35, lookAhead: 0.16, aggression: 0.78)
        }
    }
}

enum BallSpeed: String, CaseIterable, Codable, Identifiable {
    case chill, normal, turbo

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var scale: Double {
        switch self {
        case .chill: 0.8
        case .normal: 1.0
        case .turbo: 1.3
        }
    }
}

/// Everything chosen on the match setup screen.
struct MatchSetup: Codable, Equatable {
    var mode: GameMode = .classic
    var opponent: Opponent = .cpu
    var difficulty: Difficulty = .medium
    var goalsToWin: Int = 5
    var blitzMinutes: Int = 2
    var ballSpeed: BallSpeed = .normal

    static let goalOptions = [3, 5, 7, 10]
    static let minuteOptions = [1, 2, 3, 5]

    var rules: MatchRules {
        var rules = MatchRules()
        rules.ballSpeedScale = ballSpeed.scale
        switch mode {
        case .classic:
            rules.goalsToWin = goalsToWin
        case .blitz:
            rules.timeLimit = Double(blitzMinutes * 60)
        case .chaos:
            rules.goalsToWin = goalsToWin
            rules.ballCount = 3
            rules.continuousPlay = true
        case .suddenDeath:
            rules.goalsToWin = 1
            rules.speedRampPerHit = 1.06
        }
        return rules
    }

    var summary: String {
        var parts = [mode.title]
        switch mode {
        case .classic, .chaos: parts.append("First to \(goalsToWin)")
        case .blitz: parts.append("\(blitzMinutes) min")
        case .suddenDeath: parts.append("1 goal")
        }
        parts.append(opponent == .cpu ? difficulty.title + " CPU" : "2 Players")
        return parts.joined(separator: " · ")
    }
}

extension MatchSetup {
    private enum CodingKeys: String, CodingKey {
        case mode, opponent, difficulty, goalsToWin, blitzMinutes, ballSpeed
    }

    /// Tolerant decoding: a missing key or an unknown value (e.g. a mode added
    /// in a later version) falls back to the default instead of failing.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decodeIfPresent(GameMode.self, forKey: .mode) { mode = v }
        if let v = try? c.decodeIfPresent(Opponent.self, forKey: .opponent) { opponent = v }
        if let v = try? c.decodeIfPresent(Difficulty.self, forKey: .difficulty) { difficulty = v }
        if let v = try? c.decodeIfPresent(Int.self, forKey: .goalsToWin), Self.goalOptions.contains(v) { goalsToWin = v }
        if let v = try? c.decodeIfPresent(Int.self, forKey: .blitzMinutes), Self.minuteOptions.contains(v) { blitzMinutes = v }
        if let v = try? c.decodeIfPresent(BallSpeed.self, forKey: .ballSpeed) { ballSpeed = v }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mode, forKey: .mode)
        try c.encode(opponent, forKey: .opponent)
        try c.encode(difficulty, forKey: .difficulty)
        try c.encode(goalsToWin, forKey: .goalsToWin)
        try c.encode(blitzMinutes, forKey: .blitzMinutes)
        try c.encode(ballSpeed, forKey: .ballSpeed)
    }
}

enum AppAppearance: String, CaseIterable, Codable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

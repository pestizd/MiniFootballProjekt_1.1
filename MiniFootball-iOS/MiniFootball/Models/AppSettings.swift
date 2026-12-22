import SwiftUI
import Observation

/// User preferences, saved to UserDefaults as JSON whenever they change.
@MainActor
@Observable
final class AppSettings {
    private struct Stored: Codable {
        var setup = MatchSetup()
        var homeTeam = TeamStyle.defaultHome
        var awayTeam = TeamStyle.defaultAway
        var theme = PitchTheme.stadium
        var ballStyle = BallStyle.classic
        var soundOn = true
        var hapticsOn = true
        var trailsOn = true
        var centreLineFouls = true
        var goalCamping = true
        var appearance = AppAppearance.dark
        var hasSeenOnboarding = false

        init() {}

        /// Every field is optional on disk, so adding or removing a setting in
        /// a later version keeps the rest of the user's preferences.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let v = try? c.decodeIfPresent(MatchSetup.self, forKey: .setup) { setup = v }
            if let v = try? c.decodeIfPresent(TeamStyle.self, forKey: .homeTeam) { homeTeam = v }
            if let v = try? c.decodeIfPresent(TeamStyle.self, forKey: .awayTeam) { awayTeam = v }
            if let v = try? c.decodeIfPresent(PitchTheme.self, forKey: .theme) { theme = v }
            if let v = try? c.decodeIfPresent(BallStyle.self, forKey: .ballStyle) { ballStyle = v }
            if let v = try? c.decodeIfPresent(Bool.self, forKey: .soundOn) { soundOn = v }
            if let v = try? c.decodeIfPresent(Bool.self, forKey: .hapticsOn) { hapticsOn = v }
            if let v = try? c.decodeIfPresent(Bool.self, forKey: .trailsOn) { trailsOn = v }
            if let v = try? c.decodeIfPresent(Bool.self, forKey: .centreLineFouls) { centreLineFouls = v }
            if let v = try? c.decodeIfPresent(Bool.self, forKey: .goalCamping) { goalCamping = v }
            if let v = try? c.decodeIfPresent(AppAppearance.self, forKey: .appearance) { appearance = v }
            if let v = try? c.decodeIfPresent(Bool.self, forKey: .hasSeenOnboarding) { hasSeenOnboarding = v }
        }
    }

    private static let key = "minifootball.settings.v1"
    @ObservationIgnored private var isLoading = false

    var setup = MatchSetup() { didSet { save() } }
    var homeTeam = TeamStyle.defaultHome { didSet { save() } }
    var awayTeam = TeamStyle.defaultAway { didSet { save() } }
    var theme = PitchTheme.stadium { didSet { save() } }
    var ballStyle = BallStyle.classic { didSet { save() } }
    var soundOn = true { didSet { save() } }
    var hapticsOn = true { didSet { save() } }
    var trailsOn = true { didSet { save() } }
    /// Two players on one phone: a finger that stays in the other half is whistled (`CentreLineFouls`).
    var centreLineFouls = true { didSet { save() } }
    /// Every match: a player who stays in their own penalty area too long shrinks (`GoalCamping`).
    var goalCamping = true { didSet { save() } }
    var appearance = AppAppearance.dark { didSet { save() } }
    var hasSeenOnboarding = false { didSet { save() } }

    /// Graphics tier. Device-local on purpose: it is NOT part of `Stored`, so it never roams through iCloud
    /// and `apply(_:)` / `save()` never touch it.
    var graphics: GraphicsQuality = GraphicsQuality.loadStored() {
        didSet {
            guard oldValue != graphics else { return }
            UserDefaults.standard.set(graphics.rawValue, forKey: GraphicsQuality.storageKey)
            Graphics.chosen = graphics
        }
    }

    init() {
        load()
        CloudSync.shared.observe(Self.key) { [weak self] data in self?.apply(data) }
    }

    /// Name shown for the top side: the CPU or the second player's team.
    var awayDisplayName: String {
        setup.opponent == .cpu ? "CPU · \(awayTeam.name)" : awayTeam.name
    }

    private func load() {
        guard let data = CloudSync.shared.load(Self.key) else { return }
        apply(data)
    }

    /// Applies saved settings (from this device or from iCloud) without re-saving them.
    private func apply(_ data: Data) {
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        isLoading = true
        setup = stored.setup
        homeTeam = stored.homeTeam.withValidName(fallback: TeamStyle.defaultHome.name)
        awayTeam = stored.awayTeam.withValidName(fallback: TeamStyle.defaultAway.name)
        theme = stored.theme
        ballStyle = stored.ballStyle
        soundOn = stored.soundOn
        hapticsOn = stored.hapticsOn
        trailsOn = stored.trailsOn
        centreLineFouls = stored.centreLineFouls
        goalCamping = stored.goalCamping
        appearance = stored.appearance
        hasSeenOnboarding = stored.hasSeenOnboarding
        isLoading = false
    }

    private func save() {
        guard !isLoading else { return }
        var stored = Stored()
        stored.setup = setup
        stored.homeTeam = homeTeam
        stored.awayTeam = awayTeam
        stored.theme = theme
        stored.ballStyle = ballStyle
        stored.soundOn = soundOn
        stored.hapticsOn = hapticsOn
        stored.trailsOn = trailsOn
        stored.centreLineFouls = centreLineFouls
        stored.goalCamping = goalCamping
        stored.appearance = appearance
        stored.hasSeenOnboarding = hasSeenOnboarding
        if let data = try? JSONEncoder().encode(stored) {
            CloudSync.shared.save(data, key: Self.key)
        }
    }

    /// Swaps any Premium-only pick for its free equivalent (when Premium ends).
    func enforceFree() {
        if !theme.isFree { theme = .stadium }
        if !ballStyle.isFree { ballStyle = .classic }
        if !homeTeam.isFree { homeTeam = homeTeam.asFree(fallback: TeamStyle.freePresets[0]) }
        if !awayTeam.isFree { awayTeam = awayTeam.asFree(fallback: TeamStyle.freePresets[1]) }
    }

    func resetCustomization() {
        homeTeam = .defaultHome
        awayTeam = .defaultAway
        theme = .stadium
        ballStyle = .classic
    }
}

/// Career stats for matches against the CPU plus local match totals.
@MainActor
@Observable
final class StatsStore {
    struct Record: Codable, Equatable {
        var wins = 0
        var losses = 0
        var played: Int { wins + losses }
        var winRate: Double { played == 0 ? 0 : Double(wins) / Double(played) }
    }

    private struct Stored: Codable {
        var byMode: [String: Record] = [:]
        var byDifficulty: [String: Record] = [:]
        var goalsFor = 0
        var goalsAgainst = 0
        var currentStreak = 0
        var bestStreak = 0
        var localMatches = 0
        var biggestWinMargin = 0

        init() {}

        /// Tolerant decoding: new counters added later default to zero
        /// instead of wiping the player's career record.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            byMode = (try? c.decodeIfPresent([String: Record].self, forKey: .byMode)) ?? [:]
            byDifficulty = (try? c.decodeIfPresent([String: Record].self, forKey: .byDifficulty)) ?? [:]
            goalsFor = (try? c.decodeIfPresent(Int.self, forKey: .goalsFor)) ?? 0
            goalsAgainst = (try? c.decodeIfPresent(Int.self, forKey: .goalsAgainst)) ?? 0
            currentStreak = (try? c.decodeIfPresent(Int.self, forKey: .currentStreak)) ?? 0
            bestStreak = (try? c.decodeIfPresent(Int.self, forKey: .bestStreak)) ?? 0
            localMatches = (try? c.decodeIfPresent(Int.self, forKey: .localMatches)) ?? 0
            biggestWinMargin = (try? c.decodeIfPresent(Int.self, forKey: .biggestWinMargin)) ?? 0
        }
    }

    private static let key = "minifootball.stats.v1"
    private var stored = Stored() { didSet { save() } }

    @ObservationIgnored private var isApplyingRemote = false

    init() {
        if let data = CloudSync.shared.load(Self.key),
           let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            isApplyingRemote = true
            stored = decoded
            isApplyingRemote = false
        }
        CloudSync.shared.observe(Self.key) { [weak self] data in
            guard let self, let decoded = try? JSONDecoder().decode(Stored.self, from: data) else { return }
            self.isApplyingRemote = true
            self.stored = decoded
            self.isApplyingRemote = false
        }
    }

    var total: Record {
        stored.byMode.values.reduce(into: Record()) { $0.wins += $1.wins; $0.losses += $1.losses }
    }
    var goalsFor: Int { stored.goalsFor }
    var goalsAgainst: Int { stored.goalsAgainst }
    var currentStreak: Int { stored.currentStreak }
    var bestStreak: Int { stored.bestStreak }
    var localMatches: Int { stored.localMatches }
    var biggestWinMargin: Int { stored.biggestWinMargin }

    func record(for mode: GameMode) -> Record { stored.byMode[mode.rawValue] ?? Record() }
    func record(for difficulty: Difficulty) -> Record { stored.byDifficulty[difficulty.rawValue] ?? Record() }

    func log(setup: MatchSetup, homeScore: Int, awayScore: Int, homeWon: Bool) {
        guard setup.opponent == .cpu else {
            stored.localMatches += 1
            return
        }
        var s = stored
        var m = s.byMode[setup.mode.rawValue] ?? Record()
        var d = s.byDifficulty[setup.difficulty.rawValue] ?? Record()
        if homeWon {
            m.wins += 1; d.wins += 1
            s.currentStreak += 1
            s.bestStreak = max(s.bestStreak, s.currentStreak)
            s.biggestWinMargin = max(s.biggestWinMargin, homeScore - awayScore)
        } else {
            m.losses += 1; d.losses += 1
            s.currentStreak = 0
        }
        s.byMode[setup.mode.rawValue] = m
        s.byDifficulty[setup.difficulty.rawValue] = d
        s.goalsFor += homeScore
        s.goalsAgainst += awayScore
        stored = s
    }

    func reset() { stored = Stored() }

    private func save() {
        guard !isApplyingRemote else { return }
        if let data = try? JSONEncoder().encode(stored) {
            CloudSync.shared.save(data, key: Self.key)
        }
    }
}

extension StatsStore.Record {
    private enum CodingKeys: String, CodingKey { case wins, losses }

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wins = (try? c.decodeIfPresent(Int.self, forKey: .wins)) ?? 0
        losses = (try? c.decodeIfPresent(Int.self, forKey: .losses)) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(wins, forKey: .wins)
        try c.encode(losses, forKey: .losses)
    }
}

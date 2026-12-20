import Foundation
import Observation

/// Owns a running match: the engine, the AI and the state the SwiftUI HUD shows.
/// The SpriteKit scene drives it by calling `tick(_:)` every frame.
@MainActor
@Observable
final class MatchController: Identifiable {
    enum Banner: Equatable {
        case none
        case goal(Side)
        case goldenGoal
    }

    let setup: MatchSetup
    let home: TeamStyle
    let away: TeamStyle
    let theme: PitchTheme
    let ballStyle: BallStyle
    let trailsOn: Bool

    private(set) var homeScore = 0
    private(set) var awayScore = 0
    /// 3, 2, 1 during the countdown, 0 for "GO!", nil otherwise.
    private(set) var countdown: Int?
    private(set) var clockSeconds: Int?
    private(set) var isGoldenGoal = false
    private(set) var banner: Banner = .none
    private(set) var winner: Side?
    private(set) var seriesHome = 0
    private(set) var seriesAway = 0
    /// Changes whenever a new match starts, so the scene can reset its visuals.
    private(set) var matchNumber = 0
    var isPaused = false

    @ObservationIgnored private(set) var engine: MatchEngine?
    @ObservationIgnored private var ai: AIController?
    @ObservationIgnored private var bannerToken = 0
    @ObservationIgnored var onFinished: ((_ homeScore: Int, _ awayScore: Int, _ homeWon: Bool) -> Void)?

    var isVersusCPU: Bool { setup.opponent == .cpu }
    var isFinished: Bool { winner != nil }

    init(setup: MatchSetup, home: TeamStyle, away: TeamStyle, theme: PitchTheme, ballStyle: BallStyle, trailsOn: Bool) {
        self.setup = setup
        self.home = home
        self.away = away
        self.theme = theme
        self.ballStyle = ballStyle
        self.trailsOn = trailsOn
    }

    func team(_ side: Side) -> TeamStyle { side == .bottom ? home : away }

    func displayName(_ side: Side) -> String {
        if side == .top && isVersusCPU { return "CPU" }
        return team(side).name
    }

    /// Creates the engine for the given pitch size (called by the scene once it knows its size).
    ///
    /// If the pitch size changes once the ball is in play (e.g. the safe area
    /// changes mid-match) the running engine is kept so the match is not reset;
    /// the scene then scales the engine's coordinates to the new pitch.
    func prepare(fieldSize: Vec2) {
        if let engine {
            if engine.fieldSize == fieldSize { return }
            if engine.elapsed > 0 || isFinished { return }
        }
        engine = MatchEngine(fieldSize: fieldSize, rules: setup.rules)
        makeAI()
        resetPublishedState()
    }

    func rematch() {
        engine?.restart()
        makeAI()
        resetPublishedState()
        isPaused = false
    }

    private func makeAI() {
        ai = isVersusCPU ? AIController(side: .top, profile: setup.difficulty.aiProfile) : nil
    }

    private func resetPublishedState() {
        homeScore = 0
        awayScore = 0
        winner = nil
        banner = .none
        isGoldenGoal = false
        countdown = 3
        clockSeconds = setup.rules.timeLimit.map { Int($0) }
        matchNumber += 1
    }

    /// Advances the match. Returns the engine's events so the scene can play effects.
    func tick(_ dt: Double) -> [MatchEvent] {
        guard let engine, !isPaused, dt > 0 else { return [] }
        ai?.update(engine: engine, dt: dt)
        let events = engine.step(dt)

        for event in events { handle(event) }

        // Only write observed properties when they change, so SwiftUI is not
        // invalidated every frame.
        if let t = engine.timeRemaining {
            let secs = Int(t.rounded(.up))
            if secs != clockSeconds {
                clockSeconds = secs
                if secs <= 10 && secs > 0 && engine.phase == .playing && !engine.isGoldenGoal {
                    SoundManager.shared.play(.tap, volume: 0.5)
                }
            }
        }
        return events
    }

    private func handle(_ event: MatchEvent) {
        let sound = SoundManager.shared
        let haptics = Haptics.shared
        switch event {
        case .countdownTick(let n):
            countdown = n
            sound.play(.countdown, volume: 0.6)
            haptics.tick()
        case .kickoff:
            if countdown != nil {
                countdown = 0
                sound.play(.tap)
                let token = matchNumber
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(700))
                    guard let self, self.matchNumber == token else { return }
                    self.countdown = nil
                }
            }
            if case .goal = banner { banner = .none }
        case .paddleHit(_, let strength):
            sound.play(.kick, volume: Float(0.35 + strength * 0.65))
            haptics.hit(strength: strength)
        case .wallHit(let strength):
            if strength > 0.12 { sound.play(.wall, volume: Float(min(1, strength * 1.2))) }
        case .postHit:
            sound.play(.wall)
            haptics.hit(strength: 0.8)
        case .goal(let scorer):
            homeScore = engine?.score(for: .bottom) ?? homeScore
            awayScore = engine?.score(for: .top) ?? awayScore
            sound.play(.goal)
            haptics.goal()
            showBanner(.goal(scorer), duration: setup.rules.continuousPlay ? 1.0 : 1.4)
        case .goldenGoal:
            isGoldenGoal = true
            showBanner(.goldenGoal, duration: 1.8)
            haptics.goal()
        case .finished(let side):
            guard winner == nil else { return }
            winner = side
            banner = .none
            if side == .bottom { seriesHome += 1 } else { seriesAway += 1 }
            let homeWon = side == .bottom
            if isVersusCPU {
                sound.play(homeWon ? .win : .lose)
                if homeWon { haptics.win() } else { haptics.lose() }
            } else {
                sound.play(.win)
                haptics.win()
            }
            onFinished?(homeScore, awayScore, homeWon)
        }
    }

    private func showBanner(_ banner: Banner, duration: Double) {
        self.banner = banner
        bannerToken += 1
        let token = bannerToken
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, self.bannerToken == token, self.banner == banner else { return }
            self.banner = .none
        }
    }

    // MARK: - Input

    func setTarget(_ point: Vec2, for side: Side) {
        guard let engine else { return }
        if side == .top && isVersusCPU { return }
        engine.setTarget(point, for: side)
    }
}

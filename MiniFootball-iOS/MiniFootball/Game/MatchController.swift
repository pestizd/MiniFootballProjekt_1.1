import Foundation
import Observation
import QuartzCore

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

    /// The whistle for a centre-line foul, as the HUD shows it. It has its own slot, apart from
    /// `banner`: a foul is called while the ball is live, and it must neither wipe a goal or
    /// Golden Goal announcement nor be wiped by one.
    struct FoulNotice: Equatable {
        let side: Side
        /// How long the side's player is frozen.
        let seconds: Int
        /// Tells two fouls of the same side and length apart.
        let serial: Int
    }

    /// A player shrunk by the goal-area rule, as the HUD shows it (its own slot, like `FoulNotice`).
    struct CampNotice: Equatable {
        let side: Side
        /// Tells two shrinks of the same side apart.
        let serial: Int
    }

    let setup: MatchSetup
    let home: TeamStyle
    let away: TeamStyle
    let theme: PitchTheme
    let ballStyle: BallStyle
    let trailsOn: Bool
    /// The "Centre line fouls" setting, as it was when the match was made.
    let centreLineFouls: Bool
    /// The "Goal camping" setting, as it was when the match was made. In a Nearby match the host's counts.
    let goalCamping: Bool

    private(set) var homeScore = 0
    private(set) var awayScore = 0
    /// 3, 2, 1 during the countdown, 0 for "GO!", nil otherwise.
    private(set) var countdown: Int?
    /// While the opening coin toss plays: the side that won it.
    private(set) var coinToss: Side?
    private(set) var clockSeconds: Int?
    private(set) var isGoldenGoal = false
    private(set) var banner: Banner = .none
    /// Two players on one phone: the foul that was just whistled (nil most of the time).
    private(set) var foulNotice: FoulNotice?
    /// The player the goal-area rule just shrank (nil most of the time).
    private(set) var campNotice: CampNotice?
    private(set) var winner: Side?
    private(set) var seriesHome = 0
    private(set) var seriesAway = 0
    /// Changes whenever a new match starts, so the scene can reset its visuals.
    private(set) var matchNumber = 0
    var isPaused = false {
        didSet {
            isPausedNow = isPaused
            guard oldValue != isPaused else { return }
            // Start from a clean beat after a pause, so the first frame does not catch up.
            if !isPaused { resetClock() }
            // Play stops: time counted over the centre line starts again (a running freeze just waits).
            if isPaused, foulsActive {
                _ = fouls.step(dt: 0, bottomReach: bottomReach, topReach: topReach, live: false)
            }
            guard nearbyRole != nil else { return }
            // A paused phone stops sending match packets (heartbeats only): be patient with the link.
            link?.realtime.stallTimeout = isPaused ? NetTuning.stallWhilePaused : NetTuning.stallWhilePlaying
            if !applyingRemote, connectionLost == nil {
                link?.send(.pause(isPaused), reliable: true)
            }
        }
    }

    // MARK: Contract (DESIGN.md 2.7): simulation clock and render helpers
    /// Fixed simulation step, every mode.
    nonisolated static let tickDt: Double = 1.0 / 120.0
    /// Seconds between the newest simulation tick and the instant being drawn (about -tickDt/2 ... +tickDt/2).
    @ObservationIgnored private(set) var renderLead: Double = 0
    /// Same values as `isPaused` / `matchNumber`, but not observed: for the frame loop.
    @ObservationIgnored private(set) var isPausedNow = false
    @ObservationIgnored private(set) var matchSerial = 0
    /// Nearby only: pitch height / width that both phones lay out. nil = fill the native pitch.
    @ObservationIgnored private(set) var fieldAspect: Double?
    /// Nearby only. Observed; written at most twice a second and only when it changes.
    private(set) var linkQuality: LinkQuality?

    // MARK: Nearby play
    enum NearbyRole { case host, guest }
    private(set) var nearbyRole: NearbyRole?
    /// Set when the other phone leaves or the connection drops.
    private(set) var connectionLost: String?
    /// The joining phone asked for a rematch and is waiting for the host.
    private(set) var rematchRequested = false
    // The algorithms that use these live in MatchController+Nearby.swift.
    @ObservationIgnored private(set) var link: NearbyService?
    @ObservationIgnored var remoteReady = false
    @ObservationIgnored private var applyingRemote = false
    /// Everything the Nearby match loop keeps between frames.
    @ObservationIgnored var net = NearbyLoopState()

    // MARK: Simulation clock
    /// Frame time not yet turned into simulation ticks (-tickDt/2 ... +tickDt/2).
    @ObservationIgnored private var accumulator: Double = 0
    /// Ticks of the last frame that had any (for the paddle velocity window).
    @ObservationIgnored private var previousTicks = 1
    /// The events of the current frame (reused every frame).
    @ObservationIgnored var frameEvents: [MatchEvent] = []
    #if DEBUG
    @ObservationIgnored private let reportTickRate = QA.flag("-qaTickRate")
    @ObservationIgnored private var tickRateCount = 0
    @ObservationIgnored private var tickRateSince: Double = 0
    #endif

    // MARK: Centre-line fouls (two players on one phone)
    /// The rule applies to this match. Not observed: for the frame loop and the touch handlers.
    @ObservationIgnored private(set) var foulsActive = false
    /// Warnings, freezes and foul counts. Not observed: the scene reads it every frame, and the HUD
    /// only shows `foulNotice`.
    @ObservationIgnored private(set) var fouls = CentreLineFouls()
    /// How far each side's steering finger is past the centre line (points), as the scene last reported it.
    @ObservationIgnored private var bottomReach = CentreLineFouls.noFinger
    @ObservationIgnored private var topReach = CentreLineFouls.noFinger
    /// Ticks of the rule in this match: the clock of the warning haptic's rate limit.
    @ObservationIgnored private var foulTicks = 0
    /// `foulTicks` at each side's last warning haptic (index = `Side.rawValue`).
    @ObservationIgnored private var lastWarningHaptic = [Int.min / 2, Int.min / 2]
    /// The least time between two warning haptics for the same side, in ticks (0.5 s).
    private static let warningHapticGap = 60
    @ObservationIgnored private var foulNoticeSerial = 0
    #if DEBUG
    /// `-qaFoulDemo [top]`: the side whose finger "crosses the line and stays there" by itself.
    @ObservationIgnored private let foulDemoSide: Side? = QA.foulDemoSide
    /// Seconds of live play the demo has seen.
    @ObservationIgnored private var foulDemoClock: Double = 0
    #endif

    // MARK: Goal-area rule (every kind of match)
    /// The rule shows in this match. Not observed: for the frame loop. On the joining phone of a
    /// Nearby match it is always on: that phone only shows what the host's rule decides.
    @ObservationIgnored private(set) var campingActive = false
    /// Counts, warnings and sizes. Not observed: the scene reads it every frame.
    @ObservationIgnored private(set) var camping = GoalCamping()
    /// Ticks of the rule in this match: the clock of the warning haptic's rate limit.
    @ObservationIgnored private var campTicks = 0
    /// `campTicks` at each side's last warning haptic (index = `Side.rawValue`).
    @ObservationIgnored private var lastCampHaptic = [Int.min / 2, Int.min / 2]
    /// The least time between two goal-area warning haptics for the same side, in ticks (0.75 s).
    private static let campHapticGap = 90
    @ObservationIgnored private var campNoticeSerial = 0

    @ObservationIgnored private(set) var engine: MatchEngine?
    @ObservationIgnored private(set) var ai: AIController?
    #if DEBUG
    /// `-qaBots` in a CPU match: a second bot plays the player's paddle, so test runs show live play.
    @ObservationIgnored private var qaBot: AIController?
    #endif
    @ObservationIgnored private var bannerToken = 0
    @ObservationIgnored var onFinished: ((_ homeScore: Int, _ awayScore: Int, _ homeWon: Bool) -> Void)?

    var isVersusCPU: Bool { setup.opponent == .cpu }
    var isNearby: Bool { nearbyRole != nil }
    /// Two players on one phone (the top player reads things upside down).
    var isSharedScreen: Bool { !isVersusCPU && !isNearby }
    var isFinished: Bool { winner != nil }

    init(setup: MatchSetup, home: TeamStyle, away: TeamStyle, theme: PitchTheme, ballStyle: BallStyle, trailsOn: Bool,
         centreLineFouls: Bool = true, goalCamping: Bool = true) {
        self.setup = setup
        self.home = home
        self.away = away
        self.theme = theme
        self.ballStyle = ballStyle
        self.trailsOn = trailsOn
        self.centreLineFouls = centreLineFouls
        self.goalCamping = goalCamping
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
    ///
    /// A Nearby match ignores the argument: both phones simulate the same canonical pitch.
    func prepare(fieldSize: Vec2) {
        var size = fieldSize
        if nearbyRole != nil, let aspect = fieldAspect {
            size = Vec2(NetTuning.canonicalPitchWidth, NetTuning.canonicalPitchWidth * aspect)
        }
        if let engine {
            if engine.fieldSize == size { return }
            if engine.elapsed > 0 || isFinished { return }
        }
        let engine = MatchEngine(fieldSize: size, rules: setup.rules)
        // The joining phone predicts; the host decides goals, clock and phases.
        engine.predictOnly = nearbyRole == .guest
        // Its ball comes with the host's first update.
        if nearbyRole == .guest { engine.clearBalls() }
        self.engine = engine
        makeAI()
        resetPublishedState()
        resetClock()
        if nearbyRole != nil { link?.send(.ready, reliable: true) }
        #if DEBUG
        if nearbyRole == nil { NearbyLoopbackTest.runIfAsked(like: self) }
        #endif
    }

    func rematch() {
        // A lost Nearby match is over for good: only "Back to Menu" is left.
        if nearbyRole != nil, connectionLost != nil { return }
        if nearbyRole == .guest {
            // The host restarts the match for both phones.
            rematchRequested = true
            link?.send(.rematchRequest, reliable: true)
            return
        }
        engine?.restart()
        makeAI()
        resetPublishedState()
        resetClock()
        isPaused = false
        if nearbyRole == .host { hostDidRestart() }
    }

    func makeAI() {
        ai = isVersusCPU ? AIController(side: .top, profile: setup.difficulty.aiProfile) : nil
        #if DEBUG
        if nearbyRole != nil && QA.bots {
            // The loopback self-check wants goals: a weak bot plays the host there.
            let weak = nearbyRole == .host && QA.flag("-qaNearbyLoopback")
            ai = AIController(side: .bottom, profile: (weak ? Difficulty.easy : Difficulty.hard).aiProfile)
        }
        qaBot = nearbyRole == nil && isVersusCPU && QA.bots
            ? AIController(side: .bottom, profile: Difficulty.medium.aiProfile) : nil
        #endif
    }

    func resetPublishedState() {
        homeScore = 0
        awayScore = 0
        winner = nil
        banner = .none
        isGoldenGoal = false
        countdown = nil
        // The guest learns the toss from the host's first update.
        coinToss = nearbyRole == .guest ? nil : engine?.kickoffSide
        clockSeconds = setup.rules.timeLimit.map { Int($0) }
        // Never against the computer and never in a Nearby match: there is only one player per phone.
        foulsActive = centreLineFouls && isSharedScreen
        fouls.reset()
        foulNotice = nil
        foulTicks = 0
        lastWarningHaptic = [Int.min / 2, Int.min / 2]
        #if DEBUG
        foulDemoClock = 0
        #endif
        campingActive = goalCamping || nearbyRole == .guest
        camping.reset()
        campNotice = nil
        campTicks = 0
        lastCampHaptic = [Int.min / 2, Int.min / 2]
        engine?.setPaddleScale(1, for: .bottom)
        engine?.setPaddleScale(1, for: .top)
        matchNumber += 1
        matchSerial = matchNumber
    }

    func resetClock() {
        accumulator = 0
        renderLead = 0
        previousTicks = 1
    }

    /// Advances the match by one rendered frame and returns what happened, so the scene can play effects.
    ///
    /// `frameDt` is the real frame time. The simulation always runs in fixed `tickDt` steps: the
    /// nearest whole number of ticks per frame (exactly 1 at 120 Hz and 2 at 60 Hz, never a 0 / 2 beat);
    /// the remainder is kept and drawn as `renderLead`.
    func tick(_ frameDt: Double) -> [MatchEvent] {
        guard let engine, !isPaused, frameDt > 0 else { return [] }
        accumulator += min(frameDt, 4 * Self.tickDt)
        var ticks = Int((accumulator / Self.tickDt).rounded())
        ticks = min(max(ticks, 0), 4)
        accumulator -= Double(ticks) * Self.tickDt
        accumulator = accumulator.clamped(-0.5 * Self.tickDt, 0.5 * Self.tickDt)
        // Let the remainder drift back to zero. One odd frame (say 12.5 ms) would otherwise leave it
        // on the rounding boundary for good, and every frame after it would toss a coin between 0, 1
        // and 2 ticks.
        accumulator *= 0.9
        renderLead = accumulator
        frameEvents.removeAll(keepingCapacity: true)
        // Hit power is the paddle's speed over two rendered frames: the ticks of this frame and of
        // the one before, which need not be the same number (a dropped frame, 80 Hz).
        if ticks > 0 {
            engine.velocityWindowTicks = ticks + previousTicks
            engine.frameTicks = ticks
            previousTicks = ticks
        }
        switch nearbyRole {
        case nil:
            for _ in 0..<ticks {
                ai?.update(engine: engine, dt: Self.tickDt)
                #if DEBUG
                qaBot?.update(engine: engine, dt: Self.tickDt)
                #endif
                frameEvents.append(contentsOf: engine.step(Self.tickDt))
                if foulsActive { stepFouls(engine) }
                if campingActive { stepCamping(engine) }
            }
            for event in frameEvents { handle(event) }
        case .host:
            hostTicks(engine, ticks, frameDt: frameDt)
        case .guest:
            guestTicks(engine, ticks, frameDt: frameDt)
        }
        updateClock(engine)
        #if DEBUG
        if reportTickRate { countTicks(ticks) }
        #endif
        return frameEvents
    }

    #if DEBUG
    private func countTicks(_ ticks: Int) {
        let now = CACurrentMediaTime()
        if tickRateSince == 0 { tickRateSince = now }
        tickRateCount += ticks
        if now - tickRateSince >= 1 {
            print("TICKRATE \(Int((Double(tickRateCount) / (now - tickRateSince)).rounded()))")
            tickRateCount = 0
            tickRateSince = now
        }
    }
    #endif

    private func updateClock(_ engine: MatchEngine) {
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
    }

    func handle(_ event: MatchEvent) {
        let sound = SoundManager.shared
        let haptics = Haptics.shared
        switch event {
        case .countdownTick(let n):
            countdown = n
            coinToss = nil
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
            foulNotice = nil
            campNotice = nil
            if side == .bottom { seriesHome += 1 } else { seriesAway += 1 }
            let homeWon = side == .bottom
            if !isSharedScreen {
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

    // MARK: - Centre-line fouls

    /// The scene reports, whenever a finger moves, how far each side's steering finger is past the
    /// centre line into the other half, in points (`CentreLineFouls.noFinger` without a finger).
    func setFingerReach(bottom: Double, top: Double) {
        bottomReach = bottom
        topReach = top
    }

    /// One simulation tick of the centre-line rule (two players on one phone only).
    private func stepFouls(_ engine: MatchEngine) {
        let live = engine.phase == .playing
        var bottom = bottomReach, top = topReach
        #if DEBUG
        if let side = foulDemoSide { runFoulDemo(side, engine, live: live, bottom: &bottom, top: &top) }
        #endif
        foulTicks += 1
        let changes = fouls.step(dt: Self.tickDt, bottomReach: bottom, topReach: top, live: live)
        if !changes.isEmpty { apply(changes, engine) }
    }

    /// Shows the foul in the HUD for a moment. Short: the ball is live. The frozen player's dimming,
    /// its countdown ring and the strip on the centre line carry the state after that.
    private func showFoulNotice(_ side: Side, seconds: Int) {
        foulNoticeSerial += 1
        let notice = FoulNotice(side: side, seconds: seconds, serial: foulNoticeSerial)
        foulNotice = notice
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard let self, self.foulNotice == notice else { return }
            self.foulNotice = nil
        }
    }

    private func apply(_ changes: CentreLineFouls.Changes, _ engine: MatchEngine) {
        for side in Side.allCases {
            if changes.contains(.foul(side)) {
                // Frozen: the player stays where it is and stops following the finger (see `setTarget`).
                engine.setTarget(engine.paddle(side).position, for: side)
                SoundManager.shared.play(.foul, volume: 0.7)
                Haptics.shared.foul()
                showFoulNotice(side, seconds: Int(fouls.freezeDuration(side).rounded()))
            } else if changes.contains(.warning(side)), fouls.isWarning(side),
                      foulTicks - lastWarningHaptic[side.rawValue] >= Self.warningHapticGap {
                // Counted in ticks, not wall time: a warning that goes out and comes straight back
                // does not rattle the phone.
                lastWarningHaptic[side.rawValue] = foulTicks
                Haptics.shared.lineWarning()
            }
            if changes.contains(.freezeEnded(side)) {
                Haptics.shared.tick()
            }
            #if DEBUG
            if foulDemoSide != nil {
                if changes.contains(.warning(side)) { print("FOULDEMO warning \(side) \(fouls.isWarning(side) ? "on" : "off")") }
                if changes.contains(.foul(side)) { print("FOULDEMO foul \(side) #\(fouls.foulCount(side)) freeze \(fouls.freezeDuration(side))") }
                if changes.contains(.freezeEnded(side)) { print("FOULDEMO freeze ended \(side)") }
            }
            #endif
        }
    }

    // MARK: - Goal-area rule

    /// The side's player is steered from this phone: by a finger here, not by the computer or the
    /// other phone. Only those players get the rule's haptics.
    private func isPlayedHere(_ side: Side) -> Bool {
        side == .bottom || isSharedScreen
    }

    /// One simulation tick of the goal-area rule (local, CPU and the host of a Nearby match): counts,
    /// then hands the sizes to the engine and the counts to the computer players.
    func stepCamping(_ engine: MatchEngine) {
        campTicks += 1
        let changes = camping.step(dt: Self.tickDt,
                                   bottomInArea: engine.isInOwnPenaltyArea(.bottom),
                                   topInArea: engine.isInOwnPenaltyArea(.top),
                                   live: engine.phase == .playing)
        engine.setPaddleScale(camping.scale(.bottom), for: .bottom)
        engine.setPaddleScale(camping.scale(.top), for: .top)
        if let ai { ai.campPressure = camping.pressure(ai.side) }
        #if DEBUG
        if let qaBot { qaBot.campPressure = camping.pressure(qaBot.side) }
        #endif
        if !changes.isEmpty { applyCamping(changes) }
    }

    /// The joining phone of a Nearby match: the host's verdict, already in this phone's sides.
    func adoptCamping(bottom: (warning: Bool, shrunk: Bool, scale: Double),
                      top: (warning: Bool, shrunk: Bool, scale: Double), _ engine: MatchEngine) {
        campTicks += 1
        var changes = camping.adopt(.bottom, warning: bottom.warning, shrunk: bottom.shrunk, scale: bottom.scale)
        changes.formUnion(camping.adopt(.top, warning: top.warning, shrunk: top.shrunk, scale: top.scale))
        engine.setPaddleScale(camping.scale(.bottom), for: .bottom)
        engine.setPaddleScale(camping.scale(.top), for: .top)
        if !changes.isEmpty { applyCamping(changes) }
    }

    /// The whistle and the HUD notice for a shrink, a light tap for a warning (own players only).
    private func applyCamping(_ changes: GoalCamping.Changes) {
        for side in Side.allCases {
            if changes.contains(.shrunk(side)) {
                SoundManager.shared.play(.foul, volume: 0.55)
                if isPlayedHere(side) { Haptics.shared.foul() }
                showCampNotice(side)
            } else if changes.contains(.warning(side)), camping.isWarning(side), isPlayedHere(side),
                      campTicks - lastCampHaptic[side.rawValue] >= Self.campHapticGap {
                lastCampHaptic[side.rawValue] = campTicks
                Haptics.shared.lineWarning()
            }
            // Back to full size during play (not the quiet regrowth at a goal or the final whistle).
            if changes.contains(.regrown(side)), isPlayedHere(side), engine?.phase == .playing {
                Haptics.shared.tick()
            }
        }
    }

    /// Shows the shrink in the HUD for a moment. The lit penalty area and the smaller player carry
    /// the state after that.
    private func showCampNotice(_ side: Side) {
        campNoticeSerial += 1
        let notice = CampNotice(side: side, serial: campNoticeSerial)
        campNotice = notice
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, self.campNotice == notice else { return }
            self.campNotice = nil
        }
    }

    #if DEBUG
    /// `-qaFoulDemo`: one second into live play the demo side's player runs up to the centre line,
    /// then its "finger" crosses over and stays, so the warning, the whistle, the freeze and the
    /// repeat fouls can be watched (and screenshotted) without a finger on the glass.
    private func runFoulDemo(_ side: Side, _ engine: MatchEngine, live: Bool, bottom: inout Double, top: inout Double) {
        guard live else { return }
        foulDemoClock += Self.tickDt
        guard foulDemoClock >= 1 else { return }
        if !fouls.isBlocked(side), fouls.foulCount(side) == 0 {
            let bounds = engine.paddle(side).bounds
            engine.setTarget(Vec2(engine.width * 0.3, side == .bottom ? bounds.maxY : bounds.minY), for: side)
        }
        guard foulDemoClock >= 1.5 else { return }
        if side == .bottom { bottom = max(bottom, 60) } else { top = max(top, 60) }
    }
    #endif

    // MARK: - Input

    func setTarget(_ point: Vec2, for side: Side) {
        guard let engine else { return }
        if side == .top && (isVersusCPU || isNearby) { return }
        // A whistled player does not follow its finger.
        if foulsActive && fouls.isBlocked(side) { return }
        engine.setTarget(point, for: side)
        // The joining phone sends its paddle once per frame from the match loop, right after the touches.
        if nearbyRole == .guest { net.touched = true }
    }

    // MARK: - Nearby plumbing (the stored state stays in this file; see MatchController+Nearby.swift)

    func bindNearby(link: NearbyService, role: NearbyRole, fieldAspect: Double?) {
        self.link = link
        nearbyRole = role
        self.fieldAspect = fieldAspect
    }

    func unbindNearby() {
        link = nil
    }

    /// Pause state that came from the other phone (or from a lost link): not echoed back.
    func setPausedByRemote(_ paused: Bool) {
        applyingRemote = true
        isPaused = paused
        applyingRemote = false
    }

    func setConnectionLost(_ message: String) {
        connectionLost = message
    }

    func setRematchRequested(_ requested: Bool) {
        if rematchRequested != requested { rematchRequested = requested }
    }

    func setCoinToss(_ side: Side) {
        if coinToss != side { coinToss = side }
    }

    /// The host's score, when the goal event itself never arrived.
    func adoptScores(home: Int, away: Int) {
        if homeScore != home { homeScore = home }
        if awayScore != away { awayScore = away }
    }

    func setLinkQuality(_ quality: LinkQuality?) {
        if linkQuality != quality { linkQuality = quality }
    }
}


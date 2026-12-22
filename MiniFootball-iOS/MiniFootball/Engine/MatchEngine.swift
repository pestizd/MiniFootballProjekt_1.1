import Foundation

/// A ball on the pitch.
struct Ball: Identifiable, Equatable, Sendable {
    let id: Int
    var position: Vec2
    var velocity: Vec2 = .zero
    var radius: Double
    /// Accumulated rolling angle in radians, for rendering.
    var rotation: Double = 0
    /// Current speed cap. Grows in modes with a speed ramp.
    var speedCap: Double
    var isActive: Bool = true
    /// Seconds left before an inactive ball comes back (continuous play only).
    var respawnTimer: Double = 0
}

/// A player's disc ("the player" in the old Unity project).
struct Paddle: Equatable, Sendable {
    let side: Side
    var position: Vec2
    var target: Vec2
    /// Smoothed velocity (points per second) used for hit impulses.
    var velocity: Vec2 = .zero
    var radius: Double
    var bounds: Bounds
    /// Max movement speed in points per second.
    var maxSpeed: Double
    let home: Vec2
}

enum MatchPhase: Equatable, Sendable {
    case countdown(remaining: Double)
    case playing
    case goalPause(remaining: Double, scorer: Side)
    case finished(winner: Side)
}

enum MatchEvent: Equatable, Sendable {
    case countdownTick(Int)
    case kickoff
    case paddleHit(Side, strength: Double)
    case wallHit(strength: Double)
    case postHit
    case goal(scorer: Side)
    case goldenGoal
    case finished(winner: Side)
}

/// Platform-independent air-hockey style football simulation.
///
/// Coordinates: origin bottom-left, y grows upwards. The bottom goal belongs to
/// `Side.bottom`, the top goal to `Side.top`. A goal is scored when a ball's
/// centre crosses a goal line between the posts.
final class MatchEngine {
    let fieldSize: Vec2
    let rules: MatchRules
    let config: PhysicsConfig

    private(set) var balls: [Ball] = []
    private(set) var paddles: [Paddle] = []
    private(set) var scores: [Int] = [0, 0]
    private(set) var phase: MatchPhase = .countdown(remaining: 3)
    private(set) var timeRemaining: Double?
    private(set) var isGoldenGoal = false
    private(set) var elapsed: Double = 0

    let goalWidth: Double
    let paddleRadius: Double
    let ballRadius: Double

    private var nextBallID = 0
    private var lastCountdownTick = 4
    private var rng = SystemRandomNumberGenerator()

    // Per-paddle frame state (index = Side.rawValue). Fixed-size, reused every frame.
    private var frameStart: [Vec2] = [.zero, .zero]
    private var frameEnd: [Vec2] = [.zero, .zero]
    /// The last ticks of each paddle's movement: the hit velocity is averaged over them.
    private var motion: [PaddleMotion] = [PaddleMotion(), PaddleMotion()]
    /// How many ticks the paddle velocity is averaged over: two rendered frames. The match loop sets
    /// it to the ticks of this frame plus those of the frame before, so 60 Hz (two ticks a frame)
    /// feels like 120 Hz (one), also when a frame was dropped in between.
    var velocityWindowTicks = 2
    /// The ticks of the current rendered frame (set by the match loop together with the window).
    var frameTicks = 1
    /// Strongest hit this frame per paddle (-1 = none), and per-paddle event cooldown.
    private var pendingHit: [Double] = [-1, -1]
    private var hitCooldown: [Double] = [0, 0]
    private var pendingWall: Double = -1
    private var pendingPost = false
    private var postCooldown: Double = 0

    // Nearby play. Local and CPU matches never set these, so their path through `step` is unchanged.
    /// The joining phone's engine: no goals, no clock, no phase changes, no respawns, no kick-off placement.
    var predictOnly = false
    /// Paddles that follow reported samples instead of gliding to a target (index = Side.rawValue).
    private var driven: [Bool] = [false, false]
    private var drivenPosition: [Vec2] = [.zero, .zero]
    private var drivenVelocity: [Vec2] = [.zero, .zero]

    static let countdownDuration: Double = 3.0
    /// The coin toss plays before the 3-2-1 countdown.
    static let coinTossDuration: Double = 1.9
    /// Who won the opening coin toss: the ball starts on their side.
    private(set) var kickoffSide: Side = .bottom
    static let goalPauseDuration: Double = 1.4
    static let respawnDelay: Double = 0.9
    /// Minimum time between two `paddleHit` events of the same paddle, so a ball
    /// that is dribbled or pinned doesn't spam sounds and haptics.
    private static let hitEventCooldown: Double = 0.09
    private static let maxSubsteps = 48

    /// A phone's pitch is about twice as tall as it is wide, and goals, players and ball are sized from
    /// its width. A tablet's pitch fills its squarer screen, so there the sizes come from the height
    /// instead (as if the pitch had this height / width shape): everything keeps the proportions it has
    /// on a phone rather than growing with the extra width. Phones are above the limit and unchanged.
    static let sizingAspect: Double = 1.85
    static func sizingWidth(fieldWidth: Double, fieldHeight: Double) -> Double {
        min(fieldWidth, fieldHeight / sizingAspect)
    }

    init(fieldSize: Vec2, rules: MatchRules, config: PhysicsConfig = PhysicsConfig()) {
        self.fieldSize = fieldSize
        self.rules = rules
        self.config = config
        let reference = Self.sizingWidth(fieldWidth: fieldSize.x, fieldHeight: fieldSize.y)
        goalWidth = reference * config.goalWidthFraction
        paddleRadius = reference * config.paddleRadiusFraction
        ballRadius = reference * config.ballRadiusFraction
        restart()
    }

    // MARK: - Geometry helpers

    var width: Double { fieldSize.x }
    var height: Double { fieldSize.y }
    var center: Vec2 { Vec2(width / 2, height / 2) }
    var leftPostX: Double { (width - goalWidth) / 2 }
    var rightPostX: Double { (width + goalWidth) / 2 }

    /// Centre of the goal that `side` defends.
    func goalCenter(of side: Side) -> Vec2 {
        Vec2(width / 2, side == .bottom ? 0 : height)
    }

    func score(for side: Side) -> Int { scores[side.rawValue] }
    func paddle(_ side: Side) -> Paddle { paddles[side.rawValue] }

    private var baseSpeedCap: Double { config.maxBallSpeed * height * rules.ballSpeedScale }

    // MARK: - Control

    /// Moves the target the paddle glides towards (finger position or AI target).
    func setTarget(_ point: Vec2, for side: Side) {
        let i = side.rawValue
        paddles[i].target = paddles[i].bounds.clamp(point)
    }

    /// Limits how fast a paddle can move, in pitch heights per second.
    func setPaddleSpeed(_ heightsPerSecond: Double, for side: Side) {
        paddles[side.rawValue].maxSpeed = heightsPerSecond * height
    }

    func restart() {
        scores = [0, 0]
        isGoldenGoal = false
        elapsed = 0
        timeRemaining = rules.timeLimit
        lastCountdownTick = 4
        kickoffSide = Bool.random(using: &rng) ? .bottom : .top
        phase = .countdown(remaining: Self.countdownDuration + Self.coinTossDuration)
        paddles = Side.allCases.map(makePaddle)
        frameEnd = paddles.map(\.position)
        motion[0].clear()
        motion[1].clear()
        pendingHit = [-1, -1]
        hitCooldown = [0, 0]
        pendingWall = -1
        pendingPost = false
        postCooldown = 0
        driven = [false, false]
        balls = []
        placeBallsForKickoff(conceding: kickoffSide)
    }

    private func makePaddle(_ side: Side) -> Paddle {
        let r = paddleRadius
        let home = Vec2(width / 2, side == .bottom ? height * 0.16 : height * 0.84)
        return Paddle(side: side, position: home, target: home, radius: r,
                      bounds: paddleBounds(side, radius: r), maxSpeed: config.humanPaddleSpeed * height, home: home)
    }

    /// Where the centre of a paddle of radius `r` may go: its own half, a radius clear of every edge.
    private func paddleBounds(_ side: Side, radius r: Double) -> Bounds {
        switch side {
        case .bottom: Bounds(minX: r, maxX: width - r, minY: r, maxY: height / 2 - r)
        case .top: Bounds(minX: r, maxX: width - r, minY: height / 2 + r, maxY: height - r)
        }
    }

    /// Sets a paddle's size as a fraction of `paddleRadius` (the goal-area rule shrinks a player).
    /// The bounds follow, so a smaller paddle still reaches the walls and the centre line; a paddle
    /// that grows back next to a wall is eased off it.
    func setPaddleScale(_ scale: Double, for side: Side) {
        let i = side.rawValue
        let r = paddleRadius * (scale.isFinite ? scale.clamped(0.3, 1) : 1)
        guard abs(paddles[i].radius - r) > 1e-9 else { return }
        let bounds = paddleBounds(side, radius: r)
        paddles[i].radius = r
        paddles[i].bounds = bounds
        paddles[i].position = bounds.clamp(paddles[i].position)
        paddles[i].target = bounds.clamp(paddles[i].target)
        frameEnd[i] = bounds.clamp(frameEnd[i])
    }

    // MARK: - Penalty areas

    /// The penalty area drawn in front of each goal (`TextureFactory` draws it from the same numbers):
    /// this share of the pitch height deep, and this many goal widths wide, but at most this share
    /// of the pitch width.
    static let penaltyAreaDepth = 0.13
    static let penaltyAreaGoalWidths = 2.1
    static let penaltyAreaMaxWidth = 0.72

    /// The penalty area in front of the goal `side` defends, in engine units.
    func penaltyArea(of side: Side) -> Bounds {
        let halfWidth = min(width * Self.penaltyAreaMaxWidth, goalWidth * Self.penaltyAreaGoalWidths) / 2
        let depth = height * Self.penaltyAreaDepth
        return Bounds(minX: width / 2 - halfWidth, maxX: width / 2 + halfWidth,
                      minY: side == .bottom ? 0 : height - depth, maxY: side == .bottom ? depth : height)
    }

    /// The paddle of `side` stands in its own penalty area: its centre is inside the box.
    func isInOwnPenaltyArea(_ side: Side) -> Bool {
        let p = paddles[side.rawValue].position
        let area = penaltyArea(of: side)
        return p.x > area.minX && p.x < area.maxX && p.y > area.minY && p.y < area.maxY
    }

    private func makeBall(at position: Vec2, velocity: Vec2 = .zero) -> Ball {
        defer { nextBallID += 1 }
        return Ball(id: nextBallID, position: position, velocity: velocity,
                    radius: ballRadius, speedCap: baseSpeedCap)
    }

    /// Puts balls back on the pitch on the side of the player who kicks off:
    /// the coin-toss winner at the start, the player who conceded after a goal.
    private func placeBallsForKickoff(conceding: Side) {
        let toward: Double = conceding == .bottom ? -1 : 1
        if rules.ballCount <= 1 {
            var pos = center
            pos.y += toward * height * 0.12
            balls = [makeBall(at: pos)]
        } else {
            // Several balls: they all roll gently toward the kicking-off side.
            let n = rules.ballCount
            balls = (0..<n).map { i in
                let x = width * Double(i + 1) / Double(n + 1)
                let dir = toward
                return makeBall(at: Vec2(x, height / 2), velocity: Vec2(0, dir * height * 0.12))
            }
        }
    }

    // MARK: - Simulation

    /// Advances the match by `dt` seconds and returns what happened.
    @discardableResult
    func step(_ dt: Double) -> [MatchEvent] {
        let dt = min(max(dt, 0), 1.0 / 20.0)
        var events: [MatchEvent] = []
        guard dt > 0 else { return events }

        switch phase {
        case .finished:
            movePaddlesSimple(dt)
            return events

        case .countdown(let remaining):
            movePaddlesSimple(dt)
            if predictOnly { return events }
            let left = remaining - dt
            let tick = Int(left.rounded(.up))
            if tick < lastCountdownTick && tick > 0 {
                lastCountdownTick = tick
                events.append(.countdownTick(tick))
            }
            if left <= 0 {
                phase = .playing
                events.append(.kickoff)
            } else {
                phase = .countdown(remaining: left)
            }
            return events

        case .goalPause(let remaining, let scorer):
            movePaddlesSimple(dt)
            if predictOnly { return events }
            let left = remaining - dt
            if left <= 0 {
                placeBallsForKickoff(conceding: scorer.opponent)
                phase = .playing
                events.append(.kickoff)
            } else {
                phase = .goalPause(remaining: left, scorer: scorer)
            }
            return events

        case .playing:
            break
        }

        // The joining phone takes the clock from the host.
        if !predictOnly { elapsed += dt }
        if !predictOnly, var t = timeRemaining, !isGoldenGoal {
            t -= dt
            timeRemaining = max(t, 0)
            if t <= 0 {
                if scores[0] == scores[1] {
                    isGoldenGoal = true
                    events.append(.goldenGoal)
                } else {
                    let winner: Side = scores[0] > scores[1] ? .bottom : .top
                    phase = .finished(winner: winner)
                    events.append(.finished(winner: winner))
                    return events
                }
            }
        }

        for i in 0..<2 { hitCooldown[i] -= dt }
        postCooldown -= dt

        // Plan where each paddle ends this frame; it moves there evenly over the substeps,
        // so its speed (and hit power) doesn't depend on how many substeps run.
        var maxTravel = 0.0
        for i in paddles.indices {
            let p = paddles[i]
            if driven[i] {
                // Follows the reported sample; the reported velocity gives the hit power.
                let move = (p.bounds.clamp(drivenPosition[i]) - p.position).clampedLength(1.5 * p.maxSpeed * dt)
                let end = p.bounds.clamp(p.position + move)
                let disp = end - p.position
                frameStart[i] = p.position
                frameEnd[i] = end
                paddles[i].velocity = drivenVelocity[i].clampedLength(config.maxPaddleImpactSpeed * height)
                motion[i].push(disp, dt)
                maxTravel = max(maxTravel, disp.length)
                continue
            }
            let move = (p.target - p.position).clampedLength(p.maxSpeed * dt)
            let end = p.bounds.clamp(p.position + move)
            let disp = end - p.position
            frameStart[i] = p.position
            frameEnd[i] = end
            // Two-frame average: touches can arrive at a different rate than frames,
            // which would otherwise make the velocity alternate between 0 and 2x. The finger moves
            // once per rendered frame, so the window counts in frames, however many ticks one has.
            motion[i].push(disp, dt)
            var v = motion[i].average(newest: velocityWindowTicks)
            v = v.clampedLength(config.maxPaddleImpactSpeed * height)
            paddles[i].velocity = v
            maxTravel = max(maxTravel, disp.length)
        }
        var maxBallTravel = 0.0
        for b in balls where b.isActive { maxBallTravel = max(maxBallTravel, b.speedCap * dt) }
        // Keep the relative motion per substep well below a ball radius: no tunneling.
        let needed = Int(((maxTravel + maxBallTravel) / (ballRadius * 0.5)).rounded(.up))
        let substeps = min(Self.maxSubsteps, max(1, config.substeps, needed))
        let h = dt / Double(substeps)

        var goalScored = false
        for s in 0..<substeps {
            let remaining = Double(substeps - s)
            for i in paddles.indices {
                let p = paddles[i].position
                paddles[i].position = paddles[i].bounds.clamp(p + (frameEnd[i] - p) / remaining)
            }
            for i in balls.indices where balls[i].isActive {
                if let scorer = integrate(ballAt: i, dt: h) {
                    if predictOnly {
                        // The host decides goals: park the ball in the goal mouth until it says so.
                        balls[i].velocity = .zero
                        let limit = 2 * balls[i].radius
                        balls[i].position.y = balls[i].position.y.clamped(-limit, height + limit)
                        continue
                    }
                    flushContactEvents(into: &events)
                    events.append(.goal(scorer: scorer))
                    if handleGoal(scorer: scorer, ballIndex: i, events: &events) { return events }
                    goalScored = true
                }
            }
            if rules.ballCount > 1 { collideBalls() }
            separatePaddlesFromBalls()
            if goalScored && phase != .playing { break }
        }
        flushContactEvents(into: &events)
        // Remember how far each paddle really got (it may have been held up by a jammed ball).
        for i in paddles.indices { motion[i].replaceNewest(paddles[i].position - frameStart[i]) }

        // Respawn balls in continuous-play modes.
        if rules.continuousPlay && phase == .playing && !predictOnly {
            for i in balls.indices where !balls[i].isActive {
                balls[i].respawnTimer -= dt
                if balls[i].respawnTimer <= 0 {
                    let x = width * Double.random(in: 0.3...0.7, using: &rng)
                    let dir: Double = Bool.random(using: &rng) ? 1 : -1
                    balls[i] = makeBall(at: Vec2(x, height / 2), velocity: Vec2(0, dir * height * 0.1))
                }
            }
        }
        return events
    }

    private func flushContactEvents(into events: inout [MatchEvent]) {
        for i in 0..<2 where pendingHit[i] >= 0 {
            events.append(.paddleHit(Side(rawValue: i)!, strength: pendingHit[i]))
            pendingHit[i] = -1
        }
        if pendingWall >= 0 {
            events.append(.wallHit(strength: pendingWall))
            pendingWall = -1
        }
        if pendingPost {
            events.append(.postHit)
            pendingPost = false
        }
    }

    /// Returns true when the goal ended the match.
    private func handleGoal(scorer: Side, ballIndex: Int, events: inout [MatchEvent]) -> Bool {
        scores[scorer.rawValue] += 1
        let s = scores[scorer.rawValue]

        let reachedTarget = rules.goalsToWin.map { s >= $0 } ?? false
        if reachedTarget || isGoldenGoal {
            balls[ballIndex].isActive = false
            phase = .finished(winner: scorer)
            events.append(.finished(winner: scorer))
            return true
        }

        if rules.continuousPlay {
            balls[ballIndex].isActive = false
            balls[ballIndex].respawnTimer = Self.respawnDelay
        } else {
            for i in balls.indices { balls[i].isActive = false }
            phase = .goalPause(remaining: Self.goalPauseDuration, scorer: scorer)
        }
        return false
    }

    /// Paddle movement outside of live play (no ball contact).
    private func movePaddlesSimple(_ dt: Double) {
        for i in paddles.indices {
            let p = paddles[i]
            if driven[i] {
                let move = (p.bounds.clamp(drivenPosition[i]) - p.position).clampedLength(1.5 * p.maxSpeed * dt)
                let newPos = p.bounds.clamp(p.position + move)
                paddles[i].velocity = drivenVelocity[i].clampedLength(config.maxPaddleImpactSpeed * height)
                paddles[i].position = newPos
                frameEnd[i] = newPos
                motion[i].push(newPos - p.position, dt)
                continue
            }
            let move = (p.target - p.position).clampedLength(p.maxSpeed * dt)
            let newPos = p.bounds.clamp(p.position + move)
            // The movement of one rendered frame (see `frameTicks`).
            motion[i].push(newPos - p.position, dt)
            paddles[i].velocity = motion[i].average(newest: max(1, frameTicks))
            paddles[i].position = newPos
            frameEnd[i] = newPos
        }
    }

    /// When a ball is jammed against a wall (or another paddle) and can't move
    /// out of the way, the paddle yields instead of overlapping it.
    private func separatePaddlesFromBalls() {
        for i in paddles.indices {
            for b in balls where b.isActive {
                let p = paddles[i]
                let offset = p.position - b.position
                let minDist = b.radius + p.radius
                let d2 = offset.lengthSquared
                guard d2 < (minDist - 0.5) * (minDist - 0.5) else { continue }
                let dist = d2.squareRoot()
                let n = dist > 1e-6 ? offset / dist : Vec2(0, p.side == .bottom ? -1 : 1)
                let pushed = p.bounds.clamp(b.position + n * minDist)
                paddles[i].position = pushed
            }
        }
    }

    /// Elastic collisions between balls (multi-ball modes).
    private func collideBalls() {
        let n = balls.count
        guard n > 1 else { return }
        for a in 0..<(n - 1) where balls[a].isActive {
            for b in (a + 1)..<n where balls[b].isActive {
                let offset = balls[b].position - balls[a].position
                let minDist = balls[a].radius + balls[b].radius
                let d2 = offset.lengthSquared
                guard d2 < minDist * minDist else { continue }
                let dist = d2.squareRoot()
                let nrm = dist > 1e-6 ? offset / dist : Vec2(1, 0)
                let push = (minDist - dist) / 2
                balls[a].position -= nrm * push
                balls[b].position += nrm * push
                let vn = (balls[b].velocity - balls[a].velocity).dot(nrm)
                if vn < 0 {
                    let j = -(1 + config.ballRestitution) * vn / 2
                    balls[a].velocity -= nrm * j
                    balls[b].velocity += nrm * j
                }
                keepInside(&balls[a])
                keepInside(&balls[b])
            }
        }
    }

    /// Pushes a ball that was shoved by another ball back inside the walls.
    private func keepInside(_ ball: inout Ball) {
        let r = ball.radius
        ball.position.x = ball.position.x.clamped(r, width - r)
        let inMouth = ball.position.x > leftPostX && ball.position.x < rightPostX
        if !inMouth { ball.position.y = ball.position.y.clamped(r, height - r) }
    }

    private func softCap(_ v: Vec2, cap: Double) -> Vec2 {
        let speed = v.length
        let knee = cap * config.shotSoftKnee
        guard speed > knee, cap > knee else { return v.clampedLength(cap) }
        let span = cap - knee
        let compressed = knee + span * tanh((speed - knee) / span)
        return v * (compressed / speed)
    }

    private func collidePost(_ ball: inout Ball, postX: Double, postY: Double, postRadius: Double) {
        let offset = ball.position - Vec2(postX, postY)
        let minDist = ball.radius + postRadius
        let d2 = offset.lengthSquared
        guard d2 < minDist * minDist, d2 > 1e-12 else { return }
        let dist = d2.squareRoot()
        let n = offset / dist
        ball.position = Vec2(postX, postY) + n * minDist
        let vn = ball.velocity.dot(n)
        if vn < 0 {
            ball.velocity -= n * ((1 + config.wallRestitution) * vn)
            if -vn > baseSpeedCap * 0.08 && postCooldown <= 0 {
                pendingPost = true
                postCooldown = 0.1
            }
        }
    }


    /// Moves one ball and resolves its collisions. Returns the scorer if it went in.
    private func integrate(ballAt i: Int, dt: Double) -> Side? {
        var ball = balls[i]
        let r = ball.radius
        let damping = pow(config.ballDampingPerSecond, dt)
        ball.velocity *= damping
        var speed = ball.velocity.length
        let friction = config.ballFriction * height * dt
        if speed <= friction {
            ball.velocity = .zero
            speed = 0
        } else {
            ball.velocity *= (speed - friction) / speed
            speed -= friction
        }

        // Dead-ball spots no paddle can play out of: a paddle is bigger than the ball
        // and can't get between it and the end wall, so a ball resting on the end
        // line (or in the goal mouth, where any touch would push it in, or tucked
        // into a corner) could only be shoved along the wall. A nearly stopped ball
        // there drifts gently back into play, like a slightly raised rim.
        if speed < 0.06 * height {
            let zone = r * 2.2
            let p = ball.position
            let nearEnd: Double = p.y < zone ? 1 : (p.y > height - zone ? -1 : 0)
            if nearEnd != 0 {
                let drift = 0.35 * height * dt
                let nearSide: Double = p.x < zone ? 1 : (p.x > width - zone ? -1 : 0)
                if nearSide != 0 {
                    ball.velocity += Vec2(nearSide, nearEnd) * (drift * 0.7071)
                } else {
                    ball.velocity.y += nearEnd * drift
                }
            }
        }

        if speed > ball.speedCap { ball.velocity = ball.velocity * (ball.speedCap / speed) }
        ball.position += ball.velocity * dt

        // Paddles.
        for pi in paddles.indices {
            let p = paddles[pi]
            let offset = ball.position - p.position
            let minDist = r + p.radius
            let d2 = offset.lengthSquared
            guard d2 < minDist * minDist else { continue }
            let dist = d2.squareRoot()
            let n = dist > 1e-6 ? offset / dist : Vec2(0, p.side == .bottom ? 1 : -1)
            ball.position = p.position + n * minDist
            let relative = ball.velocity - p.velocity
            let vn = relative.dot(n)
            if vn < 0 {
                let before = ball.velocity
                let isNewHit = hitCooldown[pi] <= 0
                let awaySpeed = ball.velocity.dot(n)
                if !isNewHit && awaySpeed > 0 {
                    // Follow-through of the same swipe: the paddle is faster than the ball
                    // may go. Keep the shot's direction instead of re-aiming it on every
                    // re-contact, which would make hard swipes curl off target.
                    let speedNow = ball.velocity.length
                    let wanted = min(ball.speedCap, max(speedNow, p.velocity.dot(n) * (1 + config.paddleRestitution)))
                    if speedNow > 1e-6 { ball.velocity = ball.velocity * (wanted / speedNow) }
                    continue
                }
                ball.velocity -= n * ((1 + config.paddleRestitution) * vn)
                let outgoing = (ball.velocity - p.velocity).dot(n)
                let minKick = config.minimumKick * height
                if outgoing < minKick { ball.velocity += n * (minKick - outgoing) }
                if isNewHit && rules.speedRampPerHit > 1 {
                    ball.speedCap = min(ball.speedCap * rules.speedRampPerHit, baseSpeedCap * 1.6)
                }
                ball.velocity = softCap(ball.velocity, cap: ball.speedCap)
                let strength = min(1, (ball.velocity - before).length / baseSpeedCap)
                if isNewHit {
                    hitCooldown[pi] = Self.hitEventCooldown
                    pendingHit[pi] = max(pendingHit[pi], strength)
                }
            }
        }

        // Goal posts (treated as small circles at the ends of the goal mouth).
        let postRadius = r * 0.35
        if ball.position.y < r + postRadius || ball.position.y > height - r - postRadius {
            let postY = ball.position.y < height / 2 ? 0.0 : height
            collidePost(&ball, postX: leftPostX, postY: postY, postRadius: postRadius)
            collidePost(&ball, postX: rightPostX, postY: postY, postRadius: postRadius)
        }

        // Side walls.
        var wallSpeed = 0.0
        if ball.position.x < r {
            ball.position.x = r
            if ball.velocity.x < 0 {
                wallSpeed = max(wallSpeed, -ball.velocity.x)
                ball.velocity.x = -ball.velocity.x * config.wallRestitution
            }
        } else if ball.position.x > width - r {
            ball.position.x = width - r
            if ball.velocity.x > 0 {
                wallSpeed = max(wallSpeed, ball.velocity.x)
                ball.velocity.x = -ball.velocity.x * config.wallRestitution
            }
        }

        // End lines and goals.
        let inMouth = ball.position.x > leftPostX && ball.position.x < rightPostX
        if ball.position.y < r && !inMouth {
            ball.position.y = r
            if ball.velocity.y < 0 {
                wallSpeed = max(wallSpeed, -ball.velocity.y)
                ball.velocity.y = -ball.velocity.y * config.wallRestitution
            }
        } else if ball.position.y > height - r && !inMouth {
            ball.position.y = height - r
            if ball.velocity.y > 0 {
                wallSpeed = max(wallSpeed, ball.velocity.y)
                ball.velocity.y = -ball.velocity.y * config.wallRestitution
            }
        }

        // Pinned: the paddle pushed the ball into a wall (or post) and they still
        // overlap. The ball can't go anywhere along the contact normal, so it must
        // not bounce there endlessly (that would buzz with hit/wall events and keep
        // full speed). Keep only the sideways slide so it squirts out, and stop the
        // paddle from feeding more energy in; `separatePaddlesFromBalls` moves it back.
        var pinned = false
        for pi in paddles.indices {
            let offset = ball.position - paddles[pi].position
            let minDist = r + paddles[pi].radius - 0.5
            let d2 = offset.lengthSquared
            guard d2 < minDist * minDist, d2 > 1e-12 else { continue }
            let n = offset / d2.squareRoot()
            ball.velocity -= n * ball.velocity.dot(n)
            ball.velocity *= 0.9
            let pv = paddles[pi].velocity.dot(n)
            if pv > 0 { paddles[pi].velocity -= n * pv }
            pendingHit[pi] = -1
            pinned = true
        }
        if !pinned && wallSpeed > 0 {
            pendingWall = max(pendingWall, min(1, wallSpeed / baseSpeedCap))
        }

        // Rolling animation.
        // The joining phone sees the pitch turned by 180 degrees: x is mirrored there, but a turn keeps
        // the sense of rotation, so its predicted ball must roll the way the host's does.
        let rollSpeed = ball.velocity.length
        let rollsForward = predictOnly ? ball.velocity.x <= 0 : ball.velocity.x >= 0
        ball.rotation -= rollSpeed / max(r, 1) * dt * (rollsForward ? 1 : -1)

        balls[i] = ball

        if inMouth && ball.position.y < 0 { return .top }
        if inMouth && ball.position.y > height { return .bottom }
        return nil
    }
}

/// The last eight ticks of one paddle's movement (displacement and time), newest at `head`.
/// Fixed size and stored inline: copying it (replays do, 60 times a second) allocates nothing.
struct PaddleMotion: Sendable {
    static let capacity = 8
    private var x = SIMD8<Double>()
    private var y = SIMD8<Double>()
    private var t = SIMD8<Double>()
    private var head = 0

    mutating func clear() { self = PaddleMotion() }

    mutating func push(_ displacement: Vec2, _ dt: Double) {
        head = (head + 1) & (Self.capacity - 1)
        x[head] = displacement.x
        y[head] = displacement.y
        t[head] = dt
    }

    /// The newest tick turned out differently than planned (a jammed ball held the paddle up).
    mutating func replaceNewest(_ displacement: Vec2) {
        x[head] = displacement.x
        y[head] = displacement.y
    }

    /// Mean velocity over the newest `count` ticks (1...8). Ticks that never happened count as nothing.
    func average(newest count: Int) -> Vec2 {
        let n = min(max(count, 1), Self.capacity)
        var sx = 0.0, sy = 0.0, st = 0.0
        for k in 0..<n {
            let i = (head - k) & (Self.capacity - 1)
            sx += x[i]
            sy += y[i]
            st += t[i]
        }
        return st > 0 ? Vec2(sx / st, sy / st) : .zero
    }
}

// MARK: - Nearby play

/// Everything the engine keeps about one paddle, so a replay can put it back untouched.
struct PaddleMemo: Sendable {
    fileprivate var paddle: Paddle
    fileprivate var frameEnd: Vec2
    fileprivate var motion: PaddleMotion
    fileprivate var driven: Bool
    fileprivate var drivenPosition: Vec2
    fileprivate var drivenVelocity: Vec2

    var position: Vec2 { paddle.position }
}

extension MatchEngine {
    /// Until released, the paddle ends each step at `position` (clamped to its bounds) and uses
    /// `velocity` for impulses.
    func drivePaddle(_ side: Side, position: Vec2, velocity: Vec2) {
        let i = side.rawValue
        driven[i] = true
        drivenPosition[i] = position
        drivenVelocity[i] = velocity
    }

    func releasePaddle(_ side: Side) {
        driven[side.rawValue] = false
    }

    /// Teleports a paddle (reconciliation): position, velocity, target = position, per-frame history cleared.
    func placePaddle(_ side: Side, position: Vec2, velocity: Vec2) {
        let i = side.rawValue
        let spot = paddles[i].bounds.clamp(position)
        paddles[i].position = spot
        paddles[i].target = spot
        paddles[i].velocity = velocity
        frameStart[i] = spot
        frameEnd[i] = spot
        motion[i].clear()
    }

    /// A paddle with its per-frame history, to be put back with `restorePaddle` after a replay.
    func capturePaddle(_ side: Side) -> PaddleMemo {
        let i = side.rawValue
        return PaddleMemo(paddle: paddles[i], frameEnd: frameEnd[i], motion: motion[i], driven: driven[i],
                          drivenPosition: drivenPosition[i], drivenVelocity: drivenVelocity[i])
    }

    func restorePaddle(_ memo: PaddleMemo) {
        let i = memo.paddle.side.rawValue
        paddles[i] = memo.paddle
        frameStart[i] = memo.paddle.position
        frameEnd[i] = memo.frameEnd
        motion[i] = memo.motion
        driven[i] = memo.driven
        drivenPosition[i] = memo.drivenPosition
        drivenVelocity[i] = memo.drivenVelocity
    }

    /// Before replaying `seconds` of play: winds the contact cooldowns back by that time. A contact
    /// that happened inside the replayed span has not happened yet at its start.
    func rewindContactTimers(by seconds: Double) {
        guard seconds > 0 else { return }
        for i in 0..<2 {
            let rewound = hitCooldown[i] + seconds
            hitCooldown[i] = rewound > Self.hitEventCooldown ? 0 : rewound
        }
        let rewoundPost = postCooldown + seconds
        postCooldown = rewoundPost > 0.1 ? 0 : rewoundPost
    }

    /// The joining phone, before the host's first update of a match: no ball yet. Its own kick-off
    /// toss is not the host's, and a ball drawn from it could show up in the wrong half.
    func clearBalls() {
        balls.removeAll(keepingCapacity: true)
    }

    /// Paddles only, for the time the link is silent.
    func stepPaddlesOnly(_ dt: Double) {
        let dt = min(max(dt, 0), 1.0 / 20.0)
        guard dt > 0 else { return }
        movePaddlesSimple(dt)
    }

    /// Replaces everything the host owns (already mirrored into this phone's coordinates).
    /// Paddles are untouched.
    func applyAuthoritative(balls remote: [Ball], phase remotePhase: MatchPhase, scores remoteScores: [Int],
                            timeRemaining remoteClock: Double?, isGoldenGoal golden: Bool, elapsed remoteElapsed: Double) {
        balls.removeAll(keepingCapacity: true)
        balls.append(contentsOf: remote)
        if remoteScores.count == 2 { scores = remoteScores }
        phase = remotePhase
        timeRemaining = remoteClock
        isGoldenGoal = golden
        elapsed = remoteElapsed
        pendingHit[0] = -1
        pendingHit[1] = -1
        pendingWall = -1
        pendingPost = false
    }

    func remoteBall(id: Int, position: Vec2, velocity: Vec2, rotation: Double, isActive: Bool, speedCap: Double) -> Ball {
        Ball(id: id, position: position, velocity: velocity, radius: ballRadius, rotation: rotation,
             speedCap: speedCap, isActive: isActive)
    }
}

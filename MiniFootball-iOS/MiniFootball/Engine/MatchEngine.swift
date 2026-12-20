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
    private var prevDisplacement: [Vec2] = [.zero, .zero]
    private var prevFrameDt: [Double] = [0, 0]
    /// Strongest hit this frame per paddle (-1 = none), and per-paddle event cooldown.
    private var pendingHit: [Double] = [-1, -1]
    private var hitCooldown: [Double] = [0, 0]
    private var pendingWall: Double = -1
    private var pendingPost = false
    private var postCooldown: Double = 0

    static let countdownDuration: Double = 3.0
    static let goalPauseDuration: Double = 1.4
    static let respawnDelay: Double = 0.9
    /// Minimum time between two `paddleHit` events of the same paddle, so a ball
    /// that is dribbled or pinned doesn't spam sounds and haptics.
    private static let hitEventCooldown: Double = 0.09
    private static let maxSubsteps = 48

    init(fieldSize: Vec2, rules: MatchRules, config: PhysicsConfig = PhysicsConfig()) {
        self.fieldSize = fieldSize
        self.rules = rules
        self.config = config
        goalWidth = fieldSize.x * config.goalWidthFraction
        paddleRadius = fieldSize.x * config.paddleRadiusFraction
        ballRadius = fieldSize.x * config.ballRadiusFraction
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
        phase = .countdown(remaining: Self.countdownDuration)
        paddles = Side.allCases.map(makePaddle)
        frameEnd = paddles.map(\.position)
        prevDisplacement = [.zero, .zero]
        prevFrameDt = [0, 0]
        pendingHit = [-1, -1]
        hitCooldown = [0, 0]
        pendingWall = -1
        pendingPost = false
        postCooldown = 0
        balls = []
        placeBallsForKickoff(conceding: nil)
    }

    private func makePaddle(_ side: Side) -> Paddle {
        let r = paddleRadius
        let bounds: Bounds
        let home: Vec2
        switch side {
        case .bottom:
            bounds = Bounds(minX: r, maxX: width - r, minY: r, maxY: height / 2 - r)
            home = Vec2(width / 2, height * 0.16)
        case .top:
            bounds = Bounds(minX: r, maxX: width - r, minY: height / 2 + r, maxY: height - r)
            home = Vec2(width / 2, height * 0.84)
        }
        return Paddle(side: side, position: home, target: home, radius: r,
                      bounds: bounds, maxSpeed: config.humanPaddleSpeed * height, home: home)
    }

    private func makeBall(at position: Vec2, velocity: Vec2 = .zero) -> Ball {
        defer { nextBallID += 1 }
        return Ball(id: nextBallID, position: position, velocity: velocity,
                    radius: ballRadius, speedCap: baseSpeedCap)
    }

    /// Puts balls back on the pitch. As in the original game, after a goal the
    /// ball is placed on the side of the player who conceded.
    private func placeBallsForKickoff(conceding: Side?) {
        if rules.ballCount <= 1 {
            var pos = center
            if let conceding {
                pos.y += (conceding == .bottom ? -1 : 1) * height * 0.12
            } else {
                // Opening kickoff: a small random offset so nobody waits on a dead ball.
                pos.y += (Bool.random(using: &rng) ? -1 : 1) * height * 0.04
            }
            balls = [makeBall(at: pos)]
        } else {
            let n = rules.ballCount
            balls = (0..<n).map { i in
                let x = width * Double(i + 1) / Double(n + 1)
                let dir: Double = i % 2 == 0 ? 1 : -1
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

        elapsed += dt
        if var t = timeRemaining, !isGoldenGoal {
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
            let move = (p.target - p.position).clampedLength(p.maxSpeed * dt)
            let end = p.bounds.clamp(p.position + move)
            let disp = end - p.position
            frameStart[i] = p.position
            frameEnd[i] = end
            // Two-frame average: touches can arrive at a different rate than frames,
            // which would otherwise make the velocity alternate between 0 and 2x.
            var v = (disp + prevDisplacement[i]) / (dt + prevFrameDt[i])
            v = v.clampedLength(config.maxPaddleImpactSpeed * height)
            paddles[i].velocity = v
            prevDisplacement[i] = disp
            prevFrameDt[i] = dt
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
        for i in paddles.indices { prevDisplacement[i] = paddles[i].position - frameStart[i] }

        // Respawn balls in continuous-play modes.
        if rules.continuousPlay && phase == .playing {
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
            let move = (p.target - p.position).clampedLength(p.maxSpeed * dt)
            let newPos = p.bounds.clamp(p.position + move)
            paddles[i].velocity = (newPos - p.position) / dt
            paddles[i].position = newPos
            frameEnd[i] = newPos
            prevDisplacement[i] = newPos - p.position
            prevFrameDt[i] = dt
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
        let rollSpeed = ball.velocity.length
        ball.rotation -= rollSpeed / max(r, 1) * dt * (ball.velocity.x >= 0 ? 1 : -1)

        balls[i] = ball

        if inMouth && ball.position.y < 0 { return .top }
        if inMouth && ball.position.y > height { return .bottom }
        return nil
    }
}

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

    static let countdownDuration: Double = 3.0
    static let goalPauseDuration: Double = 1.4
    static let respawnDelay: Double = 0.9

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

        switch phase {
        case .finished:
            movePaddles(dt)
            return events

        case .countdown(let remaining):
            movePaddles(dt)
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
            movePaddles(dt)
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

        let substeps = max(1, config.substeps)
        let h = dt / Double(substeps)
        for _ in 0..<substeps {
            movePaddles(h)
            for i in balls.indices where balls[i].isActive {
                if let scorer = integrate(ballAt: i, dt: h, events: &events) {
                    events.append(.goal(scorer: scorer))
                    if handleGoal(scorer: scorer, ballIndex: i, events: &events) { return events }
                }
            }
        }

        // Respawn balls in continuous-play modes.
        for i in balls.indices where !balls[i].isActive {
            balls[i].respawnTimer -= dt
            if balls[i].respawnTimer <= 0 {
                let x = width * Double.random(in: 0.3...0.7, using: &rng)
                let dir: Double = Bool.random(using: &rng) ? 1 : -1
                balls[i] = makeBall(at: Vec2(x, height / 2), velocity: Vec2(0, dir * height * 0.1))
            }
        }
        return events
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

    private func movePaddles(_ dt: Double) {
        guard dt > 0 else { return }
        for i in paddles.indices {
            let p = paddles[i]
            let delta = p.target - p.position
            let maxStep = p.maxSpeed * dt
            let move = delta.clampedLength(maxStep)
            let newPos = p.bounds.clamp(p.position + move)
            paddles[i].velocity = (newPos - p.position) / dt
            paddles[i].position = newPos
        }
    }

    /// Moves one ball and resolves its collisions. Returns the scorer if it went in.
    private func integrate(ballAt i: Int, dt: Double, events: inout [MatchEvent]) -> Side? {
        var ball = balls[i]
        let damping = pow(config.ballDampingPerSecond, dt)
        ball.velocity *= damping
        ball.velocity = ball.velocity.clampedLength(ball.speedCap)
        ball.position += ball.velocity * dt

        // Paddles.
        for p in paddles {
            let offset = ball.position - p.position
            let minDist = ball.radius + p.radius
            let dist = offset.length
            guard dist < minDist else { continue }
            let n = dist > 1e-6 ? offset / dist : Vec2(0, p.side == .bottom ? 1 : -1)
            ball.position = p.position + n * minDist
            let relative = ball.velocity - p.velocity
            let vn = relative.dot(n)
            if vn < 0 {
                ball.velocity -= n * ((1 + config.paddleRestitution) * vn)
                let outgoing = (ball.velocity - p.velocity).dot(n)
                let minKick = config.minimumKick * height
                if outgoing < minKick { ball.velocity += n * (minKick - outgoing) }
                if rules.speedRampPerHit > 1 {
                    ball.speedCap = min(ball.speedCap * rules.speedRampPerHit, baseSpeedCap * 1.6)
                }
                ball.velocity = ball.velocity.clampedLength(ball.speedCap)
                let strength = min(1, -vn / baseSpeedCap)
                events.append(.paddleHit(p.side, strength: strength))
            }
        }

        // Goal posts (treated as small circles at the ends of the goal mouth).
        let postRadius = ball.radius * 0.35
        for postX in [leftPostX, rightPostX] {
            for postY in [0.0, height] {
                let offset = ball.position - Vec2(postX, postY)
                let minDist = ball.radius + postRadius
                let dist = offset.length
                guard dist < minDist, dist > 1e-6 else { continue }
                let n = offset / dist
                ball.position = Vec2(postX, postY) + n * minDist
                let vn = ball.velocity.dot(n)
                if vn < 0 {
                    ball.velocity -= n * ((1 + config.wallRestitution) * vn)
                    events.append(.postHit)
                }
            }
        }

        // Side walls.
        let r = ball.radius
        if ball.position.x < r {
            ball.position.x = r
            if ball.velocity.x < 0 {
                events.append(.wallHit(strength: min(1, -ball.velocity.x / baseSpeedCap)))
                ball.velocity.x = -ball.velocity.x * config.wallRestitution
            }
        } else if ball.position.x > width - r {
            ball.position.x = width - r
            if ball.velocity.x > 0 {
                events.append(.wallHit(strength: min(1, ball.velocity.x / baseSpeedCap)))
                ball.velocity.x = -ball.velocity.x * config.wallRestitution
            }
        }

        // End lines and goals.
        let inMouth = ball.position.x > leftPostX && ball.position.x < rightPostX
        if ball.position.y < r && !inMouth {
            ball.position.y = r
            if ball.velocity.y < 0 {
                events.append(.wallHit(strength: min(1, -ball.velocity.y / baseSpeedCap)))
                ball.velocity.y = -ball.velocity.y * config.wallRestitution
            }
        } else if ball.position.y > height - r && !inMouth {
            ball.position.y = height - r
            if ball.velocity.y > 0 {
                events.append(.wallHit(strength: min(1, ball.velocity.y / baseSpeedCap)))
                ball.velocity.y = -ball.velocity.y * config.wallRestitution
            }
        }

        // Rolling animation.
        let speed = ball.velocity.length
        ball.rotation -= speed / max(ball.radius, 1) * dt * (ball.velocity.x >= 0 ? 1 : -1)

        balls[i] = ball

        if inMouth && ball.position.y < 0 { return .top }
        if inMouth && ball.position.y > height { return .bottom }
        return nil
    }
}

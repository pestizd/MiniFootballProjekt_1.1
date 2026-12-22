import Foundation

/// How the computer opponent plays. Values are in pitch heights per second
/// (speed) and seconds (reaction time).
struct AIProfile: Equatable, Sendable {
    var maxSpeed: Double
    var reactionTime: Double
    /// Random aiming error, as a fraction of the paddle radius.
    var aimError: Double
    /// How far ahead (seconds) the AI predicts the ball's motion.
    var lookAhead: Double
    /// 0...1, how willing the AI is to leave its goal and attack.
    var aggression: Double
}

/// Computer opponent. Based on the original Unity `AiScript` (guard the goal while
/// the ball is away, attack it when it comes over), extended with:
/// - ball prediction with wall bounces,
/// - shot selection (straight or off a side wall, away from the opponent's paddle),
/// - pathing around the ball so it never knocks the ball into its own goal,
/// - a smooth, acceleration-limited "hand" so it moves like a person, not a robot.
final class AIController {
    let side: Side
    var profile: AIProfile

    private var reactionTimer: Double = 0
    /// Where the AI wants its paddle to be (re-planned every reaction interval).
    private var desired: Vec2?
    /// The AI's virtual finger: moves smoothly towards `desired`.
    private var hand: Vec2?
    private var handVelocity: Vec2 = .zero
    private var aimOffset: Double = 0
    private var aimTimer: Double = 0
    private var focusBallID: Int?
    /// Shot plan: once lined up behind the ball the AI commits to the strike for a moment.
    private var striking: Double = 0
    /// Jab-and-retreat sequence for balls stuck in a corner or against our end wall.
    private var pocketClock: Double = 0
    private var pocketRetreat: Vec2?
    /// How long the paddle has been pressing on a ball that isn't going anywhere.
    private var stallTime: Double = 0
    /// Extra shot angle (radians) tried after a stall, so the AI doesn't repeat
    /// the exact same approach into the same jam.
    private var shotJitter: Double = 0
    /// Safety net: how long a slow ball has sat in our half without us playing it.
    private var idleBallTime: Double = 0
    /// The goal-area rule's count for this side, 0...1 (`GoalCamping.pressure`). The match sets it
    /// every tick; it stays 0 when the rule is off.
    var campPressure: Double = 0
    /// Guarding from the edge of the penalty area instead of inside it, until the count has drained.
    private var steppingUp = false
    private static let jabTime = 0.26
    private static let retreatTime = 0.4

    init(side: Side = .top, profile: AIProfile) {
        self.side = side
        self.profile = profile
    }

    // MARK: - Tuning derived from the profile

    /// Seconds of ball prediction used when intercepting.
    private var predictionHorizon: Double { 0.15 + profile.lookAhead * 4 }
    /// Time to reach full speed. Quicker for sharper opponents.
    private var accelTime: Double { 0.06 + profile.reactionTime * 0.5 }

    func update(engine: MatchEngine, dt: Double) {
        guard dt > 0 else { return }
        // The paddle itself may go a little faster than the hand so it never lags behind.
        engine.setPaddleSpeed(profile.maxSpeed * 1.15, for: side)
        let paddle = engine.paddle(side)
        if hand == nil { hand = paddle.position }
        // The goal-area rule: well before the warning, guard from the edge of the box until the
        // count has drained, like a person who knows the rule.
        if campPressure > 0.4 { steppingUp = true } else if campPressure < 0.1 { steppingUp = false }

        reactionTimer -= dt
        aimTimer -= dt
        striking -= dt
        // Pressing on a ball that's jammed (against a wall or the other paddle) gets
        // nowhere: back off and come again instead of leaning on it forever.
        if pocketClock <= 0, let jammed = jammedBall(engine: engine, paddle: paddle) {
            stallTime += dt
            if stallTime > 0.3 {
                stallTime = 0
                var away = (paddle.position - jammed).normalized
                let wobble = Double.random(in: -0.7...0.7)
                away = Vec2(away.x * cos(wobble) - away.y * sin(wobble), away.x * sin(wobble) + away.y * cos(wobble))
                desired = paddle.bounds.clamp(paddle.position + away * paddle.radius * Double.random(in: 0.8...1.6))
                shotJitter = Double.random(in: 0.35...0.8) * (Bool.random() ? 1 : -1)
                aimTimer = 1.2
                pocketRetreat = nil
                pocketClock = Self.retreatTime * 0.75
            }
        } else {
            stallTime = 0
        }
        if pocketClock > 0 {
            pocketClock -= dt
            if pocketClock <= Self.retreatTime, let retreat = pocketRetreat {
                // The jab is done: step aside so the rebound can escape past us.
                desired = retreat
                pocketRetreat = nil
            }
            if pocketClock <= 0 { reactionTimer = 0 }
        } else if let unstick = unstickTarget(engine: engine, paddle: paddle, dt: dt) {
            desired = unstick
        } else if reactionTimer <= 0 || desired == nil {
            reactionTimer = profile.reactionTime * Double.random(in: 0.75...1.25)
            desired = plan(engine: engine, paddle: paddle)
        }
        moveHand(toward: desired ?? paddle.home, paddle: paddle, engine: engine, dt: dt)
    }

    // MARK: - Motion

    private func moveHand(toward goal: Vec2, paddle: Paddle, engine: MatchEngine, dt: Double) {
        guard var h = hand else { return }
        // Don't let the virtual finger wander far from the real paddle (e.g. when the
        // paddle is blocked by a ball pinned against a wall).
        if h.distance(to: paddle.position) > paddle.radius * 1.5 {
            h = paddle.position + (h - paddle.position).normalized * paddle.radius * 1.5
        }
        let vMax = profile.maxSpeed * engine.height
        let aMax = vMax / accelTime
        let toGoal = goal - h
        let dist = toGoal.length
        // Time-optimal approach: full speed, braking just in time to stop on the goal.
        let desiredSpeed = min(vMax, (2 * aMax * dist).squareRoot())
        let desiredVel = dist > 1e-6 ? toGoal * (desiredSpeed / dist) : .zero
        let dv = (desiredVel - handVelocity).clampedLength(aMax * dt)
        handVelocity += dv
        var next = h + handVelocity * dt
        // Don't overshoot a resting goal.
        if (goal - next).dot(toGoal) < 0 && desiredSpeed < vMax * 0.5 {
            next = goal
            handVelocity = .zero
        }
        let clamped = paddle.bounds.clamp(next)
        if clamped.x != next.x { handVelocity.x = 0 }
        if clamped.y != next.y { handVelocity.y = 0 }
        hand = clamped
        engine.setTarget(clamped, for: side)
    }

    // MARK: - Decisions

    private func plan(engine: MatchEngine, paddle: Paddle) -> Vec2 {
        let ownGoal = engine.goalCenter(of: side)
        let toOwn: Double = side == .top ? 1 : -1 // direction of our goal along y
        let halfY = engine.height / 2

        guard engine.phase == .playing, let ball = pickBall(engine: engine, ownGoal: ownGoal, toOwn: toOwn) else {
            striking = 0
            return idlePosition(engine: engine, paddle: paddle)
        }
        if focusBallID != ball.id || aimTimer <= 0 {
            focusBallID = ball.id
            aimTimer = 0.8
            shotJitter = 0
            aimOffset = Double.random(in: -1...1) * profile.aimError * paddle.radius
        }

        let r = ball.radius + paddle.radius
        let reachY = side == .top ? halfY - ball.radius * 0.9 : halfY + ball.radius * 0.9
        // How far the ball is into our half (positive = ours).
        func depth(_ p: Vec2) -> Double { (p.y - reachY) * toOwn }

        let speedTowardUs = ball.velocity.y * toOwn
        let soon = predict(ball, after: min(predictionHorizon, 0.35), engine: engine)
        let ballInOurHalf = depth(ball.position) > 0
        let comingInto = depth(soon) > 0

        if !ballInOurHalf && !comingInto {
            striking = 0
            return guardPosition(engine: engine, paddle: paddle, ball: ball, ownGoal: ownGoal, toOwn: toOwn)
        }

        // Ball trapped on our goal line inside the mouth: any touch would push it in.
        // Wait in front of it; the engine nudges dead balls back into play.
        let distToOwnLine = side == .top ? engine.height - ball.position.y : ball.position.y
        let inMouth = abs(ball.position.x - engine.width / 2) < engine.goalWidth / 2 + ball.radius
        if inMouth && distToOwnLine < paddle.radius - 2 && ball.velocity.length < 0.25 * engine.height {
            striking = 0
            let side: Double = ball.position.x < engine.width / 2 ? 1 : -1
            return Vec2(ball.position.x + side * (r + 12), ball.position.y - toOwn * (r * 0.6))
        }

        // A fast ball heading at our goal: block it first unless we're bold and in position.
        let ballBehindPaddle = (ball.position.y - paddle.position.y) * toOwn > -paddle.radius * 0.2
        let threatSpeed = (0.35 + 1.1 * profile.aggression) * engine.height
        if speedTowardUs > threatSpeed || (ballBehindPaddle && speedTowardUs > 0.25 * engine.height) {
            striking = 0
            return interceptPosition(engine: engine, paddle: paddle, ball: ball, ownGoal: ownGoal, toOwn: toOwn)
        }

        // The ball is coming out from behind us (e.g. our own clearance off the end
        // wall): step out of its way instead of knocking it back toward our goal.
        let upfieldSpeed = -speedTowardUs
        if ballBehindPaddle && upfieldSpeed > 0.15 * engine.height {
            let v = ball.velocity / max(ball.velocity.length, 1e-6)
            let rel = paddle.position - ball.position
            let along = rel.dot(v)
            let perp = rel - v * along
            if along > 0 && perp.length < r + 6 {
                striking = 0
                var away = perp.length > 1 ? perp.normalized : Vec2(v.y, -v.x)
                if (paddle.position + away * r).x.clamped(paddle.bounds.minX, paddle.bounds.maxX) != (paddle.position + away * r).x { away = -away }
                return paddle.position + away * (r + 10)
            }
            striking = 0
            return paddle.position
        }

        // Attack: approach from behind the ball along the shot line and drive through it.
        let contactTime = min(predictionHorizon, paddle.position.distance(to: ball.position) / max(profile.maxSpeed * engine.height, 1))
        let aimBall = predict(ball, after: contactTime * 0.8, engine: engine)
        let (shotDir, pocket) = chooseShot(engine: engine, from: aimBall, ball: ball, toOwn: toOwn)
        if pocket {
            return pocketPlay(engine: engine, paddle: paddle, ball: ball, dir: shotDir, toOwn: toOwn)
        }
        let approach = paddle.bounds.clamp(aimBall - shotDir * (r + paddle.radius * 0.35))
        let lined = paddle.position.distance(to: approach) < paddle.radius * 0.6
            || (striking > 0 && (aimBall - paddle.position).dot(shotDir) > 0)

        if lined {
            if striking <= 0 { striking = 0.35 }
            // Follow through: target well past the ball so the shot carries pace.
            let power = 0.9 + 1.4 * profile.aggression
            return aimBall + shotDir * (paddle.radius * power)
        }
        let waypoint = routeAround(from: paddle.position, to: approach, ball: aimBall, clearance: r + 4, toOwn: toOwn, engine: engine)
        if waypoint != approach {
            // Getting around the ball would take a detour. If hitting it from where we
            // are already sends it upfield, just do that.
            let here = (aimBall - paddle.position).normalized
            if here.y * -toOwn > 0.35 && paddle.position.distance(to: aimBall) < r * 2.5 {
                striking = 0.25
                return aimBall + here * (paddle.radius * (0.6 + profile.aggression))
            }
        }
        return waypoint
    }

    /// A ball we can't get behind (corner / against our end wall). If it's dead, wait
    /// for the engine to ease it out; if it's still moving, back off for a run-up,
    /// jab it into the wall so it rebounds upfield, then step aside.
    private func pocketPlay(engine: MatchEngine, paddle: Paddle, ball: Ball, dir: Vec2, toOwn: Double) -> Vec2 {
        let r = ball.radius + paddle.radius
        let towardMiddle: Double = ball.position.x < engine.width / 2 ? 1 : -1
        // Same zone in which the engine eases dead balls off the end line.
        let zone = ball.radius * 2.2
        let toOwnLine = side == .top ? engine.height - ball.position.y : ball.position.y
        if toOwnLine < zone && ball.velocity.length < 0.1 * engine.height {
            // Can't be played from here; the engine eases it back into play.
            // Wait off to the side, clear of the path it drifts along.
            striking = 0
            let inCorner = min(ball.position.x, engine.width - ball.position.x) < zone
            let dx = inCorner ? r * 2.2 : r + 14
            var x = ball.position.x + towardMiddle * dx
            if !inCorner && (x < paddle.bounds.minX || x > paddle.bounds.maxX) { x = ball.position.x - towardMiddle * dx }
            return paddle.bounds.clamp(Vec2(x, ball.position.y - toOwn * r * 0.3))
        }
        let runUp = paddle.bounds.clamp(ball.position - dir * (r + paddle.radius * 1.4))
        let dist = paddle.position.distance(to: ball.position)
        if dist < r + 3 || paddle.position.distance(to: runUp) > paddle.radius * 0.5 {
            striking = 0
            return routeAround(from: paddle.position, to: runUp, ball: ball.position, clearance: r + 2, toOwn: toOwn, engine: engine)
        }
        // Lined up: jab, then retreat sideways toward the middle, out of the rebound's path.
        var perp = Vec2(dir.y, -dir.x)
        if (perp.x > 0) != (ball.position.x < engine.width / 2) { perp = -perp }
        pocketRetreat = paddle.bounds.clamp(runUp + perp * (r + 10) + Vec2(0, -toOwn * paddle.radius * 0.5))
        pocketClock = Self.jabTime + Self.retreatTime
        striking = 0
        return ball.position + dir * r
    }

    /// Last line of defence against any situation the planner can't resolve: if a
    /// slow ball has sat in our half for a while, go and play it from the side.
    private func unstickTarget(engine: MatchEngine, paddle: Paddle, dt: Double) -> Vec2? {
        guard engine.phase == .playing else { idleBallTime = 0; return nil }
        let toOwn: Double = side == .top ? 1 : -1
        var idle: Ball?
        for b in engine.balls where b.isActive {
            let inOurHalf = (b.position.y - engine.height / 2) * toOwn > 0
            // Balls on our end line are left alone: the engine eases those out.
            let toOwnLine = side == .top ? engine.height - b.position.y : b.position.y
            if inOurHalf && toOwnLine > b.radius * 2.4 && b.velocity.length < 0.1 * engine.height { idle = b; break }
        }
        guard let ball = idle else { idleBallTime = 0; return nil }
        idleBallTime += dt
        guard idleBallTime > 2.0 else { return nil }
        if idleBallTime > 3.0 { idleBallTime = 0 } // give the planner another go
        let r = ball.radius + paddle.radius
        let dir = (ball.position - paddle.position).normalized
        // Hitting from here must not send it toward our goal.
        if dir.y * toOwn < 0.1 {
            return ball.position + dir * r
        }
        // Otherwise get level with it first, on the roomier side.
        let s: Double = ball.position.x < engine.width / 2 ? 1 : -1
        return paddle.bounds.clamp(Vec2(ball.position.x + s * (r + 10), ball.position.y - toOwn * 6))
    }

    private func jammedBall(engine: MatchEngine, paddle: Paddle) -> Vec2? {
        for b in engine.balls where b.isActive {
            let reach = b.radius + paddle.radius + 2
            if b.position.distance(to: paddle.position) < reach && b.velocity.length < 0.12 * engine.height {
                return b.position
            }
        }
        return nil
    }

    /// The ball that matters most: the one that will reach our goal soonest.
    private func pickBall(engine: MatchEngine, ownGoal: Vec2, toOwn: Double) -> Ball? {
        var best: Ball?
        var bestScore = Double.infinity
        for b in engine.balls where b.isActive {
            let dist = abs(ownGoal.y - b.position.y)
            let approach = b.velocity.y * toOwn
            var score = dist - approach * 0.4
            if b.id == focusBallID { score -= engine.height * 0.05 } // stickiness, avoids dithering
            if score < bestScore {
                bestScore = score
                best = b
            }
        }
        return best
    }

    /// Ball position after `t` seconds, with damping and side-wall bounces.
    private func predict(_ ball: Ball, after t: Double, engine: MatchEngine) -> Vec2 {
        guard t > 0 else { return ball.position }
        let k = -log(engine.config.ballDampingPerSecond)
        let travel = k > 1e-6 ? (1 - exp(-k * t)) / k : t
        var p = ball.position + ball.velocity * travel
        let minX = ball.radius, maxX = engine.width - ball.radius
        let span = maxX - minX
        if span > 0 {
            var x = (p.x - minX).truncatingRemainder(dividingBy: 2 * span)
            if x < 0 { x += 2 * span }
            p.x = minX + (x > span ? 2 * span - x : x)
        }
        p.y = p.y.clamped(ball.radius, engine.height - ball.radius)
        return p
    }

    private func idlePosition(engine: MatchEngine, paddle: Paddle) -> Vec2 {
        paddle.home
    }

    /// Stand between the ball and our goal, a little in front of the goal mouth.
    private func guardPosition(engine: MatchEngine, paddle: Paddle, ball: Ball, ownGoal: Vec2, toOwn: Double) -> Vec2 {
        let predicted = predict(ball, after: profile.lookAhead * 2, engine: engine)
        let towardBall = (predicted - ownGoal).normalized
        let guardDistance = engine.height * (0.1 + 0.04 * profile.aggression)
        var target = ownGoal + towardBall * guardDistance
        target.x += aimOffset * 0.5
        let limit = engine.goalWidth * 0.5 + paddle.radius * 0.5
        target.x = target.x.clamped(engine.width / 2 - limit, engine.width / 2 + limit)
        if side == .top { target.y = min(target.y, paddle.home.y) } else { target.y = max(target.y, paddle.home.y) }
        return outsideAreaIfSteppingUp(target, engine: engine)
    }

    /// While stepping up (goal-area rule), a defending spot inside the own penalty area moves out
    /// to just past its front line.
    private func outsideAreaIfSteppingUp(_ point: Vec2, engine: MatchEngine) -> Vec2 {
        guard steppingUp else { return point }
        let area = engine.penaltyArea(of: side)
        let margin = engine.paddleRadius * 0.25
        var p = point
        if side == .bottom { p.y = max(p.y, area.maxY + margin) } else { p.y = min(p.y, area.minY - margin) }
        return p
    }

    /// Get onto the ball's path between it and our goal.
    private func interceptPosition(engine: MatchEngine, paddle: Paddle, ball: Ball, ownGoal: Vec2, toOwn: Double) -> Vec2 {
        // Defend on a line in front of the goal; better AIs read the ball's path further.
        let lineY = side == .top ? engine.height - engine.height * 0.085 : engine.height * 0.085
        let vy = ball.velocity.y
        var cross = ball.position
        if abs(vy) > 1 {
            let t = (lineY - ball.position.y) / vy
            if t > 0 { cross = predict(ball, after: min(t, predictionHorizon), engine: engine) }
        }
        // Less anticipation: drift toward the ball's current x.
        let anticipation = min(1, 0.35 + profile.lookAhead * 4)
        var x = ball.position.x + (cross.x - ball.position.x) * anticipation + aimOffset * 0.4
        let limit = engine.goalWidth * 0.5 + paddle.radius
        x = x.clamped(engine.width / 2 - limit, engine.width / 2 + limit)
        let goalSide = (ball.position.y - paddle.position.y) * toOwn > -paddle.radius * 0.2
        let target = outsideAreaIfSteppingUp(Vec2(x, lineY), engine: engine)
        if goalSide {
            // The ball is already between us and the goal: race back without touching it.
            // Steer around where the ball will be as we pass it, never into its back:
            // hitting a goal-bound ball from behind only speeds it into our net.
            let vMax = max(profile.maxSpeed * engine.height, 1)
            var obstacle = ball.position
            let path = target - paddle.position
            let len = max(path.length, 1)
            for _ in 0..<2 {
                let along = (obstacle - paddle.position).dot(path / len).clamped(0, len)
                obstacle = predict(ball, after: min(along / vMax + 0.05, 0.5), engine: engine)
            }
            let clearance = ball.radius + paddle.radius + 8 + min(16, ball.velocity.length * 0.015)
            return routeAround(from: paddle.position, to: target, ball: obstacle, clearance: clearance, toOwn: toOwn, engine: engine)
        }
        return target
    }

    /// Direction to hit the ball: straight at the goal, or off a side wall when the
    /// opponent is covering the straight line (better AIs only).
    private func chooseShot(engine: MatchEngine, from ball: Vec2, ball b: Ball, toOwn: Double) -> (Vec2, pocket: Bool) {
        let enemyGoal = engine.goalCenter(of: side.opponent)
        let goalPoint = Vec2(enemyGoal.x + aimOffset * 1.5, enemyGoal.y)
        var best = (goalPoint - ball).normalized
        if profile.aggression >= 0.5 {
            let opp = engine.paddle(side.opponent).position
            func clearance(_ a: Vec2, _ c: Vec2) -> Double { distanceToSegment(opp, a, c) }
            var bestScore = clearance(ball, goalPoint) + engine.width * 0.12 // prefer straight
            for k in 0..<2 {
                let wallX = k == 0 ? engine.width - b.radius : b.radius
                // Mirror the goal across the wall line to find the bank point.
                let mirrored = Vec2(2 * wallX - goalPoint.x, goalPoint.y)
                let dir = (mirrored - ball).normalized
                guard abs(dir.x) > 1e-3 else { continue }
                let t = (wallX - ball.x) / dir.x
                guard t > 0 else { continue }
                let bank = ball + dir * t
                // The bank point must be in the opponent's half region ahead of us.
                guard (bank.y - ball.y) * toOwn < 0 else { continue }
                let score = min(clearance(ball, bank), clearance(bank, goalPoint))
                if score > bestScore {
                    bestScore = score
                    best = dir
                }
            }
        }
        if shotJitter != 0 {
            let c = cos(shotJitter), s = sin(shotJitter)
            best = Vec2(best.x * c - best.y * s, best.x * s + best.y * c)
        }
        // Never aim backwards toward our own goal.
        if best.y * toOwn > -0.25 {
            best = Vec2(best.x, -0.25 * toOwn).normalized
        }
        // From a spot where we can't get behind the ball (near our end wall or a
        // corner), turn the shot until the approach point is reachable.
        let r = engine.paddleRadius + b.radius
        let bounds = engine.paddle(side).bounds
        func reachable(_ d: Vec2) -> Bool {
            let a = ball - d * (r + engine.paddleRadius * 0.35)
            let c = bounds.clamp(a)
            return c.distance(to: a) < engine.paddleRadius * 0.4
        }
        if reachable(best) { return (best, false) }
        // Turn the shot until we can get behind it, preferring small turns and
        // approach points close to where we already are.
        let fwd = Vec2(0, -toOwn)
        let here = engine.paddle(side).position
        var pick: Vec2?
        var pickScore = Double.infinity
        for step in 1...6 {
            let angle = Double(step) * 0.26
            for sign in 0..<2 {
                let a = sign == 0 ? angle : -angle
                let c = cos(a), s = sin(a)
                let d = Vec2(best.x * c - best.y * s, best.x * s + best.y * c)
                guard d.dot(fwd) > 0.05, reachable(d) else { continue }
                let approach = ball - d * (r + engine.paddleRadius * 0.35)
                let score = angle * r + here.distance(to: approach)
                if score < pickScore {
                    pickScore = score
                    pick = d
                }
            }
        }
        if let pick { return (pick, false) }
        // Pocketed against our end wall or in a corner: we can't get behind it.
        // Jab it into the end wall, angled toward the near side wall; it rebounds
        // upfield. (Balls on the line inside the goal mouth are handled elsewhere.)
        let towardSide: Double = ball.x < engine.width / 2 ? -1 : 1
        return (Vec2(towardSide * 0.7, toOwn).normalized, true)
    }

    /// If going straight to `to` would bump the ball toward our goal, go around it.
    private func routeAround(from: Vec2, to: Vec2, ball obstacle: Vec2, clearance baseClearance: Double, toOwn: Double, engine: MatchEngine) -> Vec2 {
        let seg = to - from
        let len = seg.length
        guard len > 1 else { return to }
        let dir = seg / len
        let ball = obstacle
        let clearance = baseClearance
        let rel = ball - from
        let along = rel.dot(dir)
        guard along > 0, along < len + clearance else { return to }
        let perpDist = abs(rel.x * dir.y - rel.y * dir.x)
        guard perpDist < clearance else { return to }
        // Pass on the side we're already on, unless the wall is in the way.
        var s: Double = from.x < ball.x ? -1 : 1
        if abs(from.x - ball.x) < 1 { s = ball.x < engine.width / 2 ? 1 : -1 }
        let roomOnSide = s < 0 ? ball.x - engine.paddleRadius * 2 : engine.width - ball.x - engine.paddleRadius * 2
        if roomOnSide < clearance { s = -s }
        let besideX = ball.x + s * clearance * 1.15
        // Already level with the ball and clear of it sideways: slip past on the goal side.
        if abs(from.x - ball.x) > clearance * 0.95 && (from.y - ball.y) * toOwn > -clearance * 0.4 {
            return Vec2(besideX, ball.y + toOwn * clearance)
        }
        // Otherwise first get beside the ball, level with it (slightly upfield).
        return Vec2(besideX, ball.y - toOwn * clearance * 0.25)
    }

    private func distanceToSegment(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Double {
        let ab = b - a
        let l2 = ab.lengthSquared
        guard l2 > 1e-9 else { return p.distance(to: a) }
        let t = ((p - a).dot(ab) / l2).clamped(0, 1)
        return p.distance(to: a + ab * t)
    }
}

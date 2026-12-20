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

/// Computer opponent for the top side. Based on the original Unity `AiScript`:
/// it guards its goal while the ball is in the other half and chases it when the
/// ball comes over, but it also predicts the ball's path and aims at the goal.
final class AIController {
    let side: Side
    var profile: AIProfile

    private var reactionTimer: Double = 0
    private var currentTarget: Vec2?
    private var aimOffset: Double = 0
    private var wasInOwnHalf = false

    init(side: Side = .top, profile: AIProfile) {
        self.side = side
        self.profile = profile
    }

    func update(engine: MatchEngine, dt: Double) {
        engine.setPaddleSpeed(profile.maxSpeed, for: side)

        reactionTimer -= dt
        guard reactionTimer <= 0 else {
            if let currentTarget { engine.setTarget(currentTarget, for: side) }
            return
        }
        reactionTimer = profile.reactionTime * Double.random(in: 0.7...1.3)

        let paddle = engine.paddle(side)
        let ownGoal = engine.goalCenter(of: side)
        let enemyGoal = engine.goalCenter(of: side.opponent)
        let dirToOwn: Double = side == .top ? 1 : -1 // +y for top

        // Pick the most dangerous ball: the one closest to our goal.
        let active = engine.balls.filter(\.isActive)
        guard let ball = active.min(by: { $0.position.distance(to: ownGoal) < $1.position.distance(to: ownGoal) }) else {
            let target = paddle.home
            currentTarget = target
            engine.setTarget(target, for: side)
            return
        }

        let predicted = ball.position + ball.velocity * profile.lookAhead
        // A ball sitting on the halfway line is still within reach, so treat it as ours.
        let reach = ball.radius
        let inOwnHalf = side == .top ? predicted.y >= engine.height / 2 - reach : predicted.y <= engine.height / 2 + reach

        if inOwnHalf != wasInOwnHalf {
            wasInOwnHalf = inOwnHalf
            aimOffset = Double.random(in: -1...1) * profile.aimError * paddle.radius
        }

        var target: Vec2
        if !inOwnHalf || engine.phase != .playing {
            // Defend: stay between the ball and our goal, on our home line.
            let towardBall = (predicted - ownGoal).normalized
            let guardDistance = engine.height * (0.14 + 0.06 * profile.aggression)
            target = ownGoal + towardBall * guardDistance
            target.x += aimOffset
            target.y = side == .top ? min(target.y, paddle.home.y) : max(target.y, paddle.home.y)
        } else {
            let ballIsBehindPaddle = (ball.position.y - paddle.position.y) * dirToOwn > -paddle.radius * 0.3
            if ballIsBehindPaddle {
                // Get back around the ball without knocking it into our own goal.
                let sideStep: Double = ball.position.x < engine.width / 2 ? 1 : -1
                target = Vec2(ball.position.x + sideStep * (ball.radius + paddle.radius) * 1.1,
                              ball.position.y + dirToOwn * (ball.radius + paddle.radius))
            } else {
                // Strike: approach from behind the ball along the line to the enemy goal.
                let aimPoint = Vec2(enemyGoal.x + aimOffset * 2, enemyGoal.y)
                let shotDir = (aimPoint - predicted).normalized
                let contact = predicted - shotDir * (ball.radius + paddle.radius) * 0.6
                // Charge through the ball so the shot carries pace.
                target = contact + shotDir * paddle.radius * (0.8 + profile.aggression)
            }
        }

        currentTarget = target
        engine.setTarget(target, for: side)
    }
}

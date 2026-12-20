import Foundation

/// The two sides of the pitch. `bottom` is always player one (the phone's owner),
/// `top` is either the computer or the second player.
enum Side: Int, Codable, CaseIterable, Sendable {
    case bottom
    case top

    var opponent: Side { self == .bottom ? .top : .bottom }
}

/// Everything the engine needs to know about how a match is played.
struct MatchRules: Equatable, Sendable {
    /// Goals needed to win. `nil` means the match is decided by the clock.
    var goalsToWin: Int?
    /// Match length in seconds. `nil` means no clock.
    var timeLimit: Double?
    /// Number of balls on the pitch at the same time.
    var ballCount: Int = 1
    /// Multiplier applied to the ball's speed cap after every paddle hit (1 = off).
    var speedRampPerHit: Double = 1.0
    /// When true, play continues after a goal and only the scoring ball respawns.
    var continuousPlay: Bool = false
    /// Global ball speed multiplier from settings.
    var ballSpeedScale: Double = 1.0
}

/// Tunable numbers for the simulation, expressed relative to the pitch size so
/// the game feels the same on every phone.
struct PhysicsConfig: Equatable, Sendable {
    var goalWidthFraction: Double = 0.36
    var paddleRadiusFraction: Double = 0.085
    var ballRadiusFraction: Double = 0.045
    /// Max ball speed, in pitch heights per second.
    var maxBallSpeed: Double = 1.9
    /// Fraction of velocity kept every second (air-hockey style glide).
    var ballDampingPerSecond: Double = 0.62
    /// Constant rolling friction in pitch heights per second², so a slow ball
    /// eventually comes to rest instead of creeping forever.
    var ballFriction: Double = 0.02
    var wallRestitution: Double = 0.88
    var paddleRestitution: Double = 0.92
    /// Restitution between balls (multi-ball modes).
    var ballRestitution: Double = 0.9
    /// Max paddle speed for human players, in pitch heights per second.
    var humanPaddleSpeed: Double = 9.0
    /// Extra kick added to the ball on contact, so even a resting paddle bounces it.
    var minimumKick: Double = 0.18
    /// Minimum number of physics substeps per frame. More are added automatically
    /// when paddles or balls move fast, so nothing can tunnel.
    var substeps: Int = 6
    /// Paddle hits above this fraction of the speed cap are softly compressed
    /// towards the cap, so swipe speed still matters near the top end.
    var shotSoftKnee: Double = 0.5
    /// Highest paddle speed (pitch heights per second) used for the hit impulse.
    /// Protects against finger jumps producing absurd velocities.
    var maxPaddleImpactSpeed: Double = 4.0
}

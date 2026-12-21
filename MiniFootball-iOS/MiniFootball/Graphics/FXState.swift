import CoreGraphics
import simd

/// Per-frame match state for the Metal post chain (HIGH tier).
/// GameScene writes it; PostFXRenderer reads it right after `SKRenderer.update(atTime:)` in the same frame.
///
/// Units: SCENE POINTS, origin bottom-left, y up: the scene's own coordinates, BEFORE camera shake.
/// Colours: gamma-encoded sRGB components 0...1, as stored in `RGBA`.
/// Under SpriteView (LOW / MEDIUM) nobody reads it; writing to it is harmless and cheap.
@MainActor
final class FXState {
    struct Paddle {
        var center: SIMD2<Float> = .zero
        var radius: Float = 0
        /// 0...1, 1 while a finger holds the paddle (it is drawn 8 % larger).
        var press: Float = 0
        /// Team primary colour.
        var color: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
    }

    struct Ball {
        var center: SIMD2<Float> = .zero
        /// Points per second.
        var velocity: SIMD2<Float> = .zero
        var radius: Float = 0
        /// 0 = ordinary ball, 1 = self-lit (Neon Orb, Fireball, Golden, Galaxy).
        var emissive: Float = 0
        /// Colour of the light the ball throws on the pitch.
        var color: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
        /// true when an SKShader already shades this ball as a sphere (the composite then skips its own shading).
        var shadedInScene = false
    }

    struct Shockwave {
        var center: SIMD2<Float> = .zero
        /// In `FXState.time` seconds. -100 = never.
        var startTime: Float = -100
        /// 0...1.
        var strength: Float = 0
        var color: SIMD3<Float> = SIMD3<Float>(1, 1, 1)
    }

    static let maxBalls = 3
    static let maxShockwaves = 4

    // MARK: Written by the host view, once per frame, before the scene updates
    /// Seconds since the host started presenting. Monotonic; frozen while the match is paused.
    var time: Float = 0

    // MARK: Written by GameScene.buildNodes()
    var sceneSize: SIMD2<Float> = SIMD2<Float>(390, 844)
    /// Playing area: x, y, width, height.
    var fieldRect: SIMD4<Float> = .zero
    var theme: PitchTheme = .stadium
    var ballStyle: BallStyle = .classic
    /// `UIAccessibility.isReduceMotionEnabled`: the renderer drops shockwaves and the exposure pulse.
    var reduceMotion = false

    // MARK: Written by GameScene.syncNodes(), every frame
    /// Camera position minus scene centre (the shake). The image is shifted by MINUS this.
    var cameraOffset: SIMD2<Float> = .zero
    /// Index = `Side.rawValue`.
    var paddles: [Paddle] = [Paddle(), Paddle()]
    /// Only the first `ballCount` entries are valid.
    var balls: [Ball] = Array(repeating: Ball(), count: FXState.maxBalls)
    var ballCount = 0

    // MARK: Events (GameScene.playEffects)
    private(set) var shockwaves: [Shockwave] = Array(repeating: Shockwave(), count: FXState.maxShockwaves)
    private var nextWave = 0
    /// In `time` seconds. -100 = never.
    private(set) var goalPulseStart: Float = -100
    private(set) var goalPulseColor: SIMD3<Float> = SIMD3<Float>(1, 1, 1)

    /// A ripple through the image, centred on `point` (scene points). `strength` 0...1.
    func addShockwave(at point: CGPoint, strength: Float, color: SIMD3<Float> = SIMD3<Float>(1, 1, 1)) {
        let s = min(max(strength, 0), 1)
        guard s > 0.02 else { return }
        shockwaves[nextWave] = Shockwave(center: SIMD2<Float>(Float(point.x), Float(point.y)),
                                         startTime: time, strength: s, color: color)
        nextWave = (nextWave + 1) % FXState.maxShockwaves
    }

    /// A short exposure / bloom kick in the scorer's colour.
    func goalPulse(color: SIMD3<Float>) {
        goalPulseStart = time
        goalPulseColor = color
    }

    /// Forget running events (new match, rebuilt scene).
    func resetEvents() {
        for i in shockwaves.indices { shockwaves[i] = Shockwave() }
        nextWave = 0
        goalPulseStart = -100
    }
}

extension RGBA {
    /// For `FXState` colours.
    var simd: SIMD3<Float> { SIMD3<Float>(Float(r), Float(g), Float(b)) }
}

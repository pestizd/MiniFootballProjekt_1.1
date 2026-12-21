import SpriteKit
import UIKit

extension PitchTheme {
    /// Premium pitches with live, moving surfaces.
    var isAnimated: Bool {
        switch self {
        case .galaxy, .volcano, .sakura, .ice, .synthwave, .arcade: true
        default: false
        }
    }
}

/// Live pitch effects drawn above the turf and below the players and ball.
/// Everything uses particle emitters and simple repeating actions, so the
/// cost per frame stays tiny even at 120 Hz. The whole layer pauses with the
/// match (it lives in the scene's `world` node).
@MainActor
enum PitchEffects {
    static let zPosition: CGFloat = 5

    /// `field` is the playing area in scene coordinates (origin bottom-left).
    /// `density` scales the particle birth rates and `additive` allows additive
    /// blending; both come from the scene's graphics profile. The defaults are
    /// the classic (MEDIUM) look: `nil` means `FrameRate.effectsScale` (a
    /// main-actor value cannot be written as a default argument).
    static func make(theme: PitchTheme, field f: CGRect, dot: SKTexture,
                     density requestedDensity: CGFloat? = nil, additive: Bool = true) -> SKNode? {
        guard theme.isAnimated, !UIAccessibility.isReduceMotionEnabled else { return nil }
        let root = SKNode()
        root.zPosition = zPosition
        let density = requestedDensity ?? FrameRate.effectsScale
        let glowBlend: SKBlendMode = additive ? .add : .alpha
        let center = CGPoint(x: f.midX, y: f.midY)

        switch theme {
        case .galaxy:
            // Twinkling stars.
            let stars = emitter(dot, at: center, range: CGVector(dx: f.width, dy: f.height))
            stars.particleBirthRate = 9 * density
            stars.particleLifetime = 2.6
            stars.particleLifetimeRange = 1
            stars.particleScale = 0.22
            stars.particleScaleRange = 0.15
            stars.particleColor = UIColor(red: 0.85, green: 0.85, blue: 1, alpha: 1)
            stars.particleAlphaSequence = SKKeyframeSequence(keyframeValues: [0, 0.95, 0], times: [0, 0.5, 1])
            stars.particleBlendMode = glowBlend
            root.addChild(stars)
            // Shooting stars every few seconds.
            let streak = SKSpriteNode(texture: dot)
            streak.size = CGSize(width: f.width * 0.32, height: 3)
            streak.color = .white
            streak.colorBlendFactor = 1
            streak.blendMode = glowBlend
            streak.alpha = 0
            root.addChild(streak)
            let shoot = SKAction.run { [weak streak] in
                guard let streak else { return }
                let start = CGPoint(x: CGFloat.random(in: f.minX...f.midX), y: CGFloat.random(in: f.midY...f.maxY))
                let angle = CGFloat.random(in: -0.6 ... -0.3)
                streak.position = start
                streak.zRotation = angle
                let travel = f.width * 0.7
                streak.run(.group([
                    .move(by: CGVector(dx: cos(angle) * travel, dy: sin(angle) * travel), duration: 0.7),
                    .sequence([.fadeAlpha(to: 0.9, duration: 0.12), .fadeAlpha(to: 0, duration: 0.58)]),
                ]))
            }
            root.run(.repeatForever(.sequence([.wait(forDuration: 4, withRange: 3), shoot])))

        case .volcano:
            // Lava pools pulsing under the surface.
            for (fx, fy, r) in [(0.22, 0.3, 0.55), (0.8, 0.72, 0.5), (0.6, 0.12, 0.4), (0.15, 0.85, 0.35)] {
                let glow = SKSpriteNode(texture: dot)
                glow.size = CGSize(width: f.width * r, height: f.width * r)
                glow.position = CGPoint(x: f.minX + f.width * fx, y: f.minY + f.height * fy)
                glow.color = UIColor(red: 1, green: 0.35, blue: 0.05, alpha: 1)
                glow.colorBlendFactor = 1
                glow.blendMode = glowBlend
                glow.alpha = 0.1
                let period = Double.random(in: 1.4...2.2)
                glow.run(.repeatForever(.sequence([.fadeAlpha(to: 0.28, duration: period),
                                                   .fadeAlpha(to: 0.08, duration: period)])))
                root.addChild(glow)
            }
            // Rising embers.
            let embers = emitter(dot, at: CGPoint(x: f.midX, y: f.minY + f.height * 0.5), range: CGVector(dx: f.width, dy: f.height))
            embers.particleBirthRate = 16 * density
            embers.particleLifetime = 2.8
            embers.particleLifetimeRange = 1
            embers.emissionAngle = .pi / 2
            embers.emissionAngleRange = 0.5
            embers.particleSpeed = 34
            embers.particleSpeedRange = 18
            embers.particleScale = 0.18
            embers.particleScaleRange = 0.1
            embers.particleScaleSpeed = -0.05
            embers.particleColor = UIColor(red: 1, green: 0.55, blue: 0.15, alpha: 1)
            embers.particleAlphaSequence = SKKeyframeSequence(keyframeValues: [0, 1, 0], times: [0, 0.2, 1])
            embers.particleBlendMode = glowBlend
            root.addChild(embers)

        case .sakura:
            let petals = fallingEmitter(TextureFactory.petalTexture, field: f, speed: 38, birthRate: 5 * density)
            petals.particleScale = 0.9
            petals.particleScaleRange = 0.4
            petals.particleRotationRange = .pi * 2
            petals.particleRotationSpeed = 1.4
            petals.particleColor = UIColor(red: 1, green: 0.74, blue: 0.82, alpha: 1)
            petals.particleColorBlendFactor = 1
            petals.particleAlphaSequence = SKKeyframeSequence(keyframeValues: [0, 0.9, 0.9, 0], times: [0, 0.1, 0.85, 1])
            petals.xAcceleration = 6
            root.addChild(petals)

        case .ice:
            let snow = fallingEmitter(dot, field: f, speed: 26, birthRate: 12 * density)
            snow.particleScale = 0.16
            snow.particleScaleRange = 0.1
            snow.particleColor = .white
            snow.particleAlphaSequence = SKKeyframeSequence(keyframeValues: [0, 0.85, 0.85, 0], times: [0, 0.1, 0.85, 1])
            snow.xAcceleration = -3
            root.addChild(snow)

        case .synthwave, .arcade:
            // A glowing scan beam sweeping across the pitch.
            let isArcade = theme == .arcade
            let beam = SKSpriteNode(texture: dot)
            beam.size = CGSize(width: f.width * 1.6, height: isArcade ? 26 : 70)
            beam.color = isArcade ? UIColor(red: 0.25, green: 1, blue: 0.2, alpha: 1) : UIColor(red: 1, green: 0.3, blue: 0.85, alpha: 1)
            beam.colorBlendFactor = 1
            beam.blendMode = glowBlend
            beam.alpha = isArcade ? 0.35 : 0.3
            beam.position = CGPoint(x: f.midX, y: isArcade ? f.maxY : f.minY)
            let duration = isArcade ? 2.6 : 3.6
            let sweep = SKAction.sequence([
                .move(to: CGPoint(x: f.midX, y: isArcade ? f.minY : f.maxY), duration: duration),
                .move(to: CGPoint(x: f.midX, y: isArcade ? f.maxY : f.minY), duration: 0),
            ])
            beam.run(.repeatForever(sweep))
            root.addChild(beam)
            if !isArcade {
                // Neon pulse across the whole surface.
                let pulse = SKSpriteNode(texture: dot)
                pulse.size = CGSize(width: f.width * 1.8, height: f.height * 1.3)
                pulse.position = center
                pulse.color = UIColor(red: 0.55, green: 0.2, blue: 1, alpha: 1)
                pulse.colorBlendFactor = 1
                pulse.blendMode = glowBlend
                pulse.alpha = 0.04
                pulse.run(.repeatForever(.sequence([.fadeAlpha(to: 0.16, duration: 1.1), .fadeAlpha(to: 0.04, duration: 1.1)])))
                root.addChild(pulse)
            }

        default:
            return nil
        }
        return root
    }

    private static func emitter(_ texture: SKTexture, at position: CGPoint, range: CGVector) -> SKEmitterNode {
        let e = SKEmitterNode()
        e.particleTexture = texture
        e.position = position
        e.particlePositionRange = range
        e.particleColorBlendFactor = 1
        e.particleSpeed = 0
        // Start already populated instead of filling up after kickoff.
        e.advanceSimulationTime(3)
        return e
    }

    /// Particles drifting down from the top of the pitch to the bottom.
    private static func fallingEmitter(_ texture: SKTexture, field f: CGRect, speed: CGFloat, birthRate: CGFloat) -> SKEmitterNode {
        let e = SKEmitterNode()
        e.particleTexture = texture
        e.position = CGPoint(x: f.midX, y: f.maxY + 10)
        e.particlePositionRange = CGVector(dx: f.width * 1.1, dy: 0)
        e.emissionAngle = -.pi / 2
        e.emissionAngleRange = 0.35
        e.particleSpeed = speed
        e.particleSpeedRange = speed * 0.4
        e.particleBirthRate = birthRate
        e.particleLifetime = (f.height + 20) / speed
        e.particleLifetimeRange = 2
        e.particleColorBlendFactor = 1
        e.advanceSimulationTime(Double(e.particleLifetime))
        return e
    }
}

extension TextureFactory {
    /// A soft petal shape (tinted pink by the emitter).
    static let petalTexture: SKTexture = {
        let size = CGSize(width: 14, height: 9)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: size.height / 2))
            path.addQuadCurve(to: CGPoint(x: size.width, y: size.height / 2), controlPoint: CGPoint(x: size.width / 2, y: -size.height * 0.4))
            path.addQuadCurve(to: CGPoint(x: 0, y: size.height / 2), controlPoint: CGPoint(x: size.width / 2, y: size.height * 1.4))
            UIColor.white.setFill()
            path.fill()
        }
        return SKTexture(image: image)
    }()
}

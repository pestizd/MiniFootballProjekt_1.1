import SpriteKit
import UIKit

/// Renders the match and turns touches into paddle targets. All game logic
/// lives in `MatchEngine`; this class only draws it and adds effects.
final class GameScene: SKScene {
    let controller: MatchController

    /// Safe-area insets of the hosting view, so the goals stay clear of the
    /// Dynamic Island and the home indicator.
    var safeInsets: UIEdgeInsets = .zero {
        didSet { if oldValue != safeInsets { needsLayout = true; layoutIfNeeded() } }
    }

    private var fieldRect: CGRect = .zero
    private var builtForSize: CGSize = .zero
    private var needsLayout = true
    private var lastUpdate: TimeInterval?
    private var lastMatchNumber = -1

    private let world = SKNode()
    private let cameraNode = SKCameraNode()
    private var paddleNodes: [Side: SKNode] = [:]
    private var paddleSprites: [Side: SKSpriteNode] = [:]
    private var ballNodes: [Int: BallNode] = [:]
    private var flashNode: SKSpriteNode?
    private var touchOwners: [ObjectIdentifier: Side] = [:]

    private lazy var dotTexture = SKTexture(image: TextureFactory.softDot())
    private lazy var confettiTexture = SKTexture(image: TextureFactory.confettiPiece())
    private var ballTexture: SKTexture?
    private var shadowTexture: SKTexture?

    private struct BallNode {
        let root: SKNode
        let sprite: SKSpriteNode
        let shadow: SKSpriteNode
        let trail: SKEmitterNode?
    }

    private var palette: PitchPalette { controller.theme.palette }

    init(controller: MatchController) {
        self.controller = controller
        super.init(size: CGSize(width: 390, height: 844))
        scaleMode = .resizeFill
        backgroundColor = controller.theme.palette.surround.uiColor
        anchorPoint = .zero
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMove(to view: SKView) {
        view.isMultipleTouchEnabled = true
        view.ignoresSiblingOrder = true
        if camera == nil {
            addChild(cameraNode)
            camera = cameraNode
        }
        if world.parent == nil { addChild(world) }
        layoutIfNeeded()
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        layoutIfNeeded()
    }

    // MARK: - Layout

    private func layoutIfNeeded() {
        guard size.width > 100, size.height > 100, needsLayout || size != builtForSize else { return }
        builtForSize = size
        needsLayout = false

        let sideMargin: CGFloat = 14
        let bottom = max(safeInsets.bottom, 10) + 30
        let top = max(safeInsets.top, 10) + 30
        fieldRect = CGRect(x: sideMargin, y: bottom, width: size.width - sideMargin * 2, height: size.height - bottom - top)

        controller.prepare(fieldSize: Vec2(Double(fieldRect.width), Double(fieldRect.height)))
        cameraNode.position = CGPoint(x: size.width / 2, y: size.height / 2)
        buildNodes()
    }

    private func buildNodes() {
        guard let engine = controller.engine else { return }
        world.removeAllChildren()
        paddleNodes = [:]
        paddleSprites = [:]
        ballNodes = [:]

        // Pitch.
        let uiField = CGRect(x: fieldRect.minX, y: size.height - fieldRect.maxY, width: fieldRect.width, height: fieldRect.height)
        let geometry = TextureFactory.PitchGeometry(sceneSize: size, field: uiField, goalWidth: CGFloat(engine.goalWidth))
        let pitch = SKSpriteNode(texture: SKTexture(image: TextureFactory.pitchImage(geometry, palette: palette, theme: controller.theme)))
        pitch.anchorPoint = .zero
        pitch.position = .zero
        pitch.size = size
        pitch.zPosition = 0
        world.addChild(pitch)

        // Paddles.
        let paddleDiameter = CGFloat(engine.paddleRadius * 2)
        shadowTexture = SKTexture(image: TextureFactory.shadowImage(diameter: paddleDiameter * 1.3))
        for side in Side.allCases {
            let root = SKNode()
            root.zPosition = 40

            let shadow = SKSpriteNode(texture: shadowTexture)
            shadow.size = CGSize(width: paddleDiameter * 1.25, height: paddleDiameter * 1.25)
            shadow.position = CGPoint(x: 3, y: -5)
            shadow.zPosition = -2
            root.addChild(shadow)

            if palette.glow {
                let glow = SKSpriteNode(texture: dotTexture)
                glow.size = CGSize(width: paddleDiameter * 2, height: paddleDiameter * 2)
                glow.color = controller.team(side).primary.uiColor
                glow.colorBlendFactor = 1
                glow.blendMode = .add
                glow.alpha = 0.55
                glow.zPosition = -1
                root.addChild(glow)
            }

            let sprite = SKSpriteNode(texture: SKTexture(image: TextureFactory.paddleImage(team: controller.team(side), diameter: paddleDiameter)))
            sprite.size = CGSize(width: paddleDiameter, height: paddleDiameter)
            if side == .top { sprite.zRotation = .pi }
            root.addChild(sprite)

            world.addChild(root)
            paddleNodes[side] = root
            paddleSprites[side] = sprite
        }

        // Ball texture.
        let ballDiameter = CGFloat(engine.ballRadius * 2)
        let ballTex = SKTexture(image: TextureFactory.ballImage(style: controller.ballStyle, diameter: ballDiameter,
                                                               accent: palette.accent.uiColor))
        if controller.ballStyle == .pixel { ballTex.filteringMode = .nearest }
        ballTexture = ballTex

        // Goal flash overlay.
        let flash = SKSpriteNode(color: .white, size: size)
        flash.anchorPoint = .zero
        flash.alpha = 0
        flash.zPosition = 90
        world.addChild(flash)
        flashNode = flash

        syncNodes()
    }

    private func scenePoint(_ v: Vec2) -> CGPoint {
        CGPoint(x: fieldRect.minX + CGFloat(v.x), y: fieldRect.minY + CGFloat(v.y))
    }

    private func enginePoint(_ p: CGPoint) -> Vec2 {
        Vec2(Double(p.x - fieldRect.minX), Double(p.y - fieldRect.minY))
    }

    // MARK: - Frame loop

    override func update(_ currentTime: TimeInterval) {
        defer { lastUpdate = currentTime }
        guard let last = lastUpdate, !controller.isPaused else { return }
        if controller.matchNumber != lastMatchNumber {
            lastMatchNumber = controller.matchNumber
            for node in ballNodes.values { node.root.removeFromParent() }
            ballNodes = [:]
        }
        let events = controller.tick(currentTime - last)
        syncNodes()
        playEffects(for: events)
    }

    private func syncNodes() {
        guard let engine = controller.engine else { return }

        for side in Side.allCases {
            paddleNodes[side]?.position = scenePoint(engine.paddle(side).position)
        }

        var seen = Set<Int>()
        for ball in engine.balls where ball.isActive {
            seen.insert(ball.id)
            let node = ballNodes[ball.id] ?? makeBallNode()
            if ballNodes[ball.id] == nil {
                ballNodes[ball.id] = node
                node.root.setScale(0.1)
                node.root.run(.scale(to: 1, duration: 0.25))
            }
            let p = scenePoint(ball.position)
            node.root.position = p
            node.sprite.zRotation = CGFloat(ball.rotation)
            if let trail = node.trail {
                let speedFraction = ball.velocity.length / (engine.config.maxBallSpeed * engine.height)
                trail.particleBirthRate = speedFraction > 0.12 ? CGFloat(60 + speedFraction * 180) : 0
            }
        }

        for (id, node) in ballNodes where !seen.contains(id) {
            ballNodes[id] = nil
            node.trail?.particleBirthRate = 0
            node.root.run(.sequence([.group([.fadeOut(withDuration: 0.2), .scale(to: 0.4, duration: 0.2)]), .removeFromParent()]))
        }
    }

    private func makeBallNode() -> BallNode {
        let d = CGFloat((controller.engine?.ballRadius ?? 10) * 2)
        let root = SKNode()
        root.zPosition = 30

        let shadow = SKSpriteNode(texture: shadowTexture)
        shadow.size = CGSize(width: d * 1.3, height: d * 1.3)
        shadow.position = CGPoint(x: 2, y: -4)
        shadow.zPosition = -1
        root.addChild(shadow)

        let sprite = SKSpriteNode(texture: ballTexture)
        sprite.size = CGSize(width: d, height: d)
        root.addChild(sprite)

        if controller.ballStyle == .glow || controller.ballStyle == .fire {
            let halo = SKSpriteNode(texture: dotTexture)
            halo.size = CGSize(width: d * 2.4, height: d * 2.4)
            halo.color = controller.ballStyle == .glow ? palette.accent.uiColor : controller.ballStyle.trailColor.uiColor
            halo.colorBlendFactor = 1
            halo.blendMode = .add
            halo.alpha = 0.7
            halo.zPosition = -0.5
            root.addChild(halo)
        }

        var trail: SKEmitterNode?
        if controller.trailsOn {
            let e = SKEmitterNode()
            e.particleTexture = dotTexture
            e.particleBirthRate = 0
            e.particleLifetime = 0.35
            e.particleLifetimeRange = 0.1
            let scale = d / 24 * 1.1
            e.particleScale = scale
            e.particleScaleSpeed = -scale * 2.4
            e.particleAlpha = 0.6
            e.particleAlphaSpeed = -1.7
            e.particleColor = controller.ballStyle == .glow ? palette.accent.uiColor : controller.ballStyle.trailColor.uiColor
            e.particleColorBlendFactor = 1
            e.particleBlendMode = palette.stripeA.isLight ? .alpha : .add
            e.targetNode = world
            e.zPosition = -2
            root.addChild(e)
            trail = e
        }

        world.addChild(root)
        return BallNode(root: root, sprite: sprite, shadow: shadow, trail: trail)
    }

    // MARK: - Effects

    private func playEffects(for events: [MatchEvent]) {
        guard let engine = controller.engine else { return }
        for event in events {
            switch event {
            case .paddleHit(let side, let strength):
                if let paddle = paddleNodes[side] {
                    let pulse = SKAction.sequence([.scale(to: 1 + 0.12 * strength, duration: 0.05), .scale(to: 1, duration: 0.12)])
                    paddle.run(pulse)
                    let contact = closestBall(to: paddle.position, engine: engine)
                    ring(at: contact ?? paddle.position, color: controller.team(side).primary.uiColor, strength: strength)
                }
            case .goal(let scorer):
                let goalY = scorer == .top ? fieldRect.minY : fieldRect.maxY
                let point = CGPoint(x: fieldRect.midX, y: goalY)
                let team = controller.team(scorer)
                confetti(at: point, colors: [team.primary.uiColor, team.secondary.uiColor, .white], upward: scorer == .top)
                flash(color: team.primary.uiColor)
                shake(intensity: 9)
            case .finished(let winner):
                let team = controller.team(winner)
                confetti(at: CGPoint(x: fieldRect.midX, y: fieldRect.midY), colors: [team.primary.uiColor, team.secondary.uiColor],
                         upward: true, amount: 140)
            case .postHit:
                shake(intensity: 3)
            default:
                break
            }
        }
    }

    private func closestBall(to point: CGPoint, engine: MatchEngine) -> CGPoint? {
        engine.balls.filter(\.isActive)
            .map { scenePoint($0.position) }
            .min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) }
    }

    private func ring(at point: CGPoint, color: UIColor, strength: Double) {
        let r = CGFloat(controller.engine?.ballRadius ?? 10)
        let ring = SKShapeNode(circleOfRadius: r)
        ring.strokeColor = color.withAlphaComponent(0.9)
        ring.lineWidth = 3
        ring.fillColor = .clear
        ring.glowWidth = palette.glow ? 4 : 0
        ring.position = point
        ring.zPosition = 50
        world.addChild(ring)
        let grow = SKAction.scale(to: 2.2 + CGFloat(strength) * 1.5, duration: 0.28)
        grow.timingMode = .easeOut
        ring.run(.sequence([.group([grow, .fadeOut(withDuration: 0.28)]), .removeFromParent()]))
    }

    private func confetti(at point: CGPoint, colors: [UIColor], upward: Bool, amount: Int = 70) {
        for color in colors {
            let e = SKEmitterNode()
            e.particleTexture = confettiTexture
            e.particleBirthRate = 600
            e.numParticlesToEmit = amount / max(1, colors.count) + 20
            e.particleLifetime = 1.6
            e.particleLifetimeRange = 0.5
            e.particleSpeed = 420
            e.particleSpeedRange = 220
            e.emissionAngle = upward ? .pi / 2 : -.pi / 2
            e.emissionAngleRange = .pi * 0.85
            e.yAcceleration = upward ? -520 : 520
            e.particleRotationRange = .pi * 2
            e.particleRotationSpeed = 7
            e.particleScale = 0.9
            e.particleScaleRange = 0.5
            e.particleAlphaSpeed = -0.55
            e.particleColor = color
            e.particleColorBlendFactor = 1
            e.particlePositionRange = CGVector(dx: CGFloat(controller.engine?.goalWidth ?? 100), dy: 4)
            e.position = point
            e.zPosition = 80
            world.addChild(e)
            e.run(.sequence([.wait(forDuration: 2.5), .removeFromParent()]))
        }
    }

    private func flash(color: UIColor) {
        guard let flashNode else { return }
        flashNode.color = color
        flashNode.removeAllActions()
        flashNode.alpha = 0
        flashNode.run(.sequence([.fadeAlpha(to: 0.35, duration: 0.06), .fadeAlpha(to: 0, duration: 0.5)]))
    }

    private func shake(intensity: CGFloat) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var actions: [SKAction] = []
        var amp = intensity
        for _ in 0..<6 {
            let offset = CGPoint(x: CGFloat.random(in: -amp...amp), y: CGFloat.random(in: -amp...amp))
            actions.append(.move(to: CGPoint(x: center.x + offset.x, y: center.y + offset.y), duration: 0.035))
            amp *= 0.7
        }
        actions.append(.move(to: center, duration: 0.04))
        cameraNode.removeAction(forKey: "shake")
        cameraNode.run(.sequence(actions), withKey: "shake")
    }

    // MARK: - Touches

    private func side(for point: CGPoint) -> Side {
        point.y < fieldRect.midY ? .bottom : .top
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let p = touch.location(in: self)
            let side = side(for: p)
            if side == .top && controller.isVersusCPU { continue }
            guard !touchOwners.values.contains(side) else { continue }
            touchOwners[ObjectIdentifier(touch)] = side
            controller.setTarget(enginePoint(p), for: side)
            paddleSprites[side]?.run(.scale(to: 1.08, duration: 0.08))
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let side = touchOwners[ObjectIdentifier(touch)] else { continue }
            controller.setTarget(enginePoint(touch.location(in: self)), for: side)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches)
    }

    private func release(_ touches: Set<UITouch>) {
        for touch in touches {
            if let side = touchOwners.removeValue(forKey: ObjectIdentifier(touch)) {
                paddleSprites[side]?.run(.scale(to: 1, duration: 0.1))
            }
        }
    }
}

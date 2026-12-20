import SpriteKit
import UIKit

/// Renders the match and turns touches into paddle targets. All game logic
/// lives in `MatchEngine`; this class only draws it and adds effects.
final class GameScene: SKScene {
    let controller: MatchController

    /// Safe-area insets of the hosting view, so the goals stay clear of the
    /// Dynamic Island and the home indicator. Layout is deferred to the next
    /// frame, so several changes in a row only rebuild the scene once.
    var safeInsets: UIEdgeInsets = .zero {
        didSet { if oldValue != safeInsets { needsLayout = true } }
    }

    private var fieldRect: CGRect = .zero
    /// Points per engine unit. Normally 1; differs only if the pitch was
    /// resized after kickoff (the running match is kept, not reset).
    private var fieldScale = CGSize(width: 1, height: 1)
    private var builtForSize: CGSize = .zero
    private var builtForInsets: UIEdgeInsets = .zero
    private var needsLayout = true
    private var lastUpdate: TimeInterval?
    private var lastMatchNumber = -1

    private let world = SKNode()
    private let cameraNode = SKCameraNode()
    private var paddleNodes: [Side: SKNode] = [:]
    private var paddleSprites: [Side: SKSpriteNode] = [:]
    private var ballNodes: [Int: BallNode] = [:]
    private var seenBalls = Set<Int>()
    private var flashNode: SKSpriteNode?
    private var pitchNode: SKSpriteNode?
    private var pitchKey: PitchKey?
    private var touchOwners: [Side: UITouch] = [:]

    private var ringPool: [SKSpriteNode] = []
    private var nextRing = 0
    private var confettiPool: [SKEmitterNode] = []
    private var nextConfetti = 0

    private lazy var dotTexture = SKTexture(image: TextureFactory.softDot())
    private lazy var confettiTexture = SKTexture(image: TextureFactory.confettiPiece())
    private lazy var ringTexture = SKTexture(image: TextureFactory.ringImage())
    private var ballTexture: SKTexture?
    private var shadowTexture: SKTexture?

    private struct BallNode {
        let root: SKNode
        let sprite: SKSpriteNode
        let shadow: SKSpriteNode
        let trail: SKEmitterNode?
    }

    private struct PitchKey: Equatable {
        var size: CGSize
        var field: CGRect
        var goalWidth: CGFloat
    }

    private var palette: PitchPalette { controller.theme.palette }
    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    /// Frames longer than this (app switch, debugger, a long hitch) are
    /// skipped instead of simulated, so nothing jumps on resume.
    private static let maxFrameGap: TimeInterval = 0.25
    /// Longest single step handed to the simulation.
    private static let maxStep: TimeInterval = 1.0 / 30.0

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
        lastUpdate = nil
        needsLayout = true
        Haptics.shared.prepare()
    }

    override func willMove(from view: SKView) {
        touchOwners.removeAll()
        lastFinger.removeAll()
        lastUpdate = nil
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        if size != oldSize { needsLayout = true }
    }

    // MARK: - Layout

    /// The insets used for layout: the ones set by the host, or the window's
    /// until the host has provided them (avoids building the pitch twice).
    private var effectiveInsets: UIEdgeInsets {
        if safeInsets != .zero { return safeInsets }
        return view?.window?.safeAreaInsets ?? .zero
    }

    private func layoutIfNeeded() {
        guard view != nil, size.width > 100, size.height > 100 else { return }
        let insets = effectiveInsets
        guard needsLayout || size != builtForSize || insets != builtForInsets else { return }
        needsLayout = false
        guard size != builtForSize || insets != builtForInsets || controller.engine == nil else { return }
        builtForSize = size
        builtForInsets = insets

        let sideMargin: CGFloat = 14
        let bottom = max(insets.bottom, 10) + 30
        let top = max(insets.top, 10) + 30
        fieldRect = CGRect(x: sideMargin, y: bottom, width: size.width - sideMargin * 2, height: size.height - bottom - top)

        controller.prepare(fieldSize: Vec2(Double(fieldRect.width), Double(fieldRect.height)))
        if let engine = controller.engine {
            fieldScale = CGSize(width: fieldRect.width / CGFloat(engine.width),
                                height: fieldRect.height / CGFloat(engine.height))
        }
        cameraNode.removeAction(forKey: "shake")
        cameraNode.position = CGPoint(x: size.width / 2, y: size.height / 2)
        buildNodes()
    }

    private func buildNodes() {
        guard let engine = controller.engine else { return }
        // Keep the (expensive) pitch texture if its geometry did not change.
        pitchNode?.removeFromParent()
        world.removeAllChildren()
        paddleNodes = [:]
        paddleSprites = [:]
        ballNodes = [:]
        ringPool = []
        confettiPool = []
        lastMatchNumber = controller.matchNumber

        // Pitch.
        let uiField = CGRect(x: fieldRect.minX, y: size.height - fieldRect.maxY, width: fieldRect.width, height: fieldRect.height)
        let goalWidth = CGFloat(engine.goalWidth) * fieldScale.width
        let key = PitchKey(size: size, field: uiField, goalWidth: goalWidth)
        let pitch: SKSpriteNode
        if let existing = pitchNode, pitchKey == key {
            pitch = existing
        } else {
            let geometry = TextureFactory.PitchGeometry(sceneSize: size, field: uiField, goalWidth: goalWidth)
            pitch = SKSpriteNode(texture: SKTexture(image: TextureFactory.pitchImage(geometry, palette: palette, theme: controller.theme)))
            pitch.anchorPoint = .zero
            pitch.position = .zero
            pitch.size = size
            pitch.zPosition = 0
            // Opaque full-screen background: skip blending (saves fill rate at 120 Hz).
            pitch.blendMode = .replace
            pitchNode = pitch
            pitchKey = key
        }
        world.addChild(pitch)
        if let effects = PitchEffects.make(theme: controller.theme, field: fieldRect, dot: dotTexture) {
            world.addChild(effects)
        }

        // Paddles.
        let paddleDiameter = CGFloat(engine.paddleRadius * 2) * fieldScale.width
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
            if touchOwners[side] != nil { sprite.setScale(1.08) }
            root.addChild(sprite)

            world.addChild(root)
            paddleNodes[side] = root
            paddleSprites[side] = sprite
        }

        // Ball texture.
        let ballDiameter = CGFloat(engine.ballRadius * 2) * fieldScale.width
        let ballTex = SKTexture(image: TextureFactory.ballImage(style: controller.ballStyle, diameter: ballDiameter,
                                                               accent: palette.accent.uiColor))
        if controller.ballStyle == .pixel { ballTex.filteringMode = .nearest }
        ballTexture = ballTex

        // Pooled hit ripples (replaces a new SKShapeNode per hit).
        for _ in 0..<8 {
            let ring = SKSpriteNode(texture: ringTexture)
            ring.colorBlendFactor = 1
            ring.blendMode = palette.glow ? .add : .alpha
            ring.zPosition = 50
            ring.isHidden = true
            world.addChild(ring)
            ringPool.append(ring)
        }

        // Pooled confetti emitters (a goal plus the final whistle use up to 5).
        for _ in 0..<6 {
            let e = makeConfettiEmitter()
            world.addChild(e)
            confettiPool.append(e)
        }

        // Goal flash overlay.
        let flash = SKSpriteNode(color: .white, size: size)
        flash.anchorPoint = .zero
        flash.alpha = 0
        flash.isHidden = true
        flash.zPosition = 90
        world.addChild(flash)
        flashNode = flash

        syncNodes()
    }

    private func scenePoint(_ v: Vec2) -> CGPoint {
        CGPoint(x: fieldRect.minX + CGFloat(v.x) * fieldScale.width,
                y: fieldRect.minY + CGFloat(v.y) * fieldScale.height)
    }

    private func enginePoint(_ p: CGPoint) -> Vec2 {
        Vec2(Double((p.x - fieldRect.minX) / fieldScale.width),
             Double((p.y - fieldRect.minY) / fieldScale.height))
    }

    // MARK: - Frame loop

    override func update(_ currentTime: TimeInterval) {
        layoutIfNeeded()

        let paused = controller.isPaused
        if world.isPaused != paused { world.isPaused = paused }

        // Measure the frame, ignoring gaps from pauses, backgrounding or hitches.
        let previous = lastUpdate
        lastUpdate = currentTime
        guard !paused, let previous else { return }
        let gap = currentTime - previous
        guard gap > 0, gap < Self.maxFrameGap else { return }

        if controller.matchNumber != lastMatchNumber {
            lastMatchNumber = controller.matchNumber
            for node in ballNodes.values { node.root.removeFromParent() }
            ballNodes.removeAll(keepingCapacity: true)
        }
        let events = controller.tick(min(gap, Self.maxStep))
        syncNodes()
        if !events.isEmpty { playEffects(for: events) }
    }

    private func syncNodes() {
        guard let engine = controller.engine else { return }

        for side in Side.allCases {
            paddleNodes[side]?.position = scenePoint(engine.paddle(side).position)
        }

        seenBalls.removeAll(keepingCapacity: true)
        let trailThreshold = engine.config.maxBallSpeed * engine.height
        for ball in engine.balls where ball.isActive {
            seenBalls.insert(ball.id)
            let node: BallNode
            if let existing = ballNodes[ball.id] {
                node = existing
            } else {
                node = makeBallNode()
                ballNodes[ball.id] = node
                node.root.setScale(0.1)
                node.root.run(.scale(to: 1, duration: 0.25))
            }
            node.root.position = scenePoint(ball.position)
            node.sprite.zRotation = CGFloat(ball.rotation)
            if let trail = node.trail {
                let speedFraction = ball.velocity.length / trailThreshold
                let rate = speedFraction > 0.12 ? CGFloat(60 + speedFraction * 180) : 0
                if trail.particleBirthRate != rate { trail.particleBirthRate = rate }
            }
        }

        if ballNodes.count != seenBalls.count {
            for (id, node) in ballNodes where !seenBalls.contains(id) {
                ballNodes[id] = nil
                node.trail?.particleBirthRate = 0
                node.root.run(.sequence([.group([.fadeOut(withDuration: 0.2), .scale(to: 0.4, duration: 0.2)]), .removeFromParent()]))
            }
        }
    }

    private func makeBallNode() -> BallNode {
        let d = CGFloat((controller.engine?.ballRadius ?? 10) * 2) * fieldScale.width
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

        if [.glow, .fire, .gold, .galaxy].contains(controller.ballStyle) {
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
                    paddle.run(pulse, withKey: "pulse")
                    let contact = closestBall(to: paddle.position, engine: engine)
                    ring(at: contact ?? paddle.position, color: controller.team(side).primary.uiColor, strength: strength)
                }
            case .goal(let scorer):
                let goalY = scorer == .top ? fieldRect.minY : fieldRect.maxY
                let point = CGPoint(x: fieldRect.midX, y: goalY)
                let team = controller.team(scorer)
                confetti(at: point, colors: [team.primary.uiColor, team.secondary.uiColor, .white], upward: scorer == .top)
                flash(color: team.primary.uiColor)
                shake(intensity: 7)
            case .finished(let winner):
                let team = controller.team(winner)
                confetti(at: CGPoint(x: fieldRect.midX, y: fieldRect.midY), colors: [team.primary.uiColor, team.secondary.uiColor],
                         upward: true, amount: 140)
            case .postHit:
                shake(intensity: 2.5)
            default:
                break
            }
        }
    }

    private func closestBall(to point: CGPoint, engine: MatchEngine) -> CGPoint? {
        var best: CGPoint?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for ball in engine.balls where ball.isActive {
            let p = scenePoint(ball.position)
            let d = (p.x - point.x) * (p.x - point.x) + (p.y - point.y) * (p.y - point.y)
            if d < bestDistance { bestDistance = d; best = p }
        }
        return best
    }

    private func ring(at point: CGPoint, color: UIColor, strength: Double) {
        guard !ringPool.isEmpty else { return }
        let ring = ringPool[nextRing % ringPool.count]
        nextRing += 1
        let d = CGFloat(controller.engine?.ballRadius ?? 10) * 2 * fieldScale.width
        ring.removeAllActions()
        ring.size = CGSize(width: d, height: d)
        ring.setScale(1)
        ring.color = color
        ring.alpha = 0.9
        ring.position = point
        ring.isHidden = false
        let grow = SKAction.scale(to: 2.2 + CGFloat(strength) * 1.5, duration: 0.28)
        grow.timingMode = .easeOut
        ring.run(.sequence([.group([grow, .fadeOut(withDuration: 0.28)]), .hide()]))
    }

    private func makeConfettiEmitter() -> SKEmitterNode {
        let e = SKEmitterNode()
        e.particleTexture = confettiTexture
        e.particleBirthRate = 0
        e.particleLifetime = 1.6
        e.particleLifetimeRange = 0.5
        e.particleSpeed = 420
        e.particleSpeedRange = 220
        e.emissionAngleRange = .pi * 0.85
        e.particleRotationRange = .pi * 2
        e.particleRotationSpeed = 7
        e.particleScale = 0.9
        e.particleScaleRange = 0.5
        e.particleAlphaSpeed = -0.55
        e.particleColorBlendFactor = 1
        e.zPosition = 80
        return e
    }

    private func confetti(at point: CGPoint, colors: [UIColor], upward: Bool, amount: Int = 70) {
        guard !confettiPool.isEmpty else { return }
        let goalWidth = CGFloat(controller.engine?.goalWidth ?? 100) * fieldScale.width
        for color in colors {
            let e = confettiPool[nextConfetti % confettiPool.count]
            nextConfetti += 1
            e.resetSimulation()
            e.emissionAngle = upward ? .pi / 2 : -.pi / 2
            e.yAcceleration = upward ? -520 : 520
            e.particleColor = color
            e.particlePositionRange = CGVector(dx: goalWidth, dy: 4)
            e.position = point
            e.numParticlesToEmit = amount / max(1, colors.count) + 20
            e.particleBirthRate = 600
        }
    }

    private func flash(color: UIColor) {
        guard let flashNode else { return }
        flashNode.color = color
        flashNode.removeAllActions()
        flashNode.alpha = 0
        flashNode.isHidden = false
        let peak: CGFloat = reduceMotion ? 0.15 : 0.32
        flashNode.run(.sequence([.fadeAlpha(to: peak, duration: 0.06), .fadeAlpha(to: 0, duration: 0.5), .hide()]))
    }

    private func shake(intensity: CGFloat) {
        guard !reduceMotion else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var actions: [SKAction] = []
        var amp = intensity
        for _ in 0..<6 {
            let offset = CGPoint(x: CGFloat.random(in: -amp...amp), y: CGFloat.random(in: -amp...amp))
            actions.append(.move(to: CGPoint(x: center.x + offset.x, y: center.y + offset.y), duration: 0.035))
            amp *= 0.65
        }
        actions.append(.move(to: center, duration: 0.04))
        cameraNode.removeAction(forKey: "shake")
        cameraNode.run(.sequence(actions), withKey: "shake")
    }

    // MARK: - Touches

    /// Location in scene coordinates, measured against the view so the camera
    /// shake does not move the finger's target.
    private func location(of touch: UITouch) -> CGPoint {
        guard let view else { return touch.location(in: self) }
        let p = touch.location(in: view)
        return CGPoint(x: p.x * size.width / max(view.bounds.width, 1),
                       y: size.height - p.y * size.height / max(view.bounds.height, 1))
    }

    private func side(for point: CGPoint) -> Side {
        // Against the computer the player can steer from anywhere on screen.
        if controller.isVersusCPU { return .bottom }
        return point.y < fieldRect.midY ? .bottom : .top
    }

    /// Last finger position (scene points) for each side's active drag.
    private var lastFinger: [Side: CGPoint] = [:]

    private func owner(of touch: UITouch) -> Side? {
        for (side, owned) in touchOwners where owned === touch { return side }
        return nil
    }

    /// Takes ownership of a side for this finger. Touching down never moves the
    /// player: it only starts a drag, and the player then follows the finger's
    /// movement (relative drag), so tapping somewhere can't teleport it.
    private func claim(_ touch: UITouch) {
        guard let engine = controller.engine else { return }
        let point = location(of: touch)
        let side = side(for: point)
        if let current = touchOwners[side] {
            // A stale touch (lost end event) never blocks a side.
            guard current.phase == .ended || current.phase == .cancelled else { return }
        }
        touchOwners[side] = touch
        lastFinger[side] = point
        // Stop wherever the player is right now instead of finishing an old glide.
        controller.setTarget(engine.paddle(side).position, for: side)
        paddleSprites[side]?.run(.scale(to: 1.08, duration: 0.08), withKey: "press")
    }

    /// Moves the side's target by the finger's movement since the last event.
    private func drag(_ touch: UITouch, side: Side) {
        guard let engine = controller.engine, let last = lastFinger[side] else { return }
        let point = location(of: touch)
        lastFinger[side] = point
        let dx = Double(point.x - last.x) / Double(max(fieldScale.width, 0.0001))
        let dy = Double(point.y - last.y) / Double(max(fieldScale.height, 0.0001))
        guard dx != 0 || dy != 0 else { return }
        // Start from the clamped target, so dragging past a wall and back
        // responds immediately instead of first "unwinding" the overshoot.
        let current = engine.paddle(side).target
        controller.setTarget(Vec2(current.x + dx, current.y + dy), for: side)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { claim(touch) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if let side = owner(of: touch) {
                drag(touch, side: side)
            } else {
                // A spare finger takes over a half that has been released.
                claim(touch)
            }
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
            if let side = owner(of: touch) {
                touchOwners[side] = nil
                lastFinger[side] = nil
                paddleSprites[side]?.run(.scale(to: 1, duration: 0.1), withKey: "press")
            }
        }
    }
}

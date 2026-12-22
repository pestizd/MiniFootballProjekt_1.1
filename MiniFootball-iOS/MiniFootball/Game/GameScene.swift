import SpriteKit
import UIKit
import simd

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

    /// The view that hosts the scene when it is drawn by the Metal chain
    /// (`scene.view` is nil under `SKRenderer`).
    private(set) weak var hostView: UIView?
    /// The view touches and safe-area insets are measured against.
    private var layoutHost: UIView? { hostView ?? view }

    private var fieldRect: CGRect = .zero
    /// Points per engine unit. Normally 1; differs only if the pitch was
    /// resized after kickoff (the running match is kept, not reset).
    private var fieldScale = CGSize(width: 1, height: 1)
    private var builtForSize: CGSize = .zero
    private var builtForInsets: UIEdgeInsets = .zero
    private var needsLayout = true
    /// Set by a profile change: the nodes are rebuilt even if the size did not change.
    private var needsRebuild = false
    private var lastUpdate: TimeInterval?
    private var lastMatchSerial = -1
    /// A full-resolution pitch bitmap is being drawn in the background; a placeholder is on screen.
    private var pitchTexturePending = false

    /// Number of `update(_:)` calls so far (each is followed by a rendered frame).
    private(set) var updateCount = 0
    /// A layout, a node rebuild or the final pitch texture is still outstanding, so the picture on
    /// screen is not yet the one the current profile asks for. The host must keep rendering until then.
    var hasPendingBuild: Bool { needsLayout || needsRebuild || pitchTexturePending }

    private let world = SKNode()
    private let cameraNode = SKCameraNode()
    /// Index = `Side.rawValue`.
    private var paddleNodes: [SKNode?] = [nil, nil]
    private var paddleSprites: [SKSpriteNode?] = [nil, nil]
    private var teamColors: [UIColor] = [.white, .white]
    private var teamLights: [SIMD3<Float>] = [SIMD3<Float>(1, 1, 1), SIMD3<Float>(1, 1, 1)]
    private var ballNodes: [Int: BallNode] = [:]
    private var seenBalls = Set<Int>()
    private var flashNode: SKSpriteNode?
    private var pitchNode: SKSpriteNode?
    private var pitchKey: PitchKey?
    private var linesNode: SKSpriteNode?
    /// The animated pitch decoration (`PitchEffects`), kept so a density change replaces only this node.
    private var pitchEffectsNode: SKNode?
    /// Bumped whenever a new pitch / lines texture is requested, so a stale
    /// background render is dropped after a relayout.
    private var pitchGeneration = 0
    private var linesGeneration = 0
    private var touchOwners: [Side: UITouch] = [:]

    // Centre-line fouls (two players on one phone, `controller.foulsActive`). Index = `Side.rawValue`.
    /// Every finger on the glass with the half it came down in. Empty in every other kind of match.
    private var fingers: [(touch: UITouch, home: Side)] = []
    /// The warning strips along the centre line, on each side's own half.
    private var lineWarningNodes: [SKSpriteNode?] = [nil, nil]
    /// What a strip shows: nothing, the warning (amber, pulsing), "move your finger back" after a
    /// whistle (red, steady), or both (red, pulsing: the next whistle is coming).
    private enum LineCue { case none, warning, comeBack, comeBackWarning }
    /// The countdown ring around a frozen player, and its segments in the order they go out.
    private var freezeRings: [SKNode?] = [nil, nil]
    private var freezeSegments: [[SKSpriteNode]] = [[], []]
    private var paddleGlows: [SKSpriteNode?] = [nil, nil]
    /// What is on screen, so the frame loop only touches nodes when the rule's state changes.
    private var shownCue: [LineCue] = [.none, .none]
    private var shownBlocked = [false, false]
    private var shownSegments = [0, 0]
    private var shownFouls = [0, 0]
    private static let freezeSegmentCount = 24

    // Goal-area rule (`controller.campingActive`). Index = `Side.rawValue`.
    /// The node inside each player's root that carries its size. The root keeps the hit pulse and
    /// the sprite the press, so the three scales multiply instead of fighting.
    private var paddleBodies: [SKNode?] = [nil, nil]
    /// Each side's own penalty area, lit while the rule warns (amber, pulsing) or its player is shrunk (red).
    private var areaNodes: [SKNode?] = [nil, nil]
    private enum AreaCue { case none, warning, shrunk }
    /// What is on screen, so the frame loop only touches nodes when something changed.
    private var shownAreaCue: [AreaCue] = [.none, .none]
    private var shownShrinks = [0, 0]
    private var shownPaddleScale: [CGFloat] = [1, 1]
    private static let warningColor = UIColor(red: 1, green: 0.76, blue: 0.03, alpha: 1)
    private static let foulColor = UIColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)
    private static let foulLight = SIMD3<Float>(1, 0.23, 0.19)
    /// A frozen player is multiplied with this: darker and colder.
    private static let frozenTint = UIColor(red: 0.24, green: 0.3, blue: 0.4, alpha: 1)

    private var ringPool: [SKSpriteNode] = []
    private var nextRing = 0
    private var confettiPool: [SKEmitterNode] = []
    private var nextConfetti = 0
    private var sparkPool: [SKEmitterNode] = []
    private var nextSpark = 0

    private lazy var dotTexture = SKTexture(image: TextureFactory.softDot())
    private lazy var confettiTexture = SKTexture(image: TextureFactory.confettiPiece())
    private lazy var ringTexture = SKTexture(image: TextureFactory.ringImage())
    private lazy var fadeTexture = SKTexture(image: TextureFactory.fadeStrip())
    private var ballTexture: SKTexture?
    private var shadowTexture: SKTexture?

    // Values that are constant between two `buildNodes()` calls, cached so the
    // frame loop does no colour conversion and no lookups.
    private var paddleRadius: Float = 0
    private var ballRadius: Float = 0
    private var ballEmissive: Float = 0
    private var ballLight = SIMD3<Float>(1, 1, 1)
    private var ballShadedInScene = false
    private var ballRolls = false

    // Actions that never change, built once.
    private let pressDown = SKAction.scale(to: 1.08, duration: 0.08)
    private let pressUp = SKAction.scale(to: 1, duration: 0.1)
    private let ballAppear = SKAction.scale(to: 1, duration: 0.25)
    private let ballDisappear = SKAction.sequence([.group([.fadeOut(withDuration: 0.2), .scale(to: 0.4, duration: 0.2)]),
                                                   .removeFromParent()])
    private let warningPulse = SKAction.repeatForever(.sequence([.fadeAlpha(to: 0.45, duration: 0.2),
                                                                 .fadeAlpha(to: 1, duration: 0.16)]))

    private final class BallNode {
        let root: SKNode
        let sprite: SKSpriteNode
        let trail: SKEmitterNode?
        /// HIGH: additive copy of a self-lit ball, so its core exceeds 1.0 and blooms.
        let core: SKSpriteNode?
        /// HIGH, Classic ball: the shader attribute carrying the sphere's orientation.
        let rotationValue: SKAttributeValue?
        var orientation = simd_quatf(angle: 0.6, axis: simd_normalize(SIMD3<Float>(1, 0.3, 0)))
        var lastPoint: CGPoint?

        init(root: SKNode, sprite: SKSpriteNode, trail: SKEmitterNode?, core: SKSpriteNode?, rotationValue: SKAttributeValue?) {
            self.root = root
            self.sprite = sprite
            self.trail = trail
            self.core = core
            self.rotationValue = rotationValue
        }
    }

    private struct PitchKey: Equatable {
        var size: CGSize
        var field: CGRect
        var goalWidth: CGFloat
        var theme: PitchTheme
        var detail: PitchDetail
        var scale: CGFloat?
    }

    /// Everything a pitch bitmap is drawn from, handed to a background queue.
    /// All members are plain values; the palette is only read.
    private struct PitchJob: @unchecked Sendable {
        var geometry: TextureFactory.PitchGeometry
        var palette: PitchPalette
        var theme: PitchTheme
        var detail: PitchDetail
        var scale: CGFloat?
    }

    private var palette: PitchPalette { controller.theme.palette }
    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    private static let sides: [Side] = [.bottom, .top]

    /// Frames longer than this (app switch, debugger, a long hitch) are
    /// skipped instead of simulated, so nothing jumps on resume.
    private static let maxFrameGap: TimeInterval = 0.25
    /// Longest single step handed to the simulation.
    private static let maxStep: TimeInterval = 1.0 / 30.0

    /// `false` with the DEBUG launch argument `-qaNoRoll`: the Classic ball keeps its 2D sprite on HIGH.
    private static let rollingBallAllowed: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-qaNoRoll") { return false }
        #endif
        return HighTuning.rollingBallEnabled
    }()

    /// The tier switches this scene is built with. Changing it rebuilds the nodes on the next frame.
    var profile: GraphicsProfile {
        didSet {
            guard oldValue != profile else { return }
            // Heat or Low Power Mode only thin out the pitch decoration: replace that one node and
            // leave the match on screen alone (balls, trails, confetti, a goal flash, the shake).
            var sameDensity = oldValue
            sameDensity.particleScale = profile.particleScale
            if sameDensity == profile {
                if !needsRebuild, builtForSize != .zero, controller.engine != nil { rebuildPitchEffects() }
                return
            }
            needsLayout = true
            needsRebuild = true
        }
    }
    /// Per-frame state for the Metal post chain (written every frame, read only on HIGH).
    let fx = FXState()

    init(controller: MatchController, profile: GraphicsProfile) {
        self.controller = controller
        self.profile = profile
        super.init(size: CGSize(width: 390, height: 844))
        scaleMode = .resizeFill
        backgroundColor = controller.theme.palette.surround.uiColor
        anchorPoint = .zero
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Hosting

    override func didMove(to view: SKView) {
        // Presented by a SpriteView (again): whatever the Metal host set up no longer applies.
        hostView = nil
        // Fingers that were down in the old host never report here again: no owner, drag base or
        // centre-line reach may survive the change of host. (Nothing to drop the first time.)
        dropTouches()
        if scaleMode != .resizeFill { scaleMode = .resizeFill }
        view.isMultipleTouchEnabled = true
        view.ignoresSiblingOrder = true
        prepareForPresentation()
    }

    override func willMove(from view: SKView) {
        dropTouches()
    }

    /// What a host must do before the first frame: `didMove(to:)` calls it for
    /// a SpriteView, the Metal host calls it itself (there `didMove` never fires).
    func prepareForPresentation() {
        if camera == nil {
            addChild(cameraNode)
            camera = cameraNode
        }
        if world.parent == nil { addChild(world) }
        lastUpdate = nil
        needsLayout = true
        Haptics.shared.prepare()
    }

    /// The scene is about to be drawn by `SKRenderer` inside `view` (HIGH).
    func attachToMetalHost(_ view: UIView) {
        hostView = view
        scaleMode = .fill
        prepareForPresentation()
    }

    /// The Metal host lets go; the scene can be presented by a SpriteView again.
    func detachFromMetalHost() {
        hostView = nil
        scaleMode = .resizeFill
        dropTouches()
    }

    /// A finger is steering a player right now. The Metal host asks before it lets go in mid-play:
    /// those fingers stay bound to the view that goes away and steer nothing until they are lifted.
    var hasSteeringFinger: Bool {
        touchOwners.values.contains { $0.phase != .ended && $0.phase != .cancelled }
    }

    private func dropTouches() {
        // Nobody presses a player down any more.
        for side in touchOwners.keys { paddleSprites[side.rawValue]?.run(pressUp, withKey: "press") }
        fingers.removeAll()
        touchOwners.removeAll()
        lastFinger.removeAll()
        dragTarget.removeAll()
        lastUpdate = nil
        // Nobody steers any more: no finger is over the line.
        reportFingerReach()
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
        return layoutHost?.window?.safeAreaInsets ?? .zero
    }

    private func layoutIfNeeded() {
        guard layoutHost != nil, size.width > 100, size.height > 100 else { return }
        let insets = effectiveInsets
        guard needsLayout || size != builtForSize || insets != builtForInsets else { return }
        needsLayout = false
        guard size != builtForSize || insets != builtForInsets || controller.engine == nil || needsRebuild else { return }
        // Only the profile changed, in the middle of a match: the balls on the pitch are not new.
        let profileOnly = needsRebuild && size == builtForSize && insets == builtForInsets
            && controller.engine != nil && lastMatchSerial == controller.matchSerial
        needsRebuild = false
        builtForSize = size
        builtForInsets = insets

        let sideMargin = PitchLayout.sideMargin
        let bottom = PitchLayout.bottomMargin(safeBottom: insets.bottom)
        let top = PitchLayout.topMargin(safeTop: insets.top)
        fieldRect = CGRect(x: sideMargin, y: bottom, width: size.width - sideMargin * 2, height: size.height - bottom - top)

        // Nearby: both phones lay out a pitch of the same shape, centred in the native one.
        if let aspect = controller.fieldAspect.map({ CGFloat($0) }), aspect > 0, fieldRect.width > 0, fieldRect.height > 0 {
            if fieldRect.height / fieldRect.width > aspect {
                let height = fieldRect.width * aspect
                fieldRect = CGRect(x: fieldRect.minX, y: fieldRect.midY - height / 2, width: fieldRect.width, height: height)
            } else {
                let width = fieldRect.height / aspect
                fieldRect = CGRect(x: fieldRect.midX - width / 2, y: fieldRect.minY, width: width, height: fieldRect.height)
            }
        }

        controller.prepare(fieldSize: Vec2(Double(fieldRect.width), Double(fieldRect.height)))
        if let engine = controller.engine {
            fieldScale = CGSize(width: fieldRect.width / CGFloat(engine.width),
                                height: fieldRect.height / CGFloat(engine.height))
        }
        cameraNode.removeAction(forKey: "shake")
        cameraNode.position = CGPoint(x: size.width / 2, y: size.height / 2)
        buildNodes(keepBallScale: profileOnly)
    }

    /// `keepBallScale`: the balls come back at full size, without the spawn animation.
    private func buildNodes(keepBallScale: Bool = false) {
        guard let engine = controller.engine else { return }
        // Keep the (expensive) pitch texture if its geometry did not change.
        pitchNode?.removeFromParent()
        world.removeAllChildren()
        paddleNodes = [nil, nil]
        paddleSprites = [nil, nil]
        paddleBodies = [nil, nil]
        areaNodes = [nil, nil]
        ballNodes = [:]
        ringPool = []
        confettiPool = []
        sparkPool = []
        lineWarningNodes = [nil, nil]
        freezeRings = [nil, nil]
        freezeSegments = [[], []]
        paddleGlows = [nil, nil]
        linesNode = nil
        pitchEffectsNode = nil
        lastMatchSerial = controller.matchSerial

        // Pitch.
        let uiField = CGRect(x: fieldRect.minX, y: size.height - fieldRect.maxY, width: fieldRect.width, height: fieldRect.height)
        let goalWidth = CGFloat(engine.goalWidth) * fieldScale.width
        let screenScale = layoutHost?.window?.screen.scale ?? layoutHost?.traitCollection.displayScale ?? 3
        let pitchScale: CGFloat? = profile.pitchScaleCap < screenScale ? profile.pitchScaleCap : nil
        let geometry = TextureFactory.PitchGeometry(sceneSize: size, field: uiField, goalWidth: goalWidth)
        let key = PitchKey(size: size, field: uiField, goalWidth: goalWidth, theme: controller.theme,
                           detail: profile.pitchDetail, scale: pitchScale)
        let pitch: SKSpriteNode
        if let existing = pitchNode, pitchKey == key {
            pitch = existing
        } else {
            pitch = SKSpriteNode(texture: pitchTexture(PitchJob(geometry: geometry, palette: palette, theme: controller.theme,
                                                                detail: profile.pitchDetail, scale: pitchScale)))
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

        // HIGH: the markings once more, additively, so glowing lines exceed 1.0 and bloom.
        if palette.glow && profile.postFX {
            let lines = SKSpriteNode(color: .clear, size: size)
            lines.anchorPoint = .zero
            lines.position = .zero
            lines.zPosition = 1
            lines.blendMode = .add
            lines.alpha = HighTuning.emissiveLinesAlpha
            lines.isHidden = true
            world.addChild(lines)
            linesNode = lines
            loadLinesTexture(geometry)
        }

        rebuildPitchEffects()

        // Paddles.
        let paddleDiameter = CGFloat(engine.paddleRadius * 2) * fieldScale.width
        paddleRadius = Float(paddleDiameter / 2)
        if profile.spriteShadows {
            let shadowDiameter = paddleDiameter * 1.3
            shadowTexture = SceneTextureCache.texture(for: SceneTextureCache.shadowKey(diameter: shadowDiameter)) {
                SKTexture(image: TextureFactory.shadowImage(diameter: shadowDiameter))
            }
        } else {
            shadowTexture = nil
        }
        for side in Self.sides {
            let team = controller.team(side)
            let teamColor = team.primary.uiColor
            teamColors[side.rawValue] = teamColor
            teamLights[side.rawValue] = team.primary.simd

            let root = SKNode()
            root.zPosition = 40
            // Everything that shrinks with the player (goal-area rule) hangs from the body.
            let body = SKNode()
            let scale = CGFloat(engine.paddle(side).radius / max(engine.paddleRadius, 1e-6))
            body.setScale(scale)
            shownPaddleScale[side.rawValue] = scale
            root.addChild(body)

            if profile.spriteShadows {
                let shadow = SKSpriteNode(texture: shadowTexture)
                shadow.size = CGSize(width: paddleDiameter * 1.25, height: paddleDiameter * 1.25)
                shadow.position = CGPoint(x: 3, y: -5)
                shadow.zPosition = -2
                body.addChild(shadow)
            }

            if palette.glow && profile.glowSprites {
                let glow = SKSpriteNode(texture: dotTexture)
                glow.size = CGSize(width: paddleDiameter * 2, height: paddleDiameter * 2)
                glow.color = teamColor
                glow.colorBlendFactor = 1
                glow.blendMode = .add
                glow.alpha = 0.55
                glow.zPosition = -1
                body.addChild(glow)
                paddleGlows[side.rawValue] = glow
            }

            let paddleTexture = SceneTextureCache.texture(for: SceneTextureCache.paddleKey(team: team, diameter: paddleDiameter)) {
                SKTexture(image: TextureFactory.paddleImage(team: team, diameter: paddleDiameter))
            }
            let sprite = SKSpriteNode(texture: paddleTexture)
            sprite.size = CGSize(width: paddleDiameter, height: paddleDiameter)
            if side == .top { sprite.zRotation = .pi }
            if touchOwners[side] != nil { sprite.setScale(1.08) }
            body.addChild(sprite)

            world.addChild(root)
            paddleNodes[side.rawValue] = root
            paddleSprites[side.rawValue] = sprite
            paddleBodies[side.rawValue] = body
        }
        if controller.foulsActive { buildFoulNodes(paddleDiameter: paddleDiameter) }
        if controller.campingActive { buildAreaNodes(engine) }

        // Ball texture.
        let ballStyle = controller.ballStyle
        let ballDiameter = CGFloat(engine.ballRadius * 2) * fieldScale.width
        let accent = palette.accent
        let ballTex = SceneTextureCache.texture(for: SceneTextureCache.ballKey(style: ballStyle, diameter: ballDiameter, accent: accent)) {
            SKTexture(image: TextureFactory.ballImage(style: ballStyle, diameter: ballDiameter, accent: accent.uiColor))
        }
        if ballStyle == .pixel { ballTex.filteringMode = .nearest }
        ballTexture = ballTex
        ballRadius = Float(ballDiameter / 2)
        ballEmissive = Self.isSelfLit(ballStyle) ? 1 : 0
        ballLight = ballStyle == .glow ? accent.simd : ballStyle.trailColor.simd
        ballRolls = profile.rollingBall && ballStyle == .classic && Self.rollingBallAllowed
        ballShadedInScene = ballRolls || ballStyle == .pixel

        // Pooled hit ripples (replaces a new SKShapeNode per hit).
        for _ in 0..<8 {
            let ring = SKSpriteNode(texture: ringTexture)
            ring.colorBlendFactor = 1
            ring.blendMode = palette.glow && profile.additive ? .add : .alpha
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

        // HIGH: pooled spark bursts for wall and post hits.
        if profile.impactSparks {
            for _ in 0..<4 {
                let e = makeSparkEmitter()
                world.addChild(e)
                sparkPool.append(e)
            }
        }

        // Goal flash overlay.
        let flash = SKSpriteNode(color: .white, size: size)
        flash.anchorPoint = .zero
        flash.alpha = 0
        flash.isHidden = true
        flash.zPosition = 90
        world.addChild(flash)
        flashNode = flash

        // Static inputs of the Metal post chain.
        fx.sceneSize = SIMD2<Float>(Float(size.width), Float(size.height))
        fx.fieldRect = SIMD4<Float>(Float(fieldRect.minX), Float(fieldRect.minY), Float(fieldRect.width), Float(fieldRect.height))
        fx.theme = controller.theme
        fx.ballStyle = ballStyle
        fx.reduceMotion = reduceMotion

        syncNodes(animateNewBalls: !keepBallScale)
    }

    /// Two players on one phone: the centre-line warning strips and the countdown rings of frozen
    /// players, all hidden until `syncFoulVisuals()` needs them. Flat sprites only; on LOW the strip
    /// has no fade.
    private func buildFoulNodes(paddleDiameter: CGFloat) {
        let flat = profile.quality == .low
        // The countdown ring has to read on ice and snow as well as on grass and neon.
        let ringColor: UIColor = palette.stripeA.isLight ? UIColor(red: 0.1, green: 0.16, blue: 0.3, alpha: 1) : .white
        for side in Self.sides {
            let i = side.rawValue
            // The strip lies on the offender's own half, along the centre line.
            let strip: SKSpriteNode
            if flat {
                strip = SKSpriteNode(color: Self.warningColor, size: CGSize(width: fieldRect.width, height: 7))
            } else {
                strip = SKSpriteNode(texture: fadeTexture, color: Self.warningColor,
                                     size: CGSize(width: fieldRect.width, height: 46))
                strip.colorBlendFactor = 1
                let core = SKSpriteNode(color: Self.warningColor, size: CGSize(width: fieldRect.width, height: 4))
                core.anchorPoint = CGPoint(x: 0.5, y: 1)
                core.zPosition = 0.1
                strip.addChild(core)
            }
            strip.anchorPoint = CGPoint(x: 0.5, y: 1)
            strip.position = CGPoint(x: fieldRect.midX, y: fieldRect.midY)
            if side == .top { strip.yScale = -1 }
            strip.zPosition = 6
            strip.isHidden = true
            world.addChild(strip)
            lineWarningNodes[i] = strip

            // The ring empties clockwise from twelve o'clock, as its own player sees it.
            let ring = SKNode()
            ring.zPosition = 2
            ring.isHidden = true
            if side == .top { ring.zRotation = .pi }
            let radius = paddleDiameter / 2 + 7
            let count = Self.freezeSegmentCount
            let segmentSize = CGSize(width: 2 * .pi * radius / CGFloat(count) * 0.62, height: 3.5)
            var segments: [SKSpriteNode] = []
            segments.reserveCapacity(count)
            for n in 0..<count {
                let angle = .pi / 2 - 2 * .pi * (CGFloat(n) + 0.5) / CGFloat(count)
                let segment = SKSpriteNode(color: ringColor, size: segmentSize)
                segment.position = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
                segment.zRotation = angle + .pi / 2
                ring.addChild(segment)
                segments.append(segment)
            }
            // On the body: a shrunk player's ring stays snug around it.
            (paddleBodies[i] ?? paddleNodes[i])?.addChild(ring)
            freezeRings[i] = ring
            freezeSegments[i] = segments

            // Nothing is shown yet; a foul that was whistled before a rebuild is not played again.
            shownCue[i] = .none
            shownBlocked[i] = false
            shownSegments[i] = -1
            shownFouls[i] = controller.fouls.foulCount(side)
        }
    }

    /// Brings the centre-line nodes in line with the rule's state. Called every frame; it only
    /// touches a node when something changed.
    private func syncFoulVisuals() {
        let fouls = controller.fouls
        // After the final whistle nobody is asked back any more.
        var matchOver = false
        if case .finished? = controller.engine?.phase { matchOver = true }
        for i in 0..<2 {
            let side = Self.sides[i]

            // Whistled and still over the line: the strip stays lit, steady and red, until the finger
            // is back. It pulses whenever time is being counted towards the (next) whistle.
            let warning = fouls.isWarning(side)
            let cue: LineCue = matchOver ? .none
                : fouls.needsReturn(side) ? (warning ? .comeBackWarning : .comeBack)
                : (warning ? .warning : .none)
            if cue != shownCue[i] {
                shownCue[i] = cue
                if let strip = lineWarningNodes[i] {
                    let color = cue == .warning ? Self.warningColor : Self.foulColor
                    strip.color = color
                    for case let core as SKSpriteNode in strip.children { core.color = color }
                    strip.removeAllActions()
                    strip.alpha = 1
                    strip.isHidden = cue == .none
                    if (cue == .warning || cue == .comeBackWarning) && !reduceMotion { strip.run(warningPulse) }
                }
            }

            let blocked = fouls.isBlocked(side)
            if blocked != shownBlocked[i] {
                shownBlocked[i] = blocked
                if let sprite = paddleSprites[i] {
                    sprite.color = Self.frozenTint
                    sprite.colorBlendFactor = blocked ? 0.78 : 0
                }
                paddleGlows[i]?.alpha = blocked ? 0.12 : 0.55
            }

            let count = Self.freezeSegmentCount
            let lit = fouls.isFrozen(side) ? min(count, Int((fouls.freezeFraction(side) * Double(count)).rounded(.up))) : 0
            if lit != shownSegments[i] {
                shownSegments[i] = lit
                freezeRings[i]?.isHidden = lit == 0
                let segments = freezeSegments[i]
                for n in 0..<segments.count { segments[n].isHidden = n < count - lit }
            }

            let whistled = fouls.foulCount(side)
            if whistled != shownFouls[i] {
                if whistled > shownFouls[i], let paddle = paddleNodes[i] {
                    ring(at: paddle.position, color: Self.foulColor, strength: 0.9)
                    if profile.postFX { fx.addShockwave(at: paddle.position, strength: 0.4, color: Self.foulLight) }
                }
                shownFouls[i] = whistled
            }
        }
    }

    /// The goal-area rule: a highlight over each side's own penalty area (a faint fill and its three
    /// lines on the pitch), hidden until `syncAreaVisuals()` needs it. Flat sprites only.
    private func buildAreaNodes(_ engine: MatchEngine) {
        let flat = profile.quality == .low
        for side in Self.sides {
            let i = side.rawValue
            let area = engine.penaltyArea(of: side)
            let low = scenePoint(Vec2(area.minX, area.minY))
            let high = scenePoint(Vec2(area.maxX, area.maxY))
            let rect = CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
            let node = SKNode()
            node.zPosition = 5
            node.isHidden = true

            let fill = SKSpriteNode(color: Self.warningColor, size: rect.size)
            fill.position = CGPoint(x: rect.midX, y: rect.midY)
            fill.alpha = flat ? 0.14 : 0.18
            node.addChild(fill)
            // The front line, then the two side lines (the fourth side is the goal line).
            let t: CGFloat = 4
            let frontY = side == .bottom ? rect.maxY : rect.minY
            let lines = [
                (CGPoint(x: rect.midX, y: frontY), CGSize(width: rect.width + t, height: t)),
                (CGPoint(x: rect.minX, y: rect.midY), CGSize(width: t, height: rect.height)),
                (CGPoint(x: rect.maxX, y: rect.midY), CGSize(width: t, height: rect.height)),
            ]
            for (position, size) in lines {
                let line = SKSpriteNode(color: Self.warningColor, size: size)
                line.position = position
                line.zPosition = 0.1
                node.addChild(line)
            }
            world.addChild(node)
            areaNodes[i] = node
            // Nothing is shown yet; a shrink from before a rebuild is not played again.
            shownAreaCue[i] = .none
            shownShrinks[i] = controller.camping.shrinkCount(side)
        }
    }

    /// Brings the penalty-area highlights in line with the goal-area rule. Called every frame; it
    /// only touches a node when something changed.
    private func syncAreaVisuals() {
        let camping = controller.camping
        var matchOver = false
        if case .finished? = controller.engine?.phase { matchOver = true }
        for i in 0..<2 {
            let side = Self.sides[i]
            let cue: AreaCue = matchOver ? .none : camping.isShrunk(side) ? .shrunk : camping.isWarning(side) ? .warning : .none
            if cue != shownAreaCue[i] {
                shownAreaCue[i] = cue
                if let node = areaNodes[i] {
                    let color = cue == .shrunk ? Self.foulColor : Self.warningColor
                    for case let sprite as SKSpriteNode in node.children { sprite.color = color }
                    node.removeAllActions()
                    node.alpha = 1
                    node.isHidden = cue == .none
                    if cue == .warning && !reduceMotion { node.run(warningPulse) }
                }
            }
            let shrinks = camping.shrinkCount(side)
            if shrinks != shownShrinks[i] {
                if shrinks > shownShrinks[i], let paddle = paddleNodes[i] {
                    ring(at: paddle.position, color: Self.foulColor, strength: 0.7)
                    if profile.postFX { fx.addShockwave(at: paddle.position, strength: 0.35, color: Self.foulLight) }
                }
                shownShrinks[i] = shrinks
            }
        }
    }

    /// (Re)creates the animated pitch decoration for the current profile.
    private func rebuildPitchEffects() {
        pitchEffectsNode?.removeFromParent()
        pitchEffectsNode = nil
        guard profile.liveEffects,
              let effects = PitchEffects.make(theme: controller.theme, field: fieldRect, dot: dotTexture,
                                              density: profile.particleScale, additive: profile.additive) else { return }
        world.addChild(effects)
        pitchEffectsNode = effects
    }

    private static func isSelfLit(_ style: BallStyle) -> Bool {
        style == .glow || style == .fire || style == .gold || style == .galaxy
    }

    // MARK: - Pitch textures

    /// The pitch texture for `job`: from the cache, or a low-resolution
    /// placeholder that is replaced as soon as the real bitmap has been drawn
    /// on a background queue (this keeps the first frame free of a long hitch).
    private func pitchTexture(_ job: PitchJob) -> SKTexture {
        pitchGeneration += 1
        let key = SceneTextureCache.pitchKey(kind: "pitch", theme: job.theme, geometry: job.geometry,
                                             detail: job.detail, scale: job.scale)
        if let cached = SceneTextureCache.texture(for: key) {
            pitchTexturePending = false
            return cached
        }

        pitchTexturePending = true
        let placeholder = SKTexture(image: TextureFactory.pitchImage(job.geometry, palette: job.palette, theme: job.theme,
                                                                     detail: job.detail, scale: 1))
        let generation = pitchGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = TextureFactory.pitchImage(job.geometry, palette: job.palette, theme: job.theme,
                                                  detail: job.detail, scale: job.scale)
            DispatchQueue.main.async { [weak self] in
                let texture = SKTexture(image: image)
                SceneTextureCache.store(texture, for: key, cost: GameScene.byteCount(of: image))
                guard let self, self.pitchGeneration == generation else { return }
                self.pitchTexturePending = false
                self.pitchNode?.texture = texture
            }
        }
        return placeholder
    }

    /// HIGH: fills `linesNode` with the markings-only bitmap (hidden until it is ready).
    private func loadLinesTexture(_ geometry: TextureFactory.PitchGeometry) {
        linesGeneration += 1
        let key = SceneTextureCache.pitchKey(kind: "lines", theme: controller.theme, geometry: geometry,
                                             detail: .classic, scale: nil)
        if let cached = SceneTextureCache.texture(for: key) {
            linesNode?.texture = cached
            linesNode?.isHidden = false
            return
        }
        let generation = linesGeneration
        let job = PitchJob(geometry: geometry, palette: palette, theme: controller.theme, detail: .classic, scale: nil)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = TextureFactory.pitchLinesImage(job.geometry, palette: job.palette, theme: job.theme)
            DispatchQueue.main.async { [weak self] in
                let texture = SKTexture(image: image)
                SceneTextureCache.store(texture, for: key, cost: GameScene.byteCount(of: image))
                guard let self, self.linesGeneration == generation, let lines = self.linesNode else { return }
                lines.texture = texture
                lines.isHidden = false
            }
        }
    }

    private static func byteCount(of image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return cg.bytesPerRow * cg.height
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
        updateCount &+= 1
        layoutIfNeeded()

        // The unobserved mirror: reading it does not touch the observation registrar.
        let paused = controller.isPausedNow
        if world.isPaused != paused { world.isPaused = paused }

        // Measure the frame, ignoring gaps from pauses, backgrounding or hitches.
        let previous = lastUpdate
        lastUpdate = currentTime
        guard !paused, let previous else { return }
        let gap = currentTime - previous
        guard gap > 0, gap < Self.maxFrameGap else { return }

        if controller.matchSerial != lastMatchSerial {
            lastMatchSerial = controller.matchSerial
            for node in ballNodes.values { node.root.removeFromParent() }
            ballNodes.removeAll(keepingCapacity: true)
            fx.resetEvents()
        }
        // The controller turns the frame time into fixed 120 Hz ticks.
        let events = controller.tick(min(gap, Self.maxStep))
        syncNodes()
        if !events.isEmpty { playEffects(for: events) }
    }

    /// The Metal host calls this right after `SKRenderer.update(atTime:)`: the actions of this frame
    /// (camera shake) have run by then, so the post chain gets the camera the image is rendered with.
    func refreshFXAfterActions() {
        fx.cameraOffset = SIMD2<Float>(Float(cameraNode.position.x - size.width / 2),
                                       Float(cameraNode.position.y - size.height / 2))
        // The post chain shades a disc of the radius the paddle is drawn with: the hit pulse scales
        // the root, the goal-area rule the body, the press the sprite. The renderer multiplies by (1 + 0.08 * press) again,
        // hence the division; with a smaller disc the enlarged rim would be shaded as pitch.
        for i in 0..<2 {
            let drawn = Float((paddleNodes[i]?.xScale ?? 1) * (paddleBodies[i]?.xScale ?? 1) * (paddleSprites[i]?.xScale ?? 1))
            fx.paddles[i].radius = paddleRadius * drawn / (1 + 0.08 * min(max(fx.paddles[i].press, 0), 1))
        }
    }

    /// `animateNewBalls`: false when the nodes are only rebuilt (the balls were already on the pitch).
    private func syncNodes(animateNewBalls: Bool = true) {
        guard let engine = controller.engine else { return }

        for i in 0..<2 {
            let side = Self.sides[i]
            let p = scenePoint(controller.renderPosition(of: side))
            paddleNodes[i]?.position = p
            // The size the engine plays with (goal-area rule).
            let scale = CGFloat(engine.paddle(side).radius / max(engine.paddleRadius, 1e-6))
            if abs(scale - shownPaddleScale[i]) > 0.0005 {
                shownPaddleScale[i] = scale
                paddleBodies[i]?.setScale(scale)
            }
            fx.paddles[i].center = SIMD2<Float>(Float(p.x), Float(p.y))
            fx.paddles[i].press = touchOwners[side] != nil ? 1 : 0
            // A frozen player (centre-line foul) hardly lights the pitch around it.
            fx.paddles[i].color = shownBlocked[i] ? teamLights[i] * 0.25 : teamLights[i]
        }
        // After `press`: the paddle radius depends on it.
        refreshFXAfterActions()
        if controller.foulsActive { syncFoulVisuals() }
        if controller.campingActive { syncAreaVisuals() }

        seenBalls.removeAll(keepingCapacity: true)
        let trailThreshold = engine.config.maxBallSpeed * engine.height
        var fxBalls = 0
        // The ball's place gives the toss away: it only appears once the coin has landed and gone.
        let tossShowing = controller.coinToss != nil
        for ball in engine.balls where ball.isActive && !tossShowing {
            seenBalls.insert(ball.id)
            let node: BallNode
            if let existing = ballNodes[ball.id] {
                node = existing
            } else {
                node = makeBallNode()
                ballNodes[ball.id] = node
                if animateNewBalls {
                    node.root.setScale(0.1)
                    node.root.run(ballAppear)
                }
            }
            let p = scenePoint(controller.renderPosition(of: ball))
            node.root.position = p
            if let rotationValue = node.rotationValue {
                roll(node, to: p, attribute: rotationValue)
            } else {
                let rotation = CGFloat(ball.rotation)
                node.sprite.zRotation = rotation
                node.core?.zRotation = rotation
            }
            if let trail = node.trail {
                let speedFraction = ball.velocity.length / trailThreshold
                let rate = speedFraction > 0.12 ? CGFloat(60 + speedFraction * 180) : 0
                if trail.particleBirthRate != rate { trail.particleBirthRate = rate }
            }
            if fxBalls < FXState.maxBalls {
                fx.balls[fxBalls] = FXState.Ball(center: SIMD2<Float>(Float(p.x), Float(p.y)),
                                                 velocity: SIMD2<Float>(Float(ball.velocity.x) * Float(fieldScale.width),
                                                                        Float(ball.velocity.y) * Float(fieldScale.height)),
                                                 // The post chain shades a disc of this radius: follow the
                                                 // appear animation, or a full-size ghost shows around the dot.
                                                 radius: ballRadius * Float(node.root.xScale),
                                                 emissive: ballEmissive, color: ballLight,
                                                 shadedInScene: ballShadedInScene)
                fxBalls += 1
            }
        }
        fx.ballCount = fxBalls

        if ballNodes.count != seenBalls.count {
            for (id, node) in ballNodes where !seenBalls.contains(id) {
                ballNodes[id] = nil
                node.trail?.particleBirthRate = 0
                node.root.run(ballDisappear)
            }
        }
    }

    /// Turns the rolling ball by the distance it travelled since the last frame.
    private func roll(_ node: BallNode, to point: CGPoint, attribute: SKAttributeValue) {
        defer { node.lastPoint = point }
        guard let last = node.lastPoint, ballRadius > 0 else { return }
        let d = SIMD2<Float>(Float(point.x - last.x), Float(point.y - last.y))
        let distance = simd_length(d)
        guard distance > 0.01 else { return }
        // Rolling without slipping: the axis lies in the pitch, at right angles to the movement.
        let axis = SIMD3<Float>(-d.y / distance, d.x / distance, 0)
        let turn = simd_quatf(angle: min(distance / ballRadius, HighTuning.maxRollPerFrame), axis: axis)
        node.orientation = simd_normalize(turn * node.orientation)
        attribute.vectorFloat4Value = HighMaterials.rotationAttribute(node.orientation)
        node.sprite.setValue(attribute, forAttribute: "a_rot")
    }

    private func makeBallNode() -> BallNode {
        let d = CGFloat((controller.engine?.ballRadius ?? 10) * 2) * fieldScale.width
        let style = controller.ballStyle
        let root = SKNode()
        root.zPosition = 30

        if profile.spriteShadows {
            let shadow = SKSpriteNode(texture: shadowTexture)
            shadow.size = CGSize(width: d * 1.3, height: d * 1.3)
            shadow.position = CGPoint(x: 2, y: -4)
            shadow.zPosition = -1
            root.addChild(shadow)
        }

        let sprite = SKSpriteNode(texture: ballTexture)
        sprite.size = CGSize(width: d, height: d)
        root.addChild(sprite)

        // HIGH, Classic ball: a lit sphere that really rolls.
        var rotationValue: SKAttributeValue?
        if ballRolls {
            sprite.shader = HighMaterials.rollingBallShader(for: controller.theme)
            rotationValue = SKAttributeValue(vectorFloat4: SIMD4<Float>(0, 0, 0, 1))
        }

        let selfLit = Self.isSelfLit(style)
        if selfLit && profile.glowSprites {
            let halo = SKSpriteNode(texture: dotTexture)
            halo.size = CGSize(width: d * 2.4, height: d * 2.4)
            halo.color = style == .glow ? palette.accent.uiColor : style.trailColor.uiColor
            halo.colorBlendFactor = 1
            halo.blendMode = .add
            halo.alpha = 0.7
            halo.zPosition = -0.5
            root.addChild(halo)
        }

        // HIGH: the ball once more, additively, so a self-lit ball is brighter than white and blooms.
        var core: SKSpriteNode?
        if selfLit && profile.postFX {
            let c = SKSpriteNode(texture: ballTexture)
            c.size = CGSize(width: d, height: d)
            c.blendMode = .add
            c.alpha = HighTuning.emissiveCoreAlpha
            c.zPosition = 0.1
            root.addChild(c)
            core = c
        }

        var trail: SKEmitterNode?
        if controller.trailsOn && profile.trails {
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
            e.particleColor = style == .glow ? palette.accent.uiColor : style.trailColor.uiColor
            e.particleColorBlendFactor = 1
            e.particleBlendMode = profile.additive && !palette.stripeA.isLight ? .add : .alpha
            e.targetNode = world
            e.zPosition = -2
            root.addChild(e)
            trail = e
        }

        world.addChild(root)
        let node = BallNode(root: root, sprite: sprite, trail: trail, core: core, rotationValue: rotationValue)
        if let rotationValue {
            rotationValue.vectorFloat4Value = HighMaterials.rotationAttribute(node.orientation)
            sprite.setValue(rotationValue, forAttribute: "a_rot")
        }
        return node
    }

    // MARK: - Effects

    private func playEffects(for events: [MatchEvent]) {
        guard let engine = controller.engine else { return }
        for event in events {
            switch event {
            case .paddleHit(let side, let strength):
                if let paddle = paddleNodes[side.rawValue] {
                    let pulse = SKAction.sequence([.scale(to: 1 + 0.12 * strength, duration: 0.05), .scale(to: 1, duration: 0.12)])
                    paddle.run(pulse, withKey: "pulse")
                    let contact = closestBall(to: paddle.position, engine: engine) ?? paddle.position
                    ring(at: contact, color: teamColors[side.rawValue], strength: strength)
                    if profile.postFX {
                        fx.addShockwave(at: contact, strength: Float(0.25 + 0.6 * strength), color: teamLights[side.rawValue])
                    }
                }
            case .wallHit(let strength):
                // MEDIUM and LOW: nothing, as before.
                guard strength > 0.25, profile.impactSparks || profile.postFX,
                      let hit = edgeContact(engine: engine) else { break }
                if profile.impactSparks { sparks(at: hit.point, normal: hit.normal, strength: strength) }
                if profile.postFX && strength > 0.5 {
                    fx.addShockwave(at: hit.point, strength: Float(0.3 * strength))
                }
            case .goal(let scorer):
                let goalY = scorer == .top ? fieldRect.minY : fieldRect.maxY
                let point = CGPoint(x: fieldRect.midX, y: goalY)
                let team = controller.team(scorer)
                confetti(at: point, colors: [team.primary.uiColor, team.secondary.uiColor, .white], upward: scorer == .top)
                flash(color: team.primary.uiColor)
                shake(intensity: 7)
                if profile.postFX {
                    fx.addShockwave(at: point, strength: 1, color: teamLights[scorer.rawValue])
                    fx.goalPulse(color: teamLights[scorer.rawValue])
                }
            case .finished(let winner):
                let team = controller.team(winner)
                let center = CGPoint(x: fieldRect.midX, y: fieldRect.midY)
                confetti(at: center, colors: [team.primary.uiColor, team.secondary.uiColor], upward: true, amount: 140)
                if profile.postFX { fx.addShockwave(at: center, strength: 0.8) }
            case .postHit:
                shake(intensity: 2.5)
                if profile.impactSparks || profile.postFX, let hit = edgeContact(engine: engine) {
                    if profile.impactSparks { sparks(at: hit.point, normal: hit.normal, strength: 1) }
                    if profile.postFX { fx.addShockwave(at: hit.point, strength: 0.45) }
                }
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

    /// Where a wall or post hit happened. The events carry no position, so this
    /// is the active ball closest to any pitch edge, projected onto that edge,
    /// with the direction pointing back into the pitch.
    private func edgeContact(engine: MatchEngine) -> (point: CGPoint, normal: CGVector)? {
        var best: (point: CGPoint, normal: CGVector)?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for ball in engine.balls where ball.isActive {
            let p = scenePoint(ball.position)
            let left = abs(p.x - fieldRect.minX), right = abs(fieldRect.maxX - p.x)
            let low = abs(p.y - fieldRect.minY), high = abs(fieldRect.maxY - p.y)
            let nearest = min(min(left, right), min(low, high))
            guard nearest < bestDistance else { continue }
            bestDistance = nearest
            if nearest == left {
                best = (CGPoint(x: fieldRect.minX, y: p.y), CGVector(dx: 1, dy: 0))
            } else if nearest == right {
                best = (CGPoint(x: fieldRect.maxX, y: p.y), CGVector(dx: -1, dy: 0))
            } else if nearest == low {
                best = (CGPoint(x: p.x, y: fieldRect.minY), CGVector(dx: 0, dy: 1))
            } else {
                best = (CGPoint(x: p.x, y: fieldRect.maxY), CGVector(dx: 0, dy: -1))
            }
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

    private func confetti(at point: CGPoint, colors: [UIColor], upward: Bool, amount baseAmount: Int = 70) {
        guard !confettiPool.isEmpty else { return }
        let amount = Int(CGFloat(baseAmount) * profile.confettiScale)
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

    private func makeSparkEmitter() -> SKEmitterNode {
        let e = SKEmitterNode()
        e.particleTexture = dotTexture
        e.particleBirthRate = 0
        e.particleLifetime = 0.35
        e.particleLifetimeRange = 0.12
        e.particleSpeed = 260
        e.particleSpeedRange = 120
        e.emissionAngleRange = .pi * 0.9
        e.particleScale = 0.25
        e.particleScaleRange = 0.1
        e.particleScaleSpeed = -0.6
        e.particleAlpha = 1
        e.particleAlphaSpeed = -2.6
        e.particleColor = palette.glow ? palette.line.uiColor : UIColor(red: 1, green: 0.93, blue: 0.75, alpha: 1)
        e.particleColorBlendFactor = 1
        e.particleBlendMode = profile.additive ? .add : .alpha
        e.zPosition = 55
        return e
    }

    /// HIGH: a short burst of sparks flying back into the pitch from a wall or post.
    private func sparks(at point: CGPoint, normal: CGVector, strength: Double) {
        guard !sparkPool.isEmpty, !reduceMotion else { return }
        let e = sparkPool[nextSpark % sparkPool.count]
        nextSpark += 1
        e.resetSimulation()
        e.position = point
        e.emissionAngle = atan2(normal.dy, normal.dx)
        e.numParticlesToEmit = 10 + Int(8 * min(max(strength, 0), 1))
        e.particleBirthRate = 900
    }

    private func flash(color: UIColor) {
        guard let flashNode else { return }
        flashNode.color = color
        flashNode.removeAllActions()
        flashNode.alpha = 0
        flashNode.isHidden = false
        // HIGH: the Metal chain adds its own exposure pulse, so the flat flash is halved.
        let peak: CGFloat = (reduceMotion ? 0.15 : 0.32) * (profile.postFX ? 0.5 : 1)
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

    /// Location in scene coordinates, measured against the hosting view so the
    /// camera shake (and the image distortion on HIGH) does not move the
    /// finger's target.
    private func location(of touch: UITouch) -> CGPoint {
        guard let view = layoutHost else { return touch.location(in: self) }
        let p = touch.location(in: view)
        return CGPoint(x: p.x * size.width / max(view.bounds.width, 1),
                       y: size.height - p.y * size.height / max(view.bounds.height, 1))
    }

    private func side(for point: CGPoint) -> Side {
        // Against the computer the player can steer from anywhere on screen.
        if !controller.isSharedScreen { return .bottom }
        return point.y < fieldRect.midY ? .bottom : .top
    }

    /// Last finger position (scene points) for each side's active drag.
    private var lastFinger: [Side: CGPoint] = [:]
    /// Where each drag has moved the player to, from real touches only
    /// (engine units). The engine target adds iOS's touch prediction on top.
    private var dragTarget: [Side: Vec2] = [:]
    /// The match (`controller.matchSerial`) the drag bases belong to. A rematch or restart puts the
    /// players back home; a finger held through it must carry on from there, not from the old spot.
    private var dragSerial = -1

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
        let side: Side
        if controller.foulsActive {
            // With the centre-line rule a finger only ever steers the player of the half it came down in.
            side = home(of: touch, at: point)
            // ... and only takes it while it is in that half: a finger that has wandered into the
            // other half (the other player's, down past the line and back home) must not take over
            // a released player, or its owner would be whistled for a line they never crossed.
            guard self.side(for: point) == side else { return }
        } else {
            side = self.side(for: point)
        }
        if let current = touchOwners[side] {
            // A stale touch (lost end event) never blocks a side.
            guard current.phase == .ended || current.phase == .cancelled else { return }
        }
        rebaseDragsIfMatchChanged(engine)
        touchOwners[side] = touch
        lastFinger[side] = point
        // Stop wherever the player is right now instead of finishing an old glide.
        dragTarget[side] = engine.paddle(side).position
        controller.setTarget(engine.paddle(side).position, for: side)
        paddleSprites[side.rawValue]?.run(pressDown, withKey: "press")
    }

    /// Moves the side's target by the finger's movement since the last event.
    ///
    /// The real movement accumulates in `dragTarget`; iOS's predicted touch
    /// (where the finger will be next frame) is added on top without being
    /// accumulated, which hides about a frame of touch latency, most
    /// noticeable on 60 Hz screens.
    private func drag(_ touch: UITouch, side: Side, event: UIEvent?) {
        guard let engine = controller.engine, let last = lastFinger[side] else { return }
        let point = location(of: touch)
        lastFinger[side] = point
        rebaseDragsIfMatchChanged(engine)
        if controller.foulsActive && controller.fouls.isBlocked(side) {
            // Whistled: the player stays put, and the drag carries on from there once the finger may steer again.
            dragTarget[side] = engine.paddle(side).position
            return
        }
        let sx = Double(max(fieldScale.width, 0.0001)), sy = Double(max(fieldScale.height, 0.0001))
        let bounds = engine.paddle(side).bounds
        // Clamped, so dragging past a wall and back responds immediately.
        var base = dragTarget[side] ?? engine.paddle(side).target
        base = bounds.clamp(Vec2(base.x + Double(point.x - last.x) / sx, base.y + Double(point.y - last.y) / sy))
        dragTarget[side] = base

        var target = base
        if let predicted = event?.predictedTouches(for: touch)?.last {
            let p = location(of: predicted)
            target = Vec2(base.x + Double(p.x - point.x) / sx, base.y + Double(p.y - point.y) / sy)
        }
        controller.setTarget(target, for: side)
    }

    /// After a rematch, a restart or a new engine, every running drag continues from where its
    /// player stands now. (Both sides at once: the serial is shared.)
    private func rebaseDragsIfMatchChanged(_ engine: MatchEngine) {
        guard dragSerial != controller.matchSerial else { return }
        dragSerial = controller.matchSerial
        for side in Side.allCases where touchOwners[side] != nil {
            dragTarget[side] = engine.paddle(side).position
        }
    }

    // MARK: Centre-line fouls: which finger belongs to whom, and how far it reaches

    /// The half this finger came down in (only asked while the centre-line rule applies): the side
    /// of the centre line of the first point it was seen at, for as long as it stays on the glass.
    private func home(of touch: UITouch, at point: CGPoint) -> Side {
        for finger in fingers where finger.touch === touch { return finger.home }
        let side = side(for: point)
        fingers.append((touch, side))
        return side
    }

    /// Tells the controller how far each side's steering finger is past the centre line, into the
    /// other half (points). Called from the touch handlers, after any change of ownership: a resting
    /// finger sends no events, and its last report stands.
    ///
    /// Only the finger that steers a side's player is judged against that side. A finger that merely
    /// came down in a half is not: it may be the other player's (down past the line, then back home),
    /// and the side whose own finger never left its half must not be whistled for it.
    private func reportFingerReach() {
        guard controller.foulsActive else { return }
        fingers.removeAll { $0.touch.phase == .ended || $0.touch.phase == .cancelled }
        controller.setFingerReach(bottom: reach(of: .bottom), top: reach(of: .top))
    }

    private func reach(of side: Side) -> Double {
        // A stale touch (lost end event) is never held against anybody.
        guard let touch = touchOwners[side], touch.phase != .ended, touch.phase != .cancelled else {
            return CentreLineFouls.noFinger
        }
        let y = Double(location(of: touch).y - fieldRect.midY)
        return side == .bottom ? y : -y
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            // A new touch never inherits a half (UIKit can hand out the same object again).
            if let index = fingers.firstIndex(where: { $0.touch === touch }) { fingers.remove(at: index) }
            claim(touch)
        }
        reportFingerReach()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if let side = owner(of: touch) {
                drag(touch, side: side, event: event)
            } else {
                // A spare finger takes over a half that has been released.
                claim(touch)
            }
        }
        reportFingerReach()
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
                // Drop the prediction: settle exactly where the finger lifted.
                if let base = dragTarget.removeValue(forKey: side) { controller.setTarget(base, for: side) }
                paddleSprites[side.rawValue]?.run(pressUp, withKey: "press")
            }
            if let index = fingers.firstIndex(where: { $0.touch === touch }) { fingers.remove(at: index) }
        }
        reportFingerReach()
    }
}

#if DEBUG
// MARK: - `-qaFoulSelfTest`, part two: the touch handlers

/// A finger for the self-test: a touch whose place and phase are set by hand.
private final class ScriptedTouch: UITouch {
    /// In the host view's coordinates (y down).
    var point = CGPoint.zero
    var scriptedPhase = UITouch.Phase.began

    override func location(in view: UIView?) -> CGPoint { point }
    override var phase: UITouch.Phase { scriptedPhase }
}

extension GameScene {
    /// Runs real `GameScene`s (two players on one phone, no renderer) with scripted fingers and
    /// checks who the centre-line rule holds responsible. Returns the failed checks.
    ///
    /// The cases are the ones a pure test of `CentreLineFouls` cannot see: which finger is counted
    /// for which side.
    static func foulTouchSelfTest() -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failures.append("scene: " + what) } }

        // The matches below are silent.
        let sound = SoundManager.shared.isEnabled, haptics = Haptics.shared.isEnabled
        SoundManager.shared.isEnabled = false
        Haptics.shared.isEnabled = false
        defer {
            SoundManager.shared.isEnabled = sound
            Haptics.shared.isEnabled = haptics
        }

        /// One match in live play, with helpers to put fingers down and let time pass.
        @MainActor final class Rig {
            let controller: MatchController
            let scene: GameScene
            let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            private var clock: TimeInterval = 100

            init?(rule: Bool = true) {
                var setup = MatchSetup()
                setup.opponent = .local
                controller = MatchController(setup: setup, home: TeamStyle.freePresets[0], away: TeamStyle.freePresets[1],
                                             theme: .stadium, ballStyle: .classic, trailsOn: false, centreLineFouls: rule)
                scene = GameScene(controller: controller,
                                  profile: GraphicsProfile.resolve(chosen: .low, postFXActive: false, constrained: false))
                scene.attachToMetalHost(host)
                // Coin toss and countdown.
                var frames = 0
                while controller.engine?.phase != .playing, frames < 1200 {
                    frame()
                    frames += 1
                }
                guard controller.engine?.phase == .playing else { return nil }
            }

            func frame() {
                clock += 1.0 / 60.0
                scene.update(clock)
            }

            func wait(_ seconds: Double) {
                for _ in 0..<Int((seconds * 60).rounded()) { frame() }
            }

            /// A point `pastLine` points beyond the centre line as `side` sees it (negative = in its own half).
            private func point(_ side: Side, x: CGFloat, pastLine: CGFloat) -> CGPoint {
                let y = scene.fieldRect.midY + (side == .bottom ? pastLine : -pastLine)
                return CGPoint(x: x, y: scene.size.height - y)
            }

            /// Puts a finger down, then slides it 130 pt to the right: the player it steers (the drag
            /// is relative) leaves the middle of the pitch and cannot meet the ball on its way up.
            func down(_ side: Side, x: CGFloat = 300, pastLine: CGFloat) -> UITouch {
                let touch = ScriptedTouch()
                touch.point = point(side, x: x - 130, pastLine: pastLine)
                scene.touchesBegan([touch], with: nil)
                move(touch, side, x: x, pastLine: pastLine)
                wait(0.4)
                return touch
            }

            func move(_ touch: UITouch, _ side: Side, x: CGFloat = 300, pastLine: CGFloat) {
                guard let touch = touch as? ScriptedTouch else { return }
                touch.point = point(side, x: x, pastLine: pastLine)
                touch.scriptedPhase = .moved
                scene.touchesMoved([touch], with: nil)
                touch.scriptedPhase = .stationary
            }

            func lift(_ touch: UITouch) {
                guard let touch = touch as? ScriptedTouch else { return }
                touch.scriptedPhase = .ended
                scene.touchesEnded([touch], with: nil)
            }

            var fouls: CentreLineFouls { controller.fouls }
            func untouched(_ side: Side) -> Bool {
                fouls.foulCount(side) == 0 && !fouls.isWarning(side) && !fouls.isBlocked(side)
            }
            var live: Bool { controller.engine?.phase == .playing }
            func steers(_ touch: UITouch, _ side: Side) -> Bool { scene.touchOwners[side] === touch }
        }

        // 1. Each player steers in their own half. A third finger (the bottom player's) comes down
        //    past the line, goes back home and stays: nobody is warned and nobody is whistled.
        if let rig = Rig() {
            let top = rig.down(.top, pastLine: -200)
            let bottom = rig.down(.bottom, pastLine: -200)
            let stray = rig.down(.top, x: 340, pastLine: -40)
            rig.move(stray, .top, x: 340, pastLine: 100)
            rig.wait(3)
            check(rig.live, "1: play stopped during the test")
            check(rig.untouched(.top), "1: the top player was held responsible for a finger that is not steering")
            check(rig.untouched(.bottom), "1: the bottom player was held responsible for a stray finger")
            check(rig.steers(top, .top) && rig.steers(bottom, .bottom), "1: a stray finger took a player over")
            // The half the stray finger came down in is released while the finger is in the other
            // half: it must not take that player over (its owner would be whistled for it).
            rig.lift(top)
            rig.move(stray, .top, x: 330, pastLine: 100)
            rig.wait(3)
            check(!rig.steers(stray, .top), "1: a finger in the other half took over a released player")
            check(rig.untouched(.top) && rig.untouched(.bottom), "1: somebody was whistled for a stray finger after a release")
            rig.lift(stray)
        } else {
            check(false, "1: the match never started")
        }

        // 2. The finding as reported: the bottom player lifts, comes down again past the line and
        //    returns home. The top player's own finger never left its half: no warning, no foul.
        if let rig = Rig() {
            let top = rig.down(.top, pastLine: -200)
            let first = rig.down(.bottom, pastLine: -60)
            rig.lift(first)
            let again = rig.down(.bottom, pastLine: 30)
            rig.move(again, .bottom, pastLine: -120)
            rig.wait(3)
            check(rig.live, "2: play stopped during the test")
            check(rig.untouched(.top), "2: the top player was whistled for the bottom player's finger")
            check(rig.untouched(.bottom), "2: a finger that is back home was held against the bottom player")
            check(rig.steers(top, .top), "2: the top player lost their player")
        } else {
            check(false, "2: the match never started")
        }

        // 3. The offence itself: the steering finger crosses and stays. Warning, whistle, freeze; the
        //    frozen player ignores the finger, and follows it again once it has been back.
        if let rig = Rig() {
            let top = rig.down(.top, pastLine: -200)
            let finger = rig.down(.bottom, pastLine: -100)
            rig.move(finger, .bottom, pastLine: 60)
            rig.wait(0.8)
            check(rig.fouls.isWarning(.bottom) && rig.fouls.foulCount(.bottom) == 0, "3: no warning after 0.8 s over the line")
            rig.wait(0.6)
            check(rig.fouls.foulCount(.bottom) == 1 && rig.fouls.isFrozen(.bottom), "3: no foul after 1.4 s over the line")
            check(rig.fouls.needsReturn(.bottom), "3: the whistled finger is not asked back")
            check(rig.controller.foulNotice?.side == .bottom && rig.controller.foulNotice?.seconds == 2, "3: no foul notice for the HUD")
            check(rig.untouched(.top), "3: the top player was punished as well")
            let frozenAt = rig.controller.engine?.paddle(.bottom).position
            rig.move(finger, .bottom, x: 200, pastLine: 61)
            rig.wait(0.3)
            check(rig.controller.engine?.paddle(.bottom).position == frozenAt, "3: the frozen player moved")
            rig.move(finger, .bottom, x: 200, pastLine: -80)
            rig.frame()
            check(rig.fouls.isFrozen(.bottom) && !rig.fouls.needsReturn(.bottom), "3: still asked back behind the line")
            rig.wait(2)
            check(!rig.fouls.isBlocked(.bottom) && !rig.fouls.needsReturn(.bottom), "3: still blocked after the freeze, behind the line")
            rig.move(finger, .bottom, x: 260, pastLine: -80)
            rig.wait(0.3)
            check(rig.controller.engine?.paddle(.bottom).position != frozenAt, "3: the player does not follow the finger after the freeze")
            check(rig.steers(top, .top) && rig.steers(finger, .bottom), "3: ownership changed")
        } else {
            check(false, "3: the match never started")
        }

        // 4. A finger that lands on the line, a hair on its own side, and pushes on into the other
        //    half belongs to the half it came down in, and is whistled.
        if let rig = Rig() {
            let finger = rig.down(.bottom, pastLine: -10)
            rig.move(finger, .bottom, pastLine: 80)
            rig.wait(1.4)
            check(rig.steers(finger, .bottom), "4: a finger from the line does not steer its own half's player")
            check(rig.fouls.foulCount(.bottom) == 1, "4: a finger that came down on the line was not judged")
            check(rig.untouched(.top), "4: the other player was punished")
        } else {
            check(false, "4: the match never started")
        }

        // 5. The top player is judged the same way, and lifting the finger ends the count.
        if let rig = Rig() {
            let finger = rig.down(.top, pastLine: -100)
            rig.move(finger, .top, pastLine: 50)
            rig.wait(0.8)
            check(rig.fouls.isWarning(.top), "5: no warning for the top player")
            rig.lift(finger)
            rig.wait(1)
            check(rig.untouched(.top) && rig.untouched(.bottom), "5: a lifted finger was whistled")
            let again = rig.down(.top, pastLine: -100)
            rig.move(again, .top, pastLine: 50)
            rig.wait(1.4)
            check(rig.fouls.foulCount(.top) == 1 && rig.untouched(.bottom), "5: the top player was not whistled")
        } else {
            check(false, "5: the match never started")
        }

        // 6. "Centre line fouls" switched off: nothing is judged.
        if let rig = Rig(rule: false) {
            let finger = rig.down(.bottom, pastLine: -100)
            rig.move(finger, .bottom, pastLine: 80)
            rig.wait(2)
            check(!rig.controller.foulsActive && rig.untouched(.bottom) && rig.controller.foulNotice == nil,
                  "6: judged although the setting is off")
        } else {
            check(false, "6: the match never started")
        }

        return failures
    }
}
#endif

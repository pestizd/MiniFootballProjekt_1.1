import Combine
import MetalKit
import SpriteKit
import UIKit

/// Draws a match through the Metal post chain (HIGH tier): the SpriteKit scene is rendered by
/// `SKRenderer` into the chain's offscreen target and finished by `PostFXRenderer`.
///
/// The view paces itself with a `CADisplayLink`. The simulation is stepped on every tick; when the
/// GPU falls behind, only the drawing of that frame is skipped. Nothing in here may trap: every
/// problem ends in `fail`, which hands the same scene back for a `SpriteView` (MEDIUM look).
final class MetalMatchView: MTKView {
    // Optional only because `init(coder:)` must exist and cannot fail; `make` always sets them.
    private let post: PostFXRenderer?
    private let skRenderer: SKRenderer?
    private let gameScene: GameScene?
    private var onFailure: (@MainActor () -> Void)?

    private let governor = GraphicsGovernor()
    private let linkProxy = DisplayLinkProxy()
    private var link: CADisplayLink?
    private var environmentChanges: AnyCancellable?
    /// Low Power Mode or heat may have changed: ask the governor before the next frame.
    private var needsEnvironmentCheck = true

    /// Seconds of presented match time: `FXState.time` and the offset of the scene's clock. Stands still while paused.
    private var clock: Double = 0
    private var lastTimestamp: CFTimeInterval?
    /// Host time of the first frame: the origin of the time handed to SpriteKit.
    private var sceneTimeBase: CFTimeInterval?
    private var targetInterval: Double = 1.0 / 120.0
    private var framesInFlight = 0
    private var consecutiveMisses = 0
    private var presentedFrames = 0
    private var isConfigured = false
    private var trialOpen = false
    private var trialDone = false
    private var isShutDown = false
    /// The app is in the foreground and active. Nothing is drawn otherwise: iOS aborts GPU work
    /// submitted from the background, which must not look like a Metal failure.
    private var appActive = true
    /// Counts how often the app stopped being active, so a frame committed before that is recognised.
    private var inactiveSerial = 0

    #if DEBUG
    /// `-qaFXExitAfter <seconds>` of match time (0 = off): for checking the automatic hand-over to MEDIUM.
    private let debugExitAfter = UserDefaults.standard.double(forKey: "qaFXExitAfter")
    #endif

    /// Frames in a row without a drawable or without an encoded frame before the Metal path is left.
    private static let maxMisses = 30
    /// Frames in a row spent waiting for the GPU to finish earlier frames (about a second).
    private static let maxStalledFrames = 120
    /// Presented frames after which a HIGH launch counts as healthy (crash sentinel).
    private static let trialFrames = 120
    /// Timestamp gaps above this are not simulated (same rule as the scene's own frame gap).
    private static let maxGap: Double = 0.25

    /// The pause rule of `SpriteView(isPaused:)`: no updates and no drawing; the last frame stays on screen.
    var isRenderingPaused = false {
        didSet {
            guard oldValue != isRenderingPaused else { return }
            link?.isPaused = linkPaused
            lastTimestamp = nil
            governor.resetLoad()
            // The sentinel only guards the first frames; a paused match must not look like a crash.
            if isRenderingPaused { closeTrial() }
        }
    }

    /// A view created behind the pause menu (HIGH chosen there) still draws its first frames, so the
    /// pitch is on screen and rebuilt for HIGH; the match itself does not tick while it is paused.
    private var warmupFrames = 12
    private var linkPaused: Bool { (isRenderingPaused && warmupFrames <= 0) || !appActive }

    /// nil when the post chain is not ready (the caller then stays on `SpriteView`).
    static func make(scene: GameScene, onFailure: @escaping @MainActor () -> Void) -> MetalMatchView? {
        guard let post = PostFXRenderer() else { return nil }
        return MetalMatchView(post: post, scene: scene, onFailure: onFailure)
    }

    private init(post: PostFXRenderer, scene: GameScene, onFailure: @escaping @MainActor () -> Void) {
        let renderer = SKRenderer(device: post.device)
        renderer.ignoresSiblingOrder = true
        self.post = post
        self.skRenderer = renderer
        self.gameScene = scene
        self.onFailure = onFailure
        super.init(frame: .zero, device: post.device)

        colorPixelFormat = PostFX.drawablePixelFormat
        framebufferOnly = true
        isPaused = true
        enableSetNeedsDisplay = false
        autoResizeDrawable = false
        isOpaque = true
        backgroundColor = scene.backgroundColor
        isMultipleTouchEnabled = true
        if let metalLayer = layer as? CAMetalLayer {
            metalLayer.maximumDrawableCount = 3
            metalLayer.allowsNextDrawableTimeout = true
        }

        linkProxy.view = self
        scene.attachToMetalHost(self)
        renderer.scene = scene
    }

    /// Never used (the view is only created by `make`); such a view draws nothing.
    required init(coder: NSCoder) {
        post = nil
        skRenderer = nil
        gameScene = nil
        super.init(coder: coder)
    }

    // MARK: - Layout and lifetime

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isShutDown, let post, let scene = gameScene, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.screen.nativeScale ?? traitCollection.displayScale
        let pixels = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if drawableSize != pixels { drawableSize = pixels }
        if scene.size != bounds.size { scene.size = bounds.size }
        if post.configure(drawableSize: pixels, level: governor.level) {
            isConfigured = true
        } else {
            fail(disableSession: true)
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopLink() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { startLink() }
    }

    private func startLink() {
        guard link == nil, !isShutDown, post != nil else { return }
        let newLink = CADisplayLink(target: linkProxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        newLink.preferredFrameRateRange = FrameRate.gameRange
        appActive = UIApplication.shared.applicationState == .active
        newLink.isPaused = linkPaused
        newLink.add(to: .main, forMode: .common)
        link = newLink
        lastTimestamp = nil
        needsEnvironmentCheck = true
        environmentChanges = FrameRate.changes.sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.link?.preferredFrameRateRange = FrameRate.gameRange
                self.needsEnvironmentCheck = true
            }
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillResignActive),
                           name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        environmentChanges = nil
        lastTimestamp = nil
        let center = NotificationCenter.default
        center.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        center.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    /// Stop drawing whatever the match state is (after the final whistle the match is not paused).
    @objc private func appWillResignActive() {
        appActive = false
        inactiveSerial &+= 1
        link?.isPaused = true
        lastTimestamp = nil
    }

    @objc private func appDidBecomeActive() {
        appActive = true
        link?.isPaused = linkPaused
        lastTimestamp = nil
        consecutiveMisses = 0
        governor.resetLoad()
    }

    /// Stops drawing and releases the scene. Called when SwiftUI removes the view; safe to call twice.
    /// Does not call `onFailure`.
    func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        stopLink()
        onFailure = nil
        skRenderer?.scene = nil
        // If a SpriteView already presents the scene, it has taken over and must not be disturbed.
        if let scene = gameScene, scene.hostView === self { scene.detachFromMetalHost() }
        closeTrial()
    }

    /// Leaves the Metal path for good (at most once): the scene is detached, then `onFailure` runs.
    /// `disableSession`: a real Metal problem, so HIGH draws as MEDIUM until the next launch.
    private func fail(disableSession: Bool) {
        guard !isShutDown else { return }
        if disableSession { Graphics.postFXDisabledForSession = true }
        let callback = onFailure
        // Fingers that are steering stay bound to this view, which is about to go away: they would
        // steer nothing until lifted while the ball keeps moving. So the hand-over then happens
        // behind the pause menu, like a step-down chosen there. (Asked before the detach drops them.)
        let controller = gameScene.flatMap { $0.hostView === self && $0.hasSteeringFinger ? $0.controller : nil }
        shutDown()
        // Deferred: this can be reached from inside a layout pass, where SwiftUI state must not change.
        DispatchQueue.main.async {
            if let controller, !controller.isPaused, !controller.isFinished { controller.isPaused = true }
            callback?()
        }
    }

    private func closeTrial() {
        trialDone = true
        guard trialOpen else { return }
        trialOpen = false
        Graphics.endPostFXTrial()
    }

    // MARK: - Frame

    fileprivate func step(_ link: CADisplayLink) {
        guard !isShutDown, let skRenderer, let scene = gameScene else { return }
        // Somebody else (a SpriteView) presents the scene now: let go quietly.
        guard scene.hostView === self else {
            shutDown()
            return
        }
        if needsEnvironmentCheck {
            needsEnvironmentCheck = false
            guard apply(governor.environmentChanged()) else { return }
        }

        let timestamp = link.targetTimestamp
        targetInterval = max(link.targetTimestamp - link.timestamp, 1.0 / 240.0)
        if let last = lastTimestamp {
            let dt = timestamp - last
            if dt > 0, dt < Self.maxGap {
                clock += dt
                guard apply(governor.frameInterval(dt, target: targetInterval, now: clock)) else { return }
            }
        }
        lastTimestamp = timestamp
        #if DEBUG
        // `-qaFXExitAfter <seconds>`: leaves the Metal path in mid-play the way the governor does.
        if debugExitAfter > 0, clock >= debugExitAfter {
            fail(disableSession: false)
            return
        }
        #endif

        // The simulation always advances, whatever the GPU is doing.
        scene.fx.time = Float(clock)
        // SpriteKit needs an absolute, never-decreasing time: it reads 0 as "now" (host time), and
        // after that ignores every earlier time, which would freeze the scene. So the scene runs on
        // the host time of the first frame plus the match clock (which stands still while paused).
        let base = sceneTimeBase ?? timestamp
        sceneTimeBase = base
        skRenderer.update(atTime: base + clock)
        // The camera shake of this frame has run now; the composite must use the same camera.
        scene.refreshFXAfterActions()
        draw()
    }

    override func draw(_ rect: CGRect) {
        guard !isShutDown, isConfigured, appActive, let post, let skRenderer, let scene = gameScene else { return }
        // Back-pressure: with two frames still on the GPU, drawing this one would only add latency.
        if framesInFlight >= 2 {
            miss(limit: Self.maxStalledFrames)
            return
        }
        guard let drawable = currentDrawable, let commandBuffer = post.commandQueue.makeCommandBuffer() else {
            miss(limit: Self.maxMisses)
            return
        }
        if !trialOpen && !trialDone {
            trialOpen = true
            Graphics.beginPostFXTrial()
        }
        let encoded = post.encodeFrame(commandBuffer: commandBuffer, target: drawable.texture, fx: scene.fx) { viewport, buffer, pass in
            skRenderer.render(withViewport: viewport, commandBuffer: buffer, renderPassDescriptor: pass)
        }
        guard encoded else {
            miss(limit: Self.maxMisses)
            return
        }
        consecutiveMisses = 0
        framesInFlight += 1
        let interval = targetInterval
        let serial = inactiveSerial
        commandBuffer.present(drawable)
        commandBuffer.addCompletedHandler { [weak self] buffer in
            let gpuTime = buffer.gpuEndTime - buffer.gpuStartTime
            let failed = buffer.status == .error
            DispatchQueue.main.async {
                self?.frameCompleted(gpuTime: gpuTime, failed: failed, targetInterval: interval, inactiveSerial: serial)
            }
        }
        commandBuffer.commit()
    }

    /// `inactiveSerial`: the value of the counter when the frame was committed.
    private func frameCompleted(gpuTime: Double, failed: Bool, targetInterval: Double, inactiveSerial committedSerial: Int) {
        framesInFlight = max(0, framesInFlight - 1)
        guard !isShutDown else { return }
        if failed {
            // A frame that was on the GPU while the app left the foreground is aborted by iOS. That is
            // not a Metal problem. (The app may be active again by now, hence the counter.)
            let interrupted = committedSerial != inactiveSerial || !appActive
                || UIApplication.shared.applicationState != .active
            if !interrupted { fail(disableSession: true) }
            return
        }
        presentedFrames += 1
        if warmupFrames > 0 {
            warmupFrames -= 1
            if warmupFrames == 0 { link?.isPaused = linkPaused }
        }
        if presentedFrames >= Self.trialFrames && !trialDone { closeTrial() }
        _ = apply(governor.frameCompleted(gpuTime: gpuTime, targetInterval: targetInterval))
    }

    /// A frame that could not be drawn. Too many in a row end the Metal path.
    private func miss(limit: Int) {
        // In the background there are no drawables; that is not a failure.
        guard UIApplication.shared.applicationState == .active else { return }
        consecutiveMisses += 1
        if consecutiveMisses >= limit { fail(disableSession: true) }
    }

    /// Carries out a governor verdict. false = the Metal path was left; stop this frame.
    private func apply(_ verdict: GraphicsGovernor.Verdict) -> Bool {
        switch verdict {
        case .stay:
            return true
        case .setLevel(let level):
            guard isConfigured else { return true }     // `layoutSubviews` configures with the new level.
            guard let post, post.configure(drawableSize: drawableSize, level: level) else {
                fail(disableSession: true)
                return false
            }
            return true
        case .exit:
            fail(disableSession: false)
            return false
        }
    }

    // MARK: - Touches (handed to the scene unchanged)

    private var touchScene: GameScene? {
        guard !isShutDown, let scene = gameScene, scene.hostView === self else { return nil }
        return scene
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchScene?.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchScene?.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchScene?.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchScene?.touchesCancelled(touches, with: event)
    }
}

/// A display link retains its target; this keeps the view free to go away.
@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var view: MetalMatchView?

    @objc func tick(_ link: CADisplayLink) {
        guard let view else {
            link.invalidate()
            return
        }
        view.step(link)
    }
}

import CoreGraphics
import Foundation
import Metal
import QuartzCore
import os
import simd
#if DEBUG
import ImageIO
#endif

/// File-scope copy of the drawable format, so the background build can read it without the main actor.
private let postFXDrawableFormat: MTLPixelFormat = .bgra8Unorm

private let postFXLog = Logger(subsystem: "com.pestizd.minifootball", category: "PostFX")

private func postFXReport(_ message: String) {
    postFXLog.error("\(message, privacy: .public)")
    #if DEBUG
    print("PostFX: \(message)")
    #endif
}

/// Everything the post chain shares between matches. Immutable once built; Metal objects of these kinds
/// are safe to use from any thread.
struct PostFXResources: @unchecked Sendable {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let prefilter: MTLRenderPipelineState
    let down: MTLRenderPipelineState
    let up: MTLRenderPipelineState
    let composite: MTLRenderPipelineState
    /// `.rg11b10Float`, or `.rgba16Float` where the first one cannot be rendered to.
    let bloomFormat: MTLPixelFormat
    let linearClamp: MTLSamplerState
    let linearRepeat: MTLSamplerState
    /// 256 x 256 `.r8Unorm` noise, tiled.
    let noise: MTLTexture
}

/// Device, shader library and pipeline states for the HIGH tier. Built once, off the main thread.
/// No Metal call in this file may trap: every failure ends in `state = .failed`.
@MainActor
final class PostFX {
    static let shared = PostFX()

    enum State: Equatable { case idle, compiling, ready, failed }
    private(set) var state: State = .idle
    var isReady: Bool { state == .ready }

    /// The pixel format of the drawable the composite pass writes to. The host view must use exactly this.
    static let drawablePixelFormat: MTLPixelFormat = postFXDrawableFormat

    /// Set together with `state = .ready`.
    private(set) var resources: PostFXResources?

    /// Starts the asynchronous build if it has not started yet. Returns immediately. Safe to call repeatedly.
    func prewarm() {
        guard state == .idle else { return }
        state = .compiling
        DispatchQueue.global(qos: .userInitiated).async {
            PostFX.build { built in
                Task { @MainActor in PostFX.shared.finishBuild(built) }
            }
        }
    }

    private init() {}

    private func finishBuild(_ built: PostFXResources?) {
        guard state == .compiling else { return }
        if let built {
            resources = built
            state = .ready
        } else {
            state = .failed
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-qaFXSelfTest") { runSelfTest() }
        #endif
    }

    // MARK: Build (never on the main thread)

    /// Calls `completion` exactly once, on an arbitrary thread, with nil after any failure.
    private nonisolated static func build(completion: @escaping @Sendable (PostFXResources?) -> Void) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            postFXReport("no Metal device")
            completion(nil)
            return
        }
        guard let queue = device.makeCommandQueue() else {
            postFXReport("no command queue")
            completion(nil)
            return
        }
        let options = MTLCompileOptions()
        options.mathMode = .fast
        device.makeLibrary(source: PostFXShaders.source, options: options) { library, error in
            guard let library else {
                postFXReport("shader compile failed: \(error?.localizedDescription ?? "unknown error")")
                completion(nil)
                return
            }
            #if DEBUG
            if let error { print("PostFX: shader compile warnings: \(error.localizedDescription)") }
            #endif
            // Metal calls this handler on its own compiler queue. The pipeline builds in `assemble` are
            // synchronous and can wait on that same queue, which traps (seen with the Metal validation
            // layer switched on). So leave Metal's queue before building them.
            DispatchQueue.global(qos: .userInitiated).async {
                completion(assemble(device: device, queue: queue, library: library))
            }
        }
    }

    private nonisolated static func assemble(device: MTLDevice, queue: MTLCommandQueue,
                                             library: MTLLibrary) -> PostFXResources? {
        guard let vertex = library.makeFunction(name: PostFXShaders.vertexName),
              let prefilterFn = library.makeFunction(name: PostFXShaders.prefilterName),
              let downFn = library.makeFunction(name: PostFXShaders.downName),
              let upFn = library.makeFunction(name: PostFXShaders.upName),
              let compositeFn = library.makeFunction(name: PostFXShaders.compositeName) else {
            postFXReport("shader function missing")
            return nil
        }

        func pipeline(_ label: String, _ fragment: MTLFunction, _ format: MTLPixelFormat,
                      additive: Bool) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = label
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            guard let attachment = descriptor.colorAttachments[0] else { return nil }
            attachment.pixelFormat = format
            if additive {
                attachment.isBlendingEnabled = true
                attachment.rgbBlendOperation = .add
                attachment.alphaBlendOperation = .add
                attachment.sourceRGBBlendFactor = .one
                attachment.destinationRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = .one
            }
            do {
                return try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                postFXReport("pipeline \(label) (\(format.rawValue)) failed: \(error.localizedDescription)")
                return nil
            }
        }

        func bloomPipelines(_ format: MTLPixelFormat)
            -> (MTLRenderPipelineState, MTLRenderPipelineState, MTLRenderPipelineState)? {
            guard let prefilter = pipeline("fx.prefilter", prefilterFn, format, additive: false),
                  let down = pipeline("fx.down", downFn, format, additive: false),
                  let up = pipeline("fx.up", upFn, format, additive: true) else { return nil }
            return (prefilter, down, up)
        }

        var bloomFormat = MTLPixelFormat.rg11b10Float
        var bloom = bloomPipelines(bloomFormat)
        if bloom == nil {
            bloomFormat = .rgba16Float
            bloom = bloomPipelines(bloomFormat)
        }
        guard let bloom,
              let composite = pipeline("fx.composite", compositeFn, postFXDrawableFormat, additive: false) else {
            return nil
        }

        func sampler(_ mode: MTLSamplerAddressMode) -> MTLSamplerState? {
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = .linear
            descriptor.magFilter = .linear
            descriptor.mipFilter = .notMipmapped
            descriptor.sAddressMode = mode
            descriptor.tAddressMode = mode
            return device.makeSamplerState(descriptor: descriptor)
        }
        guard let linearClamp = sampler(.clampToEdge), let linearRepeat = sampler(.repeat) else {
            postFXReport("sampler creation failed")
            return nil
        }
        guard let noise = makeNoise(device: device) else {
            postFXReport("noise texture creation failed")
            return nil
        }
        return PostFXResources(device: device, commandQueue: queue, prefilter: bloom.0, down: bloom.1,
                               up: bloom.2, composite: composite, bloomFormat: bloomFormat,
                               linearClamp: linearClamp, linearRepeat: linearRepeat, noise: noise)
    }

    /// Deterministic white noise; bilinear sampling in the shader turns it into value noise.
    private nonisolated static func makeNoise(device: MTLDevice) -> MTLTexture? {
        let side = 256
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: side,
                                                                  height: side, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        var bytes = [UInt8](repeating: 0, count: side * side)
        var seed: UInt32 = 0x9E37_79B9
        for i in bytes.indices {
            seed ^= seed << 13
            seed ^= seed >> 17
            seed ^= seed << 5
            bytes[i] = UInt8(truncatingIfNeeded: seed >> 11)
        }
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0,
                                withBytes: base, bytesPerRow: side)
            }
        }
        return texture
    }
}

/// One per match. Owns the render targets and encodes every pass of a frame.
@MainActor
final class PostFXRenderer {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    private(set) var level: PostFXLevel = .full

    private let resources: PostFXResources

    // Render targets (nil / empty until the first successful allocation).
    private var sceneRT: MTLTexture?
    private var bloomRTs: [MTLTexture] = []
    private var allocatedWidth = 0
    private var allocatedHeight = 0
    private var allocatedLevel: PostFXLevel = .full

    // Pass descriptors are reused: nothing is allocated per frame on our side.
    private let scenePass = MTLRenderPassDescriptor()
    private let finalPass = MTLRenderPassDescriptor()
    /// Index i writes `bloomRTs[i]` from scratch (prefilter and downsamples).
    private var bloomWritePasses: [MTLRenderPassDescriptor] = []
    /// Index i blends onto `bloomRTs[i]` (upsamples).
    private var bloomBlendPasses: [MTLRenderPassDescriptor] = []

    private var uniforms = FXUniforms()
    private var blur = BlurUniforms()

    // Per-theme values, refreshed only when the theme changes (`PitchTheme.palette` allocates).
    private var cachedTheme: PitchTheme?
    private var tuning = FXTuning.tuning(for: .stadium)
    private var shadowDirection = SIMD2<Float>(0.5, -0.86)
    private var surround = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    private var mowingBands: Float = 0
    private var glowTheme = false

    private let passthrough: Bool
    #if DEBUG
    private var loggedFirstFrame = false
    #endif

    /// Larger targets are refused (far above any iPhone drawable).
    private static let maxDimension = 8192
    /// Speed at which a ball counts as "full speed" for lights and the streak, points per second.
    private static let referenceSpeed: Float = 1500

    /// nil unless `PostFX.shared.isReady`.
    init?() {
        guard PostFX.shared.isReady, let resources = PostFX.shared.resources else { return nil }
        self.resources = resources
        device = resources.device
        commandQueue = resources.commandQueue
        #if DEBUG
        passthrough = ProcessInfo.processInfo.arguments.contains("-qaFXPassthrough")
        assert(MemoryLayout<FXUniforms>.stride == FXUniforms.expectedStride)
        assert(MemoryLayout<BlurUniforms>.stride == BlurUniforms.expectedStride)
        #else
        passthrough = false
        #endif
        if let attachment = scenePass.colorAttachments[0] {
            attachment.loadAction = .clear
            attachment.storeAction = .store
        }
        if let attachment = finalPass.colorAttachments[0] {
            attachment.loadAction = .dontCare
            attachment.storeAction = .store
        }
    }

    /// (Re)allocates render targets for a drawable size in PIXELS and a quality level.
    /// Cheap when nothing changed. false = allocation failed; the caller must leave the Metal path.
    /// An empty size (a view that has no layout yet) is not a failure: the targets are then allocated
    /// by the first `encodeFrame`, from the size of its target.
    func configure(drawableSize: CGSize, level: PostFXLevel) -> Bool {
        self.level = level
        guard drawableSize.width.isFinite, drawableSize.height.isFinite else { return false }
        let width = Int(drawableSize.width.rounded())
        let height = Int(drawableSize.height.rounded())
        guard width >= 1, height >= 1 else {
            releaseTargets()
            return true
        }
        return allocate(width: width, height: height, level: level)
    }

    /// Encodes all passes of one frame into `commandBuffer`, ending with the composite into `target`
    /// (the drawable's texture). Does NOT present or commit.
    /// `renderScene` must draw the SpriteKit scene: call
    /// `SKRenderer.render(withViewport: viewport, commandBuffer: commandBuffer, renderPassDescriptor: pass)`.
    /// false = nothing usable was encoded (the caller skips presenting and counts the failure).
    func encodeFrame(commandBuffer: MTLCommandBuffer, target: MTLTexture, fx: FXState,
                     renderScene: (_ viewport: CGRect, _ commandBuffer: MTLCommandBuffer,
                                   _ pass: MTLRenderPassDescriptor) -> Void) -> Bool {
        guard target.pixelFormat == PostFX.drawablePixelFormat, target.width >= 1, target.height >= 1,
              allocate(width: target.width, height: target.height, level: level),
              let sceneRT, let firstBloom = bloomRTs.first,
              bloomWritePasses.count == bloomRTs.count, bloomBlendPasses.count == bloomRTs.count else {
            return false
        }
        refreshTheme(fx.theme)
        fillUniforms(fx: fx, target: target)
        #if DEBUG
        if !loggedFirstFrame {
            loggedFirstFrame = true
            print("PostFX: first frame \(target.width) x \(target.height), level \(level.rawValue), "
                  + "theme \(fx.theme.rawValue)\(passthrough ? ", passthrough" : "")")
        }
        #endif

        // P0: the SpriteKit scene into the float target, over the theme's surround colour.
        scenePass.colorAttachments[0]?.clearColor = surround
        renderScene(CGRect(x: 0, y: 0, width: sceneRT.width, height: sceneRT.height), commandBuffer, scenePass)

        if !passthrough {
            // P1: bright parts of the scene -> bloom[0].
            blur.params = SIMD4<Float>(tuning.bloomThreshold, 0.15, 0, 0)
            guard blurPass(commandBuffer, pass: bloomWritePasses[0], pipeline: resources.prefilter,
                           source: sceneRT) else { return false }
            // Down the chain...
            for i in 1..<bloomRTs.count {
                guard blurPass(commandBuffer, pass: bloomWritePasses[i], pipeline: resources.down,
                               source: bloomRTs[i - 1]) else { return false }
            }
            // ...and back up, each level added onto the one above.
            for i in stride(from: bloomRTs.count - 2, through: 0, by: -1) {
                guard blurPass(commandBuffer, pass: bloomBlendPasses[i], pipeline: resources.up,
                               source: bloomRTs[i + 1]) else { return false }
            }
        }

        // Composite into the drawable.
        finalPass.colorAttachments[0]?.texture = target
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: finalPass)
        finalPass.colorAttachments[0]?.texture = nil      // do not keep the drawable alive
        guard let encoder else { return false }
        encoder.setRenderPipelineState(resources.composite)
        encoder.setFragmentTexture(sceneRT, index: 0)
        encoder.setFragmentTexture(firstBloom, index: 1)
        encoder.setFragmentTexture(resources.noise, index: 2)
        encoder.setFragmentSamplerState(resources.linearClamp, index: 0)
        encoder.setFragmentSamplerState(resources.linearRepeat, index: 1)
        withUnsafeBytes(of: &uniforms) { raw in
            if let base = raw.baseAddress {
                encoder.setFragmentBytes(base, length: raw.count, index: 0)
            }
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    // MARK: Passes

    private func blurPass(_ commandBuffer: MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                          pipeline: MTLRenderPipelineState, source: MTLTexture) -> Bool {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        blur.texel = SIMD4<Float>(1 / Float(max(source.width, 1)), 1 / Float(max(source.height, 1)), 0, 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentSamplerState(resources.linearClamp, index: 0)
        withUnsafeBytes(of: &blur) { raw in
            if let base = raw.baseAddress {
                encoder.setFragmentBytes(base, length: raw.count, index: 0)
            }
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    // MARK: Uniforms

    private func refreshTheme(_ theme: PitchTheme) {
        guard cachedTheme != theme else { return }
        cachedTheme = theme
        tuning = FXTuning.tuning(for: theme)
        let palette = theme.palette
        surround = MTLClearColor(red: palette.surround.r, green: palette.surround.g,
                                 blue: palette.surround.b, alpha: 1)
        mowingBands = Float(max(palette.stripes, 0) * 2)
        glowTheme = palette.glow
        let direction = tuning.shadowDirection
        let length = simd_length(direction)
        shadowDirection = length > 1e-4 ? direction / length : SIMD2<Float>(0.5, -0.86)
    }

    private func fillUniforms(fx: FXState, target: MTLTexture) {
        let camera = fx.cameraOffset
        let field = fx.fieldRect
        let reduceMotion = fx.reduceMotion

        var pulse: Float = 0
        let pulseAge = fx.time - fx.goalPulseStart
        if pulseAge >= 0, pulseAge < 0.8 {
            pulse = exp(-5 * pulseAge) * (reduceMotion ? 0.3 : 1)
        }

        // The bloom chain sums one blurred copy per level: keep the overall glow steady across levels.
        let bloomLevels = Float(max(bloomRTs.count, 1))
        let bloomGain = tuning.bloomIntensity * (4 / (bloomLevels + 4)) * 1.5

        uniforms.sizes = SIMD4<Float>(max(fx.sceneSize.x, 1), max(fx.sceneSize.y, 1),
                                      Float(target.width), Float(target.height))
        uniforms.field = SIMD4<Float>(field.x - camera.x, field.y - camera.y, field.z, field.w)
        uniforms.timing = SIMD4<Float>(fx.time, pulse, reduceMotion ? 1 : 0, passthrough ? 1 : 0)
        uniforms.counts = SIMD4<Float>(Float(min(max(fx.ballCount, 0), FXState.maxBalls)), mowingBands,
                                       fx.theme == .original ? 0 : field.z * 0.05,
                                       level == .full ? 1 : 0)
        uniforms.bloom = SIMD4<Float>(bloomGain, 1.2, level == .full ? 1.5 / 255 : 0,
                                      level == .minimal ? 0 : 1)
        uniforms.light = SIMD4<Float>(tuning.ambient, tuning.key, shadowDirection.x, shadowDirection.y)
        uniforms.finish = SIMD4<Float>(tuning.vignette, tuning.turfGrain, tuning.ballLight,
                                       glowTheme ? 0.25 : 0)
        let tint = fx.goalPulseColor * (0.08 * pulse)
        uniforms.goal = SIMD4<Float>(tint.x, tint.y, tint.z, glowTheme ? 0.02 : 0)

        uniforms.paddleA.0 = paddleA(fx, 0, camera)
        uniforms.paddleA.1 = paddleA(fx, 1, camera)
        uniforms.paddleC.0 = paddleC(fx, 0)
        uniforms.paddleC.1 = paddleC(fx, 1)

        uniforms.ballA.0 = ballA(fx, 0, camera)
        uniforms.ballA.1 = ballA(fx, 1, camera)
        uniforms.ballA.2 = ballA(fx, 2, camera)
        uniforms.ballB.0 = ballB(fx, 0)
        uniforms.ballB.1 = ballB(fx, 1)
        uniforms.ballB.2 = ballB(fx, 2)
        uniforms.ballC.0 = ballC(fx, 0)
        uniforms.ballC.1 = ballC(fx, 1)
        uniforms.ballC.2 = ballC(fx, 2)

        uniforms.waveA.0 = waveA(fx, 0, camera)
        uniforms.waveA.1 = waveA(fx, 1, camera)
        uniforms.waveA.2 = waveA(fx, 2, camera)
        uniforms.waveA.3 = waveA(fx, 3, camera)
        uniforms.waveC.0 = waveC(fx, 0)
        uniforms.waveC.1 = waveC(fx, 1)
        uniforms.waveC.2 = waveC(fx, 2)
        uniforms.waveC.3 = waveC(fx, 3)
    }

    private func paddleA(_ fx: FXState, _ i: Int, _ camera: SIMD2<Float>) -> SIMD4<Float> {
        guard i < fx.paddles.count else { return .zero }
        let p = fx.paddles[i]
        guard p.radius > 0 else { return .zero }
        let press = min(max(p.press, 0), 1)
        return SIMD4<Float>(p.center.x - camera.x, p.center.y - camera.y, p.radius * (1 + 0.08 * press), press)
    }

    private func paddleC(_ fx: FXState, _ i: Int) -> SIMD4<Float> {
        guard i < fx.paddles.count else { return .zero }
        let p = fx.paddles[i]
        let press = min(max(p.press, 0), 1)
        // The shadow is thrown 0.22 R away; a pressed paddle sits lower (0.14 R).
        return SIMD4<Float>(p.color.x, p.color.y, p.color.z, p.radius * (0.22 - 0.08 * press))
    }

    private func ballValid(_ fx: FXState, _ i: Int) -> Bool {
        i < fx.ballCount && i < fx.balls.count && fx.balls[i].radius > 0
    }

    private func ballA(_ fx: FXState, _ i: Int, _ camera: SIMD2<Float>) -> SIMD4<Float> {
        guard ballValid(fx, i) else { return .zero }
        let b = fx.balls[i]
        return SIMD4<Float>(b.center.x - camera.x, b.center.y - camera.y, b.radius, min(max(b.emissive, 0), 1))
    }

    private func ballB(_ fx: FXState, _ i: Int) -> SIMD4<Float> {
        guard ballValid(fx, i) else { return .zero }
        let b = fx.balls[i]
        let speed = simd_length(b.velocity)
        guard speed.isFinite else { return SIMD4<Float>(0, 0, b.shadedInScene ? 1 : 0, 0) }
        return SIMD4<Float>(b.velocity.x, b.velocity.y, b.shadedInScene ? 1 : 0,
                            speed / PostFXRenderer.referenceSpeed)
    }

    private func ballC(_ fx: FXState, _ i: Int) -> SIMD4<Float> {
        guard ballValid(fx, i) else { return .zero }
        let c = fx.balls[i].color
        return SIMD4<Float>(c.x, c.y, c.z, 0)
    }

    private func waveA(_ fx: FXState, _ i: Int, _ camera: SIMD2<Float>) -> SIMD4<Float> {
        guard i < fx.shockwaves.count else { return SIMD4<Float>(0, 0, -1, 0) }
        let w = fx.shockwaves[i]
        let age = fx.time - w.startTime
        guard w.strength > 0, age >= 0, age <= 0.9 else { return SIMD4<Float>(0, 0, -1, 0) }
        return SIMD4<Float>(w.center.x - camera.x, w.center.y - camera.y, age, w.strength)
    }

    private func waveC(_ fx: FXState, _ i: Int) -> SIMD4<Float> {
        guard i < fx.shockwaves.count else { return .zero }
        let c = fx.shockwaves[i].color
        return SIMD4<Float>(c.x, c.y, c.z, 0)
    }

    // MARK: Render targets

    private func releaseTargets() {
        sceneRT = nil
        bloomRTs.removeAll()
        bloomWritePasses.removeAll()
        bloomBlendPasses.removeAll()
        scenePass.colorAttachments[0]?.texture = nil
        allocatedWidth = 0
        allocatedHeight = 0
    }

    private func makeTarget(_ format: MTLPixelFormat, width: Int, height: Int, label: String) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(width, 1),
                                                                  height: max(height, 1), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = label
        return texture
    }

    private func allocate(width: Int, height: Int, level: PostFXLevel) -> Bool {
        if sceneRT != nil, width == allocatedWidth, height == allocatedHeight, level == allocatedLevel {
            return true
        }
        releaseTargets()
        guard width >= 1, height >= 1,
              width <= PostFXRenderer.maxDimension, height <= PostFXRenderer.maxDimension else { return false }

        let sceneScale = level == .minimal ? 0.75 : 1.0
        let sceneWidth = max(1, Int((Double(width) * sceneScale).rounded()))
        let sceneHeight = max(1, Int((Double(height) * sceneScale).rounded()))
        guard let scene = makeTarget(.rgba16Float, width: sceneWidth, height: sceneHeight, label: "fx.scene") else {
            postFXReport("scene target allocation failed (\(sceneWidth) x \(sceneHeight))")
            return false
        }

        let levels: Int
        switch level {
        case .full: levels = 4
        case .reduced: levels = 3
        case .minimal: levels = 2
        }
        var targets: [MTLTexture] = []
        var writes: [MTLRenderPassDescriptor] = []
        var blends: [MTLRenderPassDescriptor] = []
        for i in 0..<levels {
            let divisor = 4 << i
            guard let texture = makeTarget(resources.bloomFormat, width: width / divisor,
                                           height: height / divisor, label: "fx.bloom\(i)") else {
                postFXReport("bloom target \(i) allocation failed")
                return false
            }
            let write = MTLRenderPassDescriptor()
            let blend = MTLRenderPassDescriptor()
            guard let writeAttachment = write.colorAttachments[0],
                  let blendAttachment = blend.colorAttachments[0] else { return false }
            writeAttachment.texture = texture
            writeAttachment.loadAction = .dontCare
            writeAttachment.storeAction = .store
            blendAttachment.texture = texture
            blendAttachment.loadAction = .load
            blendAttachment.storeAction = .store
            targets.append(texture)
            writes.append(write)
            blends.append(blend)
        }

        sceneRT = scene
        scenePass.colorAttachments[0]?.texture = scene
        bloomRTs = targets
        bloomWritePasses = writes
        bloomBlendPasses = blends
        allocatedWidth = width
        allocatedHeight = height
        allocatedLevel = level
        return true
    }
}

// MARK: - DEBUG self-test (-qaFXSelfTest)

#if DEBUG
extension PostFX {
    /// Renders one synthetic frame per quality level into an offscreen texture and prints
    /// `FXSELFTEST ok` or `FXSELFTEST error: ...`. The `.full` frame is also written to
    /// `<tmp>/fxselftest.png` so the look can be checked without a match.
    /// Optional: `-qaFXSelfTestTheme <theme raw value>`.
    fileprivate func runSelfTest() {
        guard state == .ready, let renderer = PostFXRenderer() else {
            print("FXSELFTEST error: post chain not ready (state \(state))")
            return
        }
        let theme = UserDefaults.standard.string(forKey: "qaFXSelfTestTheme").flatMap(PitchTheme.init(rawValue:))
            ?? .night
        let width = 1170, height = 2532
        let fx = FXState()
        fx.time = 2
        fx.sceneSize = SIMD2<Float>(390, 844)
        fx.fieldRect = SIMD4<Float>(16, 96, 358, 652)
        fx.theme = theme
        fx.paddles[0] = FXState.Paddle(center: SIMD2<Float>(195, 230), radius: 34, press: 1,
                                       color: SIMD3<Float>(0.95, 0.25, 0.3))
        fx.paddles[1] = FXState.Paddle(center: SIMD2<Float>(120, 640), radius: 34, press: 0,
                                       color: SIMD3<Float>(0.2, 0.5, 1))
        fx.balls[0] = FXState.Ball(center: SIMD2<Float>(240, 430), velocity: SIMD2<Float>(700, 900), radius: 15,
                                   emissive: 1, color: SIMD3<Float>(0.3, 1, 0.9), shadedInScene: false)
        fx.balls[1] = FXState.Ball(center: SIMD2<Float>(110, 330), velocity: .zero, radius: 15,
                                   emissive: 0, color: SIMD3<Float>(1, 1, 1), shadedInScene: false)
        fx.ballCount = 2
        fx.time = 1.85
        fx.addShockwave(at: CGPoint(x: 240, y: 560), strength: 1, color: SIMD3<Float>(1, 0.9, 0.6))
        fx.time = 2
        let turf = theme.palette.stripeA

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: PostFX.drawablePixelFormat,
                                                                  width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared

        let levels: [PostFXLevel] = [.minimal, .reduced, .full]
        var pending = levels.count
        var failures: [String] = []
        let finish: @MainActor (String?) -> Void = { failure in
            if let failure { failures.append(failure) }
            pending -= 1
            guard pending == 0 else { return }
            if failures.isEmpty {
                print("FXSELFTEST ok (\(levels.count) levels, \(width) x \(height), theme \(theme.rawValue), "
                      + "bloom format \(renderer.bloomFormatForSelfTest.rawValue))")
            } else {
                print("FXSELFTEST error: \(failures.joined(separator: "; "))")
            }
        }

        for level in levels {
            guard renderer.configure(drawableSize: CGSize(width: width, height: height), level: level),
                  let target = renderer.device.makeTexture(descriptor: descriptor),
                  let commandBuffer = renderer.commandQueue.makeCommandBuffer() else {
                finish("level \(level.rawValue): setup failed")
                continue
            }
            let encoded = renderer.encodeFrame(commandBuffer: commandBuffer, target: target, fx: fx) { _, buffer, pass in
                // Stand-in for SpriteKit: a flat turf-coloured scene.
                pass.colorAttachments[0]?.clearColor = MTLClearColor(red: turf.r, green: turf.g, blue: turf.b, alpha: 1)
                buffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
            }
            guard encoded else {
                finish("level \(level.rawValue): encodeFrame returned false")
                continue
            }
            let writeImage = level == .full
            nonisolated(unsafe) let output = target
            commandBuffer.addCompletedHandler { buffer in
                var failure: String?
                if buffer.status != .completed {
                    failure = "level \(level.rawValue): command buffer status \(buffer.status.rawValue) "
                        + (buffer.error?.localizedDescription ?? "")
                } else if writeImage {
                    PostFX.writeSelfTestImage(output)
                }
                let result = failure
                Task { @MainActor in finish(result) }
            }
            commandBuffer.commit()
        }
    }

    private nonisolated static func writeSelfTestImage(_ texture: MTLTexture) {
        let width = texture.width, height = texture.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                texture.getBytes(base, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height),
                                 mipmapLevel: 0)
            }
        }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else { return }
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fxselftest.png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, nil)
        if CGImageDestinationFinalize(destination) { print("FXSELFTEST image \(url.path)") }
    }
}

extension PostFXRenderer {
    fileprivate var bloomFormatForSelfTest: MTLPixelFormat { resources.bloomFormat }
}
#endif

import AVFoundation
import UIKit

/// Plays the game's sound effects (the CC0 Dustyroom clips from the original
/// Unity project).
///
/// Uses one `AVAudioEngine` with a small pool of player nodes and buffers that
/// are decoded once at launch. `play` only enqueues onto a private serial queue:
/// the audio session, the engine, the voices and `scheduleBuffer` are touched
/// only there, so a burst of kicks (or a slow audio server) can never stall a
/// frame. The `.ambient` category respects the silent switch and mixes with
/// the user's music.
@MainActor
final class SoundManager {
    static let shared = SoundManager()

    enum Effect: String, CaseIterable, Sendable {
        case kick, wall, goal, win, lose, tap, countdown
        /// The referee's whistle for a centre-line foul. It has no clip: it is synthesised at launch.
        case foul
    }

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            let core = core, enabled = isEnabled
            core.queue.async { core.setEnabled(enabled) }
        }
    }

    private let core = SoundCore()

    private init() {
        let core = core
        core.queue.async { core.setUp() }
    }

    func play(_ effect: Effect, volume: Float = 1) {
        guard isEnabled else { return }
        let core = core
        core.queue.async { core.play(effect, volume: volume) }
    }
}

/// The audio engine behind `SoundManager`. Every member except `queue` is used only on `queue`.
private final class SoundCore: @unchecked Sendable {
    let queue = DispatchQueue(label: "airfootball.audio", qos: .userInteractive)

    private struct Voice {
        let node: AVAudioPlayerNode
        var busyUntil: CFTimeInterval = 0
    }

    private static let voiceCount = 10
    private static let fallbackSampleRate: Double = 44_100

    private let engine = AVAudioEngine()
    /// Mono float at the hardware sample rate, so nothing is resampled at play time.
    private var format: AVAudioFormat?
    /// The clips as decoded from disk (kept to convert again when the hardware rate changes).
    private var sources: [SoundManager.Effect: AVAudioPCMBuffer] = [:]
    private var buffers: [SoundManager.Effect: AVAudioPCMBuffer] = [:]
    private var voices: [Voice] = []
    private var nextVoice = 0
    private var observers: [any NSObjectProtocol] = []
    private var isSetUp = false
    private var enabled = true
    /// Mirror of `engine.isRunning`, kept by start / pause / stop and the notifications below, so a
    /// sound never has to ask the engine.
    private var running = false
    /// The mirror is checked against the engine at most this often, as a safety net.
    private var lastVerified: CFTimeInterval = 0
    private static let verifyEvery: CFTimeInterval = 1

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func setUp() {
        guard !isSetUp else { return }
        isSetUp = true

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, options: [.mixWithOthers])
        try? session.setPreferredIOBufferDuration(0.005)
        try? session.setActive(true)

        for effect in SoundManager.Effect.allCases {
            guard let url = Bundle.main.url(forResource: effect.rawValue, withExtension: "wav"),
                  let buffer = Self.readFile(url) else { continue }
            sources[effect] = buffer
        }
        if sources[.foul] == nil, let whistle = Self.whistle() { sources[.foul] = whistle }
        for _ in 0..<Self.voiceCount {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            voices.append(Voice(node: node))
        }
        adoptHardwareRate()
        start()

        let center = NotificationCenter.default
        let queue = queue
        // Observers arrive on arbitrary threads; all work happens on the audio queue.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                            queue: nil) { [weak self] _ in
            queue.async { self?.restartAfterReset() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: nil) { [weak self] _ in
            queue.async { self?.verifyAndStart() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: nil) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            queue.async {
                if type == .began {
                    // The system has stopped the engine.
                    self?.running = false
                } else {
                    self?.verifyAndStart()
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                                            queue: nil) { [weak self] _ in
            queue.async { self?.restartAfterReset() }
        })
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        if value {
            verifyAndStart()
        } else {
            engine.pause()
            running = false
        }
    }

    func play(_ effect: SoundManager.Effect, volume: Float) {
        guard enabled, let buffer = buffers[effect], !voices.isEmpty else { return }
        let now = CACurrentMediaTime()
        if running, now - lastVerified > Self.verifyEvery {
            lastVerified = now
            running = engine.isRunning
        }
        if !running { start() }
        guard running else { return }

        // Prefer an idle voice; otherwise steal the one that frees up soonest.
        var index = nextVoice
        for offset in 0..<voices.count {
            let i = (nextVoice + offset) % voices.count
            if voices[i].busyUntil <= now { index = i; break }
            if voices[i].busyUntil < voices[index].busyUntil { index = i }
        }
        nextVoice = (index + 1) % voices.count

        let node = voices[index].node
        node.volume = max(0, min(1, volume))
        node.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        voices[index].busyUntil = now + Double(buffer.frameLength) / buffer.format.sampleRate
    }

    /// Connects the voices and converts the clips for the current hardware sample rate.
    /// Only while the engine is stopped. Cheap when the rate has not changed.
    private func adoptHardwareRate() {
        let reported = AVAudioSession.sharedInstance().sampleRate
        let rate = reported >= 8_000 && reported <= 192_000 ? reported : Self.fallbackSampleRate
        if let format, format.sampleRate == rate { return }
        guard let target = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return }
        format = target
        buffers.removeAll(keepingCapacity: true)
        for (effect, source) in sources {
            if let converted = Self.convert(source, to: target) { buffers[effect] = converted }
        }
        for voice in voices {
            engine.disconnectNodeOutput(voice.node)
            engine.connect(voice.node, to: engine.mainMixerNode, format: target)
        }
        engine.prepare()
    }

    /// (Re)starts the engine and its voices after launch, an interruption or a route change.
    private func start() {
        guard enabled, !buffers.isEmpty, !running else { return }
        lastVerified = CACurrentMediaTime()
        if !engine.isRunning {
            try? AVAudioSession.sharedInstance().setActive(true)
            do { try engine.start() } catch { return }
        }
        // Player nodes stop with the engine; restart them all from a clean state.
        // (A player may only be started while the engine runs.)
        for i in voices.indices {
            voices[i].node.stop()
            voices[i].node.play()
            voices[i].busyUntil = 0
        }
        running = true
    }

    /// Back in the foreground or after an interruption: trust the engine, not the mirror.
    private func verifyAndStart() {
        guard isSetUp else { return }
        lastVerified = CACurrentMediaTime()
        running = running && engine.isRunning
        start()
    }

    /// After a configuration change (route change, sample-rate change) the engine has stopped itself.
    private func restartAfterReset() {
        guard isSetUp else { return }
        if engine.isRunning { engine.stop() }
        running = false
        adoptHardwareRate()
        start()
    }

    /// Reads a sound file as it is on disk.
    private static func readFile(_ url: URL) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil else { return nil }
        return source
    }

    /// A short referee's whistle: a pea-whistle tone with its trill and a little breath, about 0.4 s.
    private static func whistle() -> AVAudioPCMBuffer? {
        let rate = fallbackSampleRate
        let duration = 0.42
        let frames = AVAudioFrameCount(rate * duration)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        var phase = 0.0
        var noise: UInt32 = 0x2545_F491
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            // The pitch climbs into the note and wobbles as the pea rattles.
            let rise = 1 - 0.07 * exp(-t / 0.018)
            let trill = sin(2 * .pi * 34 * t)
            let frequency = 2_550 * rise * (1 + 0.012 * trill)
            phase += 2 * .pi * frequency / rate
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let breath = Double(noise >> 8) / Double(1 << 24) * 2 - 1
            let tone = sin(phase) + 0.26 * sin(2 * phase) + 0.08 * sin(3 * phase)
            let attack = min(1, t / 0.012)
            let release = min(1, (duration - t) / 0.07)
            let level = attack * release * (0.74 + 0.26 * trill)
            samples[i] = Float(0.3 * level * (tone + 0.12 * breath))
        }
        return buffer
    }

    /// Converts a clip into the engine's format (rate and channel count).
    private static func convert(_ source: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if source.format == format { return source }
        guard let converter = AVAudioConverter(from: source.format, to: format) else { return nil }
        let ratio = format.sampleRate / source.format.sampleRate
        let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return source
        }
        return status == .error ? nil : output
    }
}

/// Throttled haptic feedback.
@MainActor
final class Haptics {
    static let shared = Haptics()

    var isEnabled = true
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private let notify = UINotificationFeedbackGenerator()
    private let selection = UISelectionFeedbackGenerator()
    private var lastImpact: CFTimeInterval = 0

    private init() {
        prepare()
    }

    /// Wakes the Taptic Engine so the next impacts fire without latency.
    /// Call when a match starts; generators also re-prepare after each use.
    func prepare() {
        guard isEnabled else { return }
        light.prepare(); rigid.prepare(); heavy.prepare(); notify.prepare()
    }

    func hit(strength: Double) {
        guard isEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastImpact > 0.06 else { return }
        lastImpact = now
        let intensity = CGFloat(min(1, 0.35 + strength))
        let generator = strength > 0.55 ? rigid : light
        generator.impactOccurred(intensity: intensity)
        generator.prepare()
    }

    func goal() {
        guard isEnabled else { return }
        heavy.impactOccurred()
        notify.notificationOccurred(.success)
        heavy.prepare()
    }

    func win() {
        guard isEnabled else { return }
        notify.notificationOccurred(.success)
    }

    func lose() {
        guard isEnabled else { return }
        notify.notificationOccurred(.error)
    }

    func tick() {
        guard isEnabled else { return }
        selection.selectionChanged()
        selection.prepare()
    }

    /// Centre-line warning: a finger has been in the other half for a moment.
    func lineWarning() {
        guard isEnabled else { return }
        light.impactOccurred(intensity: 0.8)
        light.prepare()
    }

    /// Centre-line foul: the whistle.
    func foul() {
        guard isEnabled else { return }
        rigid.impactOccurred(intensity: 1)
        notify.notificationOccurred(.warning)
        rigid.prepare()
    }
}

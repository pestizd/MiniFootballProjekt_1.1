import AVFoundation
import UIKit

/// Plays the game's sound effects (the CC0 Dustyroom clips from the original
/// Unity project).
///
/// Uses one `AVAudioEngine` with a small pool of player nodes and buffers that
/// are decoded once at launch. Triggering a sound only schedules a buffer, so a
/// burst of kicks never stalls the main thread the way restarting
/// `AVAudioPlayer`s can. The `.ambient` category respects the silent switch and
/// mixes with the user's music.
@MainActor
final class SoundManager {
    static let shared = SoundManager()

    enum Effect: String, CaseIterable {
        case kick, wall, goal, win, lose, tap, countdown
    }

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled { startEngine() } else { engine.pause() }
        }
    }

    private struct Voice {
        let node: AVAudioPlayerNode
        var busyUntil: CFTimeInterval = 0
    }

    private let engine = AVAudioEngine()
    private let format: AVAudioFormat
    private var buffers: [Effect: AVAudioPCMBuffer] = [:]
    private var voices: [Voice] = []
    private var nextVoice = 0
    private var observers: [any NSObjectProtocol] = []
    private static let voiceCount = 10

    private init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, options: [.mixWithOthers])
        try? session.setActive(true)

        format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        for effect in Effect.allCases {
            guard let url = Bundle.main.url(forResource: effect.rawValue, withExtension: "wav"),
                  let buffer = Self.loadBuffer(url: url, format: format) else { continue }
            buffers[effect] = buffer
        }

        for _ in 0..<Self.voiceCount {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            voices.append(Voice(node: node))
        }
        engine.prepare()
        startEngine()

        let center = NotificationCenter.default
        // All observers run on the main queue.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartAfterReset() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.startEngine() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .ended else { return }
            MainActor.assumeIsolated { self?.startEngine() }
        })
    }

    /// (Re)starts the engine and its voices after launch, an interruption or a
    /// route change. Cheap when everything is already running.
    private func startEngine() {
        guard isEnabled, !buffers.isEmpty else { return }
        if engine.isRunning {
            for voice in voices where !voice.node.isPlaying { voice.node.play() }
            return
        }
        try? AVAudioSession.sharedInstance().setActive(true)
        do { try engine.start() } catch { return }
        // Player nodes stop with the engine; restart them all from a clean state.
        for i in voices.indices {
            voices[i].node.stop()
            voices[i].node.play()
            voices[i].busyUntil = 0
        }
    }

    /// After a configuration change (route change, sample-rate change) the
    /// engine has stopped itself.
    private func restartAfterReset() {
        if engine.isRunning { engine.stop() }
        startEngine()
    }

    func play(_ effect: Effect, volume: Float = 1) {
        guard isEnabled, let buffer = buffers[effect], !voices.isEmpty else { return }
        if !engine.isRunning { startEngine() }
        guard engine.isRunning else { return }

        // Prefer an idle voice; otherwise steal the one that frees up soonest.
        let now = CACurrentMediaTime()
        var index = nextVoice
        for offset in 0..<voices.count {
            let i = (nextVoice + offset) % voices.count
            if voices[i].busyUntil <= now { index = i; break }
            if voices[i].busyUntil < voices[index].busyUntil { index = i }
        }
        nextVoice = (index + 1) % voices.count

        let node = voices[index].node
        if !node.isPlaying { node.play() }
        node.volume = max(0, min(1, volume))
        node.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        voices[index].busyUntil = now + Double(buffer.frameLength) / buffer.format.sampleRate
    }

    /// Decodes a sound file into a buffer in the engine's format.
    private static func loadBuffer(url: URL, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url),
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil else { return nil }
        if source.format == format { return source }

        // Convert files that do not match (different rate or channel count).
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
}

import Foundation

// Real-time packets of a Nearby match (protocol version 3). Binary, little-endian, sent unreliably.
// Everything is in the HOST's coordinates, normalised to the pitch: x and y are 0...1 across the
// pitch width / height (a ball inside a goal mouth is slightly below 0 or above 1); velocities are
// pitch-widths per second (x) and pitch-heights per second (y). The guest mirrors on send and on
// receive: x' = 1 - x, y' = 1 - y, v' = -v, rotation' = rotation + pi, sides swapped.

enum NetProtocolVersion {
    /// 3: snapshots carry the goal-area rule (sizes, warnings, shrinks).
    static let current = 3
}

enum NetPacketType: UInt8 {
    case hello = 0x01
    case snapshot = 0x02
    case input = 0x03
    case heartbeat = 0x04
}

/// A paddle at the end of one simulation tick.
struct NetPaddleSample: Equatable, Sendable {
    var x: Float = 0.5
    var y: Float = 0.5
    var vx: Float = 0
    var vy: Float = 0
}

struct NetBallState: Equatable, Sendable {
    /// `Ball.id & 0x7F`.
    var id: UInt8 = 0
    var active = true
    var x: Float = 0.5
    var y: Float = 0.5
    var vx: Float = 0
    var vy: Float = 0
    /// Radians, any value (wrapped on the wire).
    var rotation: Float = 0
    /// `Ball.speedCap` in pitch heights per second.
    var speedCap: Float = 1.9
}

/// A `MatchEvent` with a wrapping id, repeated in every snapshot for `NetTuning.eventRepeatSeconds`.
struct NetEventRecord: Equatable, Sendable {
    var id: UInt8
    /// 0 countdownTick, 1 kickoff, 2 paddleHit, 3 wallHit, 4 postHit, 5 goal, 6 goldenGoal, 7 finished.
    var kind: UInt8
    /// Side raw value (paddleHit, goal, finished) or n (countdownTick), in HOST terms.
    var a: UInt8
    /// Strength * 255 (paddleHit, wallHit).
    var b: UInt8

    /// Host side: wraps an engine event.
    init(id: UInt8, event: MatchEvent) {
        self.id = id
        switch event {
        case .countdownTick(let n): kind = 0; a = UInt8(clamping: n); b = 0
        case .kickoff: kind = 1; a = 0; b = 0
        case .paddleHit(let side, let strength): kind = 2; a = UInt8(side.rawValue); b = UInt8(clamping: Int((strength * 255).rounded()))
        case .wallHit(let strength): kind = 3; a = 0; b = UInt8(clamping: Int((strength * 255).rounded()))
        case .postHit: kind = 4; a = 0; b = 0
        case .goal(let scorer): kind = 5; a = UInt8(scorer.rawValue); b = 0
        case .goldenGoal: kind = 6; a = 0; b = 0
        case .finished(let winner): kind = 7; a = UInt8(winner.rawValue); b = 0
        }
    }

    init(id: UInt8, kind: UInt8, a: UInt8, b: UInt8) {
        self.id = id; self.kind = kind; self.a = a; self.b = b
    }

    /// Guest side: the event as seen from the joining phone (sides swapped). nil for an unknown kind.
    var mirrored: MatchEvent? {
        let flipped: Side = a == UInt8(Side.bottom.rawValue) ? .top : .bottom
        let strength = Double(b) / 255
        switch kind {
        case 0: return .countdownTick(Int(a))
        case 1: return .kickoff
        case 2: return .paddleHit(flipped, strength: strength)
        case 3: return .wallHit(strength: strength)
        case 4: return .postHit
        case 5: return .goal(scorer: flipped)
        case 6: return .goldenGoal
        case 7: return .finished(winner: flipped)
        default: return nil
        }
    }
}

/// Host -> guest, 60 times a second. 54 bytes with one ball and no events, 112 at most.
struct NetSnapshotPacket: Sendable {
    /// Match number (wraps). Packets from another epoch are dropped.
    var epoch: UInt8 = 0
    /// Filled by RealtimeChannel.
    var seq: UInt16 = 0
    /// Host simulation tick this state belongs to (resets per epoch).
    var hostTick: UInt32 = 0
    /// The guest tick whose paddle sample the host had applied when it produced this state.
    var ackSeq: UInt32 = 0
    /// Filled by RealtimeChannel (RTT echo).
    var echoTime: UInt32 = 0
    /// Filled by RealtimeChannel (RTT echo).
    var echoHold: UInt16 = 0
    /// 0 countdown, 1 playing, 2 goalPause, 3 finished.
    var phase: UInt8 = 0
    /// Kick-off side / scorer / winner raw value, in HOST terms.
    var phaseSide: UInt8 = 0
    var golden = false
    var paused = false
    /// The host ran out of guest paddle samples and is holding the guest paddle still.
    var inputStarved = false
    /// The host's copy of the guest paddle was pushed off the reported position by a jammed ball.
    var guestYielded = false
    /// Seconds left in the countdown / goal pause.
    var phaseValue: Float = 0
    /// Match clock in seconds, nil when the mode has none.
    var clock: Float?
    /// Score of the host (its `.bottom`).
    var s0: UInt8 = 0
    /// Score of the guest (the host's `.top`).
    var s1: UInt8 = 0
    /// The host's own paddle.
    var hostPaddle = NetPaddleSample()
    /// The guest's paddle as the host has it.
    var guestX: Float = 0.5
    var guestY: Float = 0.5
    /// The goal-area rule (protocol 3): each paddle's size as a fraction of the full radius, and
    /// whether its penalty area warns it or it is shrunk.
    var hostScale: Float = 1
    var guestScale: Float = 1
    var hostCampWarning = false
    var hostShrunk = false
    var guestCampWarning = false
    var guestShrunk = false
    /// At most 3.
    var balls: [NetBallState] = []
    /// At most 8, oldest first.
    var events: [NetEventRecord] = []
}

/// Guest -> host, once per rendered guest frame. 38 bytes with 3 samples.
struct NetInputPacket: Sendable {
    var epoch: UInt8 = 0
    /// Guest simulation tick of `samples[0]`.
    var seq: UInt32 = 0
    /// Filled by RealtimeChannel.
    var sendTime: UInt32 = 0
    /// Filled by RealtimeChannel.
    var ackSnapshot: UInt16 = 0
    /// Filled by RealtimeChannel.
    var rttMs: UInt8 = 0
    var paused = false
    var fingerDown = false
    /// Newest first: `samples[i]` is the guest's paddle at the end of guest tick `seq - i`. 1...4 entries.
    var samples: [NetPaddleSample] = []
}

/// Constants shared by the transport and the match loop.
enum NetTuning {
    /// Simulation ticks per snapshot (120 Hz tick -> 60 snapshots a second).
    static let snapshotEveryTicks = 2
    /// Each event rides in every snapshot for this long.
    static let eventRepeatSeconds = 0.5
    /// Paddle samples per input packet.
    static let inputRedundancy = 3
    /// The guest never replays more than this many ticks (150 ms).
    static let maxReplayTicks = 18
    /// The opponent paddle is never extrapolated further than this.
    static let opponentLeadCap = 0.05
    /// Visual correction decay time constants (seconds).
    static let ballErrorDecay = 0.06
    static let opponentErrorDecay = 0.04
    /// A correction larger than this fraction of the pitch height snaps instead of blending.
    static let snapDistance = 0.2
    /// Soft / hold / hard silence thresholds (seconds).
    static let weakLinkAfter = 0.35
    static let holdAfter = 1.0
    static let stallWhilePlaying = 4.0
    static let stallWhilePaused = 15.0
    /// Both phones build their engine with this pitch: width 400, height 400 * aspect (engine units).
    static let canonicalPitchWidth = 400.0
    /// Allowed range of the shared pitch aspect (height / width).
    static let minPitchAspect = 1.6
    static let maxPitchAspect = 2.1
    /// The direct UDP channel may be used (false = MultipeerConnectivity only).
    static let directChannelEnabled = true
    /// Bonjour type of the direct channel. Must be listed in NSBonjourServices (Config/Info.plist).
    static let directServiceType = "_airfootball-rt._udp"
}

// MARK: - Binary codec (DESIGN.md 3.7.4)

/// Quantisation of the wire format. Every conversion clamps first, so no value can trap.
enum NetWire {
    static let helloSize = 7
    static let heartbeatSize = 2
    static let snapshotHeaderSize = 41
    static let ballSize = 13
    static let eventSize = 4
    static let inputHeaderSize = 14
    static let sampleSize = 8
    static let maxBalls = 3
    static let maxEvents = 8
    static let maxSamples = 4
    /// Largest packet of the protocol (snapshot with 3 balls and 8 events).
    static let maxPacketSize = snapshotHeaderSize + maxBalls * ballSize + maxEvents * eventSize

    private static func clampedInt16(_ value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        return Int16(min(max(value.rounded(), -32768), 32767))
    }

    private static func clampedUInt16(_ value: Float) -> UInt16 {
        guard value.isFinite else { return 0 }
        return UInt16(min(max(value.rounded(), 0), 65535))
    }

    /// Position: 1 / 16384 of the pitch (range about -2 ... 2).
    static func position(_ n: Float) -> Int16 { clampedInt16(n * 16384) }
    static func position(_ q: Int16) -> Float { Float(q) / 16384 }

    /// Velocity: 1 / 2048 pitch per second (range about -16 ... 16).
    static func velocity(_ v: Float) -> Int16 { clampedInt16(v * 2048) }
    static func velocity(_ q: Int16) -> Float { Float(q) / 2048 }

    /// Rotation: one turn = 65536, wrapped.
    static func rotation(_ radians: Float) -> UInt16 {
        guard radians.isFinite else { return 0 }
        let turns = radians / (2 * .pi)
        let fract = turns - turns.rounded(.down)
        return UInt16(truncatingIfNeeded: Int((fract * 65536).rounded()))
    }
    static func rotation(_ q: UInt16) -> Float { Float(q) / 65536 * 2 * .pi }

    /// Speed cap: 1 / 4096 pitch height per second (range 0 ... 16).
    static func speedCap(_ v: Float) -> UInt16 { clampedUInt16(v * 4096) }
    static func speedCap(_ q: UInt16) -> Float { Float(q) / 4096 }

    /// Seconds as milliseconds (0 ... 65.5 s).
    static func millis(_ seconds: Float) -> UInt16 { clampedUInt16(seconds * 1000) }
    static func millis(_ q: UInt16) -> Float { Float(q) / 1000 }

    /// Paddle size: 1 / 200 of the full radius (range 0 ... 1.275).
    static func scale(_ s: Float) -> UInt8 {
        guard s.isFinite else { return 200 }
        return UInt8(min(max((s * 200).rounded(), 0), 255))
    }
    static func scale(_ q: UInt8) -> Float { Float(q) / 200 }

    /// Seconds as tenths (0 ... 6553 s).
    static func tenths(_ seconds: Float) -> UInt16 { clampedUInt16(seconds * 10) }
    static func tenths(_ q: UInt16) -> Float { Float(q) / 10 }

    /// HELLO (ack = false) or HELLO-ACK (ack = true) of the direct channel.
    static func hello(key: UInt32, ack: Bool) -> Data {
        var data = Data(capacity: helloSize)
        data.append(NetPacketType.hello.rawValue)
        data.append(UInt8(NetProtocolVersion.current))
        data.append(ack ? 1 : 0)
        data.appendLE(key)
        return data
    }

    /// (key, isAck) of a HELLO / HELLO-ACK, nil for anything else or another protocol version.
    static func parseHello(_ data: Data) -> (key: UInt32, ack: Bool)? {
        guard data.count == helloSize else { return nil }
        return data.withUnsafeBytes { raw -> (key: UInt32, ack: Bool)? in
            var r = NetReader(raw)
            guard r.u8() == NetPacketType.hello.rawValue, r.u8() == UInt8(NetProtocolVersion.current) else { return nil }
            let kind = r.u8()
            guard kind <= 1 else { return nil }
            return (r.u32(), kind == 1)
        }
    }

    static func heartbeat(epoch: UInt8) -> Data {
        Data([NetPacketType.heartbeat.rawValue, epoch])
    }
}

extension Data {
    fileprivate mutating func appendLE(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    fileprivate mutating func appendLE(_ value: Int16) {
        appendLE(UInt16(bitPattern: value))
    }

    fileprivate mutating func appendLE(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }
}

/// Little-endian cursor over a received datagram. The caller checks the length first; reads past the
/// end return 0 instead of trapping.
private struct NetReader {
    private let raw: UnsafeRawBufferPointer
    private var offset = 0

    init(_ raw: UnsafeRawBufferPointer) { self.raw = raw }

    mutating func u8() -> UInt8 {
        guard offset < raw.count else { return 0 }
        defer { offset += 1 }
        return raw[offset]
    }

    mutating func u16() -> UInt16 {
        let lo = UInt16(u8())
        let hi = UInt16(u8())
        return lo | hi << 8
    }

    mutating func i16() -> Int16 { Int16(bitPattern: u16()) }

    mutating func u32() -> UInt32 {
        let lo = UInt32(u16())
        let hi = UInt32(u16())
        return lo | hi << 16
    }
}

extension NetPaddleSample {
    fileprivate func encode(into data: inout Data) {
        data.appendLE(NetWire.position(x))
        data.appendLE(NetWire.position(y))
        data.appendLE(NetWire.velocity(vx))
        data.appendLE(NetWire.velocity(vy))
    }

    fileprivate init(_ r: inout NetReader) {
        x = NetWire.position(r.i16())
        y = NetWire.position(r.i16())
        vx = NetWire.velocity(r.i16())
        vy = NetWire.velocity(r.i16())
    }
}

extension NetSnapshotPacket {
    /// Replaces the contents of `data` with this packet (the buffer's capacity is kept, so a reused
    /// `Data` does not allocate). Balls beyond 3 and events beyond 8 (the oldest) are left out.
    func encode(into data: inout Data) {
        data.removeAll(keepingCapacity: true)
        let ballCount = min(balls.count, NetWire.maxBalls)
        let eventCount = min(events.count, NetWire.maxEvents)

        data.append(NetPacketType.snapshot.rawValue)
        data.append(epoch)
        data.appendLE(seq)
        data.appendLE(hostTick)
        data.appendLE(ackSeq)
        data.appendLE(echoTime)
        data.appendLE(echoHold)
        var flags = phase & 0x03
        if phaseSide & 1 != 0 { flags |= 0x04 }
        if golden { flags |= 0x08 }
        if paused { flags |= 0x10 }
        if clock != nil { flags |= 0x20 }
        if inputStarved { flags |= 0x40 }
        if guestYielded { flags |= 0x80 }
        data.append(flags)
        data.append(UInt8(ballCount) | UInt8(eventCount) << 4)
        data.appendLE(NetWire.millis(phaseValue))
        data.appendLE(NetWire.tenths(clock ?? 0))
        data.append(s0)
        data.append(s1)
        hostPaddle.encode(into: &data)
        data.appendLE(NetWire.position(guestX))
        data.appendLE(NetWire.position(guestY))
        var camp: UInt8 = 0
        if hostCampWarning { camp |= 0x01 }
        if hostShrunk { camp |= 0x02 }
        if guestCampWarning { camp |= 0x04 }
        if guestShrunk { camp |= 0x08 }
        data.append(camp)
        data.append(NetWire.scale(hostScale))
        data.append(NetWire.scale(guestScale))
        for ball in balls.prefix(ballCount) {
            data.append((ball.id & 0x7F) | (ball.active ? 0x80 : 0))
            data.appendLE(NetWire.position(ball.x))
            data.appendLE(NetWire.position(ball.y))
            data.appendLE(NetWire.velocity(ball.vx))
            data.appendLE(NetWire.velocity(ball.vy))
            data.appendLE(NetWire.rotation(ball.rotation))
            data.appendLE(NetWire.speedCap(ball.speedCap))
        }
        // Oldest first on the wire; when there are too many, the newest ones win.
        for event in events.suffix(eventCount) {
            data.append(event.id)
            data.append(event.kind)
            data.append(event.a)
            data.append(event.b)
        }
    }

    /// nil for a wrong type byte, a short buffer or counts out of range.
    static func decode(_ data: Data) -> NetSnapshotPacket? {
        guard data.count >= NetWire.snapshotHeaderSize else { return nil }
        return data.withUnsafeBytes { raw -> NetSnapshotPacket? in
            var r = NetReader(raw)
            guard r.u8() == NetPacketType.snapshot.rawValue else { return nil }
            var p = NetSnapshotPacket()
            p.epoch = r.u8()
            p.seq = r.u16()
            p.hostTick = r.u32()
            p.ackSeq = r.u32()
            p.echoTime = r.u32()
            p.echoHold = r.u16()
            let flags = r.u8()
            p.phase = flags & 0x03
            p.phaseSide = (flags >> 2) & 1
            p.golden = flags & 0x08 != 0
            p.paused = flags & 0x10 != 0
            let hasClock = flags & 0x20 != 0
            p.inputStarved = flags & 0x40 != 0
            p.guestYielded = flags & 0x80 != 0
            let counts = r.u8()
            let ballCount = Int(counts & 0x0F)
            let eventCount = Int(counts >> 4)
            guard ballCount <= NetWire.maxBalls, eventCount <= NetWire.maxEvents,
                  raw.count >= NetWire.snapshotHeaderSize + ballCount * NetWire.ballSize + eventCount * NetWire.eventSize
            else { return nil }
            p.phaseValue = NetWire.millis(r.u16())
            let clock = NetWire.tenths(r.u16())
            p.clock = hasClock ? clock : nil
            p.s0 = r.u8()
            p.s1 = r.u8()
            p.hostPaddle = NetPaddleSample(&r)
            p.guestX = NetWire.position(r.i16())
            p.guestY = NetWire.position(r.i16())
            let camp = r.u8()
            p.hostCampWarning = camp & 0x01 != 0
            p.hostShrunk = camp & 0x02 != 0
            p.guestCampWarning = camp & 0x04 != 0
            p.guestShrunk = camp & 0x08 != 0
            p.hostScale = NetWire.scale(r.u8())
            p.guestScale = NetWire.scale(r.u8())
            p.balls.reserveCapacity(ballCount)
            for _ in 0..<ballCount {
                let head = r.u8()
                var ball = NetBallState()
                ball.id = head & 0x7F
                ball.active = head & 0x80 != 0
                ball.x = NetWire.position(r.i16())
                ball.y = NetWire.position(r.i16())
                ball.vx = NetWire.velocity(r.i16())
                ball.vy = NetWire.velocity(r.i16())
                ball.rotation = NetWire.rotation(r.u16())
                ball.speedCap = NetWire.speedCap(r.u16())
                p.balls.append(ball)
            }
            p.events.reserveCapacity(eventCount)
            for _ in 0..<eventCount {
                let id = r.u8(), kind = r.u8(), a = r.u8(), b = r.u8()
                p.events.append(NetEventRecord(id: id, kind: kind, a: a, b: b))
            }
            return p
        }
    }
}

extension NetInputPacket {
    /// Replaces the contents of `data` with this packet (capacity kept). At least one and at most
    /// four samples go out: an empty packet carries one centred sample, extra samples are left out.
    func encode(into data: inout Data) {
        data.removeAll(keepingCapacity: true)
        let count = min(max(samples.count, 1), NetWire.maxSamples)
        data.append(NetPacketType.input.rawValue)
        data.append(epoch)
        data.appendLE(seq)
        data.appendLE(sendTime)
        data.appendLE(ackSnapshot)
        data.append(rttMs)
        data.append(UInt8(count) | (fingerDown ? 0x40 : 0) | (paused ? 0x80 : 0))
        if samples.isEmpty {
            NetPaddleSample().encode(into: &data)
        } else {
            for sample in samples.prefix(count) { sample.encode(into: &data) }
        }
    }

    /// nil for a wrong type byte, a short buffer or a sample count out of range.
    static func decode(_ data: Data) -> NetInputPacket? {
        guard data.count >= NetWire.inputHeaderSize + NetWire.sampleSize else { return nil }
        return data.withUnsafeBytes { raw -> NetInputPacket? in
            var r = NetReader(raw)
            guard r.u8() == NetPacketType.input.rawValue else { return nil }
            var p = NetInputPacket()
            p.epoch = r.u8()
            p.seq = r.u32()
            p.sendTime = r.u32()
            p.ackSnapshot = r.u16()
            p.rttMs = r.u8()
            let info = r.u8()
            let count = Int(info & 0x0F)
            guard count >= 1, count <= NetWire.maxSamples,
                  raw.count >= NetWire.inputHeaderSize + count * NetWire.sampleSize else { return nil }
            p.fingerDown = info & 0x40 != 0
            p.paused = info & 0x80 != 0
            p.samples.reserveCapacity(count)
            for _ in 0..<count { p.samples.append(NetPaddleSample(&r)) }
            return p
        }
    }
}

// MARK: - Self-check (`-qaNetSelfTest`)

#if DEBUG
/// Round trip of a worst-case snapshot and input through the codec, plus the rejection cases.
enum NetSelfTest {
    private static var didRun = false
    private static let lock = NSLock()

    /// Runs once per launch when the app was started with `-qaNetSelfTest`; prints `NETSELFTEST ok`
    /// or `NETSELFTEST FAILED: <reasons>`.
    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-qaNetSelfTest") else { return }
        lock.lock()
        let first = !didRun
        didRun = true
        lock.unlock()
        guard first else { return }
        let failures = run()
        if failures.isEmpty {
            print("NETSELFTEST ok")
        } else {
            print("NETSELFTEST FAILED: " + failures.joined(separator: "; "))
        }
    }

    /// The list of failed checks (empty = all good).
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
        func near(_ a: Float, _ b: Float, _ tolerance: Float) -> Bool { abs(a - b) <= tolerance }
        let posTol: Float = 0.5 / 16384 + 1e-6
        let velTol: Float = 0.5 / 2048 + 1e-6
        func sameSample(_ a: NetPaddleSample, _ b: NetPaddleSample) -> Bool {
            near(a.x, b.x, posTol) && near(a.y, b.y, posTol) && near(a.vx, b.vx, velTol) && near(a.vy, b.vy, velTol)
        }

        // Worst-case snapshot: 3 balls (one inside a goal mouth, one inactive), 8 events, every flag set.
        var snap = NetSnapshotPacket()
        snap.epoch = 251; snap.seq = 65_530; snap.hostTick = 4_000_000_123; snap.ackSeq = 3_999_999_999
        snap.echoTime = 0xDEAD_BEEF; snap.echoHold = 12_345
        snap.phase = 2; snap.phaseSide = 1; snap.golden = true; snap.paused = true
        snap.inputStarved = true; snap.guestYielded = true
        snap.phaseValue = 1.234; snap.clock = 179.9; snap.s0 = 7; snap.s1 = 250
        snap.hostPaddle = NetPaddleSample(x: 0.123, y: 0.987, vx: -3.21, vy: 4.5)
        snap.guestX = 0.777; snap.guestY = 0.031
        snap.hostScale = 0.6; snap.guestScale = 0.835
        snap.hostCampWarning = true; snap.hostShrunk = true; snap.guestCampWarning = true; snap.guestShrunk = true
        snap.balls = [
            NetBallState(id: 0, active: true, x: 0.5, y: -0.021, vx: 1.9, vy: -1.9, rotation: 12.5, speedCap: 1.9),
            NetBallState(id: 127, active: false, x: 0.999, y: 1.03, vx: -15.9, vy: 15.9, rotation: -7.25, speedCap: 3.3),
            NetBallState(id: 42, active: true, x: 0.001, y: 0.5, vx: 0, vy: 0, rotation: 0, speedCap: 0.4),
        ]
        let engineEvents: [MatchEvent] = [
            .countdownTick(3), .kickoff, .paddleHit(.top, strength: 0.8), .wallHit(strength: 0.25),
            .postHit, .goal(scorer: .bottom), .goldenGoal, .finished(winner: .top),
        ]
        snap.events = engineEvents.enumerated().map { NetEventRecord(id: UInt8(truncatingIfNeeded: 250 + $0.offset), event: $0.element) }

        var buffer = Data()
        snap.encode(into: &buffer)
        check(buffer.count == NetWire.maxPacketSize && buffer.count == 112, "snapshot size \(buffer.count)")
        if let back = NetSnapshotPacket.decode(buffer) {
            check(back.epoch == snap.epoch && back.seq == snap.seq && back.hostTick == snap.hostTick
                  && back.ackSeq == snap.ackSeq && back.echoTime == snap.echoTime && back.echoHold == snap.echoHold,
                  "snapshot header")
            check(back.phase == 2 && back.phaseSide == 1 && back.golden && back.paused && back.inputStarved
                  && back.guestYielded, "snapshot flags")
            check(near(back.phaseValue, snap.phaseValue, 0.001) && near(back.clock ?? -1, 179.9, 0.051)
                  && back.s0 == 7 && back.s1 == 250, "snapshot phase / clock / score")
            check(sameSample(back.hostPaddle, snap.hostPaddle) && near(back.guestX, snap.guestX, posTol)
                  && near(back.guestY, snap.guestY, posTol), "snapshot paddles")
            check(near(back.hostScale, 0.6, 0.0026) && near(back.guestScale, 0.835, 0.0026)
                  && back.hostCampWarning && back.hostShrunk && back.guestCampWarning && back.guestShrunk,
                  "snapshot goal-area rule")
            check(back.balls.count == 3, "snapshot ball count")
            for (a, b) in zip(back.balls, snap.balls) {
                let turn = 2 * Float.pi
                var dr = (a.rotation - b.rotation).truncatingRemainder(dividingBy: turn)
                if dr > .pi { dr -= turn } else if dr < -.pi { dr += turn }
                check(a.id == b.id && a.active == b.active && near(a.x, b.x, posTol) && near(a.y, b.y, posTol)
                      && near(a.vx, b.vx, velTol) && near(a.vy, b.vy, velTol) && abs(dr) < 0.001
                      && near(a.speedCap, b.speedCap, 0.5 / 4096 + 1e-6), "snapshot ball \(b.id)")
            }
            check(back.events == snap.events, "snapshot events")
            let mirrored = back.events.compactMap(\.mirrored)
            check(mirrored.count == 8, "event mirroring")
        } else {
            check(false, "snapshot decode")
        }

        // Smallest snapshot: one ball, no events, no clock.
        var small = NetSnapshotPacket()
        small.balls = [NetBallState()]
        small.encode(into: &buffer)
        check(buffer.count == 54, "small snapshot size \(buffer.count)")
        check(NetSnapshotPacket.decode(buffer)?.clock == nil, "small snapshot clock")
        let plain = NetSnapshotPacket.decode(buffer)
        check(plain?.hostScale == 1 && plain?.guestScale == 1 && plain?.hostShrunk == false
              && plain?.guestCampWarning == false, "small snapshot goal-area rule")

        // A sliced buffer (non-zero start index) must decode the same.
        var padded = Data([0xAA, 0xBB, 0xCC])
        padded.append(buffer)
        check(NetSnapshotPacket.decode(padded.dropFirst(3))?.balls.count == 1, "snapshot slice")

        // Out-of-range values clamp instead of trapping.
        var wild = NetSnapshotPacket()
        wild.phaseValue = .infinity; wild.clock = -5; wild.guestX = .nan; wild.hostScale = .nan; wild.guestScale = 9
        wild.hostPaddle = NetPaddleSample(x: 1e9, y: -1e9, vx: .infinity, vy: -.infinity)
        wild.balls = Array(repeating: NetBallState(rotation: .nan, speedCap: 1e9), count: 5)
        wild.events = (0..<12).map { NetEventRecord(id: UInt8($0), kind: 3, a: 0, b: 0) }
        wild.encode(into: &buffer)
        let wildBack = NetSnapshotPacket.decode(buffer)
        check(wildBack?.balls.count == 3 && wildBack?.events.count == 8 && wildBack?.events.last?.id == 11
              && wildBack?.hostScale == 1 && wildBack?.guestScale == 1.275, "snapshot clamping")

        // Rejections.
        snap.encode(into: &buffer)
        check(NetSnapshotPacket.decode(buffer.prefix(111)) == nil, "short snapshot accepted")
        check(NetSnapshotPacket.decode(buffer.prefix(20)) == nil, "truncated snapshot accepted")
        var wrong = buffer
        wrong[wrong.startIndex] = NetPacketType.input.rawValue
        check(NetSnapshotPacket.decode(wrong) == nil, "wrong snapshot type accepted")
        var counts = buffer
        counts[counts.startIndex + 19] = 0x84
        check(NetSnapshotPacket.decode(counts) == nil, "ball count 4 accepted")
        counts[counts.startIndex + 19] = 0x93
        check(NetSnapshotPacket.decode(counts) == nil, "event count 9 accepted")
        check(NetSnapshotPacket.decode(Data()) == nil, "empty snapshot accepted")

        // Worst-case input: 4 samples, both flags.
        var input = NetInputPacket()
        input.epoch = 9; input.seq = 4_294_967_290; input.sendTime = 123_456_789; input.ackSnapshot = 65_001
        input.rttMs = 255; input.paused = true; input.fingerDown = true
        input.samples = [
            NetPaddleSample(x: 0.5, y: 0.2, vx: 2.5, vy: -2.5),
            NetPaddleSample(x: 0.51, y: 0.21, vx: 0, vy: 0),
            NetPaddleSample(x: 0, y: 1, vx: -15.99, vy: 15.99),
            NetPaddleSample(x: 0.333, y: 0.666, vx: 0.001, vy: -0.001),
        ]
        input.encode(into: &buffer)
        check(buffer.count == 46, "input size \(buffer.count)")
        if let back = NetInputPacket.decode(buffer) {
            check(back.epoch == 9 && back.seq == input.seq && back.sendTime == input.sendTime
                  && back.ackSnapshot == input.ackSnapshot && back.rttMs == 255 && back.paused && back.fingerDown,
                  "input header")
            check(back.samples.count == 4 && zip(back.samples, input.samples).allSatisfy { sameSample($0, $1) },
                  "input samples")
        } else {
            check(false, "input decode")
        }
        input.samples.removeLast()
        input.encode(into: &buffer)
        check(buffer.count == 38, "3-sample input size \(buffer.count)")
        check(NetInputPacket.decode(buffer.prefix(37)) == nil, "short input accepted")
        var zero = buffer
        zero[zero.startIndex + 13] = 0xC0
        check(NetInputPacket.decode(zero) == nil, "input with 0 samples accepted")
        zero[zero.startIndex + 13] = 0x05
        check(NetInputPacket.decode(zero) == nil, "input with 5 samples accepted")
        zero[zero.startIndex] = NetPacketType.snapshot.rawValue
        check(NetInputPacket.decode(zero) == nil, "wrong input type accepted")

        // Direct-channel handshake and heartbeat.
        let hello = NetWire.hello(key: 0xCAFE_F00D, ack: false)
        let ack = NetWire.hello(key: 0xCAFE_F00D, ack: true)
        check(hello.count == 7 && NetWire.parseHello(hello)?.key == 0xCAFE_F00D && NetWire.parseHello(hello)?.ack == false,
              "hello")
        check(NetWire.parseHello(ack)?.ack == true, "hello ack")
        check(NetWire.parseHello(hello.prefix(6)) == nil, "short hello accepted")
        check(NetWire.heartbeat(epoch: 3) == Data([0x04, 3]), "heartbeat")
        // No packet type may look like the start of a JSON control message.
        check(NetPacketType.hello.rawValue != 0x7B && NetPacketType.snapshot.rawValue != 0x7B
              && NetPacketType.input.rawValue != 0x7B && NetPacketType.heartbeat.rawValue != 0x7B, "type bytes")
        return failures
    }
}
#endif

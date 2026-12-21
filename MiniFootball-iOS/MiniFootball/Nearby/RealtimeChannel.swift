import Foundation
import Network
import os
import QuartzCore

/// The real-time link of a Nearby match: unreliable binary packets in both directions.
/// Starts on MultipeerConnectivity (`.relay`) at once and moves to a direct UDP connection
/// (`.direct`) when one comes up; falls back by itself. Receivers accept both at all times.
///
/// Threading: every method may be called from any thread and never blocks. Packets are parsed and
/// time-stamped as they arrive (on the transport's own queue) and wait in a lock-protected mailbox;
/// the match loop collects them with `takeSnapshot()` / `takeInput()` at the start of a frame.
/// Everything that touches a socket or the relay closure runs on the channel's serial queue.
final class RealtimeChannel: @unchecked Sendable {
    enum Transport: Sendable { case relay, direct }

    struct Stats: Sendable {
        var transport: Transport = .relay
        /// Smoothed round trip in milliseconds; nil until measured.
        var rttMs: Double?
        /// Share of snapshots / inputs that never arrived, over the last second, 0...100.
        var lossPercent: Double = 0
        /// Seconds since anything (including heartbeats) arrived from the peer.
        var secondsSinceReceive: Double = 0
    }

    /// The direct UDP channel may be tried in this process (`NetTuning.directChannelEnabled`, `-qaNoDirect`).
    static let directAllowed: Bool = {
        guard NetTuning.directChannelEnabled else { return false }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-qaNoDirect") { return false }
        #endif
        return true
    }()

    // MARK: Tuning (transport only)

    /// Timer period: heartbeats, HELLO retries, loss window, stall check.
    private static let timerInterval = 0.1
    /// A heartbeat goes out when nothing was sent for this long (the timer adds up to one period,
    /// so the peer never waits longer than about 250 ms).
    private static let heartbeatAfter = 0.15
    /// The direct path carries the traffic until nothing at all arrived over it for this long ...
    private static let directFreshness = 0.5
    /// ... or for this long while the relay went on delivering for `directRelayLead` after it.
    private static let directQuietAfter = 0.12
    private static let directRelayLead = 0.1
    /// While the direct path carries the traffic but no match packet arrived over it for this long,
    /// every packet also goes through the relay (the receiver drops the copy).
    private static let directDoubtAfter = 0.05
    /// After a change of path, every packet goes over both for this long.
    private static let directOverlap = 0.2
    /// The direct path takes over (again) after this many arrivals within this time.
    private static let directProofCount = 3
    private static let directProofWindow = 0.7
    /// The idle direct path is probed this often so it can take over (again).
    private static let directProbeEvery = 0.2
    /// The guest's HELLO is repeated every timer period, at most this many times.
    private static let helloTries = 30
    /// How long the guest waits for its connection to become ready, and the host for a guest.
    private static let directSetupDeadline = 20.0
    /// A gap between two timer fires longer than this means the app was suspended: the silence
    /// measured across it says nothing about the link.
    private static let suspendGap = 1.0

    // MARK: Shared state (one lock)

    private struct Shared {
        var epoch: UInt8 = 0

        // Mailbox
        var snapshot: NetSnapshotPacket?
        var hasSnapshotSeq = false
        var lastSnapshotSeq: UInt16 = 0
        var input: NetInputPacket?
        var hasInputSeq = false
        var lastInputSeq: UInt32 = 0

        // RTT echo (host side: the newest input and when it arrived)
        var hasEcho = false
        var echoSendTime: UInt32 = 0
        var echoReceivedAt: CFTimeInterval = 0
        var rttMs: Double?

        // Liveness
        var connected = false
        var lastReceive: CFTimeInterval = CACurrentMediaTime()
        /// When the newest datagram came through the relay.
        var lastRelayReceive: CFTimeInterval = -100
        var sendingDirect = false

        // Loss, over one-second windows
        var lossPercent: Double = 0
        var windowStart: CFTimeInterval = CACurrentMediaTime()
        var windowExpected = 0
        var windowReceived = 0
        var hasInputCounter = false
        var lastInputCounter: UInt8 = 0
        var lastInputSendTime: UInt32 = 0

        // Stall
        var stallTimeout: TimeInterval = NetTuning.stallWhilePlaying
        var onStall: (@Sendable () -> Void)?
        var stallFired = false

        mutating func touch(_ now: CFTimeInterval) {
            lastReceive = now
            stallFired = false
        }

        mutating func resetLossWindow(_ now: CFTimeInterval) {
            windowStart = now
            windowExpected = 0
            windowReceived = 0
        }
    }

    private let shared = OSAllocatedUnfairLock<Shared>(uncheckedState: Shared())
    private let queue = DispatchQueue(label: "airfootball.rt", qos: .userInteractive)

    // MARK: Queue-confined state (touched only on `queue`)

    private var relay: (@Sendable (Data) -> Void)?
    private var timer: DispatchSourceTimer?
    private var lastTimerFire: CFTimeInterval = 0
    private var lastSend: CFTimeInterval = 0
    private var scratch = Data(capacity: NetWire.maxPacketSize)
    private var snapshotSeq: UInt16 = 0
    private var inputCounter: UInt8 = 0

    private var listener: NWListener?
    /// Host: a connection that has not shown the key yet.
    private var candidate: NWConnection?
    /// The direct connection (host: verified; guest: the one being set up or in use).
    private var connection: NWConnection?
    private var directIsHost = false
    private var directKey: UInt32 = 0
    private var directReady = false
    private var connectionReady = false
    private var helloCount = 0
    private var directStartedAt: CFTimeInterval = 0
    private var lastDirectReceive: CFTimeInterval = -100
    /// The newest snapshot or input that came over the direct path (heartbeats and probes do not count).
    private var lastDirectMatchReceive: CFTimeInterval = -100
    private var lastDirectSend: CFTimeInterval = -100
    /// The direct path carries the traffic.
    private var directActive = false
    private var lastPathChange: CFTimeInterval = -100
    private var directProofs = 0
    private var directProofStart: CFTimeInterval = -100

    #if DEBUG
    /// `-qaNetLoss <percent>`: share of outgoing real-time packets that is thrown away.
    private let debugLoss: Double
    /// `-qaNetDelay <ms>`: every outgoing real-time packet leaves this much later.
    private let debugDelay: Double
    /// `-qaNetStats`: prints one `NETSTATS` line a second while a peer is connected.
    private let debugStats = ProcessInfo.processInfo.arguments.contains("-qaNetStats")
    private var debugStatsAt: CFTimeInterval = 0
    #endif

    init() {
        #if DEBUG
        func argument(_ name: String) -> Double {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: name), i + 1 < args.count, let value = Double(args[i + 1]),
                  value.isFinite else { return 0 }
            return value
        }
        debugLoss = min(max(argument("-qaNetLoss"), 0), 100)
        debugDelay = min(max(argument("-qaNetDelay"), 0), 2000) / 1000
        NetSelfTest.runIfRequested()
        NetLoopTest.runIfRequested()
        #endif
    }

    deinit {
        timer?.cancel()
        listener?.cancel()
        candidate?.cancel()
        connection?.cancel()
    }

    // MARK: Wiring (NearbyService only)

    /// How to send a datagram through the MCSession (`.unreliable`). Called on the channel's queue.
    func setRelay(_ send: (@Sendable (Data) -> Void)?) {
        queue.async { [self] in
            relay = send
            let now = CACurrentMediaTime()
            let isConnected = send != nil
            shared.withLockUnchecked { s in
                s.connected = isConnected
                s.touch(now)
                s.resetLossWindow(now)
                if isConnected {
                    // A new peer counts from the start: nothing of an earlier link may make its
                    // first packets look old.
                    s.snapshot = nil
                    s.input = nil
                    s.hasSnapshotSeq = false
                    s.hasInputSeq = false
                    s.hasInputCounter = false
                    s.hasEcho = false
                    s.rttMs = nil
                    s.lossPercent = 0
                    s.stallFired = false
                } else {
                    s.sendingDirect = false
                }
            }
            if isConnected {
                startTimer(now)
            } else {
                stopTimer()
            }
        }
    }

    /// Hand over a binary datagram that arrived through the MCSession (first byte is not 0x7B).
    func ingest(_ data: Data, via transport: Transport) {
        let now = CACurrentMediaTime()
        if transport == .relay, let first = data.first, first != NetPacketType.hello.rawValue,
           NetPacketType(rawValue: first) != nil {
            shared.withLockUnchecked { $0.lastRelayReceive = now }
        }
        receive(data, at: now)
    }

    /// Host: advertise the direct service and wait for the guest. No-op when the direct channel is disabled.
    func startHost(serviceName: String, key: UInt32) {
        guard Self.directAllowed else { return }
        queue.async { [self] in
            teardownDirect()
            directIsHost = true
            directKey = key
            directStartedAt = CACurrentMediaTime()
            guard let created = try? NWListener(using: Self.directParameters()) else { return }
            created.service = NWListener.Service(name: serviceName, type: NetTuning.directServiceType)
            created.stateUpdateHandler = { [weak self, weak created] state in
                guard let self, let created, self.listener === created else { return }
                if case .failed = state {
                    created.cancel()
                    self.listener = nil
                }
            }
            created.newConnectionHandler = { [weak self] incoming in
                guard let self else {
                    incoming.cancel()
                    return
                }
                self.accept(incoming)
            }
            listener = created
            created.start(queue: queue)
        }
    }

    /// Guest: connect to the host's direct service.
    func startGuest(serviceName: String, key: UInt32) {
        guard Self.directAllowed else { return }
        queue.async { [self] in
            teardownDirect()
            directIsHost = false
            directKey = key
            directStartedAt = CACurrentMediaTime()
            let endpoint = NWEndpoint.service(name: serviceName, type: NetTuning.directServiceType,
                                              domain: "local.", interface: nil)
            let created = NWConnection(to: endpoint, using: Self.directParameters())
            connection = created
            watch(created)
            created.start(queue: queue)
            armReceive(created)
        }
    }

    /// Tear everything down (idempotent).
    func stop() {
        queue.async { [self] in
            teardownDirect()
            relay = nil
            stopTimer()
            shared.withLockUnchecked { s in
                s.connected = false
                s.sendingDirect = false
                s.snapshot = nil
                s.input = nil
                s.onStall = nil
                s.stallFired = false
            }
        }
    }

    // MARK: Match loop (MatchController; main thread)

    /// Drop anything queued from another match and start counting afresh.
    func resetForMatch(epoch: UInt8) {
        let now = CACurrentMediaTime()
        shared.withLockUnchecked { s in
            s.epoch = epoch
            // A snapshot that already belongs to the new match stays (it can overtake the reliable
            // `.rematch`). Inputs carry no match state (the guest's ticks count on), so they stay too.
            if let pending = s.snapshot, pending.epoch != epoch { s.snapshot = nil }
            s.lossPercent = 0
            s.resetLossWindow(now)
            s.touch(now)
        }
    }

    func send(snapshot: NetSnapshotPacket) {
        queue.async { [self] in
            var packet = snapshot
            let now = CACurrentMediaTime()
            snapshotSeq &+= 1
            packet.seq = snapshotSeq
            // 0xFFFF = "no echo": nothing received yet, or held too long to be worth measuring.
            packet.echoTime = 0
            packet.echoHold = 0xFFFF
            shared.withLockUnchecked { s in
                guard s.hasEcho else { return }
                let hold = (now - s.echoReceivedAt) * 10_000
                if hold >= 0, hold < 65_000 {
                    packet.echoTime = s.echoSendTime
                    packet.echoHold = UInt16(hold)
                }
            }
            packet.encode(into: &scratch)
            transmit(scratch, now: now)
        }
    }

    func send(input: NetInputPacket) {
        queue.async { [self] in
            var packet = input
            let now = CACurrentMediaTime()
            packet.sendTime = Self.milliseconds(now)
            (packet.ackSnapshot, packet.rttMs) = shared.withLockUnchecked { s -> (UInt16, UInt8) in
                // 0 = not measured yet.
                let rtt = s.rttMs.map { UInt8(min(max($0.rounded(), 1), 255)) } ?? 0
                return (s.lastSnapshotSeq, rtt)
            }
            packet.encode(into: &scratch)
            // Bits 4-5 of byte 13 are free in the layout: a 2-bit packet counter, so the host can tell
            // lost packets from frames that advanced the tick by more than one.
            inputCounter = (inputCounter &+ 1) & 0x03
            if scratch.count > 13 {
                scratch[scratch.startIndex + 13] |= inputCounter << 4
            }
            transmit(scratch, now: now)
        }
    }

    /// The newest snapshot that has not been taken yet, or nil.
    func takeSnapshot() -> NetSnapshotPacket? {
        shared.withLockUnchecked { s in
            let packet = s.snapshot
            s.snapshot = nil
            return packet
        }
    }

    /// The newest input packet that has not been taken yet, or nil.
    func takeInput() -> NetInputPacket? {
        shared.withLockUnchecked { s in
            let packet = s.input
            s.input = nil
            return packet
        }
    }

    var stats: Stats {
        let now = CACurrentMediaTime()
        return shared.withLockUnchecked { s in
            Stats(transport: s.sendingDirect ? .direct : .relay, rttMs: s.rttMs, lossPercent: s.lossPercent,
                  secondsSinceReceive: max(0, now - s.lastReceive))
        }
    }

    /// Silence longer than this calls `onStall` once (4 s while playing, 15 s while paused).
    var stallTimeout: TimeInterval {
        get { shared.withLockUnchecked { $0.stallTimeout } }
        set {
            shared.withLockUnchecked { s in
                let value = max(newValue, 0.5)
                // A shorter limit starts the silence window again: silence that was fine under the
                // old limit (a paused match) must not end the match the moment play resumes.
                if value < s.stallTimeout { s.lastReceive = CACurrentMediaTime() }
                s.stallTimeout = value
            }
        }
    }

    /// Called on the MAIN queue when the peer has been silent for `stallTimeout`.
    var onStall: (@Sendable () -> Void)? {
        get { shared.withLockUnchecked { $0.onStall } }
        set { shared.withLockUnchecked { $0.onStall = newValue } }
    }

    // MARK: - Receiving (any thread)

    private static func milliseconds(_ time: CFTimeInterval) -> UInt32 {
        UInt32(truncatingIfNeeded: Int64(time * 1000))
    }

    /// Parses one datagram and files it in the mailbox. HELLO packets are not handled here.
    private func receive(_ data: Data, at now: CFTimeInterval) {
        guard let first = data.first, let type = NetPacketType(rawValue: first) else { return }
        switch type {
        case .hello:
            return

        case .heartbeat:
            guard data.count >= NetWire.heartbeatSize else { return }
            shared.withLockUnchecked { $0.touch(now) }

        case .snapshot:
            guard let packet = NetSnapshotPacket.decode(data) else { return }
            let nowMs = Self.milliseconds(now)
            shared.withLockUnchecked { s in
                s.touch(now)
                var advance = 1
                if s.hasSnapshotSeq {
                    let delta = Int16(truncatingIfNeeded: packet.seq &- s.lastSnapshotSeq)
                    // Old or repeated: the mailbox already holds something newer.
                    guard delta > 0 else { return }
                    advance = Int(delta)
                }
                s.hasSnapshotSeq = true
                s.lastSnapshotSeq = packet.seq
                s.windowExpected += advance
                s.windowReceived += 1
                s.snapshot = packet
                if packet.echoHold != 0xFFFF {
                    let elapsed = Double(Int32(truncatingIfNeeded: nowMs &- packet.echoTime))
                    let rtt = elapsed - Double(packet.echoHold) / 10
                    if rtt > -5, rtt < 2000 {
                        let sample = max(rtt, 0)
                        s.rttMs = s.rttMs.map { $0 + (sample - $0) / 8 } ?? sample
                    }
                }
            }

        case .input:
            guard let packet = NetInputPacket.decode(data) else { return }
            let counter = (data[data.startIndex + 13] >> 4) & 0x03
            shared.withLockUnchecked { s in
                s.touch(now)
                // A copy that came over the other path, or an older packet overtaken by a newer one:
                // it is news of the link only, not a packet to count.
                if s.hasInputCounter {
                    let age = Int32(truncatingIfNeeded: packet.sendTime &- s.lastInputSendTime)
                    // (Two packets of the same millisecond differ in their counter.)
                    if age < 0 || (age == 0 && counter == s.lastInputCounter) {
                        let delta = Int32(truncatingIfNeeded: packet.seq &- s.lastInputSeq)
                        // ... unless the sender clearly started counting again.
                        if !s.hasInputSeq || delta > -1200 { return }
                    }
                }
                s.lastInputSendTime = packet.sendTime
                s.hasEcho = true
                s.echoSendTime = packet.sendTime
                s.echoReceivedAt = now
                if packet.rttMs > 0 { s.rttMs = Double(packet.rttMs) }

                // Loss: the 2-bit counter advances by one per packet sent.
                if s.hasInputCounter {
                    let step = Int((counter &- s.lastInputCounter) & 0x03)
                    s.windowExpected += step == 0 ? 4 : step
                } else {
                    s.windowExpected += 1
                }
                s.windowReceived += 1
                s.hasInputCounter = true
                s.lastInputCounter = counter

                if s.hasInputSeq {
                    let delta = Int32(truncatingIfNeeded: packet.seq &- s.lastInputSeq)
                    // Not newer: drop it, unless the sender clearly started counting again.
                    guard delta > 0 || delta < -1200 else { return }
                }
                s.hasInputSeq = true
                s.lastInputSeq = packet.seq
                s.input = packet
            }
        }
    }

    // MARK: - Sending (queue)

    /// A real-time packet: subject to the DEBUG loss / delay switches.
    private func transmit(_ data: Data, now: CFTimeInterval) {
        #if DEBUG
        if debugLoss > 0, Double.random(in: 0..<100) < debugLoss {
            lastSend = now
            return
        }
        if debugDelay > 0 {
            lastSend = now
            let copy = data
            queue.asyncAfter(deadline: .now() + debugDelay) { [weak self] in
                self?.rawSend(copy, now: CACurrentMediaTime())
            }
            return
        }
        #endif
        rawSend(data, now: now)
    }

    /// Direct while that path is proven and alive, otherwise the relay; both while there is doubt.
    private func rawSend(_ data: Data, now: CFTimeInterval) {
        if directActive {
            let quiet = now - lastDirectReceive
            var dead = !directReady || connection == nil || quiet > Self.directFreshness
            if !dead, quiet > Self.directQuietAfter {
                // Silent, while the relay goes on delivering: the direct path stopped, not the peer.
                let relayReceive = shared.withLockUnchecked { $0.lastRelayReceive }
                dead = relayReceive - lastDirectReceive > Self.directRelayLead
            }
            if dead { setDirectActive(false, now: now) }
        }
        let overlap = now - lastPathChange < Self.directOverlap
        var sent = false
        if directActive, let connection {
            connection.send(content: data, completion: .idempotent)
            lastDirectSend = now
            sent = true
            // Nothing of the match is coming back this way: the path may be dying, or work in one
            // direction only. The relay carries a copy until that is clear.
            if overlap || now - lastDirectMatchReceive > Self.directDoubtAfter, let relay { relay(data) }
        } else if let relay {
            relay(data)
            sent = true
            if overlap, directReady, let connection {
                connection.send(content: data, completion: .idempotent)
                lastDirectSend = now
            }
        }
        if sent { lastSend = now }
    }

    private func setDirectActive(_ active: Bool, now: CFTimeInterval) {
        directProofs = 0
        directProofStart = -100
        guard directActive != active else { return }
        directActive = active
        lastPathChange = now
        shared.withLockUnchecked { $0.sendingDirect = active }
    }

    /// Something arrived over the verified direct connection.
    private func noteDirectReceive(_ now: CFTimeInterval) {
        lastDirectReceive = now
        guard !directActive, directReady else { return }
        // One stray arrival proves nothing: a path with bursts of loss would take the traffic and drop it.
        if now - directProofStart > Self.directProofWindow {
            directProofStart = now
            directProofs = 0
        }
        directProofs += 1
        if directProofs >= Self.directProofCount { setDirectActive(true, now: now) }
    }

    // MARK: - Timer (queue)

    private func startTimer(_ now: CFTimeInterval) {
        guard timer == nil else { return }
        lastTimerFire = now
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + Self.timerInterval, repeating: Self.timerInterval, leeway: .milliseconds(10))
        source.setEventHandler { [weak self] in self?.timerFired() }
        timer = source
        source.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func timerFired() {
        let now = CACurrentMediaTime()
        let wasSuspended = now - lastTimerFire > Self.suspendGap
        lastTimerFire = now

        // Direct channel housekeeping.
        if connection != nil || listener != nil || candidate != nil {
            if !directReady, now - directStartedAt > Self.directSetupDeadline {
                teardownDirect()
            } else if !directIsHost, connectionReady, !directReady {
                if helloCount < Self.helloTries {
                    sendHello()
                } else {
                    teardownDirect()
                }
            }
        }

        // Keep the peer's silence timer quiet (also while paused: the frame loop is stopped then).
        let (epoch, connected) = shared.withLockUnchecked { ($0.epoch, $0.connected) }
        if connected, now - lastSend >= Self.heartbeatAfter {
            rawSend(NetWire.heartbeat(epoch: epoch), now: now)
        }
        // Probe the direct path while it is not carrying the traffic, so it can take over (again).
        if directReady, let connection, now - lastDirectSend >= Self.directProbeEvery {
            connection.send(content: NetWire.heartbeat(epoch: epoch), completion: .idempotent)
            lastDirectSend = now
        }

        // Loss window and stall.
        let stalled: (@Sendable () -> Void)? = shared.withLockUnchecked { s in
            if wasSuspended {
                s.touch(now)
                s.resetLossWindow(now)
                return nil
            }
            if now - s.windowStart >= 1 {
                if s.windowExpected > 0 {
                    let lost = max(s.windowExpected - s.windowReceived, 0)
                    s.lossPercent = min(100, Double(lost) / Double(s.windowExpected) * 100)
                } else {
                    s.lossPercent = 0
                }
                s.resetLossWindow(now)
            }
            guard s.connected, !s.stallFired, now - s.lastReceive > s.stallTimeout, let callback = s.onStall else {
                return nil
            }
            s.stallFired = true
            return callback
        }
        if let stalled {
            DispatchQueue.main.async { stalled() }
        }

        #if DEBUG
        if debugStats, connected, now - debugStatsAt >= 1 {
            debugStatsAt = now
            let stats = stats
            let rtt = stats.rttMs.map { String(format: "%.1f", $0) } ?? "--"
            print("NETSTATS \(stats.transport == .direct ? "direct" : "relay") rtt \(rtt) ms loss "
                  + String(format: "%.1f", stats.lossPercent) + " % silent "
                  + String(format: "%.2f", stats.secondsSinceReceive) + " s" + (stalled != nil ? " STALL" : ""))
        }
        #endif
    }

    // MARK: - Direct UDP channel (queue)

    private static func directParameters() -> NWParameters {
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        parameters.serviceClass = .interactiveVideo
        parameters.allowLocalEndpointReuse = true
        return parameters
    }

    /// Host: a datagram from a new remote endpoint. It becomes the direct connection once it shows the key.
    private func accept(_ incoming: NWConnection) {
        guard directIsHost, listener != nil, connection == nil else {
            incoming.cancel()
            return
        }
        candidate?.cancel()
        candidate = incoming
        watch(incoming)
        incoming.start(queue: queue)
        armReceive(incoming)
    }

    private func watch(_ target: NWConnection) {
        target.stateUpdateHandler = { [weak self, weak target] state in
            guard let self, let target else { return }
            switch state {
            case .ready:
                guard self.connection === target else { return }
                self.connectionReady = true
                if !self.directIsHost, !self.directReady { self.sendHello() }
            case .failed, .cancelled:
                self.dropped(target)
            default:
                break
            }
        }
    }

    private func armReceive(_ target: NWConnection) {
        target.receiveMessage { [weak self, weak target] data, _, _, error in
            guard let self, let target, self.connection === target || self.candidate === target else { return }
            if let data, !data.isEmpty {
                self.directReceived(data, from: target)
            }
            if error != nil {
                self.dropped(target)
                return
            }
            // `directReceived` may have dropped or replaced it.
            guard self.connection === target || self.candidate === target else { return }
            self.armReceive(target)
        }
    }

    private func directReceived(_ data: Data, from source: NWConnection) {
        let now = CACurrentMediaTime()
        if data.first == NetPacketType.hello.rawValue {
            guard let hello = NetWire.parseHello(data), hello.key == directKey else { return }
            if directIsHost {
                guard !hello.ack else { return }
                if candidate === source {
                    // The guest showed the key: this is the direct link. Nobody else is expected.
                    candidate = nil
                    connection = source
                    connectionReady = true
                    directReady = true
                    listener?.cancel()
                    listener = nil
                }
                guard connection === source else { return }
                noteDirectReceive(now)
                // Answer every HELLO: an ACK may have been lost.
                source.send(content: NetWire.hello(key: directKey, ack: true), completion: .idempotent)
                lastDirectSend = now
            } else if hello.ack, connection === source {
                directReady = true
                noteDirectReceive(now)
            }
            return
        }
        // Game packets count only on the verified connection (host) / the connection we opened (guest).
        guard connection === source else { return }
        noteDirectReceive(now)
        if let first = data.first, first == NetPacketType.snapshot.rawValue || first == NetPacketType.input.rawValue {
            lastDirectMatchReceive = now
        }
        receive(data, at: now)
    }

    private func sendHello() {
        guard let connection else { return }
        helloCount += 1
        connection.send(content: NetWire.hello(key: directKey, ack: false), completion: .idempotent)
    }

    /// A connection failed or was cancelled: forget it quietly. The relay carries on.
    private func dropped(_ target: NWConnection) {
        if candidate === target {
            candidate = nil
            target.cancel()
        } else if connection === target {
            teardownDirect()
        }
    }

    private func teardownDirect() {
        let oldListener = listener
        let oldCandidate = candidate
        let oldConnection = connection
        listener = nil
        candidate = nil
        connection = nil
        directReady = false
        connectionReady = false
        helloCount = 0
        lastDirectReceive = -100
        lastDirectMatchReceive = -100
        lastDirectSend = -100
        directActive = false
        lastPathChange = -100
        directProofs = 0
        directProofStart = -100
        oldListener?.cancel()
        oldCandidate?.cancel()
        oldConnection?.cancel()
        shared.withLockUnchecked { s in
            if s.sendingDirect { s.sendingDirect = false }
        }
    }
}

// MARK: - Loopback check (`-qaNetLoopTest`)

#if DEBUG
/// Two channels in one process, wired back to back: 5 s of snapshots and inputs at 60 Hz over the relay
/// closures (and over the direct UDP channel when it comes up), then one side falls silent and the
/// other must report the stall. Prints `NETLOOP` progress lines and `NETLOOPTEST ok` / `FAILED`.
/// Honours `-qaNoDirect`, `-qaNetLoss` and `-qaNetDelay`.
enum NetLoopTest {
    private static let lock = OSAllocatedUnfairLock<Bool>(initialState: false)

    private final class Counters: @unchecked Sendable {
        let lock = NSLock()
        var snapshots = 0
        var inputs = 0
        var orderOK = true
        var lastTick: UInt32 = 0
        var lastSeq: UInt32 = 0
        var stalled = false
    }

    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-qaNetLoopTest") else { return }
        // The channels made below come through the same initializer: run once.
        let first = lock.withLock { done -> Bool in
            if done { return false }
            done = true
            return true
        }
        guard first else { return }
        DispatchQueue.global(qos: .userInitiated).async { run() }
    }

    private static func run() {
        let host = RealtimeChannel()
        let guest = RealtimeChannel()
        let counters = Counters()
        host.setRelay { [weak guest] data in guest?.ingest(data, via: .relay) }
        guest.setRelay { [weak host] data in host?.ingest(data, via: .relay) }
        host.resetForMatch(epoch: 1)
        guest.resetForMatch(epoch: 1)
        let name = "looptest-" + String(UInt32.random(in: 0...UInt32.max), radix: 16)
        let key = UInt32.random(in: 1...UInt32.max)
        host.startHost(serviceName: name, key: key)
        guest.startGuest(serviceName: name, key: key)
        host.stallTimeout = 0.5
        host.onStall = {
            counters.lock.lock()
            counters.stalled = true
            counters.lock.unlock()
        }

        let frames = 300
        var sawDirect = false
        for i in 1...frames {
            var snapshot = NetSnapshotPacket()
            snapshot.epoch = 1
            snapshot.hostTick = UInt32(i * 2)
            snapshot.balls = [NetBallState()]
            host.send(snapshot: snapshot)
            var input = NetInputPacket()
            input.epoch = 1
            input.seq = UInt32(i * 2)
            input.samples = [NetPaddleSample(), NetPaddleSample(), NetPaddleSample()]
            guest.send(input: input)
            Thread.sleep(forTimeInterval: 1.0 / 60)

            counters.lock.lock()
            if let got = guest.takeSnapshot() {
                counters.snapshots += 1
                if got.hostTick <= counters.lastTick || got.epoch != 1 || got.balls.count != 1 { counters.orderOK = false }
                counters.lastTick = got.hostTick
            }
            if let got = host.takeInput() {
                counters.inputs += 1
                if got.seq <= counters.lastSeq || got.samples.count != 3 { counters.orderOK = false }
                counters.lastSeq = got.seq
            }
            counters.lock.unlock()

            if i % 60 == 0 {
                let h = host.stats, g = guest.stats
                if h.transport == .direct && g.transport == .direct { sawDirect = true }
                func text(_ stats: RealtimeChannel.Stats) -> String {
                    let rtt = stats.rttMs.map { String(format: "%.1f", $0) } ?? "--"
                    return "\(stats.transport == .direct ? "direct" : "relay") rtt \(rtt) ms loss "
                        + String(format: "%.1f", stats.lossPercent) + " %"
                }
                counters.lock.lock()
                print("NETLOOP \(i / 60) s: snapshots \(counters.snapshots) inputs \(counters.inputs) | host \(text(h)) | guest \(text(g))")
                counters.lock.unlock()
            }
        }

        // The guest falls silent: the host must notice within its stall timeout (plus timer slack).
        let guestRTT = guest.stats.rttMs
        let hostRTT = host.stats.rttMs
        guest.stop()
        // The report arrives on the main queue, which is busy while the app is still launching.
        var stalled = false
        var waited = 0.0
        while !stalled && waited < 5 {
            Thread.sleep(forTimeInterval: 0.1)
            waited += 0.1
            counters.lock.lock()
            stalled = counters.stalled
            counters.lock.unlock()
        }
        let silence = host.stats.secondsSinceReceive
        host.stop()

        counters.lock.lock()
        let snapshots = counters.snapshots, inputs = counters.inputs
        let orderOK = counters.orderOK
        counters.lock.unlock()

        let args = ProcessInfo.processInfo.arguments
        let impaired = args.contains("-qaNetLoss") || args.contains("-qaNetDelay")
        let wanted = impaired ? frames / 2 : frames * 9 / 10
        var failures: [String] = []
        if snapshots < wanted { failures.append("snapshots \(snapshots)/\(frames)") }
        if inputs < wanted { failures.append("inputs \(inputs)/\(frames)") }
        if !orderOK { failures.append("order or content") }
        if guestRTT == nil { failures.append("guest rtt not measured") }
        if hostRTT == nil { failures.append("host rtt not reported") }
        if !stalled { failures.append("stall not reported") }
        if silence < 0.5 { failures.append("silence \(silence)") }
        let direct = RealtimeChannel.directAllowed ? (sawDirect ? "direct up" : "direct did not come up (relay only)") : "direct off"
        if failures.isEmpty {
            print("NETLOOPTEST ok: snapshots \(snapshots)/\(frames) inputs \(inputs)/\(frames), \(direct), stall reported after "
                  + String(format: "%.1f s", waited))
        } else {
            print("NETLOOPTEST FAILED (\(direct)): " + failures.joined(separator: "; "))
        }
    }
}
#endif

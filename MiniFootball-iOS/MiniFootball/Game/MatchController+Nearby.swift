import Foundation
import QuartzCore
import UIKit

// The match loop of a Nearby match.
//
// Both phones run the same fixed 120 Hz simulation on the same canonical pitch. Each phone owns its
// own paddle. The host owns the ball, the score, the clock and the phases. The joining phone predicts
// the ball with the real engine: every snapshot says which of its paddle samples the host had applied,
// so it restores the host's state, replays its own paddle from there to the present and blends the
// difference to what was on screen away. No clock is estimated anywhere.

/// How good the Nearby link is right now.
enum LinkQuality: Equatable, Sendable { case good, fair, poor }

/// A paddle at the end of one simulation tick (engine units of the phone that stores it).
struct NearbyPaddleSample {
    var seq: UInt32 = 0
    var valid = false
    var position: Vec2 = .zero
    var velocity: Vec2 = .zero
}

/// Everything the Nearby match loop keeps between frames. Lives in `MatchController.net`.
struct NearbyLoopState {
    static let historySize = 64
    static let inputRingSize = 32
    static let maxBalls = 3

    /// Match number on the wire. Packets from another match are dropped.
    var epoch: UInt8 = 0

    // MARK: Host
    var hostTick: UInt32 = 0
    var lastSnapshotTick: UInt32 = 0
    var sentSnapshot = false
    /// Frames in a row the host stood still (waiting for the other phone).
    var waitingFrames = 0
    /// Guest paddle samples by guest tick.
    var inputRing = [NearbyPaddleSample](repeating: NearbyPaddleSample(), count: NearbyLoopState.inputRingSize)
    var hasInput = false
    var newestInputSeq: UInt32 = 0
    var hasUsedInput = false
    var lastUsedSeq: UInt32 = 0
    var starveTicks = 0
    /// When the newest input packet arrived (heartbeats do not count).
    var lastInputTime: Double = 0
    /// The guest paddle as the host drives it right now.
    var guestSample = NearbyPaddleSample()
    var eventLog: [(record: NetEventRecord, tick: UInt32)] = []
    var nextEventID: UInt8 = 0
    var outSnapshot = NetSnapshotPacket()

    // MARK: Guest
    /// Guest simulation tick. Keeps counting across rematches.
    var localSeq: UInt32 = 0
    /// The own paddle by guest tick.
    var history = [NearbyPaddleSample](repeating: NearbyPaddleSample(), count: NearbyLoopState.historySize)
    var hasSnapshot = false
    var lastAck: UInt32 = 0
    /// Ticks the host ran after it applied `lastAck` without a newer sample of ours: its state is
    /// that many ticks newer than the sample, so that many fewer are replayed.
    var hostStarve: UInt32 = 0
    /// `hostTick - ackSeq` at the last snapshot whose state was level with the sample it acknowledged.
    var hasAckGap = false
    var ackGap: Int32 = 0
    /// The gap was wider than `ackGap` when the host last applied a new sample, and how wide.
    var ackGapWidened = false
    var widenedAckGap: Int32 = 0
    var lastHostTick: UInt32 = 0
    /// The host is standing still (it lost sight of this phone): do not run ahead of it.
    var hostFrozen = false
    var hasEventBase = false
    var lastEventID: UInt8 = 0
    /// The opponent's paddle at the newest snapshot (this phone's coordinates).
    var oppPos: Vec2 = .zero
    var oppVel: Vec2 = .zero
    /// What is drawn minus what is simulated; decays to zero.
    var offsetIDs = [Int](repeating: -1, count: NearbyLoopState.maxBalls)
    var offsets = [Vec2](repeating: .zero, count: NearbyLoopState.maxBalls)
    var opponentOffset: Vec2 = .zero
    /// Guest tick of the last contact sound, per kind (0 own paddle, 1 wall, 2 post).
    var lastLocalContact = [UInt32](repeating: 0, count: 3)
    var hasLocalContact = [Bool](repeating: false, count: 3)
    var lastRemoteContact = [UInt32](repeating: 0, count: 3)
    var hasRemoteContact = [Bool](repeating: false, count: 3)
    /// A snapshot of the next match arrived before the reliable `.rematch`: that message is then ignored.
    var rematchesAhead = 0
    /// The finger moved this frame.
    var touched = false
    var outInput = NetInputPacket()
    var scratchBalls: [Ball] = []
    var scratchScores = [0, 0]
    var beforeIDs = [Int](repeating: -1, count: NearbyLoopState.maxBalls)
    var beforePositions = [Vec2](repeating: .zero, count: NearbyLoopState.maxBalls)
    var beforeCount = 0
    /// `-qaNoPredict` (DEBUG): draw the host's ball without prediction.
    var predict = true
    var lastSnapshotTime: Double = 0

    // MARK: Both
    var qualityTimer: Double = 0
    /// For the DEBUG part of `linkSummary`.
    var lastReplayTicks = 0
    var meanCorrection: Double = 0
    /// `-qaTickRate` (DEBUG): one line of loop statistics per second.
    var debugLog = false
    var debugTimer: Double = 0
    var debugSnapshots = 0
    var debugMaxCorrection: Double = 0
    var debugSnaps = 0

    func offset(forBall id: Int) -> Vec2 {
        for i in 0..<NearbyLoopState.maxBalls where offsetIDs[i] == id { return offsets[i] }
        return .zero
    }

    mutating func clearOffsets() {
        for i in 0..<NearbyLoopState.maxBalls {
            offsetIDs[i] = -1
            offsets[i] = .zero
        }
        opponentOffset = .zero
    }

    /// Forget everything that belongs to the match that just ended (guest side).
    mutating func resetGuestMatch() {
        hasSnapshot = false
        hostFrozen = false
        lastHostTick = 0
        hostStarve = 0
        hasAckGap = false
        ackGapWidened = false
        clearOffsets()
        for i in 0..<3 {
            hasLocalContact[i] = false
            hasRemoteContact[i] = false
        }
        lastReplayTicks = 0
        meanCorrection = 0
    }
}

// MARK: - Contract (DESIGN.md 2.7)

extension MatchController {
    /// Nearby only, e.g. "Ping 12 ms · Direct". Not observed: read it when the pause menu opens.
    var linkSummary: String? {
        guard nearbyRole != nil, let link else { return nil }
        let stats = link.realtime.stats
        let ping = stats.rttMs.map { "Ping \(Int(max(0, $0).rounded())) ms" } ?? "Ping --"
        var text = ping + " · " + (stats.transport == .direct ? "Direct" : "Relay")
        #if DEBUG
        if nearbyRole == .guest {
            text += " · replay \(net.lastReplayTicks) · fix " + String(format: "%.1f", net.meanCorrection) + " pt"
        }
        #endif
        return text
    }

    /// Where to draw a ball this frame (engine units): tick position, plus the sub-tick lead, plus the
    /// decaying network correction on the joining phone.
    func renderPosition(of ball: Ball) -> Vec2 {
        // Balls keep their velocity while the engine does not move them (countdown, final whistle):
        // a lead there would only make a ball that stands still shake.
        let live = engine?.phase == .playing
        let lead = live ? renderLead : 0
        guard nearbyRole == .guest else { return ball.position + ball.velocity * lead }
        if !net.predict {
            // A/B mode: the host's ball, carried along its path for at most 100 ms.
            let age = min(max(CACurrentMediaTime() - net.lastSnapshotTime, 0), 0.1)
            return ball.position + ball.velocity * (net.hasSnapshot && live ? age : 0)
        }
        return ball.position + ball.velocity * lead + net.offset(forBall: ball.id)
    }

    /// Where to draw a paddle this frame (engine units). Paddles get no lead: they follow the finger.
    func renderPosition(of side: Side) -> Vec2 {
        guard let engine else { return .zero }
        let position = engine.paddle(side).position
        if side == .top && nearbyRole == .guest { return position + net.opponentOffset }
        return position
    }
}

// MARK: - Lifecycle

extension MatchController {
    /// Connects this match to the other phone.
    func attach(link: NearbyService, role: NearbyRole) {
        bindNearby(link: link, role: role, fieldAspect: link.matchStart?.fieldAspect)
        net = NearbyLoopState()
        #if DEBUG
        net.predict = !QA.flag("-qaNoPredict")
        net.debugLog = QA.flag("-qaTickRate")
        #endif
        engine?.predictOnly = role == .guest
        // The joining phone's ball comes with the host's first update.
        if role == .guest { engine?.clearBalls() }
        makeAI()
        link.onDisconnect = { [weak self] in
            guard let self else { return }
            self.loseConnection("\(self.away.name) disconnected")
        }
        link.setHandler { [weak self] message in self?.receive(message) }
        link.realtime.stallTimeout = NetTuning.stallWhilePlaying
        link.realtime.onStall = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.connectionLost == nil else { return }
                self.loseConnection("\(self.away.name) disconnected")
                // The session may still be up (silence in one direction, or the other phone asleep
                // in the background): say goodbye and stop the heartbeats, so the other phone ends
                // the match too instead of waiting on a pitch that never moves.
                self.link?.send(.bye, reliable: true)
                self.link?.realtime.stop()
            }
        }
        link.realtime.resetForMatch(epoch: net.epoch)
    }

    /// Leaving the match: tell the other phone, then hang up.
    func leave() {
        guard let link else { return }
        link.onDisconnect = nil
        link.realtime.onStall = nil
        if connectionLost == nil { link.send(.bye, reliable: true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { link.stop() }
        unbindNearby()
    }

    func loseConnection(_ message: String) {
        guard connectionLost == nil else { return }
        setConnectionLost(message)
        setPausedByRemote(true)
        setLinkQuality(nil)
        Haptics.shared.lose()
    }

    /// Reliable control messages. The real-time packets do not come through here.
    func receive(_ message: NetMessage) {
        switch message {
        case .ready:
            remoteReady = true
        case .pause(let paused):
            guard connectionLost == nil else { return }
            if !paused, isPausedNow, !appIsActive {
                // Nobody is at this phone (Control Center, a call, the app switcher): stay paused
                // and put the other phone back on its pause menu.
                link?.send(.pause(true), reliable: true)
                return
            }
            setPausedByRemote(paused)
        case .rematchRequest:
            // Only from the result screen: a request that crossed the host's own rematch is stale.
            // A match this phone already gave up on stays over.
            if nearbyRole == .host, isFinished, connectionLost == nil {
                rematch()
                // The new match waits for this phone's player (the setter tells the other phone).
                if !appIsActive { isPaused = true }
            }
        case .rematch:
            guard nearbyRole == .guest, connectionLost == nil else { return }
            if net.rematchesAhead > 0 {
                // Already restarted by a snapshot of the new match.
                net.rematchesAhead -= 1
            } else {
                guestRestart()
            }
        case .bye:
            loseConnection("\(away.name) left the match")
        default:
            break
        }
    }

    /// Host: the match was restarted (`rematch()`); start a new epoch for both phones.
    func hostDidRestart() {
        net.epoch &+= 1
        net.hostTick = 0
        net.lastSnapshotTick = 0
        net.sentSnapshot = false
        net.waitingFrames = 0
        net.eventLog.removeAll(keepingCapacity: true)
        link?.realtime.resetForMatch(epoch: net.epoch)
        link?.send(.rematch, reliable: true)
    }

    /// Guest: the host restarted the match. Runs once per epoch, whichever arrives first: the
    /// reliable `.rematch` or a snapshot of the new epoch. `localSeq` keeps counting.
    private func guestRestart() {
        setRematchRequested(false)
        engine?.restart()
        makeAI()
        net.epoch &+= 1
        net.resetGuestMatch()
        link?.realtime.resetForMatch(epoch: net.epoch)
        resetPublishedState()
        resetClock()
        guard connectionLost == nil else { return }
        if appIsActive {
            setPausedByRemote(false)
        } else {
            // Nobody is at this phone: the new match waits, on both phones.
            setPausedByRemote(true)
            link?.send(.pause(true), reliable: true)
        }
    }

    /// The app is in front and takes touches (not behind Control Center, a call or the app switcher).
    private var appIsActive: Bool { UIApplication.shared.applicationState == .active }
}

// MARK: - Host

extension MatchController {
    /// The host's frame: guest input in, `ticks` simulation steps, one snapshot out.
    func hostTicks(_ engine: MatchEngine, _ ticks: Int, frameDt: Double) {
        guard let link else { return }
        let realtime = link.realtime
        let w = engine.width, h = engine.height

        // H0: the newest paddle samples of the other phone (already in host coordinates).
        let now = CACurrentMediaTime()
        if let packet = realtime.takeInput() {
            net.lastInputTime = now
            for (i, sample) in packet.samples.enumerated() {
                guard packet.seq >= UInt32(i) else { break }
                let seq = packet.seq - UInt32(i)
                net.inputRing[Int(seq % UInt32(NearbyLoopState.inputRingSize))] = NearbyPaddleSample(
                    seq: seq, valid: true,
                    position: Vec2(Double(sample.x) * w, Double(sample.y) * h),
                    velocity: Vec2(Double(sample.vx) * w, Double(sample.vy) * h))
            }
            if !packet.samples.isEmpty, !net.hasInput || packet.seq > net.newestInputSeq {
                net.newestInputSeq = packet.seq
                net.hasInput = true
            }
        }

        // H1: wait for the other phone's pitch, and do not play on against a frozen opponent.
        // Heartbeats come from a timer and say nothing about the other phone's frame loop, so once
        // paddle samples flow, only they count.
        let stats = realtime.stats
        let silence = net.hasInput ? max(0, now - net.lastInputTime) : stats.secondsSinceReceive
        let waiting = !remoteReady || silence > NetTuning.weakLinkAfter
        let steps = waiting ? 0 : ticks
        net.waitingFrames = waiting ? net.waitingFrames + 1 : 0

        // H2
        for _ in 0..<steps {
            if net.hasInput {
                var fresh = false
                if !net.hasUsedInput {
                    net.lastUsedSeq = net.newestInputSeq
                    net.hasUsedInput = true
                    fresh = true
                } else if net.newestInputSeq > net.lastUsedSeq {
                    // One sample per tick, but never more than one behind the newest.
                    let floor = net.newestInputSeq > 0 ? net.newestInputSeq - 1 : 0
                    net.lastUsedSeq = max(net.lastUsedSeq + 1, floor)
                    fresh = true
                }
                if fresh {
                    var sample = net.inputRing[Int(net.lastUsedSeq % UInt32(NearbyLoopState.inputRingSize))]
                    if !sample.valid || sample.seq != net.lastUsedSeq {
                        // That tick never arrived: take the newest one instead.
                        sample = net.inputRing[Int(net.newestInputSeq % UInt32(NearbyLoopState.inputRingSize))]
                        net.lastUsedSeq = net.newestInputSeq
                    }
                    if sample.valid {
                        net.guestSample = sample
                        net.starveTicks = 0
                    }
                } else {
                    // Out of samples: carry the paddle on for a moment, then hold it.
                    net.starveTicks += 1
                    if net.starveTicks <= 4 {
                        net.guestSample.position += net.guestSample.velocity * Self.tickDt
                    } else {
                        net.guestSample.velocity = .zero
                    }
                }
                if net.guestSample.valid {
                    engine.drivePaddle(.top, position: net.guestSample.position, velocity: net.guestSample.velocity)
                }
            }
            ai?.update(engine: engine, dt: Self.tickDt)
            let events = engine.step(Self.tickDt)
            net.hostTick &+= 1
            for event in events {
                handle(event)
                frameEvents.append(event)
                net.eventLog.append((NetEventRecord(id: net.nextEventID, event: event), net.hostTick))
                net.nextEventID &+= 1
            }
            // The host judges both players; the snapshots carry the verdict to the other phone.
            if campingActive { stepCamping(engine) }
        }

        // H3: every event rides in the snapshots for half a second.
        let repeatTicks = UInt32((NetTuning.eventRepeatSeconds / Self.tickDt).rounded())
        while let first = net.eventLog.first, net.hostTick &- first.tick > repeatTicks {
            net.eventLog.removeFirst()
        }
        if net.eventLog.count > 8 { net.eventLog.removeFirst(net.eventLog.count - 8) }

        // H4: 60 snapshots a second, and at once when something happened. While the host stands still
        // it keeps sending the same state, so the other phone knows and does not run ahead.
        var due = !frameEvents.isEmpty || net.hostTick &- net.lastSnapshotTick >= UInt32(NetTuning.snapshotEveryTicks)
        if remoteReady && (!net.sentSnapshot || (waiting && net.waitingFrames % 2 == 0)) { due = true }
        if due && remoteReady {
            net.lastSnapshotTick = net.hostTick
            net.sentSnapshot = true
            sendSnapshot(engine, over: realtime)
        }

        // H5
        refreshLinkQuality(stats, frameDt: frameDt)
    }

    private func sendSnapshot(_ engine: MatchEngine, over realtime: RealtimeChannel) {
        let w = engine.width, h = engine.height
        net.outSnapshot.epoch = net.epoch
        net.outSnapshot.hostTick = net.hostTick
        net.outSnapshot.ackSeq = net.hasUsedInput ? net.lastUsedSeq : 0
        var phase: UInt8 = 1, value: Float = 0, side: UInt8 = 0
        switch engine.phase {
        case .countdown(let remaining): phase = 0; value = Float(remaining); side = UInt8(engine.kickoffSide.rawValue)
        case .playing: phase = 1
        case .goalPause(let remaining, let scorer): phase = 2; value = Float(remaining); side = UInt8(scorer.rawValue)
        case .finished(let winner): phase = 3; side = UInt8(winner.rawValue)
        }
        net.outSnapshot.phase = phase
        net.outSnapshot.phaseSide = side
        net.outSnapshot.phaseValue = value
        net.outSnapshot.golden = engine.isGoldenGoal
        net.outSnapshot.paused = isPausedNow
        net.outSnapshot.inputStarved = net.starveTicks > 4
        net.outSnapshot.clock = engine.timeRemaining.map { Float($0) }
        net.outSnapshot.s0 = UInt8(clamping: engine.score(for: .bottom))
        net.outSnapshot.s1 = UInt8(clamping: engine.score(for: .top))

        let me = engine.paddle(.bottom)
        net.outSnapshot.hostPaddle = NetPaddleSample(x: Float(me.position.x / w), y: Float(me.position.y / h),
                                                     vx: Float(me.velocity.x / w), vy: Float(me.velocity.y / h))
        let guest = engine.paddle(.top)
        net.outSnapshot.guestX = Float(guest.position.x / w)
        net.outSnapshot.guestY = Float(guest.position.y / h)
        // A jammed ball (or the travel limit) kept the paddle off the spot the other phone reported.
        net.outSnapshot.guestYielded = net.guestSample.valid
            && (guest.position - guest.bounds.clamp(net.guestSample.position)).lengthSquared > 1
        // The goal-area rule (with the rule off: full size, nothing lit).
        net.outSnapshot.hostScale = Float(camping.scale(.bottom))
        net.outSnapshot.guestScale = Float(camping.scale(.top))
        net.outSnapshot.hostCampWarning = camping.isWarning(.bottom)
        net.outSnapshot.hostShrunk = camping.isShrunk(.bottom)
        net.outSnapshot.guestCampWarning = camping.isWarning(.top)
        net.outSnapshot.guestShrunk = camping.isShrunk(.top)

        net.outSnapshot.balls.removeAll(keepingCapacity: true)
        for ball in engine.balls where net.outSnapshot.balls.count < NearbyLoopState.maxBalls {
            net.outSnapshot.balls.append(NetBallState(
                id: UInt8(truncatingIfNeeded: ball.id & 0x7F), active: ball.isActive,
                x: Float(ball.position.x / w), y: Float(ball.position.y / h),
                vx: Float(ball.velocity.x / w), vy: Float(ball.velocity.y / h),
                rotation: Float(ball.rotation.truncatingRemainder(dividingBy: 2 * .pi)),
                speedCap: Float(ball.speedCap / h)))
        }
        net.outSnapshot.events.removeAll(keepingCapacity: true)
        for entry in net.eventLog { net.outSnapshot.events.append(entry.record) }
        realtime.send(snapshot: net.outSnapshot)
    }
}

// MARK: - Guest

extension MatchController {
    /// How long a contact sound of the same kind counts as "the same contact" (0.15 s).
    private static let contactMatchTicks: UInt32 = 18
    /// Two own-paddle or post sounds are never closer than the engine's own cooldown (0.09 s).
    private static let contactRepeatTicks: UInt32 = 11
    /// Without a snapshot for this long the ball stands still (heartbeats do not count: they keep
    /// coming while the host's frame loop is stopped).
    private static let holdWithoutSnapshot = 0.25

    /// The joining phone's frame: snapshot in, `ticks` predicted steps, one input packet out.
    func guestTicks(_ engine: MatchEngine, _ ticks: Int, frameDt: Double) {
        guard let link else { return }
        let realtime = link.realtime

        // G0
        if let snapshot = realtime.takeSnapshot() {
            if snapshot.epoch == net.epoch {
                reconcile(snapshot, engine)
            } else if snapshot.epoch == net.epoch &+ 1 {
                // The rematch reached us through the fast path first.
                net.rematchesAhead += 1
                guestRestart()
                frameEvents.removeAll(keepingCapacity: true)
                reconcile(snapshot, engine)
            }
        }

        // G1: without news from the host only the paddles move.
        let stats = realtime.stats
        let hold = !net.hasSnapshot || !net.predict || net.hostFrozen
            || stats.secondsSinceReceive > NetTuning.holdAfter
            || CACurrentMediaTime() - net.lastSnapshotTime > Self.holdWithoutSnapshot

        // G2
        for _ in 0..<ticks {
            net.localSeq &+= 1
            if net.hasSnapshot {
                let lead = min(Double(ticksBehindHost) * Self.tickDt, NetTuning.opponentLeadCap)
                engine.drivePaddle(.top, position: net.oppPos + net.oppVel * lead,
                                   velocity: lead < NetTuning.opponentLeadCap ? net.oppVel : .zero)
            }
            #if DEBUG
            ai?.update(engine: engine, dt: Self.tickDt)
            #endif
            if hold {
                engine.stepPaddlesOnly(Self.tickDt)
            } else {
                // The own paddle follows its target exactly as in a local match.
                for event in engine.step(Self.tickDt) { playPredicted(event) }
            }
            let own = engine.paddle(.bottom)
            net.history[Int(net.localSeq % UInt32(NearbyLoopState.historySize))] = NearbyPaddleSample(
                seq: net.localSeq, valid: true, position: own.position, velocity: own.velocity)
        }

        // G3: one input packet per frame, finger moving or not.
        sendInput(engine, ticks: ticks, over: realtime)

        // G4: blend the corrections away.
        let ballDecay = exp(-frameDt / NetTuning.ballErrorDecay)
        for i in 0..<NearbyLoopState.maxBalls where net.offsetIDs[i] >= 0 { net.offsets[i] *= ballDecay }
        net.opponentOffset *= exp(-frameDt / NetTuning.opponentErrorDecay)

        // G5
        refreshLinkQuality(stats, frameDt: frameDt)
    }

    /// Guest ticks between the newest snapshot's state and this phone's present.
    private var ticksBehindHost: UInt32 {
        let level = UInt64(net.lastAck) + UInt64(net.hostStarve)
        return UInt64(net.localSeq) > level ? UInt32(UInt64(net.localSeq) - level) : 0
    }

    /// Contact kinds that both the prediction and the host report (0 own paddle, 1 wall, 2 post).
    private func contactKind(_ event: MatchEvent) -> Int? {
        switch event {
        case .paddleHit(let side, _): return side == .bottom ? 0 : nil
        case .wallHit: return 1
        case .postHit: return 2
        default: return nil
        }
    }

    /// A contact the prediction produced: play it at once. Everything else waits for the host.
    private func playPredicted(_ event: MatchEvent) {
        guard let kind = contactKind(event) else { return }
        let now = net.localSeq
        // The host's copy of this contact was already played.
        if net.hasRemoteContact[kind], now &- net.lastRemoteContact[kind] < Self.contactMatchTicks { return }
        // A replay can make the engine report the same touch twice.
        if kind != 1, net.hasLocalContact[kind], now &- net.lastLocalContact[kind] < Self.contactRepeatTicks { return }
        net.lastLocalContact[kind] = now
        net.hasLocalContact[kind] = true
        handle(event)
        frameEvents.append(event)
    }

    private func sendInput(_ engine: MatchEngine, ticks: Int, over realtime: RealtimeChannel) {
        guard net.localSeq > 0 else { return }
        let w = engine.width, h = engine.height
        net.outInput.epoch = net.epoch
        net.outInput.seq = net.localSeq
        net.outInput.paused = isPausedNow
        net.outInput.fingerDown = net.touched
        net.touched = false
        net.outInput.samples.removeAll(keepingCapacity: true)
        let wanted = min(4, ticks >= 2 ? NetTuning.inputRedundancy + 1 : NetTuning.inputRedundancy)
        for i in 0..<max(1, wanted) {
            guard net.localSeq >= UInt32(i) else { break }
            let seq = net.localSeq - UInt32(i)
            let entry = net.history[Int(seq % UInt32(NearbyLoopState.historySize))]
            guard entry.valid, entry.seq == seq else { break }
            // Into the host's coordinates: we play "upside down" there.
            net.outInput.samples.append(NetPaddleSample(
                x: Float(1 - entry.position.x / w), y: Float(1 - entry.position.y / h),
                vx: Float(-entry.velocity.x / w), vy: Float(-entry.velocity.y / h)))
        }
        guard !net.outInput.samples.isEmpty else { return }
        realtime.send(input: net.outInput)
    }

    /// Takes the host's state, replays the own paddle on top of it and turns the visible difference
    /// into offsets that decay.
    private func reconcile(_ s: NetSnapshotPacket, _ engine: MatchEngine) {
        let w = engine.width, h = engine.height
        let first = !net.hasSnapshot

        // R1: what is on screen now (without the sub-tick lead).
        net.beforeCount = 0
        for ball in engine.balls where ball.isActive && net.beforeCount < NearbyLoopState.maxBalls {
            net.beforeIDs[net.beforeCount] = ball.id
            net.beforePositions[net.beforeCount] = ball.position + net.offset(forBall: ball.id)
            net.beforeCount += 1
        }
        let beforeOpponent = engine.paddle(.top).position + net.opponentOffset

        // R2: the host's state, mirrored (its bottom is our top).
        net.scratchBalls.removeAll(keepingCapacity: true)
        for ball in s.balls.prefix(NearbyLoopState.maxBalls) {
            net.scratchBalls.append(engine.remoteBall(
                id: Int(ball.id),
                position: Vec2((1 - Double(ball.x)) * w, (1 - Double(ball.y)) * h),
                velocity: Vec2(-Double(ball.vx) * w, -Double(ball.vy) * h),
                rotation: Double(ball.rotation) + .pi,
                isActive: ball.active,
                speedCap: max(0, Double(ball.speedCap)) * h))
        }
        let flipped: Side = s.phaseSide == UInt8(Side.bottom.rawValue) ? .top : .bottom
        let phase: MatchPhase
        switch s.phase {
        case 0:
            phase = .countdown(remaining: Double(s.phaseValue))
            if countdown == nil, Double(s.phaseValue) > MatchEngine.countdownDuration { setCoinToss(flipped) }
        case 2: phase = .goalPause(remaining: Double(s.phaseValue), scorer: flipped)
        case 3: phase = .finished(winner: flipped)
        default: phase = .playing
        }
        net.scratchScores[0] = Int(s.s1)
        net.scratchScores[1] = Int(s.s0)
        engine.applyAuthoritative(balls: net.scratchBalls, phase: phase, scores: net.scratchScores,
                                  timeRemaining: s.clock.map { Double($0) }, isGoldenGoal: s.golden,
                                  elapsed: Double(s.hostTick) * Self.tickDt)
        // The goal-area rule as the host judges it, before the replay below: its sizes are part of
        // the state the own paddle is replayed on.
        adoptCamping(bottom: (s.guestCampWarning, s.guestShrunk, Double(s.guestScale)),
                     top: (s.hostCampWarning, s.hostShrunk, Double(s.hostScale)), engine)

        // R3: what happened on the host. The scores are in place already, so the goal banner copies
        // the right numbers.
        for record in s.events {
            if net.hasEventBase {
                guard Int8(truncatingIfNeeded: record.id &- net.lastEventID) > 0 else { continue }
            }
            net.hasEventBase = true
            net.lastEventID = record.id
            guard let event = record.mirrored else { continue }
            if let kind = contactKind(event) {
                // Already heard from the prediction.
                if net.hasLocalContact[kind], net.localSeq &- net.lastLocalContact[kind] < Self.contactMatchTicks { continue }
                net.lastRemoteContact[kind] = net.localSeq
                net.hasRemoteContact[kind] = true
            }
            handle(event)
            frameEvents.append(event)
        }
        syncPublishedState(engine, phase: phase)

        // R4
        // The host keeps stepping when a sample of ours is late, so its state can be newer than the
        // sample it acknowledges. `hostTick - ackSeq` grows by exactly those ticks, and falls back
        // when the host catches up with a late burst.
        let gap = Int32(truncatingIfNeeded: s.hostTick &- s.ackSeq)
        let ackMoved = first || s.ackSeq != net.lastAck
        if !net.hasAckGap || gap <= net.ackGap {
            net.ackGap = gap
            net.hasAckGap = true
            net.ackGapWidened = false
            net.hostStarve = 0
        } else {
            // A wider gap that is still there after the host applied yet another sample is no
            // starvation any more: the link got slower for good, and that is the new level.
            if ackMoved, net.ackGapWidened { net.ackGap = min(gap, net.widenedAckGap) }
            // In 64 bits: both values come off the wire, and their difference must not overflow.
            let wider = Int64(gap) - Int64(net.ackGap)
            net.hostStarve = UInt32(min(max(wider, 0), Int64(NetTuning.maxReplayTicks)))
            if ackMoved {
                net.ackGapWidened = gap > net.ackGap
                net.widenedAckGap = gap
            }
        }
        net.lastAck = s.ackSeq
        net.oppPos = Vec2((1 - Double(s.hostPaddle.x)) * w, (1 - Double(s.hostPaddle.y)) * h)
        net.oppVel = Vec2(-Double(s.hostPaddle.vx) * w, -Double(s.hostPaddle.vy) * h)
        net.hostFrozen = !first && s.hostTick == net.lastHostTick
        net.lastHostTick = s.hostTick
        net.hasSnapshot = true
        net.lastSnapshotTime = CACurrentMediaTime()
        #if DEBUG
        net.debugSnapshots += 1
        #endif

        // R5: from the tick the host had applied to our present, with our own paddle as it really moved.
        engine.placePaddle(.top, position: net.oppPos, velocity: net.oppVel)
        var replayed = 0
        let behind = ticksBehindHost
        if phase == .playing, net.predict, !net.hostFrozen, behind > 0 {
            let n = min(behind, UInt32(NetTuning.maxReplayTicks))
            let startSeq = net.localSeq - n
            let own = engine.capturePaddle(.bottom)
            var start = net.history[Int(startSeq % UInt32(NearbyLoopState.historySize))]
            if s.guestYielded || !start.valid || start.seq != startSeq {
                start.position = Vec2((1 - Double(s.guestX)) * w, (1 - Double(s.guestY)) * h)
                if !start.valid || start.seq != startSeq { start.velocity = .zero }
            }
            engine.placePaddle(.bottom, position: start.position, velocity: start.velocity)
            engine.rewindContactTimers(by: Double(n) * Self.tickDt)
            var last = start
            for j in 1...n {
                let seq = startSeq + j
                let entry = net.history[Int(seq % UInt32(NearbyLoopState.historySize))]
                if entry.valid, entry.seq == seq { last = entry }
                engine.drivePaddle(.bottom, position: last.position, velocity: last.velocity)
                let lead = min(Double(j) * Self.tickDt, NetTuning.opponentLeadCap)
                engine.drivePaddle(.top, position: net.oppPos + net.oppVel * lead,
                                   velocity: lead < NetTuning.opponentLeadCap ? net.oppVel : .zero)
                engine.step(Self.tickDt)
            }
            // The own paddle is exactly where the finger left it, history included.
            engine.restorePaddle(own)
            replayed = Int(n)
        } else {
            // No replay: stand where the next tick (G2) will drive the paddle, so the offset below is
            // taken against the position that gets drawn.
            let lead = min(Double(behind) * Self.tickDt, NetTuning.opponentLeadCap)
            engine.placePaddle(.top, position: net.oppPos + net.oppVel * lead,
                               velocity: lead < NetTuning.opponentLeadCap ? net.oppVel : .zero)
        }
        net.lastReplayTicks = replayed

        // R6: keep drawing where we were and let the difference fade.
        let snap = NetTuning.snapDistance * h
        var slot = 0
        var correction = 0.0
        var corrected = 0
        var newIDs = (-1, -1, -1)
        var newOffsets = (Vec2.zero, Vec2.zero, Vec2.zero)
        for ball in engine.balls where ball.isActive && slot < NearbyLoopState.maxBalls {
            var offset = Vec2.zero
            if !first, net.predict {
                for i in 0..<net.beforeCount where net.beforeIDs[i] == ball.id {
                    let old = net.offset(forBall: ball.id)
                    offset = net.beforePositions[i] - ball.position
                    correction += (offset - old).length
                    corrected += 1
                    #if DEBUG
                    net.debugMaxCorrection = max(net.debugMaxCorrection, (offset - old).length)
                    if offset.length > snap { net.debugSnaps += 1 }
                    #endif
                    if offset.length > snap { offset = .zero }
                }
            }
            switch slot {
            case 0: newIDs.0 = ball.id; newOffsets.0 = offset
            case 1: newIDs.1 = ball.id; newOffsets.1 = offset
            default: newIDs.2 = ball.id; newOffsets.2 = offset
            }
            slot += 1
        }
        net.offsetIDs[0] = newIDs.0; net.offsets[0] = newOffsets.0
        net.offsetIDs[1] = newIDs.1; net.offsets[1] = newOffsets.1
        net.offsetIDs[2] = newIDs.2; net.offsets[2] = newOffsets.2
        if corrected > 0 {
            net.meanCorrection += (correction / Double(corrected) - net.meanCorrection) * 0.05
        }
        var opponentOffset = Vec2.zero
        if !first, net.predict {
            opponentOffset = beforeOpponent - engine.paddle(.top).position
            if opponentOffset.length > snap { opponentOffset = .zero }
        }
        net.opponentOffset = opponentOffset
    }

    /// Safety net for events that never arrived (a stall longer than their repeat time): the HUD
    /// follows the host's state anyway.
    private func syncPublishedState(_ engine: MatchEngine, phase: MatchPhase) {
        let home = engine.score(for: .bottom), away = engine.score(for: .top)
        if home != homeScore || away != awayScore { adoptScores(home: home, away: away) }
        if engine.isGoldenGoal && !isGoldenGoal {
            handle(.goldenGoal)
            frameEvents.append(.goldenGoal)
        }
        switch phase {
        case .finished(let side):
            if winner == nil {
                handle(.finished(winner: side))
                frameEvents.append(.finished(winner: side))
            }
        case .playing:
            if let n = countdown, n > 0 {
                handle(.kickoff)
                frameEvents.append(.kickoff)
            }
        default:
            break
        }
    }
}

// MARK: - Link quality

extension MatchController {
    /// Twice a second; the observed value is written only when it changes.
    private func refreshLinkQuality(_ stats: RealtimeChannel.Stats, frameDt: Double) {
        #if DEBUG
        if net.debugLog { logLoop(stats, frameDt: frameDt) }
        #endif
        net.qualityTimer += frameDt
        guard net.qualityTimer >= 0.5 || linkQuality == nil else { return }
        net.qualityTimer = 0
        let rtt = stats.rttMs ?? 0
        let quality: LinkQuality
        if stats.secondsSinceReceive > NetTuning.holdAfter {
            quality = .poor
        } else if rtt < 40 && stats.lossPercent < 3 && stats.secondsSinceReceive < NetTuning.weakLinkAfter {
            quality = .good
        } else if rtt < 90 && stats.lossPercent < 10 {
            quality = .fair
        } else {
            quality = .poor
        }
        setLinkQuality(quality)
    }
}

#if DEBUG
extension MatchController {
    /// `-qaTickRate`: what the Nearby loop did over the last second.
    private func logLoop(_ stats: RealtimeChannel.Stats, frameDt: Double) {
        net.debugTimer += frameDt
        guard net.debugTimer >= 1 else { return }
        net.debugTimer = 0
        let rtt = stats.rttMs.map { String(format: "%.0f", $0) } ?? "-"
        let link = "rtt \(rtt) loss \(String(format: "%.0f", stats.lossPercent)) \(stats.transport == .direct ? "direct" : "relay")"
        let score = "\(homeScore):\(awayScore) clock \(clockSeconds.map(String.init) ?? "-")"
        if nearbyRole == .host {
            let lag = net.hasInput ? Int(net.newestInputSeq) - Int(net.lastUsedSeq) : -1
            print("NETHOST e\(net.epoch) tick \(net.hostTick) inputLag \(lag) starve \(net.starveTicks) \(link) score \(score)")
        } else {
            print("NETGUEST e\(net.epoch) seq \(net.localSeq) snaps \(net.debugSnapshots) replay \(net.lastReplayTicks) "
                  + "fix mean \(String(format: "%.2f", net.meanCorrection)) max \(String(format: "%.1f", net.debugMaxCorrection)) "
                  + "pops \(net.debugSnaps) frozen \(net.hostFrozen) \(link) score \(score)")
            net.debugSnapshots = 0
            net.debugMaxCorrection = 0
            net.debugSnaps = 0
        }
    }
}
#endif

// MARK: - Loopback self-check (`-qaNearbyLoopback`)

#if DEBUG
/// DEBUG only. Plays a host and a joining phone against each other inside one process, with the two
/// real-time channels wired back to back (real packets, real mailboxes, no radio), and prints
/// `NETLOOP` lines: how far the predicted ball is from the host's, whether scores agree, and whether
/// pause and rematch leave both sides in step. Started by the first match of a launch that carries
/// `-qaNearbyLoopback -qaBots`.
@MainActor
enum NearbyLoopbackTest {
    private static var started = false

    static func runIfAsked(like match: MatchController) {
        guard !started, QA.flag("-qaNearbyLoopback") else { return }
        started = true
        Task { @MainActor in await run(like: match) }
    }

    private static func run(like m: MatchController) async {
        let hostLink = NearbyService(team: m.home, premium: true)
        let guestLink = NearbyService(team: m.away, premium: false)
        let hostRT = hostLink.realtime, guestRT = guestLink.realtime
        let gate = Gate()
        hostRT.setRelay { data in if gate.isOpen { guestRT.ingest(data, via: .relay) } }
        guestRT.setRelay { data in if gate.isOpen { hostRT.ingest(data, via: .relay) } }
        let host = MatchController(setup: m.setup, home: m.home, away: m.away, theme: m.theme,
                                   ballStyle: m.ballStyle, trailsOn: m.trailsOn)
        let guest = MatchController(setup: m.setup, home: m.away, away: m.home, theme: m.theme,
                                    ballStyle: m.ballStyle, trailsOn: m.trailsOn)
        host.attach(link: hostLink, role: .host)
        guest.attach(link: guestLink, role: .guest)
        let size = Vec2(NetTuning.canonicalPitchWidth, NetTuning.canonicalPitchWidth * 1.9)
        host.prepare(fieldSize: size)
        guest.prepare(fieldSize: size)
        // The reliable control channel does not exist here: deliver its messages by hand.
        host.receive(.ready)
        guest.receive(.ready)

        await play(host, guest, seconds: 25, tag: "play")

        host.isPaused = true
        guest.receive(.pause(true))
        try? await Task.sleep(for: .milliseconds(1500))
        host.isPaused = false
        guest.receive(.pause(false))
        await play(host, guest, seconds: 0.5, tag: "resume")
        await play(host, guest, seconds: 4, tag: "after-pause")

        let serial = guest.matchSerial
        host.rematch()
        await play(host, guest, seconds: 1, tag: "rematch")
        guest.receive(.rematch)   // the reliable copy arrives late and must change nothing
        print("NETLOOP rematch guestRestarts \(guest.matchSerial - serial) epochs \(host.net.epoch)/\(guest.net.epoch) "
              + "score \(guest.homeScore):\(guest.awayScore)")
        await play(host, guest, seconds: 12, tag: "second-match")

        // Silence (nothing gets through for 1.5 s): both must stand still, then carry on.
        gate.isOpen = false
        await play(host, guest, seconds: 0.7, tag: "silence-start")
        let frozenAt = host.net.hostTick
        await play(host, guest, seconds: 0.8, tag: "silence")
        print("NETLOOP silence hostTicksWhileSilent \(host.net.hostTick &- frozenAt)")
        gate.isOpen = true
        await play(host, guest, seconds: 3, tag: "after-silence")
        print("NETLOOP done lost \(host.connectionLost ?? "-")/\(guest.connectionLost ?? "-") "
              + "summary \(guest.linkSummary ?? "-") quality \(String(describing: guest.linkQuality))")
        host.leave()
        guest.leave()
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var open = true
        var isOpen: Bool {
            get { lock.lock(); defer { lock.unlock() }; return open }
            set { lock.lock(); open = newValue; lock.unlock() }
        }
    }

    private static func play(_ host: MatchController, _ guest: MatchController, seconds: Double, tag: String) async {
        var errors: [Double] = []
        // The joining phone draws the ball at its own present, a few ticks ahead of the host's
        // newest state: also compare with the host's ball `lag` frames later.
        let lags = 5
        var past = [[Vec2]](repeating: [], count: lags)      // guest ball (mirrored), `lag` frames ago
        var lagSum = [Double](repeating: 0, count: lags), lagCount = [Int](repeating: 0, count: lags)
        var paddleErrors: [Double] = []
        var scoreMismatchFrames = 0, frames = 0
        var hostGoals = 0, guestGoals = 0, hostHits = 0, guestHits = 0
        let dt = MatchController.tickDt
        let end = CACurrentMediaTime() + seconds
        var next = CACurrentMediaTime()
        while CACurrentMediaTime() < end {
            for event in host.tick(dt) {
                if case .goal = event { hostGoals += 1 }
                if case .paddleHit = event { hostHits += 1 }
            }
            for event in guest.tick(dt) {
                if case .goal = event { guestGoals += 1 }
                if case .paddleHit = event { guestHits += 1 }
            }
            frames += 1
            if let he = host.engine, let ge = guest.engine {
                if host.homeScore != guest.awayScore || host.awayScore != guest.homeScore { scoreMismatchFrames += 1 }
                if he.phase == .playing, ge.phase == .playing {
                    for hb in he.balls where hb.isActive {
                        for gb in ge.balls where gb.isActive && gb.id == (hb.id & 0x7F) {
                            let g = guest.renderPosition(of: gb)
                            let mirrored = Vec2(ge.width - g.x, ge.height - g.y)
                            let hostBall = host.renderPosition(of: hb)
                            errors.append((mirrored - hostBall).length)
                            if he.balls.count == 1 {
                                for lag in 1..<lags where past[lag].count >= lag {
                                    lagSum[lag] += (past[lag][past[lag].count - lag] - hostBall).length
                                    lagCount[lag] += 1
                                }
                                for lag in 1..<lags {
                                    past[lag].append(mirrored)
                                    if past[lag].count > lag { past[lag].removeFirst() }
                                }
                            }
                        }
                    }
                } else {
                    for lag in 1..<lags { past[lag].removeAll(keepingCapacity: true) }
                }
                if he.phase == .playing, ge.phase == .playing {
                    // The joining phone's own paddle as the host has it, against where it really is.
                    let own = guest.renderPosition(of: .bottom)
                    paddleErrors.append((Vec2(ge.width - own.x, ge.height - own.y) - he.paddle(.top).position).length)
                }
            }
            next += dt
            let wait = next - CACurrentMediaTime()
            if wait > 0 { try? await Task.sleep(for: .microseconds(Int(wait * 1_000_000))) } else { next = CACurrentMediaTime(); await Task.yield() }
        }
        errors.sort()
        paddleErrors.sort()
        func stat(_ v: [Double]) -> String {
            guard !v.isEmpty else { return "n 0" }
            let mean = v.reduce(0, +) / Double(v.count)
            return String(format: "n %d mean %.2f p95 %.2f max %.2f", v.count, mean, v[min(v.count - 1, v.count * 95 / 100)], v[v.count - 1])
        }
        print("NETLOOP \(tag) frames \(frames) fps \(Int(Double(frames) / seconds)) ballErr[\(stat(errors))] "
              + "byLag[\((1..<lags).map { lagCount[$0] > 0 ? String(format: "%.2f", lagSum[$0] / Double(lagCount[$0])) : "-" }.joined(separator: " "))] "
              + "paddleErr[\(stat(paddleErrors))] scoreMismatchFrames \(scoreMismatchFrames) "
              + "goals \(hostGoals)/\(guestGoals) hits \(hostHits)/\(guestHits) "
              + "score host \(host.homeScore):\(host.awayScore) guest \(guest.awayScore):\(guest.homeScore) "
              + "clock \(host.clockSeconds.map(String.init) ?? "-")/\(guest.clockSeconds.map(String.init) ?? "-") "
              + "winner \(String(describing: host.winner))/\(String(describing: guest.winner)) "
              + "replay \(guest.net.lastReplayTicks) fix \(String(format: "%.2f", guest.net.meanCorrection)) pops \(guest.net.debugSnaps)")
    }
}
#endif

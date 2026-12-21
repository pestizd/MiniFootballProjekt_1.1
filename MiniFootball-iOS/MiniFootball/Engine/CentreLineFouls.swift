import Foundation

/// The centre-line rule for two players on one phone: a finger that stays in the other player's
/// half is first warned, then whistled for a foul, and its player is frozen for a moment.
///
/// A pure value type, stepped once per fixed simulation tick. It knows nothing about touches or
/// drawing: it is fed how far each side's steering finger reaches past the centre line and answers
/// with what changed. Brief crossings cost nothing, and time over the line drains back at the same
/// rate behind it, so hopping back for one frame does not restart the count.
struct CentreLineFouls: Sendable {
    struct Tuning: Sendable {
        /// How far past the centre line (points) a finger may be without counting: resting on the line is fine.
        var margin: Double = 14
        /// Seconds over the line before the warning.
        var warnAfter: Double = 0.5
        /// Seconds over the line before the foul.
        var foulAfter: Double = 1.2
        /// Seconds of counted time that drain away per second spent behind the line.
        var drainRate: Double = 1
        /// The warning clears once the finger has been back behind the line this long.
        var clearAfter: Double = 0.1
        /// ... or once the count has drained this far below `warnAfter`. A finger that wobbles across
        /// the margin right at the threshold therefore gets one warning, not a flicker of them.
        var warnHysteresis: Double = 0.1
        /// Freeze for the first foul of a match; each later foul adds `freezeStep`, up to `maxFreeze`.
        var firstFreeze: Double = 2
        var freezeStep: Double = 1
        var maxFreeze: Double = 4

        /// How long foul number `count` (1 = first of the match) freezes the player.
        func freeze(forFoul count: Int) -> Double {
            min(firstFreeze + freezeStep * Double(max(count, 1) - 1), maxFreeze)
        }
    }

    /// What one `step` changed. Empty on almost every tick.
    struct Changes: OptionSet, Sendable {
        let rawValue: UInt8

        /// The side's warning switched on or off (read `isWarning`).
        static func warning(_ side: Side) -> Changes { Changes(rawValue: 1 << UInt8(side.rawValue)) }
        /// The side was whistled: it is frozen now (read `foulCount`, `freezeDuration`).
        static func foul(_ side: Side) -> Changes { Changes(rawValue: 4 << UInt8(side.rawValue)) }
        /// The side's freeze ran out.
        static func freezeEnded(_ side: Side) -> Changes { Changes(rawValue: 16 << UInt8(side.rawValue)) }
    }

    /// The `reach` of a side that has no finger on the glass.
    static let noFinger = -Double.greatestFiniteMagnitude

    private struct SideState: Sendable {
        /// Seconds counted against the side (grows over the line, drains behind it).
        var overTime: Double = 0
        /// Seconds the finger has been back behind the line in one go.
        var behindTime: Double = 0
        var warning = false
        var freezeLeft: Double = 0
        var freezeTotal: Double = 0
        var fouls = 0
        /// Whistled, and the finger has not been back behind the line since the freeze ran out.
        var mustReturn = false
        /// The finger was over the line (past the margin) on the last tick.
        var over = false
    }

    let tuning: Tuning
    private var bottom = SideState()
    private var top = SideState()

    init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    // MARK: - State

    /// The centre line is warning this side.
    func isWarning(_ side: Side) -> Bool { state(side).warning }
    /// The side's player is frozen (the countdown is running).
    func isFrozen(_ side: Side) -> Bool { state(side).freezeLeft > 0 }
    /// The side's finger does not steer its player: frozen, or not yet back behind the line after a freeze.
    func isBlocked(_ side: Side) -> Bool {
        let s = state(side)
        return s.freezeLeft > 0 || s.mustReturn
    }
    /// The side was whistled and its finger is still over the line: it has to come back before it
    /// steers again (and it is whistled again if it stays). Shown as a steady strip on the centre line.
    func needsReturn(_ side: Side) -> Bool {
        let s = state(side)
        return (s.freezeLeft > 0 || s.mustReturn) && s.over
    }
    /// Fouls of this side in the current match.
    func foulCount(_ side: Side) -> Int { state(side).fouls }
    /// Length of the side's current (or last) freeze, in seconds.
    func freezeDuration(_ side: Side) -> Double { state(side).freezeTotal }
    /// Seconds of freeze left.
    func freezeRemaining(_ side: Side) -> Double { state(side).freezeLeft }
    /// 1 right after the whistle, 0 when the freeze is over.
    func freezeFraction(_ side: Side) -> Double {
        let s = state(side)
        return s.freezeTotal > 0 ? (s.freezeLeft / s.freezeTotal).clamped(0, 1) : 0
    }

    private func state(_ side: Side) -> SideState { side == .bottom ? bottom : top }

    // MARK: - Stepping

    /// A new match: nobody is warned or frozen, and the foul counts start again.
    mutating func reset() {
        bottom = SideState()
        top = SideState()
    }

    /// Advances the rule by `dt` seconds.
    ///
    /// - `bottomReach`, `topReach`: how far the side's steering finger is past the centre line, into
    ///   the other half, in points (negative behind the line, `noFinger` without a finger).
    /// - `live`: the ball is in play. Otherwise (countdown, coin toss, goal celebration, final
    ///   whistle) nothing is counted and the counts start from zero again. A freeze keeps running
    ///   down: a goal neither cancels nor stretches it.
    mutating func step(dt: Double, bottomReach: Double, topReach: Double, live: Bool) -> Changes {
        var changes: Changes = []
        Self.step(&bottom, .bottom, reach: bottomReach, dt: dt, live: live, tuning: tuning, changes: &changes)
        Self.step(&top, .top, reach: topReach, dt: dt, live: live, tuning: tuning, changes: &changes)
        return changes
    }

    private static func step(_ s: inout SideState, _ side: Side, reach: Double, dt: Double, live: Bool,
                             tuning: Tuning, changes: inout Changes) {
        let over = reach > tuning.margin
        s.over = over

        if s.freezeLeft > 0 {
            s.freezeLeft -= dt
            if s.freezeLeft <= 0 {
                s.freezeLeft = 0
                changes.insert(.freezeEnded(side))
            }
        }
        if s.mustReturn && s.freezeLeft <= 0 && !over { s.mustReturn = false }

        // Nothing is counted while play is stopped or while the side is serving its freeze.
        guard live, s.freezeLeft <= 0 else {
            s.overTime = 0
            s.behindTime = 0
            if s.warning {
                s.warning = false
                changes.insert(.warning(side))
            }
            return
        }

        if over {
            s.behindTime = 0
            s.overTime += dt
            if s.overTime >= tuning.foulAfter {
                s.fouls += 1
                s.freezeTotal = tuning.freeze(forFoul: s.fouls)
                s.freezeLeft = s.freezeTotal
                s.mustReturn = true
                s.overTime = 0
                if s.warning {
                    s.warning = false
                    changes.insert(.warning(side))
                }
                changes.insert(.foul(side))
            } else if !s.warning && s.overTime >= tuning.warnAfter {
                s.warning = true
                changes.insert(.warning(side))
            }
        } else {
            s.behindTime += dt
            s.overTime = max(0, s.overTime - dt * tuning.drainRate)
            // Not at the first tick below the threshold: a hop back for a frame must not blink it.
            if s.warning && (s.behindTime >= tuning.clearAfter || s.overTime < tuning.warnAfter - tuning.warnHysteresis) {
                s.warning = false
                changes.insert(.warning(side))
            }
        }
    }
}

#if DEBUG
/// `-qaFoulSelfTest`: runs the centre-line rule through its cases at launch and prints
/// `FOULSELFTEST ok` (or the list of failed checks).
enum CentreLineFoulsSelfTest {
    @MainActor private static var didRun = false

    @MainActor
    static func runIfRequested() {
        guard !didRun, ProcessInfo.processInfo.arguments.contains("-qaFoulSelfTest") else { return }
        didRun = true
        // The rule by itself, then the touch handlers that feed it (`GameScene.foulTouchSelfTest`).
        let failures = run() + GameScene.foulTouchSelfTest()
        if failures.isEmpty {
            print("FOULSELFTEST ok")
        } else {
            print("FOULSELFTEST FAILED: " + failures.joined(separator: "; "))
        }
    }

    /// The list of failed checks (empty = all good).
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }

        let dt = 1.0 / 120.0
        let none = CentreLineFouls.noFinger
        /// Steps `seconds` of play with the bottom finger at `reach`; returns everything that changed.
        func run(_ rule: inout CentreLineFouls, _ seconds: Double, bottom: Double = none, top: Double = none,
                 live: Bool = true) -> CentreLineFouls.Changes {
            var all: CentreLineFouls.Changes = []
            for _ in 0..<Int((seconds / dt).rounded()) {
                all.formUnion(rule.step(dt: dt, bottomReach: bottom, topReach: top, live: live))
            }
            return all
        }

        // 1. A brief crossing costs nothing.
        var rule = CentreLineFouls()
        var changes = run(&rule, 0.4, bottom: 60)
        check(changes.isEmpty && !rule.isWarning(.bottom), "brief crossing warned")
        changes = run(&rule, 1.0, bottom: -30)
        check(changes.isEmpty && rule.foulCount(.bottom) == 0, "brief crossing left a trace")

        // 2. Resting on the line (inside the margin) is never counted; just past it is.
        rule = CentreLineFouls()
        changes = run(&rule, 5, bottom: 13.9, top: 0)
        check(changes.isEmpty, "finger on the line was judged")
        changes = run(&rule, 0.6, bottom: 14.5)
        check(changes == .warning(.bottom) && rule.isWarning(.bottom), "no warning just past the margin")

        // 3. Warning after 0.5 s; coming back clears it without a foul.
        rule = CentreLineFouls()
        changes = run(&rule, 0.49, bottom: 40)
        check(changes.isEmpty, "warned too early")
        changes = run(&rule, 0.03, bottom: 40)
        check(changes == .warning(.bottom) && rule.isWarning(.bottom), "no warning at 0.5 s")
        changes = run(&rule, 0.2, bottom: -5)
        check(changes == .warning(.bottom) && !rule.isWarning(.bottom), "warning did not clear behind the line")
        check(rule.foulCount(.bottom) == 0 && !rule.isBlocked(.bottom), "warning alone froze the player")

        // 4. Hopping back for one frame does not restart the count (and does not blink the warning).
        rule = CentreLineFouls()
        _ = run(&rule, 0.45, bottom: 40)
        changes = run(&rule, dt, bottom: -5)
        check(changes.isEmpty, "one frame behind the line changed something")
        changes = run(&rule, 0.1, bottom: 40)
        check(changes == .warning(.bottom), "a one-frame hop reset the count")
        changes = run(&rule, dt, bottom: -5)
        check(changes.isEmpty && rule.isWarning(.bottom), "a one-frame hop cleared the warning")
        changes = run(&rule, 0.7, bottom: 40)
        check(changes.contains(.foul(.bottom)), "no foul after hopping back for single frames")

        // 4b. No flicker at the threshold: the warning comes on at 0.5 s; one tick behind the line and
        //     one tick over it, again and again, changes nothing.
        rule = CentreLineFouls()
        var warningChanges = 0
        var ticks = 0
        while !rule.isWarning(.bottom), ticks < 200 {
            if rule.step(dt: dt, bottomReach: 40, topReach: none, live: true).contains(.warning(.bottom)) { warningChanges += 1 }
            ticks += 1
        }
        check(warningChanges == 1 && abs(Double(ticks) * dt - 0.5) < 1.5 * dt, "warning not at 0.5 s (\(ticks) ticks)")
        changes = run(&rule, dt, bottom: 13)
        check(changes.isEmpty && rule.isWarning(.bottom), "one tick behind the line at the threshold cleared the warning")
        changes = run(&rule, dt, bottom: 15)
        check(changes.isEmpty && rule.isWarning(.bottom), "one tick over the line at the threshold changed something")
        changes = []
        for _ in 0..<120 {
            changes.formUnion(rule.step(dt: dt, bottomReach: 13, topReach: none, live: true))
            changes.formUnion(rule.step(dt: dt, bottomReach: 15, topReach: none, live: true))
        }
        check(changes.isEmpty && rule.isWarning(.bottom), "wobbling on the margin at the threshold blinked the warning")
        // A finger that wobbles on its way to a foul is warned exactly once (on, then off with the whistle).
        rule = CentreLineFouls()
        warningChanges = 0
        var whistles = 0
        ticks = 0
        while whistles == 0, ticks < 2000 {
            let step = rule.step(dt: dt, bottomReach: ticks % 3 == 2 ? 13 : 15, topReach: none, live: true)
            if step.contains(.warning(.bottom)) { warningChanges += 1 }
            if step.contains(.foul(.bottom)) { whistles += 1 }
            ticks += 1
        }
        check(whistles == 1 && warningChanges == 2, "wobbling towards a foul gave \(warningChanges) warning changes")
        // Short hops back (under 0.1 s each) that add up: the warning goes out once the count has
        // clearly drained, exactly once, and does not come back.
        rule = CentreLineFouls()
        _ = run(&rule, 0.55, bottom: 40)
        warningChanges = 0
        for tick in 0..<240 {
            let step = rule.step(dt: dt, bottomReach: tick % 7 == 6 ? 40 : -5, topReach: none, live: true)
            if step.contains(.warning(.bottom)) { warningChanges += 1 }
        }
        check(warningChanges == 1 && !rule.isWarning(.bottom), "draining in short hops gave \(warningChanges) warning changes")

        // 5. The count drains at the rate it grew: 0.4 s over, 0.4 s back, for ever, is free;
        //    0.4 s over, 0.1 s back adds up to a foul.
        rule = CentreLineFouls()
        changes = []
        for _ in 0..<10 {
            changes.formUnion(run(&rule, 0.4, bottom: 40))
            changes.formUnion(run(&rule, 0.4, bottom: -5))
        }
        check(changes.isEmpty, "even dipping was punished")
        changes = []
        for _ in 0..<6 {
            changes.formUnion(run(&rule, 0.4, bottom: 40))
            changes.formUnion(run(&rule, 0.1, bottom: -5))
        }
        check(changes.contains(.foul(.bottom)), "mostly-over dipping was not punished")

        // 6. Foul at 1.2 s: frozen for 2 s, then blocked until the finger is back behind the line.
        rule = CentreLineFouls()
        changes = run(&rule, 1.19, bottom: 40)
        check(changes == .warning(.bottom), "fouled too early")
        changes = run(&rule, 0.03, bottom: 40)
        check(changes == [.warning(.bottom), .foul(.bottom)], "no foul at 1.2 s")
        check(rule.isFrozen(.bottom) && rule.isBlocked(.bottom) && !rule.isWarning(.bottom), "not frozen after the foul")
        check(rule.foulCount(.bottom) == 1 && rule.freezeDuration(.bottom) == 2, "first freeze is not 2 s")
        check(rule.freezeFraction(.bottom) > 0.97, "freeze fraction does not start at 1")
        changes = run(&rule, 1.9, bottom: 40)
        check(changes.isEmpty && rule.isFrozen(.bottom), "freeze ended early")
        changes = run(&rule, 0.15, bottom: 40)
        check(changes == .freezeEnded(.bottom) && !rule.isFrozen(.bottom), "freeze did not end after 2 s")
        check(rule.isBlocked(.bottom), "finger still over the line got its player back")
        changes = run(&rule, dt, bottom: -5)
        check(!rule.isBlocked(.bottom), "finger behind the line did not get its player back")

        // 7. Coming back during the freeze: the player is free the moment the freeze ends.
        rule = CentreLineFouls()
        _ = run(&rule, 1.25, bottom: 40)
        changes = run(&rule, 1.0, bottom: -5)
        check(changes.isEmpty && rule.isBlocked(.bottom), "freeze was cut short by coming back")
        _ = run(&rule, 1.0, bottom: -5)
        check(!rule.isFrozen(.bottom) && !rule.isBlocked(.bottom), "still blocked after the freeze, behind the line")
        // Lifting the finger also counts as back.
        rule = CentreLineFouls()
        _ = run(&rule, 1.25, bottom: 40)
        _ = run(&rule, 2.0)
        check(!rule.isBlocked(.bottom), "still blocked after lifting the finger")

        // 7b. "Move your finger back": lit from the whistle for as long as the whistled finger is over
        //     the line, during the freeze and after it; never without a foul.
        rule = CentreLineFouls()
        _ = run(&rule, 1.0, bottom: 40)
        check(!rule.needsReturn(.bottom), "asked back before any foul")
        _ = run(&rule, 0.25, bottom: 40)
        check(rule.isFrozen(.bottom) && rule.needsReturn(.bottom), "not asked back after the whistle")
        _ = run(&rule, 0.5, bottom: -5)
        check(rule.isBlocked(.bottom) && !rule.needsReturn(.bottom), "still asked back behind the line")
        _ = run(&rule, 0.5, bottom: 40)
        check(rule.isFrozen(.bottom) && rule.needsReturn(.bottom), "not asked back when crossing again during the freeze")
        changes = run(&rule, 1.1, bottom: 40)
        check(changes == .freezeEnded(.bottom) && rule.isBlocked(.bottom) && rule.needsReturn(.bottom),
              "not asked back after the freeze with the finger still over the line")
        changes = run(&rule, dt, bottom: -5)
        check(!rule.needsReturn(.bottom) && !rule.isBlocked(.bottom), "asked back although the finger is behind the line")
        rule = CentreLineFouls()
        _ = run(&rule, 1.25, bottom: 40)
        _ = run(&rule, dt)
        check(!rule.needsReturn(.bottom) && !rule.needsReturn(.top), "asked back with no finger on the glass")
        // Play stopped (goal celebration, pause): the whistled finger is still asked back.
        rule = CentreLineFouls()
        _ = run(&rule, 1.25, top: 40)
        _ = run(&rule, 0.2, top: 40, live: false)
        check(rule.needsReturn(.top) && !rule.needsReturn(.bottom), "not asked back while play is stopped")

        // 8. Repeat fouls freeze for 3 s, then 4 s, and stay at 4 s. Nothing is counted during a freeze.
        rule = CentreLineFouls()
        var freezes: [Double] = []
        for _ in 0..<4 {
            changes = run(&rule, 1.25, bottom: 40)
            check(changes.contains(.foul(.bottom)), "repeat foul missing")
            freezes.append(rule.freezeDuration(.bottom))
            changes = run(&rule, rule.freezeDuration(.bottom) - 0.2, bottom: 40)
            check(changes.isEmpty && !rule.isWarning(.bottom), "time over the line was counted during a freeze")
            _ = run(&rule, 0.5, bottom: -5)
            check(!rule.isBlocked(.bottom), "still blocked after freeze \(freezes.count)")
        }
        check(freezes == [2, 3, 4, 4], "freeze ladder is \(freezes)")
        check(rule.foulCount(.bottom) == 4 && rule.foulCount(.top) == 0, "foul counts are wrong")
        // A finger that simply stays over the line is whistled again after its freeze.
        rule = CentreLineFouls()
        _ = run(&rule, 1.25, bottom: 40)
        _ = run(&rule, 2.0, bottom: 40)
        changes = run(&rule, 1.25, bottom: 40)
        check(changes.contains(.foul(.bottom)) && rule.freezeDuration(.bottom) == 3, "staying over the line was not whistled again")

        // 9. A new match starts the counts again.
        rule.reset()
        check(rule.foulCount(.bottom) == 0 && !rule.isBlocked(.bottom), "reset kept state")
        _ = run(&rule, 1.25, bottom: 40)
        check(rule.freezeDuration(.bottom) == 2, "first foul after a reset is not 2 s")

        // 10. Only while play is live; the count starts from zero when play stops.
        rule = CentreLineFouls()
        changes = run(&rule, 10, bottom: 40, top: 40, live: false)
        check(changes.isEmpty, "judged while play was stopped")
        _ = run(&rule, 1.0, bottom: 40)
        changes = run(&rule, dt, bottom: 40, live: false)
        check(changes == .warning(.bottom) && !rule.isWarning(.bottom), "warning survived a stop in play")
        changes = run(&rule, 0.45, bottom: 40)
        check(changes.isEmpty, "count was kept across a stop in play")
        // A freeze keeps running down while play is stopped.
        rule = CentreLineFouls()
        _ = run(&rule, 1.25, top: 40)
        changes = run(&rule, 2.0, top: -5, live: false)
        check(changes == .freezeEnded(.top) && !rule.isBlocked(.top), "freeze did not run down during a stop in play")

        // 11. The sides are judged separately, each against its own finger.
        rule = CentreLineFouls()
        changes = run(&rule, 1.25, bottom: -200, top: 40)
        check(changes == [.warning(.top), .foul(.top)], "top foul reported wrongly")
        check(rule.isFrozen(.top) && !rule.isBlocked(.bottom) && rule.foulCount(.bottom) == 0, "wrong side punished")

        // 12. The clock is the number of ticks, not their grouping: 60 Hz frames (2 ticks) match 120 Hz.
        rule = CentreLineFouls()
        var ticksToFoul = 0
        while !rule.step(dt: dt, bottomReach: 40, topReach: none, live: true).contains(.foul(.bottom)), ticksToFoul < 1000 {
            ticksToFoul += 1
        }
        check(abs(Double(ticksToFoul + 1) * dt - 1.2) < 1.5 * dt, "foul after \(ticksToFoul + 1) ticks")

        return failures
    }
}
#endif

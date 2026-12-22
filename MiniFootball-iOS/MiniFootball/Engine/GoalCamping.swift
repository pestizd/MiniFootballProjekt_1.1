import Foundation

/// The goal-area rule: a player who stays in their own penalty area too long shrinks by 40 %, so
/// nobody can park in front of their goal.
///
/// A pure value type, stepped once per fixed simulation tick, like `CentreLineFouls`. It is fed
/// whether each side's player stands in its own penalty area (its centre inside the drawn box) and
/// answers with what changed. Time in the area is counted. Outside it the count holds for
/// `drainDelay`, then drains back more slowly than it grew, so hopping out and straight back in (or
/// hovering on the line of the area) never wipes it: the warning stays lit and the shrink comes on
/// time. A shrunk player grows back only after a long enough unbroken stay outside; its size changes
/// smoothly, never in one jump.
struct GoalCamping: Sendable {
    struct Tuning: Sendable {
        /// Seconds in the area before it lights up as a warning.
        var warnAfter: Double = 1.5
        /// Seconds in the area before the player shrinks.
        var shrinkAfter: Double = 3
        /// Seconds a player must stay out of the area without a break before the count starts to
        /// drain. Every return to the area starts this wait again, so quick in-and-out hops only
        /// ever add to the count.
        var drainDelay: Double = 1
        /// Seconds of counted time that drain away per second outside the area, once `drainDelay`
        /// has passed. Below 1, so a player must stay out longer than they stayed in.
        var drainRate: Double = 0.5
        /// A shrunk player grows back once the count has drained to this: 4 s unbroken outside the
        /// area with the defaults. Back inside, the warning is on at once and the next shrink comes sooner.
        var regrowAt: Double = 1.5
        /// The warning clears once the count has drained this far below `warnAfter`, so a player
        /// standing on the line of the area right at the threshold does not make it flicker.
        var warnHysteresis: Double = 0.1
        /// Size of a shrunk player: 0.6 = 40 % smaller.
        var shrunkScale: Double = 0.6
        /// Seconds a full change of size takes.
        var resizeTime: Double = 0.25
    }

    /// What one `step` changed. Empty on almost every tick.
    struct Changes: OptionSet, Sendable {
        let rawValue: UInt8

        /// The side's warning switched on or off (read `isWarning`).
        static func warning(_ side: Side) -> Changes { Changes(rawValue: 1 << UInt8(side.rawValue)) }
        /// The side's player shrank.
        static func shrunk(_ side: Side) -> Changes { Changes(rawValue: 4 << UInt8(side.rawValue)) }
        /// The side's player is growing back to full size.
        static func regrown(_ side: Side) -> Changes { Changes(rawValue: 16 << UInt8(side.rawValue)) }
    }

    private struct SideState: Sendable {
        /// Seconds counted against the side (grows in the area, drains outside it).
        var count: Double = 0
        /// Seconds out of the area since the player last stood in it.
        var outTime: Double = 0
        var warning = false
        var shrunk = false
        /// Size as a fraction of the full paddle radius; follows `shrunk` over `resizeTime`.
        var scale: Double = 1
        /// Times the side was shrunk in this match.
        var shrinks = 0
    }

    let tuning: Tuning
    private var bottom = SideState()
    private var top = SideState()

    init(tuning: Tuning = Tuning()) {
        self.tuning = tuning
    }

    // MARK: - State

    /// The side's penalty area is warning it: the player is about to shrink.
    func isWarning(_ side: Side) -> Bool { state(side).warning }
    /// The side's player is shrunk (or shrinking).
    func isShrunk(_ side: Side) -> Bool { state(side).shrunk }
    /// The side's player size as a fraction of the full radius (`shrunkScale` ... 1).
    func scale(_ side: Side) -> Double { state(side).scale }
    /// Times the side was shrunk in this match.
    func shrinkCount(_ side: Side) -> Int { state(side).shrinks }
    /// 0 ... 1: how far the count has come towards a shrink (1 while shrunk and still in the area).
    func pressure(_ side: Side) -> Double {
        tuning.shrinkAfter > 0 ? (state(side).count / tuning.shrinkAfter).clamped(0, 1) : 0
    }

    private func state(_ side: Side) -> SideState { side == .bottom ? bottom : top }

    // MARK: - Stepping

    /// A new match: everybody at full size, nothing counted.
    mutating func reset() {
        bottom = SideState()
        top = SideState()
    }

    /// Advances the rule by `dt` seconds.
    ///
    /// - `bottomInArea`, `topInArea`: the side's player stands in its own penalty area.
    /// - `live`: the ball is in play. Otherwise (countdown, coin toss, goal celebration, final
    ///   whistle) nothing is counted: the counts start from zero again and shrunk players grow back.
    mutating func step(dt: Double, bottomInArea: Bool, topInArea: Bool, live: Bool) -> Changes {
        var changes: Changes = []
        Self.step(&bottom, .bottom, inArea: bottomInArea, dt: dt, live: live, tuning: tuning, changes: &changes)
        Self.step(&top, .top, inArea: topInArea, dt: dt, live: live, tuning: tuning, changes: &changes)
        return changes
    }

    private static func step(_ s: inout SideState, _ side: Side, inArea: Bool, dt: Double, live: Bool,
                             tuning: Tuning, changes: inout Changes) {
        if !live {
            s.count = 0
            s.outTime = 0
            if s.warning {
                s.warning = false
                changes.insert(.warning(side))
            }
            if s.shrunk {
                s.shrunk = false
                changes.insert(.regrown(side))
            }
        } else if inArea {
            s.outTime = 0
            s.count = min(s.count + dt, tuning.shrinkAfter)
            // The tolerance stands in for the rounding of many small ticks adding up.
            if !s.shrunk && s.count >= tuning.shrinkAfter - 1e-9 {
                s.shrunk = true
                s.shrinks += 1
                changes.insert(.shrunk(side))
                // The area shows the shrink from now on, not the warning.
                if s.warning {
                    s.warning = false
                    changes.insert(.warning(side))
                }
            } else if !s.shrunk && !s.warning && s.count >= tuning.warnAfter - 1e-9 {
                s.warning = true
                changes.insert(.warning(side))
            }
        } else {
            // Nothing drains until the player has stayed out for `drainDelay`; only the part of this
            // tick past that point counts.
            let before = s.outTime
            s.outTime += dt
            let draining = max(0, s.outTime - max(before, tuning.drainDelay))
            s.count = max(0, s.count - draining * tuning.drainRate)
            if s.shrunk && s.count <= tuning.regrowAt + 1e-9 {
                s.shrunk = false
                changes.insert(.regrown(side))
            }
            if s.warning && s.count < tuning.warnAfter - tuning.warnHysteresis {
                s.warning = false
                changes.insert(.warning(side))
            }
        }
        resize(&s, dt: dt, tuning: tuning)
    }

    /// The size glides towards its target: a full change takes `resizeTime`.
    private static func resize(_ s: inout SideState, dt: Double, tuning: Tuning) {
        let target = s.shrunk ? tuning.shrunkScale : 1
        let span = 1 - tuning.shrunkScale
        let rate = tuning.resizeTime > 0 ? span / tuning.resizeTime * dt : span
        s.scale += (target - s.scale).clamped(-rate, rate)
    }

    // MARK: - Nearby

    /// The joining phone of a Nearby match: the host's verdict for one side (already mirrored into
    /// this phone's sides). The host runs the rule; this phone only shows it. Returns what changed.
    mutating func adopt(_ side: Side, warning: Bool, shrunk: Bool, scale: Double) -> Changes {
        var changes: Changes = []
        var s = state(side)
        if s.warning != warning {
            s.warning = warning
            changes.insert(.warning(side))
        }
        if s.shrunk != shrunk {
            s.shrunk = shrunk
            if shrunk {
                s.shrinks += 1
                changes.insert(.shrunk(side))
            } else {
                changes.insert(.regrown(side))
            }
        }
        s.scale = scale.isFinite ? scale.clamped(tuning.shrunkScale, 1) : 1
        if side == .bottom { bottom = s } else { top = s }
        return changes
    }
}

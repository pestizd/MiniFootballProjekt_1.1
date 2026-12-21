import Foundation

/// Watches the cost of the Metal post chain (HIGH tier) during a match and steps it down:
/// `.full` -> `.reduced` -> `.minimal` -> leave the Metal path (the match goes on as MEDIUM).
/// It never steps back up within a match.
@MainActor
final class GraphicsGovernor {
    enum Verdict: Equatable {
        /// Keep going as is.
        case stay
        /// Reconfigure the chain for this level before the next frame.
        case setLevel(PostFXLevel)
        /// Leave the Metal path. Not an error: HIGH stays available for the next match.
        case exit
    }

    private(set) var level: PostFXLevel

    /// DEBUG `-qaFXLevel 0|1|2`: the level is fixed and the load and heat steps are off.
    let isPinned: Bool

    // Tuning. Measured on an iPhone 16 Pro Max: the full chain reads about 6.5 ms of GPU time per 8.33 ms
    // frame and stays there at lower levels too (the GPU slows its clock to fill the frame), so GPU time
    // only counts as overload when it nearly fills the whole interval for several seconds.
    private static let gpuBudgetFraction = 0.92
    private static let gpuFramesOverBudget = 360
    private static let lateIntervalFactor = 1.5
    private static let lateIntervalsAllowed = 12
    private static let lateWindow: Double = 3
    private static let framesOverBudgetAtMinimal = 600
    private static let gpuAverageFactor = 0.1
    /// Late frames only count while the GPU itself is busy (share of the frame interval). Below this
    /// the cause is the main thread (a goal, the kick-off, a system hitch), which a cheaper chain cannot cure.
    private static let lateGPUFraction = 0.85
    /// Seconds after a start, a resume or a level change in which late frames are ignored.
    private static let quietTime: Double = 1

    #if DEBUG
    private var debugFrames = 0
    #endif
    private var gpuAverage: Double = 0
    private var hasGPUSample = false
    private var overBudgetFrames = 0
    /// Times (host clock) of the last late frames, oldest first.
    private var lateTimes: [Double] = []
    /// Late frames are ignored until this time (`now` of `frameInterval`); nil = set by the next frame.
    private var quietUntil: Double?

    init() {
        var pinned: PostFXLevel?
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-qaFXLevel"), index + 1 < arguments.count,
           let raw = Int(arguments[index + 1]), let parsed = PostFXLevel(rawValue: raw) {
            pinned = parsed
        }
        #endif
        isPinned = pinned != nil
        level = pinned ?? .full
        lateTimes.reserveCapacity(Self.lateIntervalsAllowed + 1)
        if !isPinned, ProcessInfo.processInfo.thermalState == .fair { level = .reduced }
    }

    /// Low Power Mode or the thermal state changed (`FrameRate.changes`), or the host just started.
    func environmentChanged() -> Verdict {
        if FrameRate.isConstrained { return .exit }
        guard !isPinned else { return .stay }
        if ProcessInfo.processInfo.thermalState == .fair, level < .reduced {
            return step(to: .reduced)
        }
        return .stay
    }

    /// A frame finished on the GPU. `gpuTime` and `targetInterval` in seconds.
    func frameCompleted(gpuTime: Double, targetInterval: Double) -> Verdict {
        guard loadRulesEnabled, gpuTime > 0, targetInterval > 0 else { return .stay }
        if hasGPUSample {
            gpuAverage += (gpuTime - gpuAverage) * Self.gpuAverageFactor
        } else {
            gpuAverage = gpuTime
            hasGPUSample = true
        }
        #if DEBUG
        debugFrames += 1
        if debugFrames % 120 == 0 {
            print(String(format: "GOVLOG gpu avg %.2f ms, last %.2f ms, target %.2f ms, level %d", gpuAverage * 1000, gpuTime * 1000, targetInterval * 1000, level.rawValue))
        }
        #endif
        if gpuAverage > targetInterval * Self.gpuBudgetFraction {
            overBudgetFrames += 1
        } else {
            overBudgetFrames = 0
        }
        if level == .minimal {
            #if DEBUG
            if overBudgetFrames >= Self.framesOverBudgetAtMinimal { print("GOVLOG exit to MEDIUM") }
            #endif
            return overBudgetFrames >= Self.framesOverBudgetAtMinimal ? .exit : .stay
        }
        return overBudgetFrames >= Self.gpuFramesOverBudget ? stepDown() : .stay
    }

    /// The display link fired. `interval` = time since the previous frame, `target` = the interval asked
    /// for, `now` = the host clock (all in seconds).
    func frameInterval(_ interval: Double, target: Double, now: Double) -> Verdict {
        guard loadRulesEnabled, target > 0 else { return .stay }
        guard let quietUntil else {
            self.quietUntil = now + Self.quietTime
            return .stay
        }
        guard now >= quietUntil, interval > target * Self.lateIntervalFactor else { return .stay }
        // The interval is measured between display-link callbacks, so it also grows when the main
        // thread stalls. Stepping the chain down only helps when the GPU is the one that is busy.
        guard hasGPUSample, gpuAverage > target * Self.lateGPUFraction else { return .stay }
        lateTimes.append(now)
        while let first = lateTimes.first, now - first > Self.lateWindow { lateTimes.removeFirst() }
        guard lateTimes.count >= Self.lateIntervalsAllowed else { return .stay }
        // At the lowest level only the GPU budget rule decides about leaving.
        return level == .minimal ? .stay : stepDown()
    }

    /// Forget the load history (after a pause: the first frames back are never representative).
    func resetLoad() {
        overBudgetFrames = 0
        lateTimes.removeAll(keepingCapacity: true)
        quietUntil = nil
    }

    private var loadRulesEnabled: Bool {
        #if targetEnvironment(simulator)
        // Simulator GPU times mean nothing (a trivial frame measures several milliseconds).
        return false
        #else
        return !isPinned
        #endif
    }

    private func stepDown() -> Verdict {
        switch level {
        case .full: return step(to: .reduced)
        case .reduced: return step(to: .minimal)
        case .minimal: return .stay
        }
    }

    private func step(to next: PostFXLevel) -> Verdict {
        #if DEBUG
        print(String(format: "GOVLOG step to level %d (gpu avg %.2f ms, late %d)", next.rawValue, gpuAverage * 1000, lateTimes.count))
        #endif
        level = next
        hasGPUSample = false
        gpuAverage = 0
        resetLoad()
        return .setLevel(next)
    }
}

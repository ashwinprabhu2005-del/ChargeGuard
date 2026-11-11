import Foundation
import ChargeGuardShared

/// Ends forced discharges and calibration steps that make no progress.
///
/// A discharge ends only when the battery is down to its target, and a calibration charge
/// step only when the battery is full. If the adapter key has no effect (firmware ignores it,
/// another tool resets it), the gauge is stuck, or macOS holds the charge (Optimized Battery
/// Charging, its own Charge Limit), that never happens: charging would stay off and the Mac
/// would be kept awake indefinitely. The watchdog stops such a run once the percentage has
/// not moved in the expected direction for `stallTimeout` of supervised time.
///
/// Time the helper could not supervise (the Mac asleep — the adapter is re-enabled for sleep —
/// or the helper not running) does not count: a gap longer than `supervisionGap` between two
/// checks restarts the watch.
enum ProgressWatchdog {
    /// No progress for this long ends the run. Generous on purpose: an idle Mac with a large
    /// battery can take well over half an hour per percentage point.
    static let stallTimeout: TimeInterval = 90 * 60
    /// A longer gap between two checks restarts the watch.
    static let supervisionGap: TimeInterval = 5 * 60
    /// The watch's check time is refreshed this often (not on every evaluation, so the
    /// persisted state does not change every few seconds).
    static let checkpointInterval: TimeInterval = 60

    enum Direction {
        case falling   // discharging
        case rising    // charging
    }

    /// Records this evaluation for `activity` and returns true when the percentage has not
    /// moved in `direction` for `stallTimeout`.
    static func isStalled(_ activity: String, _ direction: Direction, _ ctx: EvaluationContext,
                          state: inout ControllerState) -> Bool {
        let now = ctx.now
        let percent = ctx.percent
        guard var watch = state.progressWatch,
              watch.activity == activity,
              now >= watch.since, now >= watch.checkedAt,
              now.timeIntervalSince(watch.checkedAt) <= supervisionGap else {
            // New activity, unsupervised gap, or the clock moved backwards: start over.
            state.progressWatch = ProgressWatch(activity: activity, percent: percent, since: now, checkedAt: now)
            return false
        }

        let improved = direction == .falling ? percent < watch.percent : percent > watch.percent
        if improved {
            watch.percent = percent
            watch.since = now
            watch.checkedAt = now
        } else if now.timeIntervalSince(watch.checkedAt) >= checkpointInterval {
            watch.checkedAt = now
        }
        state.progressWatch = watch
        return now.timeIntervalSince(watch.since) >= stallTimeout
    }

    /// Called while a watched run is paused on purpose (lid closed, battery hot, macOS limit):
    /// the pause must not count as lack of progress.
    static func pause(_ state: inout ControllerState) {
        state.progressWatch = nil
    }
}

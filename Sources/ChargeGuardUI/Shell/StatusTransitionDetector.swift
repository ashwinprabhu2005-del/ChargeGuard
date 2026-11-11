import Foundation
import ChargeGuardShared

/// Something worth telling the user about, derived from two consecutive helper statuses.
enum StatusNotificationEvent: Equatable {
    case limitReached(limit: Int)
    case topUpComplete
    case dischargeFinished(percent: Int)
    case heatProtection(temperatureC: Double)
    case calibrationStep(CalibrationStep)
    case calibrationFinished
    case helperUnreachable

    /// Category used for per-kind cooldowns and to replace earlier deliveries.
    var kind: String {
        switch self {
        case .limitReached: return "limitReached"
        case .topUpComplete: return "topUpComplete"
        case .dischargeFinished: return "dischargeFinished"
        case .heatProtection: return "heatProtection"
        case .calibrationStep: return "calibrationStep"
        case .calibrationFinished: return "calibrationFinished"
        case .helperUnreachable: return "helperUnreachable"
        }
    }

    /// Minimum time between two deliveries of the same kind.
    var cooldown: TimeInterval {
        switch self {
        case .limitReached: return 30 * 60       // sailing can cross the limit repeatedly
        case .heatProtection: return 20 * 60
        case .dischargeFinished: return 10 * 60  // automatic discharge may repeat
        case .helperUnreachable: return 30 * 60
        case .topUpComplete, .calibrationStep, .calibrationFinished: return 30
        }
    }

    var title: String {
        switch self {
        case .limitReached: return "Charge limit reached"
        case .topUpComplete: return "Top Up complete"
        case .dischargeFinished: return "Discharge finished"
        case .heatProtection: return "Battery is warm"
        case .calibrationStep(let step): return "Calibration step \(step.index) of \(CalibrationStep.allCases.count)"
        case .calibrationFinished: return "Calibration finished"
        case .helperUnreachable: return "ChargeGuard helper not responding"
        }
    }

    var body: String {
        switch self {
        case .limitReached(let limit):
            return "Your battery reached \(limit)%. Charging is paused to keep it healthy."
        case .topUpComplete:
            return "The battery is full. Your normal limit applies again once you unplug."
        case .dischargeFinished(let percent):
            return "The battery is at \(percent)%. Power from the adapter is used again."
        case .heatProtection(let t):
            return String(format: "Battery temperature is %.1f °C. Charging is paused until it cools down.", t)
        case .calibrationStep(let step):
            return "Now: \(step.title). Keep the power adapter connected."
        case .calibrationFinished:
            return "Calibration is complete and your charge limit is active again."
        case .helperUnreachable:
            return "Charge limits may not be enforced. Open ChargeGuard to check the helper."
        }
    }

    func isEnabled(in prefs: AppPreferences) -> Bool {
        switch self {
        case .limitReached: return prefs.notifyLimitReached
        case .topUpComplete: return prefs.notifyTopUpFinished
        case .dischargeFinished: return prefs.notifyDischargeFinished
        case .heatProtection: return prefs.notifyHeatProtection
        case .calibrationStep, .calibrationFinished: return prefs.notifyCalibration
        case .helperUnreachable: return prefs.notifyHelperProblems
        }
    }
}

/// Pure function from (previous, current) status to events. Kept free of I/O so the rules
/// are easy to follow; the manager adds preferences, cooldowns and delivery.
enum StatusTransitionDetector {
    /// - Parameter userStopped: commands the user issued in the last few seconds; events that
    ///   merely confirm what the user just did (e.g. stopping a discharge) are dropped.
    static func events(previous: HelperStatus?, current: HelperStatus,
                       userStopped: (HelperCommand) -> Bool) -> [StatusNotificationEvent] {
        // The first status after launch/reconnect is a baseline, not a transition.
        guard let previous else { return [] }
        var events: [StatusNotificationEvent] = []
        let old = previous.state, new = current.state
        let percent = current.reading?.percent ?? 0

        // Charge limit reached while charging normally.
        if current.mode == .limitReached, previous.mode == .charging {
            events.append(.limitReached(limit: current.config.chargeLimit))
        }

        // Top Up: battery became full while Top Up is active (Top Up itself only ends on unplug).
        let wasFull = previous.mode == .full || (previous.reading?.percent ?? 0) >= 100
        let isFull = current.mode == .full || percent >= 100
        if new.topUpActive, old.topUpActive, isFull, !wasFull {
            events.append(.topUpComplete)
        }

        // Discharge ended on its own (target reached), not because the user stopped it.
        if old.dischargeActive, !new.dischargeActive, current.config.controlEnabled,
           !userStopped(.stopDischarge), !userStopped(.disableControl), !userStopped(.startTopUp) {
            events.append(.dischargeFinished(percent: percent))
        }

        // Heat protection kicked in.
        if new.heatHold, !old.heatHold {
            events.append(.heatProtection(temperatureC: current.reading?.temperatureC ?? 0))
        }

        // Calibration progress.
        if let step = new.calibration?.step, step != old.calibration?.step, old.calibration != nil {
            events.append(.calibrationStep(step))
        } else if old.calibration != nil, new.calibration == nil,
                  new.lastCalibrationDate != nil, new.lastCalibrationDate != old.lastCalibrationDate {
            events.append(.calibrationFinished)
        }
        return events
    }
}

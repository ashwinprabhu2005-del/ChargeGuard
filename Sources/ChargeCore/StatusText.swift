import Foundation
import ChargeGuardShared

/// Human-readable status lines shown in the menu bar popover, the dashboard and the CLI.
/// Short sentences, no trailing period.
enum StatusText {
    static let controlOff = ControlDecision.systemDefault.message
    static let unsupported = "Charge control is not supported on this Mac"
    static let onBattery = "On battery"
    static let fullyCharged = "Fully charged"
    static let toppingUp = "Topping up to 100%"
    static let topUpFull = "Fully charged — Top Up ends when you unplug"
    static let topUpWaitingForPower = "On battery — Top Up continues when plugged in"
    static let calibrationNeedsPower = "Plug in to continue calibration"

    static func charging(to limit: Int) -> String { "Charging to \(limit)%" }

    static func limitReached(_ limit: Int) -> String { "Charge limit reached (\(limit)%)" }

    static func sailing(resumesAt lowerBound: Int) -> String { "Sailing — charging resumes at \(lowerBound)%" }

    static func discharging(to target: Int, now percent: Int) -> String {
        "Discharging to \(target)% (now \(percent)%)"
    }

    /// "Battery hot (38.2°C) — charging paused"
    static func batteryHot(_ temperatureC: Double, paused activity: String = "charging") -> String {
        guard temperatureC.isFinite else { return "Battery hot — \(activity) paused" }
        return "Battery hot (\(temperature(temperatureC))) — \(activity) paused"
    }

    /// "Calibration 2/5 — discharging to 10%"
    static func calibration(_ step: CalibrationStep, _ detail: String) -> String {
        "Calibration \(step.index)/\(CalibrationStep.allCases.count) — \(detail)"
    }

    /// "Calibration 1/5 paused — battery hot (38.2°C)"
    static func calibrationHot(_ step: CalibrationStep, _ temperatureC: Double) -> String {
        let prefix = "Calibration \(step.index)/\(CalibrationStep.allCases.count) paused — battery hot"
        guard temperatureC.isFinite else { return prefix }
        return "\(prefix) (\(temperature(temperatureC)))"
    }

    /// "Charging paused until 14:30" (or "until tomorrow 07:15" when it ends on another day).
    static func paused(until: Date, now: Date, calendar: Calendar = .current) -> String {
        let day = calendar.isDate(until, inSameDayAs: now) ? "" : "tomorrow "
        return "Charging paused until \(day)\(clockTime(until, calendar: calendar))"
    }

    /// 24-hour wall-clock time ("14:30"), independent of the daemon's locale settings.
    static func clockTime(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    static func temperature(_ celsius: Double) -> String { String(format: "%.1f°C", celsius) }
}

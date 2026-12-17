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

    /// The generic line, or the detected reason (e.g. "Charge limiting is blocked by this
    /// macOS/firmware version (CHTE is an empty placeholder)").
    static func unsupported(_ capabilities: HardwareCapabilities) -> String {
        capabilities.unsupportedReason ?? unsupported
    }

    static func charging(to limit: Int) -> String { "Charging to \(limit)%" }

    /// "Charging to 90% — macOS Charge Limit stops it at 80%"
    static func charging(to limit: Int, cappedBySystemLimit systemLimit: Int) -> String {
        "Charging to \(limit)% — macOS Charge Limit stops it at \(systemLimit)%"
    }

    /// Where macOS's own limit is set, for messages that ask the user to change it.
    static let systemLimitSetting = "System Settings › Battery › Charge Limit"

    /// "Top Up stops at 80% — set the macOS Charge Limit to 100% (System Settings › Battery › Charge Limit)"
    static func topUpBlocked(bySystemLimit systemLimit: Int) -> String {
        "Top Up stops at \(systemLimit)% — set the macOS Charge Limit to 100% (\(systemLimitSetting))"
    }

    /// "Calibration 1/5 — paused: macOS Charge Limit is 80%; set it to 100% (System Settings › …)"
    static func calibrationBlocked(_ step: CalibrationStep, bySystemLimit systemLimit: Int) -> String {
        calibration(step, "paused: macOS Charge Limit is \(systemLimit)%; set it to 100% (\(systemLimitSetting))")
    }

    /// Command rejection when macOS's own limit makes 100% unreachable.
    static func systemLimitRejection(_ activity: String, systemLimit: Int) -> String {
        "macOS is limiting the charge to \(systemLimit)%, so \(activity) can't reach 100% — set the Charge Limit to 100% first (\(systemLimitSetting))"
    }

    /// "Discharge paused while the lid is closed (now 91%, target 80%)"
    static func dischargePausedLidClosed(to target: Int, now percent: Int) -> String {
        "Discharge paused while the lid is closed (now \(percent)%, target \(target)%)"
    }

    static func limitReached(_ limit: Int) -> String { "Charge limit reached (\(limit)%)" }

    static func sailing(resumesAt lowerBound: Int) -> String { "Sailing — charging resumes at \(lowerBound)%" }

    /// Adapter mode: the limit is held by running the Mac on its battery.
    static func adapterHold(limit: Int, resumesAt lowerBound: Int) -> String {
        "Limit \(limit)% reached — on battery power, charging resumes at \(lowerBound)%"
    }

    /// Bypass: macOS's own Charge Limit holds the battery, the Mac runs on the adapter.
    static func bypassHold(limit: Int) -> String {
        "Limit \(limit)% reached — battery resting, the Mac runs on adapter power"
    }

    /// Bypass with the battery a little under the limit and macOS not charging it (it doesn't top
    /// the battery up by itself once the level has slipped under the limit): it rests there.
    static func bypassResting(limit: Int, now percent: Int) -> String {
        "Resting at \(percent)% — macOS isn't topping it up to \(limit)%, the Mac runs on adapter power"
    }

    /// Bypass with the battery above the new limit: macOS runs the Mac on battery until it is down there.
    static func bypassLowering(limit: Int, now percent: Int) -> String {
        "Lowering to \(limit)% (now \(percent)%) — macOS runs the Mac on battery until it gets there"
    }

    /// The same before macOS has started to run the Mac on the battery.
    static func bypassAboveLimit(limit: Int, now percent: Int) -> String {
        "Above the \(limit)% limit (now \(percent)%) — waiting for macOS to bring it down"
    }

    /// The charger delivers power, but less than the Mac uses.
    static func adapterCannotKeepUp(watts: Int?, now percent: Int) -> String {
        let adapter = watts.map { "The \($0) W adapter" } ?? "This adapter"
        return "\(adapter) can't keep up right now — the battery is helping (\(percent)%)"
    }

    /// A charger is attached but nothing comes out of it.
    static func adapterNotSupplying(now percent: Int) -> String {
        "The charger isn't delivering power — the Mac is running on its battery (\(percent)%)"
    }

    /// macOS recalibrates its battery gauge now and then by charging to full over any limit.
    static func macOSChargingToFull(limit: Int) -> String {
        "macOS is charging to 100% to recalibrate the battery — \(limit)% applies again afterwards"
    }

    static func macOSRecalibratingAtFull(limit: Int) -> String {
        "macOS is recalibrating the battery at full — \(limit)% applies again afterwards"
    }

    /// Bypass with the battery still charging past the limit and no recalibration announced.
    static func bypassNotHeld(limit: Int, now percent: Int) -> String {
        "Charging past \(limit)% (now \(percent)%) — macOS isn't holding the limit right now"
    }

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

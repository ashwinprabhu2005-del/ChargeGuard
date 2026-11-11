import Foundation
import ChargeGuardShared

/// Human-readable rendering of the helper's `HelperStatus`.
enum StatusRenderer {
    static func headline(_ status: HelperStatus) -> String {
        var line = Output.bold("ChargeGuard — \(status.mode.title)")
        if status.dryRun { line += "  [dry run]" }
        if !status.statusMessage.isEmpty && status.statusMessage != status.mode.title {
            line += "\n" + status.statusMessage
        }
        return line
    }

    /// "Mode — message", without repeating the mode title when the message already starts with it
    /// (e.g. "On battery — Top Up continues when plugged in").
    static func modeLine(_ status: HelperStatus) -> String {
        let title = status.mode.title
        let message = status.statusMessage
        if message.isEmpty || message == title { return title }
        if message.lowercased().hasPrefix(title.lowercased()) { return message }
        return "\(title) — \(message)"
    }

    static func limitText(_ config: ChargeConfig) -> String {
        config.hasLimit ? "\(config.chargeLimit)%" : "100% (no limit)"
    }

    static func sailingText(_ config: ChargeConfig) -> String {
        guard config.sailingMode else { return "Off" }
        return "On (\(config.sailingRange)% range — charging resumes at \(config.sailingLowerBound)%)"
    }

    static func heatText(_ config: ChargeConfig) -> String {
        config.heatProtection ? "On (pause charging at \(Format.number(config.maxTemperatureC)) °C)" : "Off"
    }

    static func ledSettingText(_ config: ChargeConfig) -> String {
        switch config.ledMode {
        case .system: return "System default"
        case .alwaysOff: return "Always off"
        case .chargeAware:
            var extras: [String] = []
            extras.append(config.ledIndicateChargeLimit ? "green at limit" : "orange at limit")
            extras.append(config.ledBlinkDuringDischarge ? "blinks while discharging" : "steady while discharging")
            if config.ledOffWhileSleeping { extras.append("off while sleeping") }
            return "Charge-aware (\(extras.joined(separator: ", ")))"
        }
    }

    /// Operations currently in progress.
    static func activeOperations(_ status: HelperStatus, now: Date = Date()) -> String {
        let state = status.state
        var items: [String] = []
        if let calibration = state.calibration { items.append("Calibration — \(Format.calibration(calibration))") }
        if state.topUpActive { items.append("Top up to 100%") }
        if state.dischargeActive { items.append(state.dischargeIsAutomatic ? "Automatic discharge" : "Discharge to limit") }
        if let until = state.pauseChargingUntil, until > now { items.append("Charging paused until \(Format.time(until))") }
        if state.heatHold { items.append("Heat protection hold") }
        if state.sailingHold { items.append("Sailing hold") }
        return items.isEmpty ? "None" : items.joined(separator: "\n")
    }

    static func schedulesText(_ config: ChargeConfig) -> String {
        guard !config.schedules.isEmpty else { return "None" }
        let enabled = config.schedules.filter(\.enabled).count
        return "\(config.schedules.count) (\(enabled) enabled)"
    }

    static func report(_ status: HelperStatus, battery: BatterySnapshot?) -> Report {
        let config = status.config
        let caps = status.capabilities
        var report = Report()

        if let battery, battery.hasBattery {
            report.add("Battery", BatteryRenderer.summaryRows(battery))
        } else if let reading = status.reading {
            report.add("Battery", BatteryRenderer.readingRows(reading))
        }

        var control: [(String, String)] = [
            ("Charge control", config.controlEnabled ? "On" : "Off — macOS manages charging"),
            ("Charge limit", limitText(config)),
            ("Charging", status.chargingEnabled ? "Allowed" : "Inhibited"),
        ]
        if !caps.supportsChargeLimit {
            control.append(("Unavailable", caps.unsupportedReason ?? "This Mac has no supported charging-control key"))
        }
        if let systemLimit = status.reading?.systemChargeLimit, systemLimit < 100 {
            control.append(("macOS Charge Limit", "\(systemLimit)% — set System Settings › Battery › Charge Limit to 100% " +
                            "so Top Up and calibration can charge to full"))
        }
        if caps.supportsDischarge {
            control.append(("Adapter input", status.adapterEnabled ? "Enabled" : "Disabled (forced discharge)"))
        }
        if caps.hasMagSafeLED { control.append(("MagSafe LED", Format.ledColor(status.led))) }
        control.append(("In progress", activeOperations(status)))
        control.append(("Keeping Mac awake", Format.yesNo(status.sleepPrevented)))
        if let lpm = status.lowPowerModeEnabled { control.append(("Low Power Mode", Format.onOff(lpm))) }
        report.add("Charge control", control)

        var settings: [(String, String)] = [
            ("Automatic discharge", Format.onOff(config.automaticDischarge)),
            ("Sailing mode", sailingText(config)),
            ("Heat protection", heatText(config)),
            ("Percentage source", config.useHardwarePercentage ? "Hardware (gas gauge)" : "macOS displayed"),
            ("Sleep behavior", config.sleepBehavior.title),
        ]
        if caps.hasMagSafeLED { settings.append(("LED setting", ledSettingText(config))) }
        settings.append(("Low Power policy", Format.lowPowerPolicy(config)))
        settings.append(("Schedules", schedulesText(config)))
        settings.append(("History recording", Format.onOff(config.historyEnabled)))
        settings.append(("Last calibration", status.state.lastCalibrationDate.map(Format.dateTime) ?? "Never"))
        report.add("Settings", settings)

        var helper: [(String, String)] = [
            ("Helper version", "\(status.helperVersion) (protocol \(status.protocolVersion))"
                + (status.dryRun ? " — dry run, no hardware writes" : "")),
            ("Running since", Format.time(status.startedAt)),
            ("Hardware", Format.capabilities(caps)),
        ]
        if status.helperVersion != CGConstants.helperVersion {
            helper.append(("Note", "This CLI is version \(CGConstants.appVersion); reinstall the helper from the app to update it."))
        }
        if let error = status.lastError, !error.isEmpty { helper.append(("Last error", error)) }
        report.add("Helper", helper)
        return report
    }
}

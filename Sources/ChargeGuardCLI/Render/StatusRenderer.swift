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

    static func fullChargeText(_ status: HelperStatus) -> String {
        guard let skip = status.fullChargeSkip else { return "Unknown (helper too old)" }
        if let problem = skip.problem { return problem }
        let restart = skip.needsRestart ? " — restart your Mac for it to take effect" : ""
        if skip.stored { return "On" + (skip.needsRestart ? restart : " (macOS may still charge fully every few weeks)") }
        return "Off" + restart
    }

    static func bypassText(_ status: HelperStatus) -> String {
        let config = status.config
        guard status.capabilities.limitsViaAdapter else { return "Not needed (this Mac's charge limit keeps the adapter on)" }
        guard config.bypassMode else { return "Off" }
        guard config.hasLimit else { return "On — nothing to hold at a limit of 100%" }
        guard let limit = status.macOSLimit else { return "On (helper too old to report macOS's limit)" }
        if !limit.supported {
            return "On — macOS's Charge Limit isn't available, so the limit isn't being held (turn Bypass off to switch to battery power at the limit)"
        }
        if let problem = limit.problem { return "On — \(problem)" }
        if status.reading?.macOSChargingToFull == true {
            return "On — macOS is charging to 100% to recalibrate the battery; it holds \(config.chargeLimit)% again afterwards"
        }
        if limit.waitingForCharger {
            return "On — macOS holds \(config.chargeLimit)% while the charger is connected (the adapter input is off for now)"
        }
        if status.mode == .lowering { return "On — macOS is bringing the battery down to \(config.chargeLimit)% (running on battery)" }
        if status.mode == .weakAdapter {
            return "On — macOS stops charging at \(config.chargeLimit)%; this charger can't power the Mac by itself right now"
        }
        if limit.verified { return "On (macOS holds the battery at \(config.chargeLimit)%, the Mac runs on the adapter)" }
        return "On (asking macOS to hold \(config.chargeLimit)%…)"
    }

    /// "Allowed" only says ChargeGuard blocks nothing. With Bypass macOS decides, and at its limit nothing
    /// is charging although macOS still draws a bolt: say so rather than let "Allowed" read as "charging".
    static func chargingText(_ status: HelperStatus) -> String {
        guard status.chargingEnabled else { return "Inhibited" }
        if status.config.bypassActive, status.capabilities.limitsViaAdapter, let reading = status.reading,
           reading.pluggedIn, !reading.isCharging {
            switch status.mode {
            case .lowering: return "Allowed — not charging now (macOS is lowering the battery)"
            case .weakAdapter: return "Allowed — not charging now (the charger can't power the Mac by itself)"
            case .full: return "Allowed — not charging now (the battery is full)"
            default: return "Allowed — not charging now (macOS holds the battery)"
            }
        }
        return "Allowed"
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
            ("Charging", chargingText(status)),
        ]
        if !caps.supportsChargeLimit {
            control.append(("Unavailable", caps.unsupportedReason ?? "This Mac has no supported charging-control key"))
        }
        if let systemLimit = status.reading?.systemChargeLimit, systemLimit < 100,
           !(config.bypassActive && systemLimit == config.chargeLimit) {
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

        // Settings that switch the Mac to battery power, which ChargeGuard doesn't do by itself with Bypass.
        let bypassInForce = caps.limitsViaAdapter && config.bypassActive
        func unusedWithBypass(_ text: String, on: Bool) -> String {
            bypassInForce && on ? "\(text) — not used while Bypass is on" : text
        }
        var settings: [(String, String)] = [
            ("Automatic discharge", unusedWithBypass(Format.onOff(config.automaticDischarge), on: config.automaticDischarge)),
            ("Sailing mode", sailingText(config)),
        ]
        if caps.limitsViaAdapter {
            settings.append(("Bypass", bypassText(status)))
            settings.append(("Skip full charges", fullChargeText(status)))
        }
        settings += [
            ("Heat protection", unusedWithBypass(heatText(config), on: config.heatProtection)),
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
            ("Hardware", Format.capabilities(caps, bypass: config.bypassActive)),
        ]
        if status.helperVersion != CGConstants.helperVersion {
            helper.append(("Note", "This CLI is version \(CGConstants.appVersion); reinstall the helper from the app to update it."))
        }
        if let error = status.lastError, !error.isEmpty { helper.append(("Last error", error)) }
        report.add("Helper", helper)
        return report
    }
}

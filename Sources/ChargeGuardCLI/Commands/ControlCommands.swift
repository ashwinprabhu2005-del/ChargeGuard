import Foundation
import ChargeGuardShared

/// Commands that start or stop charging operations (forwarded as `HelperCommand`s).
enum ControlCommands {
    static let all: [Command] = [
        limit, topUp, stopTopUp, discharge, stop, pause, resume, enable, disable, calibrate, cancelCalibration,
    ]

    // MARK: Limit

    static let limit = Command(
        name: "limit",
        synopsis: "limit [20-100]",
        summary: "Show or set the charge limit",
        details: """
        Charging stops once the battery reaches the limit and resumes below it. 100 means no
        limit. Without a value, the current limit is printed. Example: chargeguard limit 80
        """,
        group: .charging, arguments: 0...1, mutates: true,
        run: { inv in
            guard let text = inv.positional(0) else {
                let status = try inv.session.status()
                if inv.json { try Output.json(status); return .success }
                Output.line("Charge limit: \(StatusRenderer.limitText(status.config))")
                return .success
            }
            let value = try ArgumentValue.integer(text, name: "The charge limit",
                                                  range: CGConstants.minimumChargeLimit...CGConstants.maximumChargeLimit,
                                                  command: "limit")
            let status = try inv.session.run(.setLimit, value: value)
            return try finish(inv, status, value == 100 ? "Charge limit removed (100%)." : "Charge limit set to \(value)%.")
        })

    // MARK: Top up

    static let topUp = Command(
        name: "topup", aliases: ["top-up"],
        synopsis: "topup",
        summary: "Charge to 100% once (ends when you unplug)",
        details: """
        Temporarily ignores the charge limit and charges to 100%, e.g. before a trip. Top up
        ends automatically when the adapter is unplugged, or with `chargeguard stop-topup`.
        """,
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.startTopUp)) { $0.state.topUpActive }
            return try finish(inv, status, "Topping up to 100%. Top up ends when you unplug the adapter.")
        })

    static let stopTopUp = Command(
        name: "stop-topup", aliases: ["stop-top-up"],
        synopsis: "stop-topup",
        summary: "Stop a running top up and return to the limit",
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.stopTopUp)) { !$0.state.topUpActive }
            return try finish(inv, status, "Top up stopped.")
        })

    // MARK: Discharge

    static let discharge = Command(
        name: "discharge",
        synopsis: "discharge",
        summary: "Run on battery while plugged in, down to the limit",
        details: """
        Switches the adapter input off so the Mac runs from its battery until the charge limit
        is reached (never below \(CGConstants.dischargeFloorPercent)%), then switches it back on. The adapter must stay
        connected. Discharge is always undone on sleep, when the helper stops, and on uninstall.
        """,
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.startDischarge)) { $0.state.dischargeActive }
            return try finish(inv, status, "Discharging to \(dischargeTarget(status.config))%. The adapter input is off until then.")
        })

    static let stop = Command(
        name: "stop",
        synopsis: "stop",
        summary: "Stop discharge and top up",
        group: .charging, mutates: true,
        run: { inv in
            _ = try inv.session.run(.stopDischarge)
            let status = try confirm(inv, try inv.session.run(.stopTopUp)) {
                !$0.state.dischargeActive && !$0.state.topUpActive
            }
            return try finish(inv, status, "Discharge and top up stopped.")
        })

    // MARK: Pause

    static let pause = Command(
        name: "pause",
        synopsis: "pause [minutes]",
        summary: "Pause charging (default 60 minutes)",
        details: """
        Stops charging for the given time (1–1440 minutes; '90', '90m' and '2h' are accepted).
        The Mac keeps running from the adapter. Resume early with `chargeguard resume`.
        """,
        group: .charging, arguments: 0...1, mutates: true,
        run: { inv in
            let minutes = try parseMinutes(inv.positional(0) ?? "60")
            let status = try confirm(inv, try inv.session.run(.pauseCharging, value: minutes)) {
                $0.state.pauseChargingUntil != nil
            }
            let until = status.state.pauseChargingUntil.map(Format.time) ?? "in \(Format.duration(minutes: minutes))"
            return try finish(inv, status, "Charging paused until \(until).")
        })

    static let resume = Command(
        name: "resume",
        synopsis: "resume",
        summary: "Resume charging after a pause",
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.resumeCharging)) { $0.state.pauseChargingUntil == nil }
            return try finish(inv, status, "Charging resumed.")
        })

    // MARK: Master switch

    static let enable = Command(
        name: "enable", aliases: ["on"],
        synopsis: "enable",
        summary: "Turn charge control on",
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.enableControl)) { $0.config.controlEnabled }
            return try finish(inv, status, "Charge control enabled.")
        })

    static let disable = Command(
        name: "disable", aliases: ["off"],
        synopsis: "disable",
        summary: "Turn charge control off (macOS default charging)",
        details: """
        Restores normal macOS charging: charging and the adapter are enabled, the MagSafe LED
        returns to system control, and any top up, discharge, calibration or pause is cancelled.
        Your settings are kept for when you enable it again.
        """,
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.disableControl)) { !$0.config.controlEnabled }
            return try finish(inv, status, "Charge control disabled — macOS now manages charging.")
        })

    // MARK: Calibration

    static let calibrate = Command(
        name: "calibrate",
        synopsis: "calibrate",
        summary: "Start the 5-step battery calibration",
        details: """
        Steps: charge to 100% → discharge to \(CGConstants.calibrationLowPercent)% → charge to 100% → hold for 1 hour →
        discharge to the charge limit. Keep the adapter connected the whole time; it usually
        takes several hours. Cancel with `chargeguard cancel-calibration`.
        """,
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.startCalibration)) { $0.state.calibration != nil }
            return try finish(inv, status, "Calibration started. Keep the adapter connected until it finishes.")
        })

    static let cancelCalibration = Command(
        name: "cancel-calibration", aliases: ["stop-calibration"],
        synopsis: "cancel-calibration",
        summary: "Cancel a running calibration",
        group: .charging, mutates: true,
        run: { inv in
            let status = try confirm(inv, try inv.session.run(.cancelCalibration)) { $0.state.calibration == nil }
            return try finish(inv, status, "Calibration cancelled.")
        })

    // MARK: Helpers

    static func dischargeTarget(_ config: ChargeConfig) -> Int {
        max(config.chargeLimit, CGConstants.dischargeFloorPercent)
    }

    /// Accepts "90", "90m", "90min", "2h".
    static func parseMinutes(_ text: String) throws -> Int {
        let lower = text.lowercased()
        var factor = 1
        var digits = lower
        if lower.hasSuffix("h") { factor = 60; digits = String(lower.dropLast()) }
        else if lower.hasSuffix("min") { digits = String(lower.dropLast(3)) }
        else if lower.hasSuffix("m") { digits = String(lower.dropLast()) }
        guard let value = Int(digits) else {
            throw CLIError.usage("Pause duration must be a number of minutes (e.g. 30, 90m or 2h), got '\(text)'.",
                                 command: "pause")
        }
        let minutes = value * factor
        guard (1...1440).contains(minutes) else {
            throw CLIError.usage("Pause duration must be between 1 minute and 24 hours, got \(minutes) minutes.",
                                 command: "pause")
        }
        return minutes
    }

    /// Returns a status in which `condition` holds, or throws `.rejected` explaining why the
    /// helper did not act. The helper normally replies with the post-command status; one
    /// short re-check covers a helper that applies commands on its next evaluation.
    static func confirm(_ inv: Invocation, _ status: HelperStatus,
                        _ condition: (HelperStatus) -> Bool) throws -> HelperStatus {
        if condition(status) { return status }
        Thread.sleep(forTimeInterval: 0.5)
        let again = try inv.session.status()
        if condition(again) { return again }
        throw CLIError.rejected(notAppliedReason(inv.command.name, again))
    }

    private static func notAppliedReason(_ command: String, _ status: HelperStatus) -> String {
        let caps = status.capabilities
        let config = status.config
        let percent = status.reading.map { $0.effectivePercent(useHardware: config.useHardwarePercentage) }
        var reason: String
        if !config.controlEnabled && command != "enable" && command != "disable" {
            reason = "Charge control is off. Turn it on first with `chargeguard enable`."
        } else if (command == "discharge" || command == "calibrate") && !caps.supportsDischarge {
            reason = "This Mac does not expose an adapter-disable key, so forced discharge is not supported."
        } else if command == "calibrate" && !caps.supportsChargeLimit {
            reason = "This Mac does not expose a charging-inhibit key, so calibration is not supported."
        } else if command == "discharge", let percent, percent <= dischargeTarget(config) {
            reason = "The battery (\(percent)%) is already at or below the discharge target (\(dischargeTarget(config))%)."
        } else {
            reason = "The helper did not apply the request."
        }
        if !status.statusMessage.isEmpty { reason += "\nCurrent status: \(status.statusMessage)" }
        if let error = status.lastError, !error.isEmpty { reason += "\nHelper reported: \(error)" }
        return reason
    }

    /// Prints the outcome of a mutating command (or the new status as JSON).
    static func finish(_ inv: Invocation, _ status: HelperStatus, _ message: String) throws -> ExitCode {
        if inv.json {
            try Output.json(status)
            return .success
        }
        Output.line(message)
        var now = "Now: \(status.mode.title)"
        if !status.statusMessage.isEmpty && status.statusMessage != status.mode.title { now += " — \(status.statusMessage)" }
        if status.dryRun { now += "  [dry run]" }
        Output.line(Output.dim(now))
        return .success
    }
}

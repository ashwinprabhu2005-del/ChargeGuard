import Foundation
import ChargeGuardShared

/// `ChargeController.apply`: user / schedule / CLI commands.
///
/// Every accepted command that changes what charging should do clears
/// `lastChargingToggleAt`, so an explicit user action is never delayed by the debounce.
/// Repeating a command that is already in effect succeeds without changing anything.
enum CommandHandler {
    /// Default pause length when `pauseCharging` comes without a value.
    static let defaultPauseMinutes = 60
    static let maximumPauseMinutes = 24 * 60

    static func apply(_ command: HelperCommand, value: Int?, config: inout ChargeConfig,
                      state: inout ControllerState, reading: BatteryReading?,
                      capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        switch command {
        case .startTopUp:
            return startTopUp(config: config, state: &state, reading: reading, capabilities: capabilities)
        case .stopTopUp:
            return stopTopUp(state: &state)
        case .startDischarge:
            return startDischarge(config: config, state: &state, reading: reading, capabilities: capabilities)
        case .stopDischarge:
            return stopDischarge(state: &state)
        case .startCalibration:
            return startCalibration(config: config, state: &state, reading: reading, capabilities: capabilities,
                                    now: now)
        case .cancelCalibration:
            return cancelCalibration(state: &state)
        case .enableControl:
            return enableControl(config: &config, state: &state)
        case .disableControl:
            return disableControl(config: &config, state: &state)
        case .setLimit:
            return setLimit(value, config: &config, state: &state)
        case .pauseCharging:
            return pauseCharging(value, config: config, state: &state, capabilities: capabilities, now: now)
        case .resumeCharging:
            return resumeCharging(state: &state)
        case .reapply:
            return CommandResult(ok: true, message: "Re-applying the current charging state")
        }
    }

    // MARK: Top Up

    private static func startTopUp(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading?,
                                   capabilities: HardwareCapabilities) -> CommandResult {
        if let rejection = rejectUnlessControllable(config: config, state: state, capabilities: capabilities) {
            return rejection
        }
        if let rejection = rejectIfSystemLimitBlocks("Top Up", config: config, reading: reading) { return rejection }
        if state.topUpActive { return CommandResult(ok: true, message: "Top Up is already running") }
        state.topUpActive = true
        DischargeRule.finish(&state)
        state.pauseChargingUntil = nil
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: "Topping up to 100% until you unplug", events: [.topUpStarted])
    }

    private static func stopTopUp(state: inout ControllerState) -> CommandResult {
        guard state.topUpActive else { return CommandResult(ok: true, message: "Top Up is not running") }
        state.topUpActive = false
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: "Top Up stopped")
    }

    // MARK: Discharge

    private static func startDischarge(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading?,
                                       capabilities: HardwareCapabilities) -> CommandResult {
        let config = config.validated()
        guard config.controlEnabled else { return Rejection.controlOff }
        guard capabilities.supportsChargeLimit, capabilities.supportsDischarge else { return Rejection.noDischarge }
        guard state.calibration == nil else { return Rejection.calibrationRunning }
        guard config.hasLimit else {
            return CommandResult(ok: false, message: "Set a charge limit below 100% to discharge to it")
        }
        let target = max(config.chargeLimit, CGConstants.dischargeFloorPercent)
        // Without a reading the next evaluation performs this same check and ends at once.
        if let reading, reading.effectivePercent(useHardware: config.useHardwarePercentage) <= target {
            return CommandResult(ok: false, message: "Battery is already at or below \(target)%")
        }
        if state.dischargeActive {
            // Taking over a running automatic discharge turns it into a manual one, so turning
            // automatic discharge off no longer stops it.
            state.dischargeIsAutomatic = false
            return CommandResult(ok: true, message: "Discharge is already running")
        }
        state.dischargeActive = true
        state.dischargeIsAutomatic = false
        state.topUpActive = false
        state.automaticDischargeSuppressed = false
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: "Discharging to \(target)%",
                             events: [.dischargeStarted(automatic: false)])
    }

    /// Stopping a discharge (manual or automatic) also suppresses automatic discharge, which
    /// would otherwise restart immediately while the battery is still above limit + 2.
    private static func stopDischarge(state: inout ControllerState) -> CommandResult {
        guard state.dischargeActive else { return CommandResult(ok: true, message: "No discharge is running") }
        DischargeRule.finish(&state)
        state.automaticDischargeSuppressed = true
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: "Discharge stopped")
    }

    // MARK: Calibration

    private static func startCalibration(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading?,
                                         capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        guard config.controlEnabled else { return Rejection.controlOff }
        guard capabilities.supportsChargeLimit, capabilities.supportsDischarge else {
            return CommandResult(ok: false, message: "Calibration needs charge limiting and discharge support, which this Mac doesn't have")
        }
        if let running = state.calibration {
            return CommandResult(ok: true, message: "Calibration is already running (step \(running.step.index)/\(CalibrationStep.allCases.count))")
        }
        if let rejection = rejectIfSystemLimitBlocks("calibration", config: config, reading: reading) { return rejection }
        state.calibration = CalibrationState(step: .chargeToFull, startedAt: now, stepStartedAt: now)
        state.topUpActive = false
        DischargeRule.finish(&state)
        state.pauseChargingUntil = nil
        state.sailingHold = false
        state.automaticDischargeSuppressed = false
        state.lastChargingToggleAt = nil
        let message = reading?.pluggedIn == false
            ? "Calibration started — plug in the power adapter to begin"
            : "Calibration started"
        return CommandResult(ok: true, message: message, events: [.calibrationStarted])
    }

    private static func cancelCalibration(state: inout ControllerState) -> CommandResult {
        guard state.calibration != nil else { return CommandResult(ok: true, message: "Calibration is not running") }
        state.calibration = nil
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: "Calibration cancelled",
                             events: [.calibrationCancelled("stopped by the user")])
    }

    // MARK: Master switch

    private static func enableControl(config: inout ChargeConfig, state: inout ControllerState) -> CommandResult {
        let wasEnabled = config.controlEnabled
        config.controlEnabled = true
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: wasEnabled ? "Charge control is already on" : "Charge control is on")
    }

    /// Turning control off ends every activity, so nothing resumes unexpectedly when it is
    /// turned back on.
    private static func disableControl(config: inout ChargeConfig, state: inout ControllerState) -> CommandResult {
        config.controlEnabled = false
        var events: [ControlEvent] = []
        if state.calibration != nil { events.append(.calibrationCancelled("charge control was turned off")) }
        state.calibration = nil
        state.topUpActive = false
        DischargeRule.finish(&state)
        state.pauseChargingUntil = nil
        state.sailingHold = false
        state.automaticDischargeSuppressed = false
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: "Charge control is off — macOS manages charging", events: events)
    }

    // MARK: Limit

    private static func setLimit(_ value: Int?, config: inout ChargeConfig, state: inout ControllerState) -> CommandResult {
        guard let value else { return CommandResult(ok: false, message: "Missing charge limit value") }
        let limit = min(max(value, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
        config.chargeLimit = limit
        state.sailingHold = false
        state.automaticDischargeSuppressed = false
        state.lastChargingToggleAt = nil
        if limit != value {
            return CommandResult(ok: true, message: "Charge limit set to \(limit)% (allowed range is \(CGConstants.minimumChargeLimit)–\(CGConstants.maximumChargeLimit)%)")
        }
        return CommandResult(ok: true, message: "Charge limit set to \(limit)%")
    }

    // MARK: Pause

    /// Pausing is the most recent explicit request, so it ends a running Top Up (just as
    /// starting a Top Up ends a pause). A running discharge continues: it doesn't charge.
    private static func pauseCharging(_ value: Int?, config: ChargeConfig, state: inout ControllerState,
                                      capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        if let rejection = rejectUnlessControllable(config: config, state: state, capabilities: capabilities) {
            return rejection
        }
        let minutes = min(max(value ?? defaultPauseMinutes, 1), maximumPauseMinutes)
        let until = now.addingTimeInterval(TimeInterval(minutes) * 60)
        let stoppedTopUp = state.topUpActive
        state.topUpActive = false
        state.pauseChargingUntil = until
        state.lastChargingToggleAt = nil
        var message = StatusText.paused(until: until, now: now)
        if stoppedTopUp { message += " (Top Up stopped)" }
        return CommandResult(ok: true, message: message, events: [.pauseStarted(until)])
    }

    private static func resumeCharging(state: inout ControllerState) -> CommandResult {
        guard state.pauseChargingUntil != nil else { return CommandResult(ok: true, message: "Charging is not paused") }
        state.pauseChargingUntil = nil
        state.lastChargingToggleAt = nil
        return CommandResult(ok: true, message: "Charging resumed", events: [.pauseEnded])
    }

    // MARK: Rejections

    /// Shared preconditions for commands that need control over charging.
    private static func rejectUnlessControllable(config: ChargeConfig, state: ControllerState,
                                                 capabilities: HardwareCapabilities) -> CommandResult? {
        guard config.controlEnabled else { return Rejection.controlOff }
        guard capabilities.supportsChargeLimit else {
            return CommandResult(ok: false, message: StatusText.unsupported(capabilities))
        }
        guard state.calibration == nil else { return Rejection.calibrationRunning }
        return nil
    }

    /// macOS's own Charge Limit (below 100%) stops charging before 100%: an activity that
    /// needs a full battery would wait forever, so it is refused with the fix.
    private static func rejectIfSystemLimitBlocks(_ activity: String, config: ChargeConfig,
                                                  reading: BatteryReading?) -> CommandResult? {
        guard let systemLimit = reading?.systemChargeLimit, (1..<100).contains(systemLimit) else { return nil }
        // With bypass that limit is ChargeGuard's own: the app lifts it while the activity runs.
        if config.bypassActive && systemLimit == config.chargeLimit { return nil }
        return CommandResult(ok: false, message: StatusText.systemLimitRejection(activity, systemLimit: systemLimit))
    }

    private enum Rejection {
        static let controlOff = CommandResult(ok: false, message: "Charge control is off — turn it on first")
        static let noDischarge = CommandResult(ok: false, message: "This Mac doesn't support discharging while plugged in")
        static let calibrationRunning = CommandResult(ok: false, message: "Calibration is running — cancel it first")
    }
}

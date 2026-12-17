import Foundation
import ChargeGuardShared

/// Turns a rule's `Outcome` into the `ControlDecision` the helper applies: MagSafe LED
/// colour, idle-sleep prevention, and the sleep-time overrides.
enum OutputPolicy {
    static func decision(from outcome: Outcome, context ctx: EvaluationContext,
                         events: [ControlEvent]) -> ControlDecision {
        ControlDecision(chargingEnabled: outcome.chargingEnabled,
                        adapterEnabled: adapterEnabled(for: outcome, context: ctx),
                        led: ledColor(for: outcome.led, context: ctx),
                        preventIdleSleep: preventsIdleSleep(outcome, config: ctx.config),
                        mode: outcome.mode,
                        message: outcome.message,
                        events: events)
    }

    /// The adapter input state. Normally the rules decide it (forced discharge). In adapter mode
    /// — firmware without a charging-inhibit key — "hold charging" can only be done by cutting
    /// the adapter input, so every hold while plugged in switches it off. Not with the lid
    /// closed (cutting the input would put a Mac in clamshell mode to sleep) and not on
    /// battery (nothing to cut; the next plug-in is handled within seconds).
    static func adapterEnabled(for outcome: Outcome, context ctx: EvaluationContext) -> Bool {
        guard ctx.capabilities.limitsViaAdapter, ctx.config.controlEnabled, outcome.adapterEnabled,
              !outcome.chargingEnabled, ctx.pluggedIn, !ctx.lidClosed else { return outcome.adapterEnabled }
        return false
    }

    /// LED mapping:
    /// - LED mode System → `.system`; Always Off → `.off`.
    /// - Charge-aware: discharging → slow orange blink (or solid orange); not plugged in → off;
    ///   charging → orange; holding (limit, sailing, pause, heat, full) → green when
    ///   "indicate charge limit" is on, otherwise orange.
    /// Macs without a MagSafe LED, charge control off and unsupported hardware always get
    /// `.system`, so the helper never writes `ACLC` needlessly.
    static func ledColor(for activity: LEDActivity, context ctx: EvaluationContext) -> LEDColor {
        let config = ctx.config
        guard ctx.capabilities.hasMagSafeLED, activity != .systemControlled else { return .system }

        switch config.ledMode {
        case .system:
            return .system
        case .alwaysOff:
            return .off
        case .chargeAware:
            // Checked before the plug state: with the adapter input disabled macOS may report
            // the adapter as disconnected although it is attached.
            if activity == .discharging {
                return config.ledBlinkDuringDischarge ? .orangeBlinkSlow : .orange
            }
            guard ctx.pluggedIn else { return .off }
            let charging = activity == .charging || (activity == .chargingIfDrawing && ctx.reading.isCharging)
            if charging { return .orange }
            return config.ledIndicateChargeLimit ? .green : .orange
        }
    }

    /// Idle sleep is prevented during discharge, calibration and Top Up (each per its own
    /// preference) and, with "prevent sleep until limit", while charging toward the limit.
    static func preventsIdleSleep(_ outcome: Outcome, config: ChargeConfig) -> Bool {
        let byActivity: Bool
        switch outcome.wake {
        case .none: byActivity = false
        case .discharge: byActivity = config.preventSleepDuringDischarge
        case .calibration: byActivity = config.preventSleepDuringCalibration
        case .topUp: byActivity = config.preventSleepDuringTopUp
        }
        let untilLimit = config.sleepBehavior == .preventSleepUntilLimit && outcome.mode == .charging
            && outcome.keepsAwakeUntilLimit
        return byActivity || untilLimit
    }

    /// Hardware state for the moment the system goes to sleep. The helper cannot supervise a
    /// sleeping Mac, so a forced discharge must never continue into sleep: the adapter is
    /// always re-enabled, and charging stays off when we were discharging (the battery is
    /// above its target). At or above the limit charging is always off for sleep — the
    /// adapter may be connected while the Mac sleeps — unless the user explicitly asked to
    /// charge past it (Top Up, calibration). Activity flags are untouched so the work resumes
    /// after wake.
    static func sleepAdjusted(_ decision: ControlDecision, context ctx: EvaluationContext,
                              state: ControllerState) -> ControlDecision {
        var sleeping = decision
        let config = ctx.config
        if !sleeping.adapterEnabled {
            sleeping.adapterEnabled = true
            sleeping.chargingEnabled = false
        }
        let controlling = config.controlEnabled && ctx.capabilities.supportsChargeLimit
        if controlling && config.sleepBehavior == .stopChargingBeforeSleep {
            sleeping.chargingEnabled = false
        }
        if controlling && config.hasLimit && ctx.percent >= ctx.limit
            && !state.topUpActive && state.calibration == nil {
            sleeping.chargingEnabled = false
        }
        // `.system` here means macOS owns the LED (control off, no LED hardware): leave it.
        if config.ledOffWhileSleeping && config.ledMode != .system && sleeping.led != .system {
            sleeping.led = .off
        }
        sleeping.preventIdleSleep = false
        return sleeping
    }

    /// Controller-side bookkeeping after each decision. Recording what was APPLIED is the
    /// helper's job (`applied*` fields); the controller only tracks toggles and transitions.
    static func record(_ decision: ControlDecision, context ctx: EvaluationContext, state: inout ControllerState) {
        if state.appliedChargingEnabled != decision.chargingEnabled {
            state.lastChargingToggleAt = ctx.now
        }
        // A plug reading taken while the adapter input was disabled is not trustworthy.
        if ctx.plugSignalTrusted { state.wasPluggedIn = ctx.reading.pluggedIn }
        state.lastMode = decision.mode
        state.lastLimit = ctx.limit
    }
}

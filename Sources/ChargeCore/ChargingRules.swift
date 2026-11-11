import Foundation
import ChargeGuardShared

// The individual rules of the priority chain in `DecisionEngine`. Each rule either settles
// the outcome of the evaluation or lets it fall through to the next rule.

/// Rule 4 — Top Up: charge to 100% once, until the adapter is unplugged.
enum TopUpRule {
    static func evaluate(_ ctx: EvaluationContext, state: inout ControllerState,
                         events: inout [ControlEvent]) -> Outcome {
        guard ctx.pluggedIn else {
            // Started while on battery: it begins as soon as the adapter is connected.
            return Outcome(chargingEnabled: true, mode: .onBattery, message: StatusText.topUpWaitingForPower,
                           led: .holding)
        }
        if HeatRule.holdsCharging(ctx, state: &state, events: &events) {
            return Outcome(chargingEnabled: false, mode: .heatProtection,
                           message: StatusText.batteryHot(ctx.reading.temperatureC, paused: "Top Up"), led: .holding)
        }
        if ctx.isFull {
            return Outcome(chargingEnabled: true, mode: .full, message: StatusText.topUpFull, led: .holding)
        }
        return Outcome(chargingEnabled: true, mode: .topUp, message: StatusText.toppingUp, led: .charging,
                       wake: .topUp)
    }
}

/// Rule 5 — forced discharge (manual or automatic): adapter input disabled until the battery
/// is down to the target. Returns nil when no discharge is (any longer) running.
enum DischargeRule {
    static func evaluate(_ ctx: EvaluationContext, state: inout ControllerState,
                         events: inout [ControlEvent]) -> Outcome? {
        guard state.dischargeActive else { return nil }

        if !ctx.capabilities.supportsDischarge {
            finish(&state)
            events.append(.dischargeFinished(ctx.percent))
            return nil
        }
        if state.dischargeIsAutomatic && !ctx.config.automaticDischarge {
            // The user turned automatic discharge off while it was running: stop quietly.
            finish(&state)
            return nil
        }
        // The target is re-read every evaluation, so a limit change mid-discharge takes effect
        // immediately (raising the limit above the current level ends the discharge).
        let target = ctx.dischargeTarget
        guard ctx.percent > target else {
            finish(&state)
            events.append(.dischargeFinished(ctx.percent))
            return nil
        }
        return Outcome(chargingEnabled: false, adapterEnabled: false, mode: .discharging,
                       message: StatusText.discharging(to: target, now: ctx.percent), led: .discharging,
                       wake: .discharge)
    }

    static func finish(_ state: inout ControllerState) {
        state.dischargeActive = false
        state.dischargeIsAutomatic = false
    }
}

/// Rule 8 — heat protection with 2 °C of hysteresis.
enum HeatRule {
    /// Hysteresis between starting and ending heat protection.
    static let hysteresisC: Double = 2

    /// Updates `state.heatHold` (emitting start/end events on transitions) and returns
    /// whether charging must be held off because the battery is too warm.
    static func holdsCharging(_ ctx: EvaluationContext, state: inout ControllerState,
                              events: inout [ControlEvent]) -> Bool {
        let temperature = ctx.reading.temperatureC
        guard ctx.config.heatProtection else {
            if state.heatHold {
                state.heatHold = false
                events.append(.heatProtectionEnded(temperature))
            }
            return false
        }
        // An unusable sensor value changes nothing: keep whatever was decided last time.
        guard temperature.isFinite else { return state.heatHold }

        let maximum = ctx.config.maxTemperatureC
        if !state.heatHold && temperature >= maximum {
            state.heatHold = true
            events.append(.heatProtectionStarted(temperature))
        } else if state.heatHold && temperature <= maximum - hysteresisC {
            state.heatHold = false
            events.append(.heatProtectionEnded(temperature))
        }
        return state.heatHold
    }
}

/// Rules 9 and 10 — the charge limit itself, sailing, automatic discharge and the
/// anti-flapping debounce.
enum LimitRule {
    static func evaluate(_ ctx: EvaluationContext, state: inout ControllerState,
                         events: inout [ControlEvent]) -> Outcome {
        let config = ctx.config
        let percent = ctx.percent
        let limit = ctx.limit

        guard config.hasLimit else { return noLimit(ctx, state: &state) }

        if startsAutomaticDischarge(ctx, state: state) {
            state.dischargeActive = true
            state.dischargeIsAutomatic = true
            events.append(.dischargeStarted(automatic: true))
            if let outcome = DischargeRule.evaluate(ctx, state: &state, events: &events) { return outcome }
        }

        if percent >= limit {
            if config.sailingMode { state.sailingHold = true }
            if reportsLimitReached(ctx, events: events) { events.append(.limitReached(limit)) }
            return holdAtLimit(limit)
        }

        if config.sailingMode && state.sailingHold && percent > config.sailingLowerBound {
            return Outcome(chargingEnabled: false, mode: .sailing,
                           message: StatusText.sailing(resumesAt: config.sailingLowerBound), led: .holding)
        }

        if debounceHoldsChargingOff(ctx, state: state) {
            // The percentage dipped right after charging stopped at the limit (gauge noise):
            // keep holding instead of flapping the charger on and off.
            return holdAtLimit(limit)
        }

        state.sailingHold = false
        if ctx.previousMode == .limitReached || ctx.previousMode == .sailing {
            events.append(.chargingResumed(percent))
        }
        return Outcome(chargingEnabled: true, mode: .charging, message: StatusText.charging(to: limit),
                       led: .chargingIfDrawing)
    }

    /// Rule 10 — limit 100%: plain macOS-like charging, no sailing, no automatic discharge.
    private static func noLimit(_ ctx: EvaluationContext, state: inout ControllerState) -> Outcome {
        state.sailingHold = false
        if ctx.isFull {
            return Outcome(chargingEnabled: true, mode: .full, message: StatusText.fullyCharged, led: .holding)
        }
        return Outcome(chargingEnabled: true, mode: .charging, message: StatusText.charging(to: 100),
                       led: .chargingIfDrawing)
    }

    private static func holdAtLimit(_ limit: Int) -> Outcome {
        Outcome(chargingEnabled: false, mode: .limitReached, message: StatusText.limitReached(limit), led: .holding)
    }

    private static func startsAutomaticDischarge(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        ctx.config.automaticDischarge
            && ctx.capabilities.supportsDischarge
            && !state.automaticDischargeSuppressed
            && ctx.percent >= ctx.automaticDischargeThreshold
    }

    /// Whether entering `.limitReached` is news. It is not when the previous evaluation already
    /// held at this same limit (limit reached, or drifting inside the sailing band), when the
    /// battery came down from above (a discharge was stopped), or when a discharge or
    /// calibration that just ended at the limit already reported the transition.
    private static func reportsLimitReached(_ ctx: EvaluationContext, events: [ControlEvent]) -> Bool {
        let heldAtSameLimit = (ctx.previousMode == .limitReached || ctx.previousMode == .sailing)
            && ctx.previousLimit == ctx.limit
        let cameDownFromAbove = ctx.previousMode == .discharging
        let alreadyReported = events.contains { event in
            switch event {
            case .dischargeFinished, .calibrationFinished: return true
            default: return false
            }
        }
        return !heldAtSameLimit && !cameDownFromAbove && !alreadyReported
    }

    /// Debounce: once charging was turned off because the limit was reached, it is not turned
    /// back on until `chargingToggleDebounce` seconds have passed since the last toggle.
    ///
    /// It only ever delays RE-ENABLING charging after a limit hold; it never delays turning
    /// charging off, never touches the adapter, and user commands bypass it by clearing
    /// `lastChargingToggleAt`. A changed limit (via `setConfig`) also bypasses it.
    static func debounceHoldsChargingOff(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        guard ctx.previousMode == .limitReached,
              ctx.previousLimit == ctx.limit,
              state.appliedChargingEnabled == false,
              let toggledAt = state.lastChargingToggleAt else { return false }
        let elapsed = ctx.now.timeIntervalSince(toggledAt)
        // A toggle "in the future" means the clock moved backwards; never let that block.
        return elapsed >= 0 && elapsed < ChargeController.chargingToggleDebounce
    }
}

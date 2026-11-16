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
        if let systemLimit = ctx.systemChargeLimit {
            // macOS stops charging at its own limit: 100% is out of reach. Say so, and don't
            // keep the Mac awake for a goal it can't reach.
            return Outcome(chargingEnabled: true, mode: .topUp, message: StatusText.topUpBlocked(bySystemLimit: systemLimit),
                           led: .chargingIfDrawing)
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
        if ctx.lidClosed {
            // Paused, not ended: the adapter powers the Mac (so a Mac in clamshell mode stays
            // awake) and charging stays off; the discharge resumes when the lid opens.
            ProgressWatchdog.pause(&state)
            return Outcome(chargingEnabled: false, mode: .discharging,
                           message: StatusText.dischargePausedLidClosed(to: target, now: ctx.percent), led: .holding)
        }
        if ProgressWatchdog.isStalled(Self.watchActivity, .falling, ctx, state: &state) {
            // The battery isn't going down: the adapter input key has no effect, another tool
            // reset it, or the gauge is stuck. Give the adapter back instead of holding
            // charging off (and the Mac awake) forever, and don't restart automatically.
            finish(&state)
            state.automaticDischargeSuppressed = true
            events.append(.dischargeStalled(ctx.percent))
            return nil
        }
        return Outcome(chargingEnabled: false, adapterEnabled: false, mode: .discharging,
                       message: StatusText.discharging(to: target, now: ctx.percent), led: .discharging,
                       wake: .discharge)
    }

    static let watchActivity = "discharge"

    static func finish(_ state: inout ControllerState) {
        if state.progressWatch?.activity == watchActivity { state.progressWatch = nil }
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

        BypassWatch.update(ctx, state: &state)

        if startsAutomaticDischarge(ctx, state: state) {
            state.dischargeActive = true
            state.dischargeIsAutomatic = true
            events.append(.dischargeStarted(automatic: true))
            if let outcome = DischargeRule.evaluate(ctx, state: &state, events: &events) { return outcome }
        }

        if percent >= limit {
            if config.sailingMode { state.sailingHold = true }
            if reportsLimitReached(ctx, events: events) { events.append(.limitReached(limit)) }
            return holdAtLimit(limit, ctx, state: state)
        }

        if config.sailingMode && state.sailingHold && percent > config.sailingLowerBound {
            let message = ctx.capabilities.limitsViaAdapter
                ? StatusText.adapterHold(limit: limit, resumesAt: config.sailingLowerBound)
                : StatusText.sailing(resumesAt: config.sailingLowerBound)
            return Outcome(chargingEnabled: false, mode: .sailing, message: message, led: .holding)
        }

        if debounceHoldsChargingOff(ctx, state: state) {
            // The percentage dipped right after charging stopped at the limit (gauge noise):
            // keep holding instead of flapping the charger on and off.
            return holdAtLimit(limit, ctx, state: state)
        }

        state.sailingHold = false
        if ctx.previousMode == .limitReached || ctx.previousMode == .sailing {
            events.append(.chargingResumed(percent))
        }
        return Outcome(chargingEnabled: true, mode: .charging, message: chargingMessage(to: limit, ctx),
                       led: .chargingIfDrawing)
    }

    /// Rule 10 — limit 100%: plain macOS-like charging, no sailing, no automatic discharge.
    private static func noLimit(_ ctx: EvaluationContext, state: inout ControllerState) -> Outcome {
        state.sailingHold = false
        if ctx.isFull {
            return Outcome(chargingEnabled: true, mode: .full, message: StatusText.fullyCharged, led: .holding)
        }
        return Outcome(chargingEnabled: true, mode: .charging, message: chargingMessage(to: 100, ctx),
                       led: .chargingIfDrawing)
    }

    /// "Charging to 80%", or — when macOS's own Charge Limit is lower — where charging will
    /// really stop, so a limit macOS overrides doesn't look like it is still being worked on.
    private static func chargingMessage(to limit: Int, _ ctx: EvaluationContext) -> String {
        if let systemLimit = ctx.systemChargeLimit, systemLimit < limit {
            return StatusText.charging(to: limit, cappedBySystemLimit: systemLimit)
        }
        return StatusText.charging(to: limit)
    }

    /// On battery (rule 7): whether charging stays inhibited anyway. At or above the limit —
    /// or inside the sailing band — connecting the adapter must not start charging, even
    /// when the helper can't react right away because the Mac is asleep.
    static func holdsChargingOnBattery(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        let config = ctx.config
        guard config.hasLimit else { return false }
        if ctx.percent >= ctx.limit { return true }
        return config.sailingMode && state.sailingHold && ctx.percent > config.sailingLowerBound
    }

    /// Bypass at (or above) the limit: macOS holds the battery and the adapter powers the Mac.
    /// Nothing is being charged then, so there is nothing for heat protection to pause — and
    /// pausing would cut the adapter, which runs the Mac on the battery for no benefit.
    static func bypassRests(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        ctx.config.hasLimit && ctx.nativeHold && !state.nativeHoldFailed && ctx.percent >= ctx.limit
    }

    private static func holdAtLimit(_ limit: Int, _ ctx: EvaluationContext, state: ControllerState) -> Outcome {
        if ctx.nativeHold && !state.nativeHoldFailed {
            // Bypass: macOS's Charge Limit stops the charge here. Nothing is inhibited and the
            // adapter stays on, so the Mac runs on it while the battery rests.
            // Two or more points above the limit macOS is still bringing the battery down (the
            // Mac runs on battery meanwhile); one point is the normal overshoot of a hold.
            let message = ctx.percent >= limit + 2
                ? StatusText.bypassLowering(limit: limit, now: ctx.percent)
                : StatusText.bypassHold(limit: limit)
            return Outcome(chargingEnabled: true, mode: .limitReached, message: message, led: .holding)
        }
        let message = ctx.capabilities.limitsViaAdapter
            ? StatusText.adapterHold(limit: limit, resumesAt: ctx.config.sailingLowerBound)
            : StatusText.limitReached(limit)
        return Outcome(chargingEnabled: false, mode: .limitReached, message: message, led: .holding)
    }

    /// Never with the lid closed: cutting the adapter input would put a Mac in clamshell
    /// mode to sleep (see `EvaluationContext.lidClosed`).
    private static func startsAutomaticDischarge(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        ctx.config.automaticDischarge
            && ctx.capabilities.supportsDischarge
            && !state.automaticDischargeSuppressed
            && !ctx.lidClosed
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


/// Safety net of bypass. ChargeGuard only asks macOS to hold the limit (the app sets macOS's
/// Charge Limit); it cannot see whether that works. A battery that is still charging
/// `overshoot` points above the limit proves it doesn't (the app isn't running, macOS ignored
/// the request, the setting was changed). The limit is then held the old way, by cutting the
/// adapter, until the battery has come down a full band and macOS gets another chance.
enum BypassWatch {
    /// Points above the limit at which a battery that is still charging counts as not held.
    static let overshoot = 2

    static func update(_ ctx: EvaluationContext, state: inout ControllerState) {
        guard ctx.capabilities.limitsViaAdapter, ctx.config.bypassActive else {
            state.nativeHoldFailed = false
            return
        }
        if state.nativeHoldFailed {
            if ctx.percent <= ctx.limit - EvaluationContext.adapterModeMinimumBand || ctx.plugStateChanged {
                state.nativeHoldFailed = false
            }
        } else if ctx.percent >= ctx.limit + overshoot && ctx.reading.isCharging {
            state.nativeHoldFailed = true
        }
    }
}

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
        if state.dischargeIsAutomatic && (!ctx.config.automaticDischarge || ctx.nativeHold) {
            // The user turned automatic discharge off while it was running, or Bypass took over
            // (macOS brings the battery down itself then): stop quietly.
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
        // Bypass: without a charging key a charge can only be paused by cutting the adapter, which
        // runs the Mac on the battery, and ChargeGuard never does that by itself then (macOS
        // manages the charging temperature). Calibration keeps its heat pause: the user starts
        // it, and it runs on battery for hours anyway.
        if ctx.nativeHold && state.calibration == nil {
            state.heatHold = false
            return false
        }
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

        if let outcome = MacOSCharging.pastTheLimit(ctx) {
            state.sailingHold = false
            return outcome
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
        if BypassRest.isResting(ctx, state: state) {
            // Bypass: macOS holds the battery a little under the limit and doesn't charge it. Nothing is
            // inhibited or cut; the Mac runs on the adapter. Not "charging", so no reason to keep it awake.
            return Outcome(chargingEnabled: true, mode: .resting,
                           message: StatusText.bypassResting(limit: limit, now: percent), led: .holding)
        }
        if [.limitReached, .sailing, .resting, .lowering].contains(ctx.previousMode) {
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

    private static func holdAtLimit(_ limit: Int, _ ctx: EvaluationContext, state: ControllerState) -> Outcome {
        if ctx.nativeHold {
            // Bypass: macOS's Charge Limit stops the charge here. Nothing is inhibited and the
            // adapter stays on, so the Mac runs on it while the battery rests.
            // Two or more points above the limit macOS is still bringing the battery down (the
            // Mac runs on battery meanwhile); one point is the normal overshoot of a hold, unless
            // it is the last point of such a way down.
            // An unknown battery power counts as draining: that is what macOS does up there.
            let draining = ctx.reading.batteryPowerW.map { $0 <= AdapterShortfallRule.drainingW } ?? true
            let lastPointDown = ctx.previousMode == .lowering && ctx.percent > limit
                && AdapterShortfallRule.isDraining(ctx.reading)
            if ctx.percent >= limit + MacOSCharging.overshoot || lastPointDown {
                let message = draining ? StatusText.bypassLowering(limit: limit, now: ctx.percent)
                                       : StatusText.bypassAboveLimit(limit: limit, now: ctx.percent)
                return Outcome(chargingEnabled: true, mode: .lowering, message: message, led: .holding)
            }
            return Outcome(chargingEnabled: true, mode: .limitReached, message: StatusText.bypassHold(limit: limit),
                           led: .holding)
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
            && !ctx.nativeHold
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
        let cameDownFromAbove = ctx.previousMode == .discharging || ctx.previousMode == .lowering
        // Bypass well above the limit (a lowered limit, or after macOS charged to full): macOS
        // is still bringing the battery down, nothing has been reached.
        let beingLowered = ctx.nativeHold && ctx.percent >= ctx.limit + MacOSCharging.overshoot
        let alreadyReported = events.contains { event in
            switch event {
            case .dischargeFinished, .calibrationFinished: return true
            default: return false
            }
        }
        return !heldAtSameLimit && !cameDownFromAbove && !beingLowered && !alreadyReported
    }

    /// Debounce: once charging was turned off because the limit was reached, it is not turned
    /// back on until `chargingToggleDebounce` seconds have passed since the last toggle.
    ///
    /// It only ever delays RE-ENABLING charging after a limit hold; it never delays turning
    /// charging off, never touches the adapter, and user commands bypass it by clearing
    /// `lastChargingToggleAt`. A changed limit (via `setConfig`) also bypasses it.
    static func debounceHoldsChargingOff(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        guard ctx.previousMode == .limitReached || ctx.previousMode == .weakAdapter,
              ctx.previousLimit == ctx.limit,
              state.appliedChargingEnabled == false,
              let toggledAt = state.lastChargingToggleAt else { return false }
        let elapsed = ctx.now.timeIntervalSince(toggledAt)
        // A toggle "in the future" means the clock moved backwards; never let that block.
        return elapsed >= 0 && elapsed < ChargeController.chargingToggleDebounce
    }
}


/// Bypass below the limit. macOS holds the battery at its limit and doesn't top it up by itself
/// when the level slips a little under it (the gauge re-adjusts after a long rest: shown 60%
/// became 58% overnight with no current flowing); plugging the adapter in again makes it charge.
/// Whether macOS really charges is visible in the reading: a battery that isn't charging for a
/// while is resting, and "Charging to 60%" would be wrong — and, with "prevent sleep until the
/// limit is reached", would keep the Mac awake for a charge that never comes.
enum BypassRest {
    /// How long the battery must have been seen not charging before it counts as resting: macOS
    /// needs a moment to start charging after the adapter is plugged in or the Mac wakes up.
    static let delay: TimeInterval = 120

    /// The adapter is plugged in with its input on, and macOS isn't charging the battery right
    /// now. While ChargeGuard itself holds the input off (heat protection, discharge) the
    /// reading says nothing about macOS, so this is false then. So it is while the battery
    /// supplies the Mac: that is not rest (see `AdapterShortfallRule`).
    static func notCharging(_ ctx: EvaluationContext) -> Bool {
        ctx.plugSignalTrusted && ctx.reading.pluggedIn && !ctx.reading.isCharging
            && !AdapterShortfallRule.isDraining(ctx.reading)
    }

    /// Whether this evaluation can tell if macOS is holding: Bypass is in charge of the limit and
    /// nothing else (Top Up, discharge, calibration, a pause, a heat hold, macOS charging to
    /// full) is why it is or isn't charging.
    private static func observes(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        ctx.nativeHold && ctx.reading.macOSChargingToFull != true
            && !state.topUpActive && !state.dischargeActive && state.calibration == nil
            && state.pauseChargingUntil == nil && !state.heatHold
    }

    /// Housekeeping: starts the clock when the battery is first seen not charging and stops it
    /// when it charges, when the adapter is plugged or unplugged, or when it can't be told.
    static func update(_ ctx: EvaluationContext, state: inout ControllerState) {
        guard observes(ctx, state: state), notCharging(ctx), !ctx.plugStateChanged else {
            state.notChargingSince = nil
            return
        }
        // A clock that moved backwards must not leave the start in the future.
        if let since = state.notChargingSince, since <= ctx.now { return }
        state.notChargingSince = ctx.now
    }

    /// The battery is under the limit and macOS has not been charging it for `delay`.
    static func isResting(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        guard ctx.percent < ctx.limit, observes(ctx, state: state), notCharging(ctx),
              let since = state.notChargingSince else { return false }
        return ctx.now.timeIntervalSince(since) >= delay
    }
}

/// Bypass while macOS charges past the limit. ChargeGuard does not step in: cutting the adapter
/// would run the Mac on the battery, and while macOS recalibrates the gauge it would only undo
/// that, so macOS would start over every time the adapter came back (a loop of small charge
/// cycles). It says what is going on instead.
enum MacOSCharging {
    /// Points above the limit at which macOS clearly isn't holding the battery there (one point
    /// is a normal overshoot).
    static let overshoot = 2

    static func pastTheLimit(_ ctx: EvaluationContext) -> Outcome? {
        guard ctx.nativeHold else { return nil }
        if ctx.reading.macOSChargingToFull == true {
            // The gauge recalibration: macOS charges to full over any limit and restores it afterwards.
            let restingAtFull = ctx.isFull && !ctx.reading.isCharging
            return Outcome(chargingEnabled: true, mode: restingAtFull ? .full : .charging,
                           message: restingAtFull ? StatusText.macOSRecalibratingAtFull(limit: ctx.limit)
                                                  : StatusText.macOSChargingToFull(limit: ctx.limit),
                           led: .chargingIfDrawing, keepsAwakeUntilLimit: ctx.percent < ctx.limit)
        }
        guard ctx.percent >= ctx.limit + overshoot, ctx.reading.isCharging else { return nil }
        return Outcome(chargingEnabled: true, mode: .charging,
                       message: StatusText.bypassNotHeld(limit: ctx.limit, now: ctx.percent),
                       led: .chargingIfDrawing, keepsAwakeUntilLimit: false)
    }
}

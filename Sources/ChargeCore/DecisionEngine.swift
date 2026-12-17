import Foundation
import ChargeGuardShared

/// The priority chain of `ChargeController.evaluate` (first matching rule wins):
///
///  1. charge control off      → macOS defaults
///  2. unsupported hardware    → everything enabled
///  3. calibration             → per-step behaviour
///  4. Top Up                  → charge to 100% until unplugged (heat protection still applies)
///  5. discharge               → adapter off until the target, then fall through
///  6. pause                   → charging off until the pause ends
///  7. on battery              → charging held off at/above the limit (adapter may be
///                                connected while the Mac sleeps), otherwise allowed
///  8. heat protection         → charging off while hot (with hysteresis); not with Bypass, where
///                                ChargeGuard never switches the Mac to battery power by itself
///  9. limit / sailing / automatic discharge / debounce (with Bypass: macOS holds the limit,
///                                and charging past it is only reported)
/// 10. limit 100%              → plain charging
///
/// The outcome of 9 and 10 is restated as "weak adapter" while the battery has been supplying
/// the Mac although it is plugged in (`AdapterShortfallRule`).
enum DecisionEngine {
    static func decide(_ ctx: EvaluationContext, state: inout ControllerState,
                       events: inout [ControlEvent]) -> Outcome {
        Housekeeping.run(ctx, state: &state, events: &events)

        // 1. Activity flags (Top Up, discharge, calibration) survive here on purpose; only the
        //    `disableControl` command clears them. The adapter is enabled either way.
        guard ctx.config.controlEnabled else {
            return Outcome(chargingEnabled: true, mode: .disabled, message: StatusText.controlOff,
                           led: .systemControlled)
        }

        // 2.
        guard ctx.capabilities.supportsChargeLimit else {
            return Outcome(chargingEnabled: true, mode: .unsupported,
                           message: StatusText.unsupported(ctx.capabilities), led: .systemControlled)
        }

        // 3.
        if let outcome = CalibrationRule.evaluate(ctx, state: &state, events: &events) { return outcome }

        // 4.
        if state.topUpActive { return TopUpRule.evaluate(ctx, state: &state, events: &events) }

        // 5.
        if let outcome = DischargeRule.evaluate(ctx, state: &state, events: &events) { return outcome }

        // 6. (Expired pauses were already cleared by the housekeeping.)
        if let until = state.pauseChargingUntil {
            return Outcome(chargingEnabled: false, mode: .paused,
                           message: StatusText.paused(until: until, now: ctx.now), led: .holding)
        }

        // 7. Inhibiting charging on battery has no immediate effect, but it decides what
        //    happens when the adapter is connected while the helper can't react (the Mac is
        //    asleep and doesn't wake for it): at or above the limit nothing must charge.
        guard ctx.pluggedIn else {
            if ctx.percent < ctx.config.sailingLowerBound { state.sailingHold = false }
            let holds = LimitRule.holdsChargingOnBattery(ctx, state: state)
            return Outcome(chargingEnabled: !holds, mode: .onBattery, message: StatusText.onBattery, led: .holding)
        }

        // 8. (Not with Bypass: see `HeatRule`.)
        if HeatRule.holdsCharging(ctx, state: &state, events: &events) {
            return Outcome(chargingEnabled: false, mode: .heatProtection,
                           message: StatusText.batteryHot(ctx.reading.temperatureC), led: .holding)
        }

        // 9. / 10. (With a charger that can't keep up, the status says so.)
        let outcome = LimitRule.evaluate(ctx, state: &state, events: &events)
        return AdapterShortfallRule.apply(to: outcome, ctx, state: state)
    }
}

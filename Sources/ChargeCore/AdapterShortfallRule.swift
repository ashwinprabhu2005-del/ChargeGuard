import Foundation
import ChargeGuardShared

/// A charger that can't power the Mac by itself — a small adapter under load, a phone charger, a
/// hub or monitor port, a poor cable: the battery supplies part (or all) of what the Mac uses
/// although it is plugged in. No limit can change that, so ChargeGuard says what is happening
/// instead of claiming the Mac runs on the adapter, and stops keeping the Mac awake for a charge
/// that can't happen. It never changes what the hardware is told to do.
enum AdapterShortfallRule {
    /// Battery power (W, negative = discharging) at or below which the battery counts as supplying.
    static let drainingW = -1.0
    /// Adapter input (W) below which the charger counts as delivering nothing.
    static let supplyingW = 1.0
    /// The battery has to supply for this long before the charger is called too weak: plugging
    /// in and short load peaks are over much sooner.
    static let enterDelay: TimeInterval = 120
    /// And has to be spared for this long before that ends, so a varying load doesn't flip the status.
    static let leaveDelay: TimeInterval = 60
    /// A longer gap between two evaluations (sleep) restarts the timing.
    static let maximumGap: TimeInterval = 180
    /// How often `checkedAt` is refreshed (the saved state isn't rewritten at every evaluation).
    static let checkInterval: TimeInterval = 60

    static func isDraining(_ reading: BatteryReading) -> Bool {
        (reading.batteryPowerW ?? 0) <= drainingW
    }

    /// Whether the battery supplying says something about the charger: it is plugged in, and
    /// nothing else — ChargeGuard cutting the input, a discharge, calibration or pause, macOS
    /// bringing the battery down to the limit — is why the Mac runs on the battery.
    private static func observes(_ ctx: EvaluationContext, state: ControllerState) -> Bool {
        guard ctx.config.controlEnabled, ctx.pluggedIn, !ctx.plugStateChanged,
              ctx.reading.batteryPowerW != nil,
              state.appliedAdapterEnabled != false,
              !state.dischargeActive, state.calibration == nil,
              state.pauseChargingUntil == nil, !state.heatHold else { return false }
        // While macOS charges to full only a charger that delivers can be falling short: anything
        // else is macOS's own doing.
        if ctx.reading.macOSChargingToFull == true { return (ctx.reading.adapterPowerInW ?? 0) >= supplyingW }
        // Above the limit with Bypass macOS itself runs the Mac on the battery, down to the last
        // point of the way (one point above is otherwise a normal hold).
        let macOSLowering = ctx.percent >= ctx.limit + MacOSCharging.overshoot
            || (ctx.previousMode == .lowering && ctx.percent > ctx.limit)
        return !(ctx.nativeHold && macOSLowering)
    }

    /// Housekeeping: times how long the battery has been supplying, or has been spared again.
    static func update(_ ctx: EvaluationContext, state: inout ControllerState) {
        guard observes(ctx, state: state) else {
            state.adapterShortfall = nil
            return
        }
        let draining = isDraining(ctx.reading)
        let previous = state.adapterShortfall.flatMap { watch -> AdapterShortfall? in
            let gap = ctx.now.timeIntervalSince(watch.checkedAt)
            // A long gap, or a clock that moved backwards, says nothing about the time between.
            return gap >= 0 && gap <= maximumGap && watch.since <= ctx.now ? watch : nil
        }
        // The charger covers the Mac and always did: nothing to time (and nothing to save).
        if !draining && previous?.isShort != true {
            state.adapterShortfall = nil
            return
        }
        var watch: AdapterShortfall
        if let previous, previous.draining == draining {
            watch = previous
            if ctx.now.timeIntervalSince(watch.checkedAt) >= checkInterval { watch.checkedAt = ctx.now }
        } else {
            watch = AdapterShortfall(draining: draining, since: ctx.now, checkedAt: ctx.now,
                                     isShort: previous?.isShort ?? false)
        }
        let held = ctx.now.timeIntervalSince(watch.since)
        if draining && held >= enterDelay { watch.isShort = true }
        state.adapterShortfall = !draining && held >= leaveDelay ? nil : watch
    }

    /// What the limit rules decided, restated while the charger can't keep up. Hardware settings
    /// stay as they are.
    static func apply(to outcome: Outcome, _ ctx: EvaluationContext, state: ControllerState) -> Outcome {
        guard state.adapterShortfall?.isShort == true, outcome.adapterEnabled, outcome.mode != .lowering,
              // A hold that cuts the adapter input (adapter mode) is about to run on the battery anyway.
              outcome.chargingEnabled || !ctx.capabilities.limitsViaAdapter else { return outcome }
        let delivering = (ctx.reading.adapterPowerInW ?? 0) >= supplyingW && ctx.reading.adapterInputDisabled != true
        let message = delivering
            ? StatusText.adapterCannotKeepUp(watts: ctx.reading.adapterWatts, now: ctx.percent)
            : StatusText.adapterNotSupplying(now: ctx.percent)
        var restated = outcome
        restated.mode = .weakAdapter
        restated.message = message
        restated.keepsAwakeUntilLimit = false
        return restated
    }
}

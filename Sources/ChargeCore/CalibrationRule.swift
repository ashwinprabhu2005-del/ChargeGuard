import Foundation
import ChargeGuardShared

/// Rule 3 — the five-step calibration routine:
/// charge to 100% → discharge to 10% → charge to 100% → hold one hour → discharge to the limit.
///
/// Returns nil when no calibration is running, or when it finished/was cancelled during this
/// evaluation (the caller then falls through to the normal rules).
enum CalibrationRule {
    private enum StepResult {
        case stay(Outcome)
        case advance(to: CalibrationStep)
        case finished
    }

    static func evaluate(_ ctx: EvaluationContext, state: inout ControllerState,
                         events: inout [ControlEvent]) -> Outcome? {
        guard let calibration = state.calibration else { return nil }
        guard ctx.capabilities.supportsDischarge else {
            // E.g. persisted state restored on hardware that lost the adapter key.
            state.calibration = nil
            events.append(.calibrationCancelled("this Mac can't turn off the power adapter input"))
            return nil
        }
        return run(ctx, calibration: calibration, state: &state, events: &events)
    }

    /// Evaluates the current step and keeps moving forward while steps complete, so a step
    /// whose condition is already met (e.g. battery already full) is skipped in the same
    /// evaluation. Recursion is bounded: steps only ever move forward.
    private static func run(_ ctx: EvaluationContext, calibration: CalibrationState, state: inout ControllerState,
                            events: inout [ControlEvent]) -> Outcome? {
        var calibration = calibration
        switch evaluateStep(ctx, calibration: &calibration, state: &state, events: &events) {
        case .stay(let outcome):
            state.calibration = calibration
            return outcome
        case .advance(let next):
            calibration.step = next
            calibration.stepStartedAt = ctx.now
            calibration.holdStartedAt = next == .holdAtFull ? ctx.now : nil
            events.append(.calibrationStepChanged(next))
            return run(ctx, calibration: calibration, state: &state, events: &events)
        case .finished:
            state.calibration = nil
            state.lastCalibrationDate = ctx.now
            events.append(.calibrationFinished)
            return nil
        }
    }

    private static func evaluateStep(_ ctx: EvaluationContext, calibration: inout CalibrationState,
                                     state: inout ControllerState, events: inout [ControlEvent]) -> StepResult {
        switch calibration.step {
        case .chargeToFull:
            if ctx.isFull { return .advance(to: .dischargeToLow) }
            return .stay(chargeTowardFull(.chargeToFull, detail: "charging to 100%", ctx, state: &state, events: &events))

        case .dischargeToLow:
            let target = max(CGConstants.calibrationLowPercent, CGConstants.dischargeFloorPercent)
            // Without the adapter connected the battery drains on its own; same check.
            if ctx.percent <= target { return .advance(to: .rechargeToFull) }
            return .stay(discharge(.dischargeToLow, to: target))

        case .rechargeToFull:
            if ctx.isFull { return .advance(to: .holdAtFull) }
            return .stay(chargeTowardFull(.rechargeToFull, detail: "charging to 100%", ctx, state: &state, events: &events))

        case .holdAtFull:
            return holdAtFull(ctx, calibration: &calibration, state: &state, events: &events)

        case .dischargeToLimit:
            if ctx.percent <= ctx.dischargeTarget { return .finished }
            return .stay(discharge(.dischargeToLimit, to: ctx.dischargeTarget))
        }
    }

    /// Step 4: keep the battery at 100% for `calibrationHoldSeconds`. The hold only counts
    /// while the battery sits full on the adapter; unplugging restarts it once full again.
    private static func holdAtFull(_ ctx: EvaluationContext, calibration: inout CalibrationState,
                                   state: inout ControllerState, events: inout [ControlEvent]) -> StepResult {
        guard ctx.pluggedIn else {
            calibration.holdStartedAt = nil
            return .stay(waitingForPower())
        }

        // A start time in the future means the clock moved backwards: restart the hold.
        let started: Date
        if let holdStart = calibration.holdStartedAt, holdStart <= ctx.now {
            started = holdStart
        } else {
            guard ctx.isFull else {
                return .stay(chargeTowardFull(.holdAtFull, detail: "charging back to 100%", ctx, state: &state,
                                              events: &events))
            }
            calibration.holdStartedAt = ctx.now
            started = ctx.now
        }

        let elapsed = ctx.now.timeIntervalSince(started)
        if elapsed >= CGConstants.calibrationHoldSeconds { return .advance(to: .dischargeToLimit) }

        let minutesLeft = max(1, Int(((CGConstants.calibrationHoldSeconds - elapsed) / 60).rounded(.up)))
        if HeatRule.holdsCharging(ctx, state: &state, events: &events) {
            // Charging is held off but the battery stays near full on adapter power; the hold
            // keeps counting.
            return .stay(Outcome(chargingEnabled: false, mode: .heatProtection,
                                 message: StatusText.calibrationHot(.holdAtFull, ctx.reading.temperatureC),
                                 led: .holding, wake: .calibration))
        }
        return .stay(Outcome(chargingEnabled: true, mode: .calibrating,
                             message: StatusText.calibration(.holdAtFull, "holding at 100% (\(minutesLeft) min left)"),
                             led: .holding, wake: .calibration))
    }

    /// Charge steps: charging and adapter enabled, unless unplugged or the battery is hot.
    private static func chargeTowardFull(_ step: CalibrationStep, detail: String, _ ctx: EvaluationContext,
                                         state: inout ControllerState, events: inout [ControlEvent]) -> Outcome {
        guard ctx.pluggedIn else { return waitingForPower() }
        if HeatRule.holdsCharging(ctx, state: &state, events: &events) {
            return Outcome(chargingEnabled: false, mode: .heatProtection,
                           message: StatusText.calibrationHot(step, ctx.reading.temperatureC), led: .holding,
                           wake: .calibration)
        }
        return Outcome(chargingEnabled: true, mode: .calibrating, message: StatusText.calibration(step, detail),
                       led: .charging, wake: .calibration)
    }

    /// Discharge steps: adapter input off, charging off.
    private static func discharge(_ step: CalibrationStep, to target: Int) -> Outcome {
        Outcome(chargingEnabled: false, adapterEnabled: false, mode: .calibrating,
                message: StatusText.calibration(step, "discharging to \(target)%"), led: .discharging,
                wake: .calibration)
    }

    /// A charge step needs the adapter. Keeping the Mac awake would only drain the battery
    /// while waiting for the user, so no wake reason here.
    private static func waitingForPower() -> Outcome {
        Outcome(chargingEnabled: true, mode: .calibrating, message: StatusText.calibrationNeedsPower, led: .holding)
    }
}

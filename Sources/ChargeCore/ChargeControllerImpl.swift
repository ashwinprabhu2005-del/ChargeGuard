import Foundation
import ChargeGuardShared

/// Implementation behind the public `ChargeController` API (see ChargeController.swift).
///
/// The controller is pure: no I/O and no clock reads. Each evaluation
///  1. derives an `EvaluationContext` (validated config, effective percent, plug state …),
///  2. runs the priority chain in `DecisionEngine`, which mutates the activity state and
///     collects transition events,
///  3. maps the outcome to LED / idle-sleep values in `OutputPolicy`,
///  4. records the controller's own bookkeeping (toggle time, plug state, mode, limit).
enum ChargeControllerImpl {
    static func evaluate(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                         capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        let ctx = EvaluationContext(config: config, state: state, reading: reading, capabilities: capabilities, now: now)
        var events: [ControlEvent] = []
        let outcome = DecisionEngine.decide(ctx, state: &state, events: &events)
        let decision = OutputPolicy.decision(from: outcome, context: ctx, events: events)
        OutputPolicy.record(decision, context: ctx, state: &state)
        return decision
    }

    static func apply(_ command: HelperCommand, value: Int?, config: inout ChargeConfig, state: inout ControllerState,
                      reading: BatteryReading?, capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        CommandHandler.apply(command, value: value, config: &config, state: &state, reading: reading,
                             capabilities: capabilities, now: now)
    }

    static func sleepDecision(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                              capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        let ctx = EvaluationContext(config: config, state: state, reading: reading, capabilities: capabilities, now: now)
        var events: [ControlEvent] = []
        let outcome = DecisionEngine.decide(ctx, state: &state, events: &events)
        let awake = OutputPolicy.decision(from: outcome, context: ctx, events: events)
        // Bookkeeping follows what is actually applied, i.e. the sleep-adjusted values.
        let asleep = OutputPolicy.sleepAdjusted(awake, context: ctx, state: state)
        OutputPolicy.record(asleep, context: ctx, state: &state)
        return asleep
    }

    static func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date,
                             calendar: Calendar) -> [ScheduleEntry] {
        ScheduleEvaluator.dueSchedules(config: config, state: &state, now: now, calendar: calendar)
    }

    static func lowPowerModeTarget(config: ChargeConfig, reading: BatteryReading) -> Bool? {
        LowPowerModePolicyEvaluator.target(config: config, reading: reading)
    }
}

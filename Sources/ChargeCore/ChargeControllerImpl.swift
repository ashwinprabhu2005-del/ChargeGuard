import Foundation
import ChargeGuardShared

// PLACEHOLDER — replaced by the ChargeCore agent with the full state machine.
enum ChargeControllerImpl {
    static func evaluate(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                         capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        guard config.controlEnabled else { return .systemDefault }
        let p = reading.effectivePercent(useHardware: config.useHardwarePercentage)
        let charge = p < config.chargeLimit
        return ControlDecision(chargingEnabled: charge, adapterEnabled: true, led: .system, preventIdleSleep: false,
                               mode: charge ? .charging : .limitReached, message: charge ? "Charging" : "Limit reached")
    }

    static func apply(_ command: HelperCommand, value: Int?, config: inout ChargeConfig, state: inout ControllerState,
                      reading: BatteryReading?, capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        CommandResult(ok: false, message: "not implemented")
    }

    static func sleepDecision(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                              capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        var d = evaluate(config: config, state: &state, reading: reading, capabilities: capabilities, now: now)
        d.adapterEnabled = true
        return d
    }

    static func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date, calendar: Calendar) -> [ScheduleEntry] { [] }

    static func lowPowerModeTarget(config: ChargeConfig, reading: BatteryReading) -> Bool? { nil }
}

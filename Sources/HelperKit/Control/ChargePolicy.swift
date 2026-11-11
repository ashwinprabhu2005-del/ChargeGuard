import Foundation
import ChargeCore
import ChargeGuardShared

/// The decision logic the control loop consults. Production uses `StandardChargePolicy`
/// (a pass-through to `ChargeCore.ChargeController`); tests inject scripted policies so the
/// loop, actuator and IPC can be verified independently of the state machine.
protocol ChargePolicy: AnyObject {
    func evaluate(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                  capabilities: HardwareCapabilities, now: Date) -> ControlDecision
    func apply(_ command: HelperCommand, value: Int?, config: inout ChargeConfig, state: inout ControllerState,
               reading: BatteryReading?, capabilities: HardwareCapabilities, now: Date) -> CommandResult
    func sleepDecision(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                       capabilities: HardwareCapabilities, now: Date) -> ControlDecision
    func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date,
                      calendar: Calendar) -> [ScheduleEntry]
    func lowPowerModeTarget(config: ChargeConfig, reading: BatteryReading) -> Bool?
}

/// `ChargeController` from ChargeCore.
final class StandardChargePolicy: ChargePolicy {
    init() {}

    func evaluate(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                  capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        ChargeController.evaluate(config: config, state: &state, reading: reading, capabilities: capabilities, now: now)
    }

    func apply(_ command: HelperCommand, value: Int?, config: inout ChargeConfig, state: inout ControllerState,
               reading: BatteryReading?, capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        ChargeController.apply(command, value: value, config: &config, state: &state, reading: reading,
                               capabilities: capabilities, now: now)
    }

    func sleepDecision(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                       capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        ChargeController.sleepDecision(config: config, state: &state, reading: reading,
                                       capabilities: capabilities, now: now)
    }

    func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date,
                      calendar: Calendar) -> [ScheduleEntry] {
        ChargeController.dueSchedules(config: config, state: &state, now: now, calendar: calendar)
    }

    func lowPowerModeTarget(config: ChargeConfig, reading: BatteryReading) -> Bool? {
        ChargeController.lowPowerModeTarget(config: config, reading: reading)
    }
}

extension ControlDecision {
    /// What the helper applies when there is no battery reading at all (desktop Mac or the
    /// battery service is unavailable): macOS defaults, so nothing stays inhibited or
    /// disabled on stale information.
    static let noBattery = ControlDecision(chargingEnabled: true, adapterEnabled: true, led: .system,
                                           preventIdleSleep: false, mode: .unsupported,
                                           message: "No battery detected")
}

import Foundation
import ChargeGuardShared
import SMCKit

/// Every dependency of the daemon, injected so the control loop, actuator and IPC can run
/// against fakes in tests. `live(options:logger:)` builds the production set.
struct HelperEnvironment {
    var hardware: ChargingHardwareControlling
    var battery: BatteryProviding
    var clock: HelperClock
    /// Calendar for schedules (local time zone) and the daily health log.
    var calendar: Calendar
    var policy: ChargePolicy
    var assertion: PowerAssertionControlling
    var lowPowerMode: LowPowerModeControlling
    var authorizer: PeerAuthorizing
    var paths: HelperPaths
    var logger: HelperLogger
    /// Decisions are computed and logged, but no SMC key or pmset setting is changed.
    var dryRun: Bool
    var ipcLimits = IPCServer.Limits()
    /// Regular evaluation period. Schedules are checked on every evaluation.
    var evaluationInterval: TimeInterval = 10
    /// Minimum spacing of history samples.
    var historyInterval: TimeInterval = 120
    /// Register power-source, sleep/wake and signal handlers (disabled in tests).
    var observesSystemEvents = true
    /// Refuse to start unless running as root (production without --dry-run).
    var requiresRoot = false

    static func live(options: HelperOptions, logger: HelperLogger) -> HelperEnvironment {
        let hardware = ChargingHardware(smc: SMC.shared, dryRun: options.dryRun) { message in
            logger.info(message)
        }
        let assertion: PowerAssertionControlling = options.dryRun
            ? SimulatedPowerAssertion(logger: logger)
            : IdleSleepAssertion()
        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        return HelperEnvironment(hardware: hardware,
                                 battery: SystemBatteryProvider(),
                                 clock: SystemClock(),
                                 calendar: calendar,
                                 policy: StandardChargePolicy(),
                                 assertion: assertion,
                                 lowPowerMode: PMSetLowPowerMode(),
                                 authorizer: AdminGroupAuthorizer(),
                                 paths: .fromEnvironment(),
                                 logger: logger,
                                 dryRun: options.dryRun,
                                 observesSystemEvents: true,
                                 requiresRoot: !options.dryRun)
    }
}

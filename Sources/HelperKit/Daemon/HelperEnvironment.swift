import Foundation
import ChargeGuardShared
import BatteryKit
import SMCKit

/// Every dependency of the daemon, injected so the control loop, actuator and IPC can run
/// against fakes in tests. `live(options:logger:)` builds the production set.
struct HelperEnvironment {
    var hardware: ChargingHardwareControlling
    var battery: BatteryProviding
    var clock: HelperClock
    /// Calendar for schedules and the daily health log, built on every use so a time-zone
    /// change (travel, manual change) takes effect without restarting the helper.
    var makeCalendar: () -> Calendar
    var policy: ChargePolicy
    var assertion: PowerAssertionControlling
    var lowPowerMode: LowPowerModeControlling
    /// macOS's own Charge Limit, which Bypass sets (see `MacOSLimitManager`).
    var macOSLimit: MacOSLimitControlling = UnavailableMacOSLimit()
    /// The setting that keeps macOS from ordering full charges (see `GaugeCheckManager`).
    var gaugeCheck: GaugeCheckControlling = UnavailableGaugeCheck()
    /// A ChargeGuard 1.2 note about the user's previous macOS limit, to take over from.
    var legacyLimitMemory: () -> LegacyLimitMemory? = { nil }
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
    /// Full wake vs. dark wake; nil answers mean "unknown" (treated as a full wake).
    var powerState: SystemPowerStateReading? = nil
    /// Name of another installed battery tool that writes the same SMC keys (for warnings).
    var conflictingTool: () -> String? = { nil }
    /// Retry budget for re-enabling the adapter before sleep and restoring defaults on exit.
    var actuatorTiming = HardwareActuator.Timing()

    /// Calendar in the current system time zone.
    var calendar: Calendar { makeCalendar() }

    static func live(options: HelperOptions, logger: HelperLogger) -> HelperEnvironment {
        let smc = SMCStartup.open(logger: logger)
        let hardware = ChargingHardware(smc: smc, dryRun: options.dryRun) { message in
            logger.info(message)
        }
        let assertion: PowerAssertionControlling = options.dryRun
            ? SimulatedPowerAssertion(logger: logger)
            : IdleSleepAssertion()
        return HelperEnvironment(hardware: hardware,
                                 battery: SystemBatteryProvider(),
                                 clock: SystemClock(),
                                 makeCalendar: HelperEnvironment.systemCalendar,
                                 policy: StandardChargePolicy(),
                                 assertion: assertion,
                                 lowPowerMode: PMSetLowPowerMode(),
                                 macOSLimit: SystemMacOSLimit(),
                                 gaugeCheck: SystemGaugeCheck(),
                                 legacyLimitMemory: { LegacyLimitMemory.find() },
                                 authorizer: AdminGroupAuthorizer(),
                                 paths: .fromEnvironment(),
                                 logger: logger,
                                 dryRun: options.dryRun,
                                 observesSystemEvents: true,
                                 requiresRoot: !options.dryRun,
                                 powerState: RootDomainPowerState(),
                                 conflictingTool: HelperEnvironment.runningConflictingTool)
    }

    /// The current calendar with the current system time zone (`TimeZone.current` is reset
    /// by `ControlLoopDriver` when macOS reports a time-zone change).
    static func systemCalendar() -> Calendar {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        return calendar
    }

    /// "AlDente" while its app or privileged helper is running (we only detect and warn).
    /// Files a removed app left behind change nothing, so they don't count.
    static func runningConflictingTool() -> String? {
        ConflictingTool.isRunning() ? ConflictingTool.name : nil
    }
}

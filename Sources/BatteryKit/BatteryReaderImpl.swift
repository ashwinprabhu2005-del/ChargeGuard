import Foundation
import ChargeGuardShared
import SMCKit

/// Gathers the live inputs (IORegistry, IOPowerSources, SMC sensors, Low Power Mode, lid state,
/// macOS Charge Limit) and hands
/// them to the pure `BatterySnapshotParser`. Safe to call from any thread; never throws.
enum BatteryReaderImpl {
    static func snapshot() -> BatterySnapshot {
        let registry = AppleSmartBatteryRegistry.copyProperties()
        let powerSources = PowerSourcesInfo.read()
        let sensors = SMCSensorValues.read(from: SMC.shared)
        return BatterySnapshotParser.parse(registry: registry,
                                           powerSources: powerSources,
                                           sensors: sensors,
                                           lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                           system: SystemPowerState.read(),
                                           timestamp: Date())
    }

    static func rawProperties() -> [String: Any] {
        AppleSmartBatteryRegistry.copyProperties() ?? [:]
    }
}

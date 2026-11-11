import Foundation
import ChargeGuardShared
import SMCKit

/// Gathers the live inputs (IORegistry, IOPowerSources, SMC sensors, Low Power Mode) and hands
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
                                           timestamp: Date())
    }

    static func rawProperties() -> [String: Any] {
        AppleSmartBatteryRegistry.copyProperties() ?? [:]
    }
}

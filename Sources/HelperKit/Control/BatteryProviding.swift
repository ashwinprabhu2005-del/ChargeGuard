import Foundation
import BatteryKit
import ChargeGuardShared

/// Source of battery snapshots. Injected so the control loop can run on fake readings.
protocol BatteryProviding: AnyObject {
    func snapshot() -> BatterySnapshot
}

/// Live readings from IOKit / SMC sensors via BatteryKit.
final class SystemBatteryProvider: BatteryProviding {
    init() {}
    func snapshot() -> BatterySnapshot { BatteryReader.snapshot() }
}

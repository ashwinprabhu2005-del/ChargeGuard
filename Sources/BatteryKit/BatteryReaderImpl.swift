import Foundation
import ChargeGuardShared

// PLACEHOLDER — replaced by the BatteryKit agent.
enum BatteryReaderImpl {
    static func snapshot() -> BatterySnapshot { BatterySnapshot() }
    static func rawProperties() -> [String: Any] { [:] }
}

final class PowerSourceMonitorImpl {
    init(queue: DispatchQueue, handler: @escaping () -> Void) {}
    func start() {}
    func stop() {}
}

enum EnergyMonitorImpl {
    static func topEnergyApps(threshold: Double, limit: Int) async -> [EnergyApp] { [] }
}

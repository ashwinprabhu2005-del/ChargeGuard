import Foundation
import ChargeGuardShared

// CONTRACT FILE — public API used by HelperKit, ChargeGuardUI and the CLI.
// Implementation owned by the BatteryKit agent (may add files in Sources/BatteryKit/).

public enum BatteryReader {
    /// Reads a full snapshot from IOKit (AppleSmartBattery + IOPowerSources) and SMC sensors.
    /// Never throws; returns `hasBattery == false` when no battery is present.
    public static func snapshot() -> BatterySnapshot {
        BatteryReaderImpl.snapshot()
    }

    /// Raw AppleSmartBattery registry properties (for the debug file / CLI `raw`).
    public static func rawProperties() -> [String: Any] {
        BatteryReaderImpl.rawProperties()
    }
}

/// Calls `handler` (on `queue`) whenever macOS reports a power-source change
/// (plug/unplug, percentage change, charging state change).
public final class PowerSourceMonitor {
    private let impl: PowerSourceMonitorImpl
    public init(queue: DispatchQueue = .main, handler: @escaping () -> Void) {
        impl = PowerSourceMonitorImpl(queue: queue, handler: handler)
    }
    public func start() { impl.start() }
    public func stop() { impl.stop() }
}

public struct EnergyApp: Identifiable, Equatable, Sendable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var name: String
    /// Energy impact as reported by `top -stats power` (same scale as Activity Monitor).
    public var energyImpact: Double
    /// Path to the .app bundle when the process belongs to one (for the icon).
    public var bundlePath: String?

    public init(pid: Int32, name: String, energyImpact: Double, bundlePath: String?) {
        self.pid = pid
        self.name = name
        self.energyImpact = energyImpact
        self.bundlePath = bundlePath
    }
}

public enum EnergyMonitor {
    /// Processes currently using significant energy, sorted by impact (descending),
    /// filtered to `energyImpact >= threshold`, at most `limit` entries. Takes ~1-2 s.
    public static func topEnergyApps(threshold: Double = 5, limit: Int = 10) async -> [EnergyApp] {
        await EnergyMonitorImpl.topEnergyApps(threshold: threshold, limit: limit)
    }
}

import Foundation
import SMCKit

/// The electrical values that change from second to second, read straight from the SMC.
///
/// The AppleSmartBattery registry (and so `BatterySnapshot`) is only refreshed by macOS about
/// once a minute, however often it is read. These sensors follow the hardware within a second,
/// so a live display needs them. Every field is optional: a sensor missing on some model
/// falls back to the snapshot's value.
///
/// Keys (verified read-only on an M5 / macOS 27): `B0AC` si16 mA and `B0AV` ui16 mV (battery;
/// current is negative while draining), `PDTR` W, `VD0R` V and `ID0R` A (adapter input),
/// `TB0T` °C.
public struct LivePower: Equatable, Sendable {
    public var batteryCurrentA: Double?
    public var batteryVoltageV: Double?
    public var temperatureC: Double?
    public var adapterPowerW: Double?
    public var adapterVoltageV: Double?
    public var adapterCurrentA: Double?

    public init(batteryCurrentA: Double? = nil, batteryVoltageV: Double? = nil, temperatureC: Double? = nil,
                adapterPowerW: Double? = nil, adapterVoltageV: Double? = nil, adapterCurrentA: Double? = nil) {
        self.batteryCurrentA = batteryCurrentA
        self.batteryVoltageV = batteryVoltageV
        self.temperatureC = temperatureC
        self.adapterPowerW = adapterPowerW
        self.adapterVoltageV = adapterVoltageV
        self.adapterCurrentA = adapterCurrentA
    }

    /// Positive while charging, negative while draining.
    public var batteryPowerW: Double? {
        guard let a = batteryCurrentA, let v = batteryVoltageV else { return nil }
        return a * v
    }

    /// True when both readings look the same at the precision the popover shows (W, A and °C of
    /// the battery to 0.1 W and 0.1 °C; adapter to 0.01 W, 0.01 V and 1 mA). The sensors jitter
    /// far below that, and publishing every jitter would redraw the popover for nothing.
    public func looksSame(as other: LivePower?) -> Bool {
        guard let other else { return false }
        func same(_ a: Double?, _ b: Double?, _ step: Double) -> Bool {
            a.map { ($0 / step).rounded() } == b.map { ($0 / step).rounded() }
        }
        return same(batteryPowerW, other.batteryPowerW, 0.1) && same(temperatureC, other.temperatureC, 0.1)
            && same(adapterPowerW, other.adapterPowerW, 0.01) && same(adapterVoltageV, other.adapterVoltageV, 0.01)
            && same(adapterCurrentA, other.adapterCurrentA, 0.001)
    }

    /// Builds a reading from raw sensor numbers, dropping implausible ones.
    static func decode(_ number: (String) -> Double?) -> LivePower {
        func value(_ key: String, _ range: ClosedRange<Double>, scale: Double = 1) -> Double? {
            number(key).map { $0 * scale }.flatMap { $0.isFinite && range.contains($0) ? $0 : nil }
        }
        return LivePower(batteryCurrentA: value("B0AC", -30...30, scale: 0.001),
                         batteryVoltageV: value("B0AV", 2...30, scale: 0.001),
                         temperatureC: value("TB0T", -20...100),
                         adapterPowerW: value("PDTR", 0...500),
                         adapterVoltageV: value("VD0R", 0...60),
                         adapterCurrentA: value("ID0R", 0...20))
    }
}

extension BatteryReader {
    /// Reads the live sensors (well under a millisecond, read-only). nil without an SMC.
    public static func livePower() -> LivePower? {
        guard let smc = SMC.shared else { return nil }
        return LivePower.decode { smc.number($0) }
    }
}

import Foundation
import SMCKit

/// Battery / power sensor values read from the SMC. Used as fallbacks when the AppleSmartBattery
/// registry lacks a value, and as extra evidence for "an adapter is physically attached".
///
/// Key semantics on Apple Silicon (verified read-only on an M5 / macOS 26, little-endian):
///  - `TB0T` flt: battery temperature in °C.
///  - `PSTR` flt: total system power in W.
///  - `PDTR` flt: power delivered by the adapter input in W (≈0.0004 on battery).
///  - `AC-W` si8: −1 while no adapter is attached (observed on battery). Assumed to hold the
///    (1-based) index of the port that supplies power otherwise; batt counts only values > 0
///    as plugged in, and so does `BatterySnapshotParser`.
///  - `VD0R` flt: DC-in voltage in V (≈0.04 V on battery). Assumed to stay at the negotiated
///    voltage while the input is disabled with `CHIE`, because the USB-PD contract remains.
///  - `CHIE` hex_: 0x00 = adapter input enabled, 0x08 = disabled (forced discharge). Exposed
///    as `BatterySnapshot.adapterInputDisabled` so the controller knows when plug readings
///    are unreliable, whoever disabled the input. (Older firmware's `CH0I` is not read: its
///    meaning on unknown models is unverified, and nil safely means "unknown".)
struct SMCSensorValues: Equatable, Sendable {
    var batteryTemperatureC: Double?
    var systemPowerW: Double?
    var adapterPowerInW: Double?
    var activeAdapterPort: Int?
    var adapterInputVoltageV: Double?
    var adapterInputDisabled: Bool?

    init(batteryTemperatureC: Double? = nil, systemPowerW: Double? = nil, adapterPowerInW: Double? = nil,
         activeAdapterPort: Int? = nil, adapterInputVoltageV: Double? = nil, adapterInputDisabled: Bool? = nil) {
        self.batteryTemperatureC = batteryTemperatureC
        self.systemPowerW = systemPowerW
        self.adapterPowerInW = adapterPowerInW
        self.activeAdapterPort = activeAdapterPort
        self.adapterInputVoltageV = adapterInputVoltageV
        self.adapterInputDisabled = adapterInputDisabled
    }

    /// Reads the sensors (read-only). Returns nil when the SMC is unavailable.
    /// Implausible readings (sensor glitches, keys with different meaning on other models)
    /// are dropped rather than propagated.
    static func read(from smc: SMC?) -> SMCSensorValues? {
        guard let smc else { return nil }
        var v = SMCSensorValues()
        v.batteryTemperatureC = smc.number("TB0T").flatMap { (-20.0...100.0).contains($0) ? $0 : nil }
        v.systemPowerW = smc.number("PSTR").flatMap(plausibleWatts)
        v.adapterPowerInW = smc.number("PDTR").flatMap(plausibleWatts)
        v.activeAdapterPort = (try? smc.read("AC-W"))?.intValue
        v.adapterInputVoltageV = smc.number("VD0R").flatMap { (0.0...60.0).contains($0) ? $0 : nil }
        v.adapterInputDisabled = (try? smc.read("CHIE"))?.intValue.map { $0 != 0 }
        return v
    }

    private static func plausibleWatts(_ w: Double) -> Double? {
        (0.0...500.0).contains(w) ? w : nil
    }
}

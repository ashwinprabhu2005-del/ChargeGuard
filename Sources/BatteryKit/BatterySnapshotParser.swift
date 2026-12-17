import Foundation
import ChargeGuardShared

/// Pure conversion of AppleSmartBattery registry properties (plus optional IOPowerSources and
/// SMC data) into a `BatterySnapshot`. No I/O, so it is unit-tested against
/// docs/ioreg-AppleSmartBattery-sample.plist.
///
/// Units in the registry: capacities mAh, voltages mV, currents mA (signed, stored as 64-bit
/// two's complement), `Temperature` centi-°C, `PowerTelemetryData` milliwatts, times minutes
/// (65535 = unknown).
enum BatterySnapshotParser {

    static func parse(registry: [String: Any]?,
                      powerSources: PowerSourcesInfo = .empty,
                      sensors: SMCSensorValues? = nil,
                      lowPowerMode: Bool = false,
                      system: SystemPowerState = .unknown,
                      timestamp: Date = Date()) -> BatterySnapshot {
        var snapshot = parseBattery(registry: registry, powerSources: powerSources, sensors: sensors,
                                    lowPowerMode: lowPowerMode, timestamp: timestamp)
        snapshot.adapterInputDisabled = sensors?.adapterInputDisabled
        snapshot.lidClosed = system.lidClosed
        snapshot.systemChargeLimit = system.chargeLimit
        snapshot.macOSChargingToFull = system.chargingToFull
        return snapshot
    }

    private static func parseBattery(registry: [String: Any]?, powerSources: PowerSourcesInfo,
                                     sensors: SMCSensorValues?, lowPowerMode: Bool,
                                     timestamp: Date) -> BatterySnapshot {
        let ps = powerSources.internalBattery ?? [:]
        let lowPower = lowPowerMode || (RegistryValue.bool(ps["LPM Active"]) ?? false)

        guard let r = registry, !r.isEmpty, RegistryValue.bool(r["BatteryInstalled"]) ?? true else {
            return noBatterySnapshot(powerSources: powerSources, sensors: sensors, lowPowerMode: lowPower,
                                     timestamp: timestamp)
        }

        let batteryData = RegistryValue.dictionary(r["BatteryData"]) ?? [:]
        let telemetry = RegistryValue.dictionary(r["PowerTelemetryData"]) ?? [:]

        var s = BatterySnapshot(timestamp: timestamp)
        s.hasBattery = true
        s.lowPowerModeEnabled = lowPower

        // MARK: Capacity & percentages
        // macOS 27 moved the raw capacity fields from the registry root into `BatteryData`;
        // older releases have them at the root. Accept both.
        func capacity(_ key: String) -> Int? {
            RegistryValue.int(r[key]) ?? RegistryValue.int(batteryData[key])
        }
        s.currentCapacitymAh = capacity("AppleRawCurrentCapacity") ?? 0
        s.maxCapacitymAh = capacity("AppleRawMaxCapacity") ?? 0
        s.designCapacitymAh = capacity("DesignCapacity") ?? 0
        s.nominalCapacitymAh = capacity("NominalChargeCapacity") ?? 0

        s.percent = uiPercent(current: r["CurrentCapacity"], max: r["MaxCapacity"])
            ?? uiPercent(current: ps["Current Capacity"], max: ps["Max Capacity"])
            ?? 0
        s.hardwarePercent = hardwarePercent(rawCurrent: s.currentCapacitymAh, rawMax: s.maxCapacitymAh)
            ?? Double(s.percent)
        s.healthPercent = healthPercent(rawMax: s.maxCapacitymAh, design: s.designCapacitymAh)

        // MARK: Charge state
        s.externalConnected = RegistryValue.bool(r["ExternalConnected"])
            ?? (RegistryValue.string(ps["Power Source State"]).map { $0 == "AC Power" } ?? false)
        s.isCharging = RegistryValue.bool(r["IsCharging"]) ?? RegistryValue.bool(ps["Is Charging"]) ?? false
        s.fullyCharged = RegistryValue.bool(r["FullyCharged"]) ?? RegistryValue.bool(ps["Is Charged"]) ?? false

        // MARK: Electrical
        let millivolts = RegistryValue.int(r["Voltage"]) ?? RegistryValue.int(r["AppleRawBatteryVoltage"])
            ?? RegistryValue.int(batteryData["Voltage"]) ?? 0
        let milliamps = RegistryValue.signedQuantity(r["Amperage"]) ?? RegistryValue.signedQuantity(r["InstantAmperage"]) ?? 0
        s.voltageV = Double(millivolts) / 1000
        s.amperageA = Double(milliamps) / 1000
        s.batteryPowerW = s.voltageV * s.amperageA
        s.temperatureC = temperature(registry: r, sensors: sensors)
        s.cellVoltagesmV = RegistryValue.intArray(batteryData["CellVoltage"]) ?? []

        // MARK: Adapter
        let adapterDict = meaningfulAdapterDetails(registry: r, powerSources: powerSources)
        s.adapter = adapterDict.map(adapterInfo(from:))
        s.adapterPhysicallyConnected = adapterPhysicallyConnected(
            registry: r, telemetry: telemetry, hasAdapterDetails: adapterDict != nil, sensors: sensors)
            || s.externalConnected

        // MARK: Power flow
        s.systemPowerW = systemPower(telemetry: telemetry, batteryData: batteryData, sensors: sensors)
        s.adapterPowerInW = adapterPowerIn(telemetry: telemetry, sensors: sensors,
                                           physicallyConnected: s.adapterPhysicallyConnected)

        // MARK: Time estimates
        let draining = !s.externalConnected || (!s.isCharging && milliamps <= -100)
        if draining {
            // IOPowerSources' estimate is what the macOS battery menu shows; the gauge's own
            // averages are the fallback.
            s.timeToEmptyMinutes = RegistryValue.minutes(ps["Time to Empty"])
                ?? RegistryValue.minutes(r["AvgTimeToEmpty"])
                ?? RegistryValue.minutes(r["TimeRemaining"])
        }
        if s.isCharging && !s.fullyCharged {
            s.timeToFullMinutes = RegistryValue.minutes(ps["Time to Full Charge"])
                ?? RegistryValue.minutes(r["AvgTimeToFull"])
                ?? RegistryValue.minutes(r["TimeRemaining"])
        }

        // MARK: Identity & lifetime
        s.cycleCount = RegistryValue.int(r["CycleCount"]) ?? RegistryValue.int(batteryData["CycleCount"]) ?? 0
        let designCycles = RegistryValue.int(r["DesignCycleCount9C"]) ?? RegistryValue.int(ps["DesignCycleCount"]) ?? 0
        s.designCycleCount = designCycles > 0 ? designCycles : 1000
        s.serial = RegistryValue.string(r["Serial"]) ?? RegistryValue.string(batteryData["Serial"])
            ?? RegistryValue.string(ps["Hardware Serial Number"])
        s.deviceName = RegistryValue.string(r["DeviceName"])
        s.healthCondition = healthCondition(powerSource: ps, registry: r)
        return s
    }

    // MARK: - Percentages

    /// macOS-displayed percentage. On Apple Silicon `MaxCapacity` is 100 and `CurrentCapacity`
    /// already is the UI percentage; on Intel both are mAh, so compute the ratio.
    static func uiPercent(current: Any?, max: Any?) -> Int? {
        guard let cur = RegistryValue.int(current) else { return nil }
        let maximum = RegistryValue.int(max) ?? 100
        guard maximum > 0 else { return nil }
        let value = maximum == 100 ? cur : Int((Double(cur) / Double(maximum) * 100).rounded())
        return Swift.min(100, Swift.max(0, value))
    }

    /// AppleRawCurrentCapacity / AppleRawMaxCapacity, one decimal, clamped to 0…100.
    /// This is the gauge's true state of charge; the UI percentage is scaled by macOS so that
    /// it reaches 100 % slightly before the cells are full.
    static func hardwarePercent(rawCurrent: Int, rawMax: Int) -> Double? {
        guard rawMax > 0 else { return nil }
        let pct = Double(rawCurrent) / Double(rawMax) * 100
        return roundedToTenth(Swift.min(100, Swift.max(0, pct)))
    }

    /// Health = AppleRawMaxCapacity / DesignCapacity, one decimal, NOT clamped (a new pack can
    /// exceed 100 %).
    ///
    /// Why AppleRawMaxCapacity and not NominalChargeCapacity: on Apple Silicon
    /// `NominalChargeCapacity == AppleRawMaxCapacity + PackReserve` (sample: 6435 = 6283 + 152;
    /// live M5: 6416 = 6264 + 152), i.e. the nominal figure includes the reserve the system never
    /// lets you use. The raw maximum is the usable full-charge capacity, matching what macOS calls
    /// "Maximum Capacity"; macOS additionally rounds and caps the value at 100 %, which callers
    /// can apply for display.
    static func healthPercent(rawMax: Int, design: Int) -> Double {
        guard rawMax > 0, design > 0 else { return 0 }
        return roundedToTenth(Double(rawMax) / Double(design) * 100)
    }

    // MARK: - Temperature

    /// `Temperature` is centi-°C (2965 → 29.65 °C). Falls back to the SMC battery sensor.
    static func temperature(registry r: [String: Any], sensors: SMCSensorValues?) -> Double {
        if let centi = RegistryValue.int(r["Temperature"]), centi != 0 {
            let celsius = Double(centi) / 100
            if (-40...120).contains(celsius) { return celsius }
        }
        return sensors?.batteryTemperatureC ?? 0
    }

    // MARK: - Adapter

    /// An adapter dictionary describes a real adapter when it carries a wattage, a family code
    /// or a name. With nothing attached the registry keeps `AdapterDetails = {FamilyCode = 0}`.
    static func isMeaningfulAdapter(_ d: [String: Any]) -> Bool {
        if let w = RegistryValue.int(d["Watts"]), w > 0 { return true }
        if let f = RegistryValue.int(d["FamilyCode"]), f != 0 { return true }
        return RegistryValue.string(d["Name"]) != nil
    }

    static func meaningfulAdapterDetails(registry r: [String: Any], powerSources: PowerSourcesInfo) -> [String: Any]? {
        if let d = RegistryValue.dictionary(r["AdapterDetails"]), isMeaningfulAdapter(d) { return d }
        if let d = powerSources.adapterDetails, isMeaningfulAdapter(d) { return d }
        // Per-port details; prefer the port powerd elected as the best adapter.
        let raw = (RegistryValue.array(r["AppleRawAdapterDetails"]) ?? []).compactMap(RegistryValue.dictionary)
        if let best = RegistryValue.int(r["BestAdapterIndex"]), raw.indices.contains(best), isMeaningfulAdapter(raw[best]) {
            return raw[best]
        }
        return raw.first(where: isMeaningfulAdapter)
    }

    static func adapterInfo(from d: [String: Any]) -> AdapterInfo {
        let watts = RegistryValue.int(d["Watts"]).flatMap { $0 > 0 ? $0 : nil }
        let millivolts = RegistryValue.int(d["AdapterVoltage"]) ?? RegistryValue.int(d["Voltage"])
        let milliamps = RegistryValue.int(d["Current"])
        // Family codes are 32-bit values such as 0xE000400A; normalise to the signed form
        // IOPowerSources uses so that both sources compare equal.
        let family = RegistryValue.int64(d["FamilyCode"]).map { Int(Int32(truncatingIfNeeded: $0)) }
        // Only the adapter's own name. "Description" is macOS's internal kind ("pd charger" for
        // any USB‑C charger that isn't Apple's), so the wattage says more than it does.
        return AdapterInfo(watts: watts,
                           name: RegistryValue.string(d["Name"]),
                           manufacturer: RegistryValue.string(d["Manufacturer"]),
                           voltageV: millivolts.flatMap { $0 > 0 ? Double($0) / 1000 : nil },
                           currentA: milliamps.flatMap { $0 > 0 ? Double($0) / 1000 : nil },
                           familyCode: family,
                           isWireless: RegistryValue.bool(d["IsWireless"]))
    }

    /// Best-effort "an adapter is plugged in" signal that should survive a forced discharge.
    ///
    /// With `CHIE = 0x08` the Mac stops drawing from the adapter. Whether `ExternalConnected`
    /// and `AppleRawExternalConnected` then go false is unknown (other tools report that macOS
    /// may keep claiming external power, or drop it); that state cannot be produced without
    /// root. The informed assumption: the USB-PD contract stays negotiated while only the
    /// input switch is open, so the adapter description (`AdapterDetails`
    /// Watts/FamilyCode/Name), the DC-in voltage and the SMC's active-port index keep
    /// describing the attached adapter. Any one of these signals counts. All of them were
    /// verified to read "nothing attached" on battery, so they do not produce false positives
    /// in the normal unplugged case. The controller additionally distrusts a "not plugged in"
    /// reading while the live adapter-input state says the input is disabled.
    static func adapterPhysicallyConnected(registry r: [String: Any], telemetry: [String: Any],
                                           hasAdapterDetails: Bool, sensors: SMCSensorValues?) -> Bool {
        if RegistryValue.bool(r["ExternalConnected"]) == true { return true }
        if RegistryValue.bool(r["AppleRawExternalConnected"]) == true { return true }
        if hasAdapterDetails { return true }
        if let sensors {
            // AC-W reads −1 on battery on the M5. Only a positive port number counts, as in
            // batt: 0 is not known to mean "attached" and would otherwise pin the plug state.
            if let port = sensors.activeAdapterPort, port > 0 { return true }
            if let w = sensors.adapterPowerInW, w >= 0.5 { return true }
            if let v = sensors.adapterInputVoltageV, v >= 4.5 { return true }
            // These follow the cable at once. The registry's power telemetry below lags it
            // (observed: still showing power 59 s after the cable was pulled), so it must not
            // overrule an input voltage that is gone.
            if sensors.adapterInputVoltageV != nil { return false }
        }
        if let mw = RegistryValue.int(telemetry["SystemPowerIn"]), mw >= 500 { return true }
        if let mv = RegistryValue.int(telemetry["SystemVoltageIn"]), mv >= 4500 { return true }
        return false
    }

    // MARK: - Power flow

    /// Total system load. `PowerTelemetryData.SystemLoad` (mW) comes from the same gauge update
    /// as voltage/current, keeping the power-flow numbers consistent; the SMC's `PSTR` and the
    /// gauge's `BatteryData.SystemPower` (W) are fallbacks.
    static func systemPower(telemetry: [String: Any], batteryData: [String: Any], sensors: SMCSensorValues?) -> Double? {
        if let mw = RegistryValue.int(telemetry["SystemLoad"]), mw > 0 { return Double(mw) / 1000 }
        if let w = sensors?.systemPowerW, w > 0 { return w }
        if let w = RegistryValue.double(batteryData["SystemPower"]), w > 0, w < 500 { return w }
        return nil
    }

    /// Power taken from the adapter. nil when no adapter is attached (whatever lagging telemetry
    /// still says); 0 while one is attached but not supplying (e.g. forced discharge).
    static func adapterPowerIn(telemetry: [String: Any], sensors: SMCSensorValues?, physicallyConnected: Bool) -> Double? {
        let watts: Double?
        if let mw = RegistryValue.int(telemetry["SystemPowerIn"]), mw >= 0 {
            watts = Double(mw) / 1000
        } else {
            watts = sensors?.adapterPowerInW
        }
        return physicallyConnected ? watts : nil
    }

    // MARK: - Health condition

    /// Apple's wording ("Normal" / "Service Recommended") derived from IOPowerSources:
    /// `BatteryHealthCondition` is empty while healthy and names the problem otherwise;
    /// `BatteryHealth` is "Good", "Fair" or "Poor".
    static func healthCondition(powerSource ps: [String: Any], registry r: [String: Any]) -> String? {
        if let condition = RegistryValue.string(ps["BatteryHealthCondition"]) {
            switch condition {
            case "Check Battery", "Permanent Battery Failure", "Service Battery":
                return "Service Recommended"
            default:
                return condition
            }
        }
        if let health = RegistryValue.string(ps["BatteryHealth"]) {
            switch health {
            case "Good": return "Normal"
            case "Fair", "Poor", "Check Battery": return "Service Recommended"
            default: return health
            }
        }
        if let failure = RegistryValue.int(r["PermanentFailureStatus"]), failure != 0 {
            return "Service Recommended"
        }
        return nil
    }

    // MARK: - No battery

    private static func noBatterySnapshot(powerSources: PowerSourcesInfo, sensors: SMCSensorValues?,
                                          lowPowerMode: Bool, timestamp: Date) -> BatterySnapshot {
        var s = BatterySnapshot(timestamp: timestamp)
        s.hasBattery = false
        s.lowPowerModeEnabled = lowPowerMode
        // A desktop Mac is always on mains power ("AC Power"); a laptop whose registry could not
        // be read falls back to what powerd says.
        let onAC = powerSources.providingSourceType.map { $0 == "AC Power" } ?? false
        let adapterDict = powerSources.adapterDetails.flatMap { isMeaningfulAdapter($0) ? $0 : nil }
        s.externalConnected = onAC
        s.adapterPhysicallyConnected = onAC || adapterDict != nil
        s.adapter = adapterDict.map(adapterInfo(from:))
        s.systemPowerW = sensors?.systemPowerW
        return s
    }

    private static func roundedToTenth(_ v: Double) -> Double { (v * 10).rounded() / 10 }
}

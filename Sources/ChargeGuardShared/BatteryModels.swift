import Foundation

/// The minimal battery reading the charge controller needs to make a decision.
public struct BatteryReading: Codable, Equatable, Sendable {
    /// macOS-displayed percentage (IOKit `CurrentCapacity`).
    public var percent: Int
    /// Hardware percentage (AppleRawCurrentCapacity / AppleRawMaxCapacity * 100, rounded).
    public var hardwarePercent: Int
    /// External power physically connected (best effort; may read false while the
    /// adapter is disabled for forced discharge — see `adapterPhysicallyConnected`).
    public var pluggedIn: Bool
    public var isCharging: Bool
    public var fullyCharged: Bool
    public var temperatureC: Double
    public var timestamp: Date
    /// Live adapter-input state read back from the SMC (`CHIE`/`CH0I` != 0): true while the
    /// adapter input is disabled, whoever disabled it. nil when unknown (no key, no SMC).
    public var adapterInputDisabled: Bool?
    /// The built-in display's lid is closed (`AppleClamshellState`). nil when unknown or
    /// the Mac has no lid.
    public var lidClosed: Bool?
    /// macOS's own charge limit in percent (System Settings › Battery › Charge Limit,
    /// macOS 26.4+). 100 = no limit active; nil = unknown or not available on this macOS.
    public var systemChargeLimit: Int?
    /// macOS is charging the battery to 100% whatever the Charge Limit says — its occasional
    /// recalibration of the battery gauge. nil = unknown.
    public var macOSChargingToFull: Bool?
    /// Signed battery power (W): + charging, - discharging. nil = unknown.
    public var batteryPowerW: Double?
    /// Power the Mac takes from the adapter (W). nil = unknown or nothing attached.
    public var adapterPowerInW: Double?
    /// The attached adapter's rated power (W). nil = unknown.
    public var adapterWatts: Int?

    public init(percent: Int, hardwarePercent: Int, pluggedIn: Bool, isCharging: Bool, fullyCharged: Bool,
                temperatureC: Double, timestamp: Date, adapterInputDisabled: Bool? = nil, lidClosed: Bool? = nil,
                systemChargeLimit: Int? = nil, macOSChargingToFull: Bool? = nil, batteryPowerW: Double? = nil,
                adapterPowerInW: Double? = nil, adapterWatts: Int? = nil) {
        self.percent = percent
        self.hardwarePercent = hardwarePercent
        self.pluggedIn = pluggedIn
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.temperatureC = temperatureC
        self.timestamp = timestamp
        self.adapterInputDisabled = adapterInputDisabled
        self.lidClosed = lidClosed
        self.systemChargeLimit = systemChargeLimit
        self.macOSChargingToFull = macOSChargingToFull
        self.batteryPowerW = batteryPowerW
        self.adapterPowerInW = adapterPowerInW
        self.adapterWatts = adapterWatts
    }

    /// Percentage used for control decisions.
    public func effectivePercent(useHardware: Bool) -> Int { useHardware ? hardwarePercent : percent }
}

public struct AdapterInfo: Codable, Equatable, Sendable {
    public var watts: Int?
    public var name: String?
    public var manufacturer: String?
    public var voltageV: Double?
    public var currentA: Double?
    public var familyCode: Int?
    public var isWireless: Bool?

    public init(watts: Int? = nil, name: String? = nil, manufacturer: String? = nil, voltageV: Double? = nil,
                currentA: Double? = nil, familyCode: Int? = nil, isWireless: Bool? = nil) {
        self.watts = watts
        self.name = name
        self.manufacturer = manufacturer
        self.voltageV = voltageV
        self.currentA = currentA
        self.familyCode = familyCode
        self.isWireless = isWireless
    }
}

/// Rich battery/power snapshot for dashboards. Filled by `BatteryKit.BatteryReader`.
/// Values that are unavailable are nil (or 0 for counts).
public struct BatterySnapshot: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var hasBattery: Bool
    /// macOS-displayed percentage.
    public var percent: Int
    /// Hardware percentage with one decimal of precision.
    public var hardwarePercent: Double
    public var isCharging: Bool
    public var fullyCharged: Bool
    /// IOKit `ExternalConnected`.
    public var externalConnected: Bool
    /// Adapter is physically present even if its input is disabled (best effort, from
    /// `AppleRawExternalConnected` / adapter details / SMC). Falls back to externalConnected.
    public var adapterPhysicallyConnected: Bool
    /// Minutes, nil when unknown/calculating.
    public var timeToEmptyMinutes: Int?
    public var timeToFullMinutes: Int?
    public var cycleCount: Int
    public var designCycleCount: Int
    public var designCapacitymAh: Int
    /// AppleRawMaxCapacity (current full-charge capacity).
    public var maxCapacitymAh: Int
    public var nominalCapacitymAh: Int
    /// AppleRawCurrentCapacity.
    public var currentCapacitymAh: Int
    /// maxCapacity / designCapacity * 100.
    public var healthPercent: Double
    /// Apple's battery condition string when available ("Normal", "Service Recommended", …).
    public var healthCondition: String?
    public var temperatureC: Double
    public var voltageV: Double
    /// Signed: positive while charging, negative while discharging.
    public var amperageA: Double
    /// Signed battery power in watts (voltage * amperage).
    public var batteryPowerW: Double
    /// Total system power draw in watts, if known.
    public var systemPowerW: Double?
    /// Power drawn from the adapter in watts, if known.
    public var adapterPowerInW: Double?
    public var adapter: AdapterInfo?
    public var cellVoltagesmV: [Int]
    public var serial: String?
    public var deviceName: String?
    public var lowPowerModeEnabled: Bool
    /// Live SMC adapter-input state (`CHIE` != 0 = input disabled). nil when unknown.
    public var adapterInputDisabled: Bool?
    /// `AppleClamshellState` of the root power domain. nil when unknown / no lid.
    public var lidClosed: Bool?
    /// macOS 26.4+ Charge Limit in percent (100 = none active). nil when unknown.
    public var systemChargeLimit: Int?
    /// See `BatteryReading.macOSChargingToFull`.
    public var macOSChargingToFull: Bool?

    public init(timestamp: Date = Date(), hasBattery: Bool = false, percent: Int = 0, hardwarePercent: Double = 0,
                isCharging: Bool = false, fullyCharged: Bool = false, externalConnected: Bool = false,
                adapterPhysicallyConnected: Bool = false, timeToEmptyMinutes: Int? = nil,
                timeToFullMinutes: Int? = nil, cycleCount: Int = 0, designCycleCount: Int = 1000,
                designCapacitymAh: Int = 0, maxCapacitymAh: Int = 0, nominalCapacitymAh: Int = 0,
                currentCapacitymAh: Int = 0, healthPercent: Double = 0, healthCondition: String? = nil,
                temperatureC: Double = 0, voltageV: Double = 0, amperageA: Double = 0, batteryPowerW: Double = 0,
                systemPowerW: Double? = nil, adapterPowerInW: Double? = nil, adapter: AdapterInfo? = nil,
                cellVoltagesmV: [Int] = [], serial: String? = nil, deviceName: String? = nil,
                lowPowerModeEnabled: Bool = false, adapterInputDisabled: Bool? = nil, lidClosed: Bool? = nil,
                systemChargeLimit: Int? = nil, macOSChargingToFull: Bool? = nil) {
        self.timestamp = timestamp
        self.hasBattery = hasBattery
        self.percent = percent
        self.hardwarePercent = hardwarePercent
        self.isCharging = isCharging
        self.fullyCharged = fullyCharged
        self.externalConnected = externalConnected
        self.adapterPhysicallyConnected = adapterPhysicallyConnected
        self.timeToEmptyMinutes = timeToEmptyMinutes
        self.timeToFullMinutes = timeToFullMinutes
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.designCapacitymAh = designCapacitymAh
        self.maxCapacitymAh = maxCapacitymAh
        self.nominalCapacitymAh = nominalCapacitymAh
        self.currentCapacitymAh = currentCapacitymAh
        self.healthPercent = healthPercent
        self.healthCondition = healthCondition
        self.temperatureC = temperatureC
        self.voltageV = voltageV
        self.amperageA = amperageA
        self.batteryPowerW = batteryPowerW
        self.systemPowerW = systemPowerW
        self.adapterPowerInW = adapterPowerInW
        self.adapter = adapter
        self.cellVoltagesmV = cellVoltagesmV
        self.serial = serial
        self.deviceName = deviceName
        self.lowPowerModeEnabled = lowPowerModeEnabled
        self.adapterInputDisabled = adapterInputDisabled
        self.lidClosed = lidClosed
        self.systemChargeLimit = systemChargeLimit
        self.macOSChargingToFull = macOSChargingToFull
    }

    /// Reading for the controller. `pluggedIn` uses the physical-connection signal so that a
    /// forced discharge (adapter input disabled) is not mistaken for an unplug.
    public var reading: BatteryReading {
        BatteryReading(percent: percent,
                       hardwarePercent: Int(hardwarePercent.rounded()),
                       pluggedIn: adapterPhysicallyConnected || externalConnected,
                       isCharging: isCharging,
                       fullyCharged: fullyCharged,
                       temperatureC: temperatureC,
                       timestamp: timestamp,
                       adapterInputDisabled: adapterInputDisabled,
                       lidClosed: lidClosed,
                       systemChargeLimit: systemChargeLimit,
                       macOSChargingToFull: macOSChargingToFull,
                       batteryPowerW: hasBattery ? batteryPowerW : nil,
                       adapterPowerInW: adapterPowerInW,
                       adapterWatts: adapter?.watts)
    }

    /// A plausible snapshot for previews, snapshots and tests.
    public static func preview(percent: Int = 78, charging: Bool = true, plugged: Bool = true) -> BatterySnapshot {
        BatterySnapshot(timestamp: Date(), hasBattery: true, percent: percent, hardwarePercent: Double(percent) - 2.6,
                        isCharging: charging, fullyCharged: false, externalConnected: plugged,
                        adapterPhysicallyConnected: plugged, timeToEmptyMinutes: plugged ? nil : 541,
                        timeToFullMinutes: charging ? 42 : nil, cycleCount: 125, designCycleCount: 1000,
                        designCapacitymAh: 6249, maxCapacitymAh: 6283, nominalCapacitymAh: 6435,
                        currentCapacitymAh: Int(Double(6283) * Double(percent) / 100), healthPercent: 100.5,
                        healthCondition: "Normal", temperatureC: 30.5, voltageV: 12.13,
                        amperageA: charging ? 2.1 : -0.41, batteryPowerW: charging ? 25.5 : -4.98,
                        systemPowerW: 11.4, adapterPowerInW: plugged ? 38.2 : nil,
                        adapter: plugged ? AdapterInfo(watts: 96, name: "96W USB-C Power Adapter", manufacturer: "Apple Inc.", voltageV: 20, currentA: 4.8) : nil,
                        cellVoltagesmV: [4042, 4044, 4041], serial: "F5DHL0000CH0000VD6", deviceName: "bq40z651",
                        lowPowerModeEnabled: false)
    }
}

/// One history sample (written by the helper every couple of minutes).
public struct HistorySample: Codable, Equatable, Sendable {
    public var time: Date
    public var percent: Int
    public var hardwarePercent: Double
    public var temperatureC: Double
    /// Signed battery power (W): + charging, - discharging.
    public var batteryPowerW: Double
    public var systemPowerW: Double?
    public var pluggedIn: Bool
    public var mode: ControlMode?

    public init(time: Date, percent: Int, hardwarePercent: Double, temperatureC: Double, batteryPowerW: Double,
                systemPowerW: Double?, pluggedIn: Bool, mode: ControlMode?) {
        self.time = time
        self.percent = percent
        self.hardwarePercent = hardwarePercent
        self.temperatureC = temperatureC
        self.batteryPowerW = batteryPowerW
        self.systemPowerW = systemPowerW
        self.pluggedIn = pluggedIn
        self.mode = mode
    }

    /// CSV header used by history.csv.
    public static let csvHeader = "time,percent,hardwarePercent,temperatureC,batteryPowerW,systemPowerW,pluggedIn,mode"

    public var csvLine: String {
        let sys = systemPowerW.map { String(format: "%.2f", $0) } ?? ""
        return "\(Int(time.timeIntervalSince1970)),\(percent),\(String(format: "%.1f", hardwarePercent)),\(String(format: "%.1f", temperatureC)),\(String(format: "%.2f", batteryPowerW)),\(sys),\(pluggedIn ? 1 : 0),\(mode?.rawValue ?? "")"
    }

    public init?(csvLine: String) {
        let f = csvLine.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 8, let t = Double(f[0]), let p = Int(f[1]), let hp = Double(f[2]), let temp = Double(f[3]),
              let bw = Double(f[4]) else { return nil }
        self.time = Date(timeIntervalSince1970: t)
        self.percent = p
        self.hardwarePercent = hp
        self.temperatureC = temp
        self.batteryPowerW = bw
        self.systemPowerW = Double(f[5])
        self.pluggedIn = f[6] == "1"
        self.mode = ControlMode(rawValue: f[7])
    }
}

/// Which SMC keys this Mac uses to control charging.
public enum ChargingKeyScheme: String, Codable, Sendable {
    /// CHTE ui32 (1 = inhibit, 0 = allow): macOS 15 – 26.6 firmware. Reported to become a
    /// zero-size placeholder with the macOS 26.7 / 27 firmware, which ends up as `.none`.
    case chte
    case ch0bch0c    // older Apple Silicon firmware: CH0B + CH0C (0x02 = inhibit, 0x00 = allow)
    /// macOS 26.7 / 27 firmware removed (or locked) every charging-inhibit key, but the
    /// adapter-input key (CHIE / CH0I) still works. The limit is then held by cutting the
    /// adapter input at the limit and restoring it a few percent lower ("adapter mode").
    case adapterOnly
    case none
}

/// Which SMC keys this Mac uses to disable the adapter input (forced discharge).
public enum AdapterKeyScheme: String, Codable, Sendable {
    case chie        // newer firmware: CHIE hex_ (0x08 = adapter off, 0x00 = on)
    case ch0i        // older firmware: CH0I (0x01 = adapter off, 0x00 = on)
    case none
}

public struct HardwareCapabilities: Codable, Equatable, Sendable {
    public var chargingScheme: ChargingKeyScheme
    public var adapterScheme: AdapterKeyScheme
    public var hasMagSafeLED: Bool
    public var isAppleSilicon: Bool
    /// True when running with root privileges (can write SMC keys).
    public var canWrite: Bool
    public var modelIdentifier: String
    /// Why charge limiting is unavailable although this Mac has (some form of) the charging
    /// keys, e.g. "blocked by this macOS/firmware version". nil when charge limiting works or
    /// the keys simply don't exist.
    public var unsupportedReason: String?

    public init(chargingScheme: ChargingKeyScheme = .none, adapterScheme: AdapterKeyScheme = .none,
                hasMagSafeLED: Bool = false, isAppleSilicon: Bool = true, canWrite: Bool = false,
                modelIdentifier: String = "", unsupportedReason: String? = nil) {
        self.chargingScheme = chargingScheme
        self.adapterScheme = adapterScheme
        self.hasMagSafeLED = hasMagSafeLED
        self.isAppleSilicon = isAppleSilicon
        self.canWrite = canWrite
        self.modelIdentifier = modelIdentifier
        self.unsupportedReason = unsupportedReason
    }

    /// A charge limit can be enforced (with a charging key, or in adapter mode).
    public var supportsChargeLimit: Bool { chargingScheme != .none }
    /// Charging itself can be inhibited with an SMC key (CHTE or CH0B/CH0C).
    public var hasChargingKey: Bool { chargingScheme == .chte || chargingScheme == .ch0bch0c }
    /// The limit is enforced by switching the adapter input off and on (no charging key).
    public var limitsViaAdapter: Bool { chargingScheme == .adapterOnly }
    public var supportsDischarge: Bool { adapterScheme != .none }
}

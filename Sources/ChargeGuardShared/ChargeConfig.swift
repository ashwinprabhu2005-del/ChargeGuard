import Foundation

// MARK: - Enums

/// What the helper does when the Mac goes to sleep.
public enum SleepBehavior: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Keep the current charging state. At or above the limit charging stays off while the
    /// Mac sleeps; below it, charging continues unsupervised and can go well past the limit
    /// (up to 100%) until the Mac wakes.
    case continueAsBefore
    /// Inhibit charging right before sleep, so the battery never charges while asleep.
    case stopChargingBeforeSleep
    /// Keep the Mac from idle-sleeping while it is charging toward the limit, so the limit
    /// is enforced precisely. (Closing the lid still sleeps the Mac.)
    case preventSleepUntilLimit

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .continueAsBefore: return "Continue like before"
        case .stopChargingBeforeSleep: return "Stop charging before sleep"
        case .preventSleepUntilLimit: return "Prevent sleep until limit is reached"
        }
    }

    public var explanation: String {
        switch self {
        case .continueAsBefore:
            return "Charging keeps its current state while the Mac sleeps. At or above the limit it stays off. If the Mac falls asleep while still charging toward the limit, ChargeGuard can't stop it until the Mac wakes, so a long sleep on power can charge the battery well past the limit, up to 100%."
        case .stopChargingBeforeSleep:
            return "Charging is paused right before sleep and resumes after wake, if needed. The limit is never exceeded during sleep."
        case .preventSleepUntilLimit:
            return "The Mac stays awake (idle sleep only) while charging toward the limit, then sleeps normally. Closing the lid still puts it to sleep."
        }
    }
}

/// How the helper manages macOS Low Power Mode.
public enum LowPowerModePolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    case unmanaged
    case alwaysOff
    case alwaysOn
    case onBatteryOnly
    case onBatteryBelowThreshold

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .unmanaged: return "Don't manage"
        case .alwaysOff: return "Always Off"
        case .alwaysOn: return "Always On"
        case .onBatteryOnly: return "On Battery Only"
        case .onBatteryBelowThreshold: return "On Battery Below Threshold"
        }
    }
}

/// MagSafe LED behaviour.
public enum MagSafeLEDMode: String, Codable, CaseIterable, Sendable, Identifiable {
    /// macOS controls the LED (default Apple behaviour).
    case system
    /// LED is always off.
    case alwaysOff
    /// ChargeGuard controls the LED: orange while charging, green when the charge limit is
    /// reached / charging is paused (if `ledIndicateChargeLimit`), blinking orange while
    /// discharging (if `ledBlinkDuringDischarge`).
    case chargeAware

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "System Default"
        case .alwaysOff: return "Always Off"
        case .chargeAware: return "Always On"
        }
    }
}

/// Colour/state written to the MagSafe LED (SMC key `ACLC`).
public enum LEDColor: String, Codable, CaseIterable, Sendable {
    case system
    case off
    case green
    case orange
    case orangeBlinkSlow
    case orangeBlinkFast

    /// Raw SMC value for `ACLC`.
    public var smcValue: UInt8 {
        switch self {
        case .system: return 0x00
        case .off: return 0x01
        case .green: return 0x03
        case .orange: return 0x04
        case .orangeBlinkSlow: return 0x06
        case .orangeBlinkFast: return 0x07
        }
    }

    public init?(smcValue: UInt8) {
        switch smcValue {
        case 0x00: self = .system
        case 0x01: self = .off
        case 0x03: self = .green
        case 0x04: self = .orange
        case 0x06: self = .orangeBlinkSlow
        case 0x07: self = .orangeBlinkFast
        default: return nil
        }
    }
}

// MARK: - Schedule

public enum ScheduleActionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case setLimit
    case topUp
    case discharge
    case startCalibration
    case enableControl
    case disableControl
    case pauseCharging   // value = minutes
    case resumeCharging

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .setLimit: return "Set Charge Limit"
        case .topUp: return "Top Up to 100%"
        case .discharge: return "Discharge to Limit"
        case .startCalibration: return "Start Calibration"
        case .enableControl: return "Enable Charge Control"
        case .disableControl: return "Disable Charge Control"
        case .pauseCharging: return "Pause Charging"
        case .resumeCharging: return "Resume Charging"
        }
    }

    /// Whether `ScheduleEntry.value` is meaningful for this action.
    public var usesValue: Bool { self == .setLimit || self == .pauseCharging }
}

public struct ScheduleEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var enabled: Bool
    /// Calendar weekdays (1 = Sunday … 7 = Saturday). Empty = every day.
    public var weekdays: Set<Int>
    public var hour: Int      // 0...23
    public var minute: Int    // 0...59
    public var action: ScheduleActionKind
    /// For `.setLimit`: the new limit (20...100). For `.pauseCharging`: minutes.
    public var value: Int
    public var name: String
    /// When the Mac was asleep (or the helper not running) at the scheduled time, run the
    /// entry as soon as possible afterwards, if that is within
    /// `ScheduleEntry.catchUpWindow`. Off = the run is skipped.
    public var runIfMissed: Bool

    /// How late a missed run may still happen (see `runIfMissed`).
    public static let catchUpWindow: TimeInterval = 2 * 60 * 60

    public init(id: UUID = UUID(), enabled: Bool = true, weekdays: Set<Int> = [], hour: Int = 8, minute: Int = 0,
                action: ScheduleActionKind = .setLimit, value: Int = 80, name: String = "", runIfMissed: Bool = true) {
        self.id = id
        self.enabled = enabled
        self.weekdays = weekdays
        self.hour = hour
        self.minute = minute
        self.action = action
        self.value = value
        self.name = name
        self.runIfMissed = runIfMissed
    }

    enum CodingKeys: String, CodingKey { case id, enabled, weekdays, hour, minute, action, value, name, runIfMissed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        weekdays = try c.decodeIfPresent(Set<Int>.self, forKey: .weekdays) ?? []
        hour = try c.decodeIfPresent(Int.self, forKey: .hour) ?? 8
        minute = try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        action = try c.decodeIfPresent(ScheduleActionKind.self, forKey: .action) ?? .setLimit
        value = try c.decodeIfPresent(Int.self, forKey: .value) ?? 80
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        runIfMissed = try c.decodeIfPresent(Bool.self, forKey: .runIfMissed) ?? true
    }

    public func validated() -> ScheduleEntry {
        var e = self
        e.weekdays = e.weekdays.filter { (1...7).contains($0) }
        e.hour = min(max(e.hour, 0), 23)
        e.minute = min(max(e.minute, 0), 59)
        switch e.action {
        case .setLimit: e.value = min(max(e.value, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
        case .pauseCharging: e.value = min(max(e.value, 1), 24 * 60)
        default: break
        }
        if e.name.count > 80 { e.name = String(e.name.prefix(80)) }
        return e
    }
}

// MARK: - ChargeConfig

/// Configuration owned and persisted by the root helper. The app edits it and sends the
/// whole struct with `HelperRequest.setConfig`. Every field has a default so that older
/// config files decode cleanly.
public struct ChargeConfig: Codable, Equatable, Sendable {
    /// Master switch (the power button in the UI). When false the helper restores macOS
    /// default behaviour: charging enabled, adapter enabled, LED system.
    public var controlEnabled: Bool = true
    /// Charge limit in percent (20...100). 100 = no limit.
    public var chargeLimit: Int = 80
    /// Use the hardware (raw gas-gauge) percentage instead of the macOS-displayed one.
    public var useHardwarePercentage: Bool = false
    /// Discharge automatically (adapter disabled) when plugged in and above the limit.
    public var automaticDischarge: Bool = false
    /// Sailing mode: once the limit was reached, let the battery drift down by
    /// `sailingRange` percent before charging again (avoids micro-charging).
    public var sailingMode: Bool = false
    public var sailingRange: Int = 5
    /// Heat protection: pause charging while battery temperature >= `maxTemperatureC`.
    public var heatProtection: Bool = false
    public var maxTemperatureC: Double = 35
    /// Sleep handling.
    public var sleepBehavior: SleepBehavior = .continueAsBefore
    /// Keep the Mac awake (idle sleep) during forced discharge. Strongly recommended.
    public var preventSleepDuringDischarge: Bool = true
    /// Keep the Mac awake (idle sleep) during calibration.
    public var preventSleepDuringCalibration: Bool = true
    /// Keep the Mac awake (idle sleep) during Top Up.
    public var preventSleepDuringTopUp: Bool = false
    /// MagSafe LED.
    public var ledMode: MagSafeLEDMode = .system
    public var ledIndicateChargeLimit: Bool = true
    public var ledBlinkDuringDischarge: Bool = true
    public var ledOffWhileSleeping: Bool = false
    /// Low Power Mode management.
    public var lowPowerMode: LowPowerModePolicy = .unmanaged
    public var lowPowerThreshold: Int = 20
    /// Scheduled automations, executed by the helper.
    public var schedules: [ScheduleEntry] = []
    /// Record battery history samples (history.csv).
    public var historyEnabled: Bool = true
    /// Bypass: on firmware without a charging-inhibit key, let macOS's own Charge Limit hold the
    /// battery at the limit instead of cutting the adapter input there. The Mac then keeps
    /// running on the adapter and the battery rests. The helper sets macOS's limit to
    /// `chargeLimit` (any value below 100%; macOS's own Settings only offers 80–95%).
    public var bypassMode: Bool = false
    /// Keep macOS from ordering charges to 100% to re-measure the battery (see `GaugeCheckKeys`:
    /// a hidden powerd setting, effective after a restart). Off by default.
    public var skipMacOSFullCharges: Bool = false

    public init() {}

    /// Bypass is in effect: macOS holds the battery at the limit (see `bypassMode`).
    public var bypassActive: Bool { bypassMode && controlEnabled && hasLimit }

    /// The setting that keeps macOS from ordering full charges should be in place.
    public var skipsMacOSFullCharges: Bool { skipMacOSFullCharges && controlEnabled && hasLimit }

    /// Effective charge limit (100 means "no limit").
    public var hasLimit: Bool { chargeLimit < 100 }

    /// Lower bound at which charging resumes when sailing mode is on.
    public var sailingLowerBound: Int { max(CGConstants.minimumChargeLimit - 5, chargeLimit - sailingRange) }

    /// Returns a copy with every value clamped into its legal range.
    public func validated() -> ChargeConfig {
        var c = self
        c.chargeLimit = min(max(c.chargeLimit, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
        c.sailingRange = min(max(c.sailingRange, 1), 20)
        if !c.maxTemperatureC.isFinite { c.maxTemperatureC = 35 }
        c.maxTemperatureC = min(max(c.maxTemperatureC, 25), 50)
        c.lowPowerThreshold = min(max(c.lowPowerThreshold, 5), 95)
        c.schedules = Array(c.schedules.prefix(50)).map { $0.validated() }
        return c
    }

    enum CodingKeys: String, CodingKey {
        case controlEnabled, chargeLimit, useHardwarePercentage, automaticDischarge
        case sailingMode, sailingRange, heatProtection, maxTemperatureC
        case sleepBehavior, preventSleepDuringDischarge, preventSleepDuringCalibration, preventSleepDuringTopUp
        case ledMode, ledIndicateChargeLimit, ledBlinkDuringDischarge, ledOffWhileSleeping
        case lowPowerMode, lowPowerThreshold, schedules, historyEnabled, bypassMode, skipMacOSFullCharges
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ChargeConfig()
        controlEnabled = try c.decodeIfPresent(Bool.self, forKey: .controlEnabled) ?? d.controlEnabled
        chargeLimit = try c.decodeIfPresent(Int.self, forKey: .chargeLimit) ?? d.chargeLimit
        useHardwarePercentage = try c.decodeIfPresent(Bool.self, forKey: .useHardwarePercentage) ?? d.useHardwarePercentage
        automaticDischarge = try c.decodeIfPresent(Bool.self, forKey: .automaticDischarge) ?? d.automaticDischarge
        sailingMode = try c.decodeIfPresent(Bool.self, forKey: .sailingMode) ?? d.sailingMode
        sailingRange = try c.decodeIfPresent(Int.self, forKey: .sailingRange) ?? d.sailingRange
        heatProtection = try c.decodeIfPresent(Bool.self, forKey: .heatProtection) ?? d.heatProtection
        maxTemperatureC = try c.decodeIfPresent(Double.self, forKey: .maxTemperatureC) ?? d.maxTemperatureC
        sleepBehavior = (try? c.decodeIfPresent(SleepBehavior.self, forKey: .sleepBehavior)) ?? d.sleepBehavior
        preventSleepDuringDischarge = try c.decodeIfPresent(Bool.self, forKey: .preventSleepDuringDischarge) ?? d.preventSleepDuringDischarge
        preventSleepDuringCalibration = try c.decodeIfPresent(Bool.self, forKey: .preventSleepDuringCalibration) ?? d.preventSleepDuringCalibration
        preventSleepDuringTopUp = try c.decodeIfPresent(Bool.self, forKey: .preventSleepDuringTopUp) ?? d.preventSleepDuringTopUp
        ledMode = (try? c.decodeIfPresent(MagSafeLEDMode.self, forKey: .ledMode)) ?? d.ledMode
        ledIndicateChargeLimit = try c.decodeIfPresent(Bool.self, forKey: .ledIndicateChargeLimit) ?? d.ledIndicateChargeLimit
        ledBlinkDuringDischarge = try c.decodeIfPresent(Bool.self, forKey: .ledBlinkDuringDischarge) ?? d.ledBlinkDuringDischarge
        ledOffWhileSleeping = try c.decodeIfPresent(Bool.self, forKey: .ledOffWhileSleeping) ?? d.ledOffWhileSleeping
        lowPowerMode = (try? c.decodeIfPresent(LowPowerModePolicy.self, forKey: .lowPowerMode)) ?? d.lowPowerMode
        lowPowerThreshold = try c.decodeIfPresent(Int.self, forKey: .lowPowerThreshold) ?? d.lowPowerThreshold
        // Element by element: one entry this version can't read (e.g. an action added by a
        // newer version) must not take every other schedule down with it.
        schedules = (try? c.decodeIfPresent(LossyScheduleList.self, forKey: .schedules))?.entries ?? d.schedules
        historyEnabled = try c.decodeIfPresent(Bool.self, forKey: .historyEnabled) ?? d.historyEnabled
        bypassMode = try c.decodeIfPresent(Bool.self, forKey: .bypassMode) ?? d.bypassMode
        skipMacOSFullCharges = try c.decodeIfPresent(Bool.self, forKey: .skipMacOSFullCharges) ?? d.skipMacOSFullCharges
    }
}

// MARK: - Lossy schedule decoding

/// Decodes a schedule array element by element, skipping entries that fail to decode.
struct LossyScheduleList: Decodable {
    var entries: [ScheduleEntry] = []
    var skipped = 0

    /// Swallows one array element whatever it contains, so the container moves past it.
    private struct Skip: Decodable { init(from decoder: Decoder) throws {} }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        while !container.isAtEnd {
            if let entry = try? container.decode(ScheduleEntry.self) {
                entries.append(entry)
                continue
            }
            skipped += 1
            // A failed decode does not advance the container: consume the element. If even
            // that fails, keep what was read so far rather than looping forever.
            if (try? container.decodeNil()) == true { continue }
            if (try? container.decode(Skip.self)) == nil { break }
        }
    }
}

extension ChargeConfig {
    /// How many schedule entries in an encoded config (e.g. config.json or a `setConfig`
    /// payload) this version cannot read. Decoding drops exactly these entries and keeps the
    /// rest, so callers can log the loss.
    public static func undecodableScheduleCount(in data: Data, decoder: JSONDecoder = JSONDecoder()) -> Int {
        struct Probe: Decodable {
            var schedules: LossyScheduleList?
        }
        return (try? decoder.decode(Probe.self, from: data))?.schedules?.skipped ?? 0
    }
}

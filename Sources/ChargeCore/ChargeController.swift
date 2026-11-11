import Foundation
import ChargeGuardShared

// CONTRACT FILE — the public API below is used by HelperKit and must keep these signatures.
// The implementation (bodies) is owned by the ChargeCore agent and may be split into
// additional files inside Sources/ChargeCore/.

/// Something noteworthy that happened during an evaluation (logged by the helper and
/// surfaced in the status as `recentEvents`).
public enum ControlEvent: Equatable, Sendable, CustomStringConvertible {
    case limitReached(Int)
    case chargingResumed(Int)
    case dischargeStarted(automatic: Bool)
    case dischargeFinished(Int)
    /// A forced discharge was ended because the battery level stopped dropping (the adapter
    /// input key had no effect, another tool reset it, or the gauge is stuck).
    case dischargeStalled(Int)
    case topUpStarted
    case topUpFinished
    case calibrationStarted
    case calibrationStepChanged(CalibrationStep)
    case calibrationFinished
    case calibrationCancelled(String)
    case heatProtectionStarted(Double)
    case heatProtectionEnded(Double)
    case pauseStarted(Date)
    case pauseEnded
    case scheduleFired(String)

    public var description: String {
        switch self {
        case .limitReached(let p): return "Charge limit reached (\(p)%)"
        case .chargingResumed(let p): return "Charging resumed at \(p)%"
        case .dischargeStarted(let auto): return auto ? "Automatic discharge started" : "Discharge started"
        case .dischargeFinished(let p): return "Discharge finished at \(p)%"
        case .dischargeStalled(let p):
            return "Discharge stopped: the battery level stayed at \(p)% for \(Int(ProgressWatchdog.stallTimeout / 60)) minutes"
        case .topUpStarted: return "Top Up started"
        case .topUpFinished: return "Top Up finished"
        case .calibrationStarted: return "Calibration started"
        case .calibrationStepChanged(let s): return "Calibration step \(s.index)/5: \(s.title)"
        case .calibrationFinished: return "Calibration finished"
        case .calibrationCancelled(let why): return "Calibration cancelled: \(why)"
        case .heatProtectionStarted(let t): return String(format: "Heat protection: charging paused at %.1f°C", t)
        case .heatProtectionEnded(let t): return String(format: "Heat protection ended at %.1f°C", t)
        case .pauseStarted(let until):
            // Local wall-clock time, like the helper log timestamps (the default Date
            // description is UTC, which reads as the wrong time in the log).
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return "Charging paused until \(formatter.string(from: until))"
        case .pauseEnded: return "Charging pause ended"
        case .scheduleFired(let name): return "Schedule fired: \(name)"
        }
    }
}

/// The hardware state the helper should apply, plus display information.
public struct ControlDecision: Equatable, Sendable {
    /// false = inhibit charging (CHTE=1 / CH0B=CH0C=2).
    public var chargingEnabled: Bool
    /// false = disable adapter input → battery discharges while plugged in (CHIE=8 / CH0I=1).
    public var adapterEnabled: Bool
    /// MagSafe LED value to apply. `.system` means "leave LED under macOS control".
    public var led: LEDColor
    /// Hold a PreventUserIdleSystemSleep assertion while true.
    public var preventIdleSleep: Bool
    public var mode: ControlMode
    public var message: String
    public var events: [ControlEvent]

    public init(chargingEnabled: Bool = true, adapterEnabled: Bool = true, led: LEDColor = .system,
                preventIdleSleep: Bool = false, mode: ControlMode = .disabled, message: String = "",
                events: [ControlEvent] = []) {
        self.chargingEnabled = chargingEnabled
        self.adapterEnabled = adapterEnabled
        self.led = led
        self.preventIdleSleep = preventIdleSleep
        self.mode = mode
        self.message = message
        self.events = events
    }

    /// macOS default behaviour (used when control is disabled / on shutdown).
    public static let systemDefault = ControlDecision(chargingEnabled: true, adapterEnabled: true, led: .system,
                                                      preventIdleSleep: false, mode: .disabled,
                                                      message: "Charge control is off")
}

public struct CommandResult: Equatable, Sendable {
    public var ok: Bool
    public var message: String?
    public var events: [ControlEvent]

    public init(ok: Bool, message: String? = nil, events: [ControlEvent] = []) {
        self.ok = ok
        self.message = message
        self.events = events
    }
}

/// Pure charge-control logic. No I/O, no clocks (time is passed in), fully deterministic.
public enum ChargeController {
    /// Seconds to wait after inhibiting charging before allowing it again (anti-flapping),
    /// unless a user action (top up, calibration, limit change, control toggle) intervenes.
    public static let chargingToggleDebounce: TimeInterval = 60

    /// Main decision function, called every few seconds and on every power-source change.
    /// Mutates `state` (holds, discharge/top-up/calibration progress, wasPluggedIn, ...).
    public static func evaluate(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                                capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        ChargeControllerImpl.evaluate(config: config, state: &state, reading: reading, capabilities: capabilities, now: now)
    }

    /// Applies a user/schedule/CLI command. `config` is mutated for `.setLimit`,
    /// `.enableControl`, `.disableControl`. Returns ok=false with a message when rejected
    /// (e.g. discharge requested but unsupported, calibration while on battery is allowed but
    /// noted, etc.).
    public static func apply(_ command: HelperCommand, value: Int?, config: inout ChargeConfig,
                             state: inout ControllerState, reading: BatteryReading?,
                             capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        ChargeControllerImpl.apply(command, value: value, config: &config, state: &state, reading: reading,
                                   capabilities: capabilities, now: now)
    }

    /// Called when the system is about to sleep. Returns the hardware state to apply before
    /// acknowledging sleep. Must never leave the adapter disabled (no uncontrolled discharge
    /// while asleep).
    public static func sleepDecision(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                                     capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        ChargeControllerImpl.sleepDecision(config: config, state: &state, reading: reading,
                                           capabilities: capabilities, now: now)
    }

    /// Schedule entries due at `now`: enabled entries whose scheduled time (weekday/hour/minute)
    /// is now, or — with `runIfMissed` — passed within the last `ScheduleEntry.catchUpWindow`
    /// while nothing was checking (the Mac was asleep or the helper not running). Each
    /// occurrence runs at most once, in chronological order. Marks them as fired in `state`.
    public static func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date,
                                    calendar: Calendar) -> [ScheduleEntry] {
        ChargeControllerImpl.dueSchedules(config: config, state: &state, now: now, calendar: calendar)
    }

    /// Desired Low Power Mode state for the current policy, or nil to leave it alone.
    /// For `.onBatteryOnly` the helper uses pmset per-source settings instead (see HelperKit),
    /// but this function still reports the effective desired value.
    public static func lowPowerModeTarget(config: ChargeConfig, reading: BatteryReading) -> Bool? {
        ChargeControllerImpl.lowPowerModeTarget(config: config, reading: reading)
    }
}

import Foundation

/// Steps of the battery calibration routine.
public enum CalibrationStep: String, Codable, CaseIterable, Sendable {
    case chargeToFull        // 1. charge to 100%
    case dischargeToLow      // 2. discharge to 10%
    case rechargeToFull      // 3. charge to 100% again
    case holdAtFull          // 4. hold at 100% for one hour
    case dischargeToLimit    // 5. discharge to the charge limit

    public var index: Int { CalibrationStep.allCases.firstIndex(of: self)! + 1 }

    public var title: String {
        switch self {
        case .chargeToFull: return "Charge to 100%"
        case .dischargeToLow: return "Discharge to \(CGConstants.calibrationLowPercent)%"
        case .rechargeToFull: return "Charge to 100%"
        case .holdAtFull: return "Hold for 1h"
        case .dischargeToLimit: return "Discharge to limit"
        }
    }

    public var next: CalibrationStep? {
        let all = CalibrationStep.allCases
        let i = all.firstIndex(of: self)!
        return i + 1 < all.count ? all[i + 1] : nil
    }
}

public struct CalibrationState: Codable, Equatable, Sendable {
    public var step: CalibrationStep
    public var startedAt: Date
    public var stepStartedAt: Date
    /// When step 4 (hold) actually began counting (battery reached full).
    public var holdStartedAt: Date?

    public init(step: CalibrationStep = .chargeToFull, startedAt: Date, stepStartedAt: Date, holdStartedAt: Date? = nil) {
        self.step = step
        self.startedAt = startedAt
        self.stepStartedAt = stepStartedAt
        self.holdStartedAt = holdStartedAt
    }
}

/// Progress supervision of a long-running activity (forced discharge, calibration steps), so
/// a run that makes no progress (adapter key ignored, gauge stuck, macOS holding the charge)
/// ends instead of keeping charging off and the Mac awake indefinitely.
public struct ProgressWatch: Codable, Equatable, Sendable {
    /// What is being watched, e.g. "discharge" or "calibration.chargeToFull". A different
    /// activity starts a new watch.
    public var activity: String
    /// Best percentage reached so far in the expected direction.
    public var percent: Int
    /// When `percent` last improved (or the watch started).
    public var since: Date
    /// Last evaluation that checked the watch (updated about once a minute). A long gap
    /// (sleep, helper not running) restarts the watch instead of counting as no progress.
    public var checkedAt: Date

    public init(activity: String, percent: Int, since: Date, checkedAt: Date) {
        self.activity = activity
        self.percent = percent
        self.since = since
        self.checkedAt = checkedAt
    }
}

/// Timing of a charger that can't power the Mac by itself: the battery supplies power although
/// the adapter is plugged in (see `AdapterShortfallRule`). Kept only while that is the case or
/// just ended.
public struct AdapterShortfall: Codable, Equatable, Sendable {
    /// Whether the battery was supplying at the last evaluation (the state `since` is timing).
    public var draining: Bool
    /// Since when that has held without interruption.
    public var since: Date
    /// Last evaluation that confirmed it (updated about once a minute). A long gap (sleep, helper
    /// not running) restarts the timing.
    public var checkedAt: Date
    /// The battery has been supplying long enough to call the charger too weak.
    public var isShort: Bool

    public init(draining: Bool, since: Date, checkedAt: Date, isShort: Bool = false) {
        self.draining = draining
        self.since = since
        self.checkedAt = checkedAt
        self.isShort = isShort
    }
}

/// High-level mode, for display and decision logging.
public enum ControlMode: String, Codable, CaseIterable, Sendable {
    case disabled         // master switch off: macOS default charging
    case unsupported      // hardware keys not found
    case onBattery        // adapter not connected
    case charging         // charging toward the limit
    case limitReached     // holding at the limit, charging inhibited
    case resting          // Bypass: macOS isn't charging the battery below the limit, the adapter powers the Mac
    case lowering         // Bypass: the battery is above the limit, macOS runs the Mac on it to bring it down
    case weakAdapter      // plugged in, but the charger can't power the Mac: the battery supplies too
    case sailing          // within sailing band, charging inhibited until lower bound
    case heatProtection   // charging inhibited because the battery is hot
    case paused           // charging paused by the user / schedule
    case discharging      // forced discharge (adapter disabled)
    case topUp            // charging to 100% once
    case calibrating      // calibration routine active
    case full             // limit is 100% and battery is full

    public var title: String {
        switch self {
        case .disabled: return "Charge control off"
        case .unsupported: return "Unsupported hardware"
        case .onBattery: return "On battery"
        case .charging: return "Charging"
        case .limitReached: return "Limit reached"
        case .resting: return "Resting"
        case .lowering: return "Lowering"
        case .weakAdapter: return "Weak adapter"
        case .sailing: return "Sailing"
        case .heatProtection: return "Heat protection"
        case .paused: return "Charging paused"
        case .discharging: return "Discharging"
        case .topUp: return "Topping up"
        case .calibrating: return "Calibrating"
        case .full: return "Fully charged"
        }
    }
}

/// Runtime state of the charge controller. Persisted by the helper (state.json) so that
/// Top Up / Discharge / Calibration survive a helper restart or reboot.
public struct ControllerState: Codable, Equatable, Sendable {
    public var topUpActive: Bool = false
    public var dischargeActive: Bool = false
    /// True when the current discharge was started by `automaticDischarge`.
    public var dischargeIsAutomatic: Bool = false
    public var calibration: CalibrationState? = nil
    public var lastCalibrationDate: Date? = nil
    /// Sailing: true while charging is held off inside the sailing band.
    public var sailingHold: Bool = false
    /// Heat protection: true while charging is held off because of temperature.
    public var heatHold: Bool = false
    /// Charging paused by user/schedule until this date (nil = not paused).
    public var pauseChargingUntil: Date? = nil
    /// Last values applied to the hardware (nil = unknown / never applied).
    public var appliedChargingEnabled: Bool? = nil
    public var appliedAdapterEnabled: Bool? = nil
    public var appliedLED: LEDColor? = nil
    /// When charging was last toggled (for debouncing).
    public var lastChargingToggleAt: Date? = nil
    /// Whether the adapter was connected at the last evaluation (to detect unplug events).
    public var wasPluggedIn: Bool = false
    /// Last time each schedule entry fired (keyed by entry id string).
    public var lastScheduleFire: [String: Date] = [:]
    /// Whether the controller asked Low Power Mode on/off last time (nil = never touched).
    public var appliedLowPowerMode: Bool? = nil
    /// Mode decided by the previous evaluation (nil = never evaluated). Lets the controller
    /// emit events only on transitions and scope the charging debounce to limit holds.
    public var lastMode: ControlMode? = nil
    /// Charge limit in effect at the previous evaluation (detects limit changes made through
    /// `setConfig`, which bypass the `setLimit` command).
    public var lastLimit: Int? = nil
    /// Set when the user stops a discharge, so automatic discharge does not restart right
    /// away. Cleared once the battery is below limit + 2, the adapter is plugged in or
    /// unplugged, the limit changes, automatic discharge is turned off, or charge control is
    /// turned off.
    public var automaticDischargeSuppressed: Bool = false
    /// Progress supervision of the running discharge / calibration step (nil when idle).
    public var progressWatch: ProgressWatch? = nil
    /// Bypass: since when the battery has been seen not charging while plugged in (nil: it
    /// charges, or the question doesn't apply). After a short while without charge macOS counts
    /// as holding the battery where it is, even when that is a little below the limit.
    public var notChargingSince: Date? = nil
    /// A charger that can't power the Mac by itself, being timed (nil: it covers the Mac, or the
    /// question doesn't apply).
    public var adapterShortfall: AdapterShortfall? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case topUpActive, dischargeActive, dischargeIsAutomatic, calibration, lastCalibrationDate
        case sailingHold, heatHold, pauseChargingUntil, appliedChargingEnabled, appliedAdapterEnabled
        case appliedLED, lastChargingToggleAt, wasPluggedIn, lastScheduleFire, appliedLowPowerMode
        case lastMode, lastLimit, automaticDischargeSuppressed, progressWatch, notChargingSince, adapterShortfall
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        topUpActive = try c.decodeIfPresent(Bool.self, forKey: .topUpActive) ?? false
        dischargeActive = try c.decodeIfPresent(Bool.self, forKey: .dischargeActive) ?? false
        dischargeIsAutomatic = try c.decodeIfPresent(Bool.self, forKey: .dischargeIsAutomatic) ?? false
        calibration = try? c.decodeIfPresent(CalibrationState.self, forKey: .calibration)
        lastCalibrationDate = try c.decodeIfPresent(Date.self, forKey: .lastCalibrationDate)
        sailingHold = try c.decodeIfPresent(Bool.self, forKey: .sailingHold) ?? false
        heatHold = try c.decodeIfPresent(Bool.self, forKey: .heatHold) ?? false
        pauseChargingUntil = try c.decodeIfPresent(Date.self, forKey: .pauseChargingUntil)
        appliedChargingEnabled = try c.decodeIfPresent(Bool.self, forKey: .appliedChargingEnabled)
        appliedAdapterEnabled = try c.decodeIfPresent(Bool.self, forKey: .appliedAdapterEnabled)
        appliedLED = try? c.decodeIfPresent(LEDColor.self, forKey: .appliedLED)
        lastChargingToggleAt = try c.decodeIfPresent(Date.self, forKey: .lastChargingToggleAt)
        wasPluggedIn = try c.decodeIfPresent(Bool.self, forKey: .wasPluggedIn) ?? false
        lastScheduleFire = (try? c.decodeIfPresent([String: Date].self, forKey: .lastScheduleFire)) ?? [:]
        appliedLowPowerMode = try c.decodeIfPresent(Bool.self, forKey: .appliedLowPowerMode)
        lastMode = (try? c.decodeIfPresent(ControlMode.self, forKey: .lastMode)) ?? nil
        lastLimit = try c.decodeIfPresent(Int.self, forKey: .lastLimit)
        automaticDischargeSuppressed = try c.decodeIfPresent(Bool.self, forKey: .automaticDischargeSuppressed) ?? false
        progressWatch = try? c.decodeIfPresent(ProgressWatch.self, forKey: .progressWatch)
        notChargingSince = try c.decodeIfPresent(Date.self, forKey: .notChargingSince)
        adapterShortfall = try? c.decodeIfPresent(AdapterShortfall.self, forKey: .adapterShortfall)
    }
}

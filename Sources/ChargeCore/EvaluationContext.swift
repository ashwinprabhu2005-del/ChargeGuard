import Foundation
import ChargeGuardShared

/// Everything one evaluation needs, derived once so that every rule sees the same numbers.
struct EvaluationContext {
    /// Validated copy of the configuration (every value clamped into its legal range), so a
    /// hand-edited or older config file can never push the controller outside safe bounds.
    let config: ChargeConfig
    let reading: BatteryReading
    let capabilities: HardwareCapabilities
    let now: Date

    /// Percentage used for control decisions (macOS or hardware, per config), clamped 0...100.
    let percent: Int
    /// Charge limit L (20...100).
    let limit: Int
    /// Forced discharge stops here: the limit, but never below the safety floor.
    let dischargeTarget: Int
    /// "Full" checks use the macOS-displayed percentage (or the gauge's fully-charged flag):
    /// the hardware percentage often tops out a few points below 100 and would never get there.
    let isFull: Bool

    /// Plug state used for decisions.
    ///
    /// While the adapter input is disabled (forced discharge) macOS may report the adapter as
    /// disconnected even though the cable is still attached. In that situation a reading of
    /// `false` is not trusted and the last trusted value is used instead; a reading of `true`
    /// is always believed (the adapter was detected physically).
    let pluggedIn: Bool
    /// Whether this reading's plug signal can be used to detect plug/unplug transitions.
    /// It is not trusted while the adapter input is disabled in hardware: per the live SMC
    /// value when the reading has one (it also covers a failed or unknown write, an SMC reset
    /// by a reboot, and another tool disabling the input), otherwise per what was applied.
    let plugSignalTrusted: Bool
    /// Plug state at the last trusted evaluation.
    let wasPluggedIn: Bool

    /// The lid is closed. Forced discharge pauses then: with the adapter input cut, macOS
    /// treats the Mac as running on battery and a Mac in clamshell mode goes to sleep — and
    /// every wake would cut the input again.
    let lidClosed: Bool
    /// macOS's own Charge Limit when it is below 100% (nil otherwise). macOS stops charging
    /// there whatever ChargeGuard decides, so nothing should wait for a higher level.
    let systemChargeLimit: Int?

    let previousMode: ControlMode?
    let previousLimit: Int?

    /// Bypass is holding the limit: macOS's own Charge Limit stops the charge at the limit and
    /// the Mac keeps running on the adapter. ChargeGuard then never switches the Mac to battery
    /// power by itself — not when macOS charges past the limit either (see `MacOSCharging`);
    /// only the user's own Discharge, Pause and Calibration do.
    let nativeHold: Bool

    /// Smallest hysteresis (percentage points below the limit) used in adapter mode.
    static let adapterModeMinimumBand = 4

    init(config rawConfig: ChargeConfig, state: ControllerState, reading: BatteryReading,
         capabilities: HardwareCapabilities, now: Date) {
        var config = rawConfig.validated()
        let nativeHold = capabilities.limitsViaAdapter && config.bypassActive
        if nativeHold {
            // macOS holds the battery at the limit, by the percentage macOS shows: no band to
            // drift in, and nothing for sailing or the hardware percentage to change.
            config.sailingMode = false
            config.useHardwarePercentage = false
        } else if capabilities.limitsViaAdapter && config.hasLimit {
            // No charging key: the limit is held by cutting the adapter input. Without a band
            // the adapter would flip on and off with every 1% of drift, so the sailing logic
            // (hold at the limit, resume `band` points lower) is always on in this mode.
            config.sailingMode = true
            config.sailingRange = max(config.sailingRange, Self.adapterModeMinimumBand)
        }
        self.nativeHold = nativeHold
        self.config = config
        self.reading = reading
        self.capabilities = capabilities
        self.now = now

        percent = min(max(reading.effectivePercent(useHardware: config.useHardwarePercentage), 0), 100)
        limit = config.chargeLimit
        dischargeTarget = max(config.chargeLimit, CGConstants.dischargeFloorPercent)
        isFull = reading.fullyCharged || reading.percent >= 100

        let trusted: Bool
        if let inputDisabled = reading.adapterInputDisabled {
            trusted = !inputDisabled
        } else {
            trusted = state.appliedAdapterEnabled != false
        }
        plugSignalTrusted = trusted
        wasPluggedIn = state.wasPluggedIn
        pluggedIn = trusted ? reading.pluggedIn : (reading.pluggedIn || state.wasPluggedIn)

        previousMode = state.lastMode
        previousLimit = state.lastLimit

        lidClosed = reading.lidClosed == true
        let reportedLimit = reading.systemChargeLimit.flatMap { (1..<100).contains($0) ? $0 : nil }
        // With bypass the macOS Charge Limit is ChargeGuard's own (the app sets it to the limit
        // and lifts it for Top Up and calibration): not someone else's cap to warn about.
        systemChargeLimit = config.bypassActive && reportedLimit == config.chargeLimit ? nil : reportedLimit
    }

    /// The adapter went from plugged in to unplugged since the last trusted evaluation.
    var didUnplug: Bool { plugSignalTrusted && wasPluggedIn && !reading.pluggedIn }

    /// The adapter was plugged in or unplugged since the last trusted evaluation.
    var plugStateChanged: Bool { plugSignalTrusted && wasPluggedIn != reading.pluggedIn }

    /// The charge limit differs from the one used by the previous evaluation (e.g. changed
    /// through `setConfig`, which does not go through the `setLimit` command).
    var limitChanged: Bool { previousLimit.map { $0 != limit } ?? false }

    /// Automatic discharge starts at this percentage (2 points of hysteresis above the limit,
    /// so the normal ~1% overshoot after charging stops does not trigger it).
    var automaticDischargeThreshold: Int { limit + 2 }
}

/// What a rule decided, before it is turned into a `ControlDecision`.
struct Outcome: Equatable {
    var chargingEnabled: Bool
    var adapterEnabled: Bool = true
    var mode: ControlMode
    var message: String
    /// What the MagSafe LED should express (mapped to a colour by `OutputPolicy`).
    var led: LEDActivity
    /// Which "keep the Mac awake" preference applies to this outcome.
    var wake: WakeReason = .none
    /// False for a `.charging` outcome that isn't heading for the limit (the battery is already
    /// there or above), so "prevent sleep until the limit is reached" doesn't apply.
    var keepsAwakeUntilLimit = true
}

/// The state the MagSafe LED should express; `OutputPolicy` maps it to a colour according
/// to the LED preferences.
enum LEDActivity: Equatable {
    /// Leave the LED to macOS (charge control off / unsupported hardware).
    case systemControlled
    /// Charging toward a target on purpose (Top Up, calibration charge steps).
    case charging
    /// Regular charging toward the limit: orange only while current actually flows.
    case chargingIfDrawing
    /// Charging held off (limit, sailing, pause, heat) or the battery is full.
    case holding
    /// Adapter input disabled, the battery powers the Mac.
    case discharging
}

/// Why the Mac might be kept awake (each maps to one preference).
enum WakeReason: Equatable {
    case none
    case discharge
    case calibration
    case topUp
}

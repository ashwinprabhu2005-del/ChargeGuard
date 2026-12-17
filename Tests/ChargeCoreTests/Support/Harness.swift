import Foundation
import XCTest
@testable import ChargeCore
import ChargeGuardShared

extension HardwareCapabilities {
    /// An M-series Mac with every control key (CHTE, CHIE, ACLC).
    static let full = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .chie, hasMagSafeLED: true,
                                           isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac17,2")
    /// Charge limiting only: no adapter-disable key.
    static let limitOnly = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .none, hasMagSafeLED: true,
                                                isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac14,7")
    /// Every control key except the MagSafe LED.
    static let noLED = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .chie, hasMagSafeLED: false,
                                            isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac14,7")
    /// No charging keys at all.
    static let unsupported = HardwareCapabilities(chargingScheme: .none, adapterScheme: .none, hasMagSafeLED: false,
                                                  isAppleSilicon: false, canWrite: true, modelIdentifier: "MacBookPro16,1")
}

/// A fixed reference time (Tue 2027-01-12 08:00:00 UTC) so tests are reproducible.
let referenceDate = Date(timeIntervalSince1970: 1_799_740_800)

/// Simulation harness for the charge controller.
///
/// It plays the helper's role: holds config/state, builds readings from a simulated battery,
/// calls the controller, and — like the real helper — records the decided hardware values in
/// `state.applied*` after every evaluation. `simulate(minutes:)` adds simple battery physics
/// (±1% per minute) so whole scenarios can be stepped through time.
struct Harness {
    var config = ChargeConfig()
    var state = ControllerState()
    var capabilities: HardwareCapabilities
    var now: Date

    // Simulated battery.
    var percent: Int
    /// Hardware percent = macOS percent + this offset (the raw gauge usually reads lower).
    var hardwareOffset = 0
    /// Adapter physically connected.
    var pluggedIn: Bool
    var temperature: Double = 30
    /// Overrides for the derived `isCharging` / `fullyCharged` flags.
    var isChargingOverride: Bool?
    var fullyChargedOverride: Bool?
    /// Mimics macOS reporting the adapter as disconnected while its input is disabled.
    var reportsUnpluggedWhileAdapterDisabled = false
    /// When false, decisions are not copied into `state.applied*` (e.g. a failing write).
    var helperApplies = true
    /// Live SMC adapter-input value reported in readings (nil = not reported, as on Macs
    /// without the key).
    var adapterInputDisabledReading: Bool?
    /// Lid (clamshell) state reported in readings.
    var lidClosed: Bool?
    /// macOS's own Charge Limit reported in readings.
    var systemChargeLimit: Int?
    /// macOS charging to full over its limit (its gauge recalibration), as reported in readings.
    var macOSChargingToFull: Bool?
    /// Power flow as reported in readings (nil = not reported).
    var batteryPowerW: Double?
    var adapterPowerInW: Double?
    var adapterWatts: Int?

    private(set) var lastDecision: ControlDecision?
    /// Every event emitted by evaluations and commands, in order.
    private(set) var events: [ControlEvent] = []

    init(limit: Int = 80, percent: Int = 50, pluggedIn: Bool = true, capabilities: HardwareCapabilities = .full,
         configure: (inout ChargeConfig) -> Void = { _ in }) {
        config.chargeLimit = limit
        configure(&config)
        self.capabilities = capabilities
        self.percent = percent
        self.pluggedIn = pluggedIn
        self.now = referenceDate
    }

    var hardwarePercent: Int { min(max(percent + hardwareOffset, 0), 100) }

    var reading: BatteryReading {
        let adapterOn = state.appliedAdapterEnabled != false
        let chargingOn = state.appliedChargingEnabled != false
        let reportedPlug = reportsUnpluggedWhileAdapterDisabled && !adapterOn ? false : pluggedIn
        let charging = isChargingOverride ?? (pluggedIn && adapterOn && chargingOn && percent < 100)
        let full = fullyChargedOverride ?? (pluggedIn && adapterOn && percent >= 100)
        return BatteryReading(percent: percent, hardwarePercent: hardwarePercent, pluggedIn: reportedPlug,
                              isCharging: charging, fullyCharged: full, temperatureC: temperature, timestamp: now,
                              adapterInputDisabled: adapterInputDisabledReading, lidClosed: lidClosed,
                              systemChargeLimit: systemChargeLimit, macOSChargingToFull: macOSChargingToFull,
                              batteryPowerW: batteryPowerW, adapterPowerInW: adapterPowerInW, adapterWatts: adapterWatts)
    }

    // MARK: Driving the controller

    @discardableResult
    mutating func evaluate() -> ControlDecision {
        let decision = ChargeController.evaluate(config: config, state: &state, reading: reading,
                                                 capabilities: capabilities, now: now)
        record(decision)
        return decision
    }

    /// Moves the clock forward, then evaluates.
    @discardableResult
    mutating func advance(_ seconds: TimeInterval) -> ControlDecision {
        now = now.addingTimeInterval(seconds)
        return evaluate()
    }

    @discardableResult
    mutating func command(_ command: HelperCommand, value: Int? = nil, includeReading: Bool = true) -> CommandResult {
        let result = ChargeController.apply(command, value: value, config: &config, state: &state,
                                            reading: includeReading ? reading : nil, capabilities: capabilities,
                                            now: now)
        events += result.events
        return result
    }

    @discardableResult
    mutating func sleep() -> ControlDecision {
        let decision = ChargeController.sleepDecision(config: config, state: &state, reading: reading,
                                                      capabilities: capabilities, now: now)
        record(decision)
        return decision
    }

    private mutating func record(_ decision: ControlDecision) {
        lastDecision = decision
        events += decision.events
        guard helperApplies else { return }
        state.appliedChargingEnabled = decision.chargingEnabled
        state.appliedAdapterEnabled = decision.adapterEnabled
        state.appliedLED = decision.led
    }

    /// Removes and returns the events collected so far.
    mutating func takeEvents() -> [ControlEvent] {
        defer { events = [] }
        return events
    }

    // MARK: Battery physics

    /// One simulated minute: the battery drains 1% when it powers the Mac (unplugged or
    /// adapter input disabled), gains 1% when charging is allowed, otherwise holds.
    mutating func tickBattery() {
        let adapterOn = state.appliedAdapterEnabled != false
        let chargingOn = state.appliedChargingEnabled != false
        if !pluggedIn || !adapterOn {
            percent = max(percent - 1, 0)
        } else if chargingOn && percent < 100 {
            percent += 1
        }
    }

    /// Runs `minutes` simulated minutes (battery tick + evaluation each), stopping early when
    /// `stop` returns true. Returns the decisions in order.
    @discardableResult
    mutating func simulate(minutes: Int, stop: (Harness) -> Bool = { _ in false }) -> [ControlDecision] {
        var decisions: [ControlDecision] = []
        for _ in 0..<minutes {
            tickBattery()
            decisions.append(advance(60))
            if stop(self) { break }
        }
        return decisions
    }
}

/// Assertion helpers shared by the suites.
extension XCTestCase {
    func assertHardware(_ decision: ControlDecision, charging: Bool, adapter: Bool,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(decision.chargingEnabled, charging, "chargingEnabled", file: file, line: line)
        XCTAssertEqual(decision.adapterEnabled, adapter, "adapterEnabled", file: file, line: line)
    }
}

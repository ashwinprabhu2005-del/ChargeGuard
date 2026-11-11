import Foundation
import ChargeCore
import ChargeGuardShared
import SMCKit

/// Result of one actuation pass.
struct ActuationOutcome: Equatable {
    /// Human-readable list of what was written, e.g. ["charging off", "LED green"].
    var writes: [String] = []
    /// Write failures (the affected value is retried on the next evaluation).
    var errors: [String] = []
    /// Values whose read-back after writing did not match.
    var mismatches: [String] = []

    var errorSummary: String? { errors.isEmpty ? nil : errors.joined(separator: "; ") }
}

/// Applies `ControlDecision`s to the charging hardware with as few SMC writes as possible.
///
/// - Diff-based: a value is written only when it differs from what was last applied
///   (`ControllerState.applied*`), unless `force` is set (startup, wake, `reapply`), because
///   the SMC can lose or change values across sleep and other tools may write the same keys.
/// - Every write is read back; mismatches are logged.
/// - A failed write marks the value as unknown so the next evaluation retries it.
/// - The MagSafe LED is left to macOS unless a custom colour is wanted; after a custom
///   colour, `.system` is written exactly once to hand control back.
final class HardwareActuator {
    let hardware: ChargingHardwareControlling
    private let logger: HelperLogger
    /// A custom LED write failed: the LED state is unknown, so write again next time
    /// (including the one-time hand-back to `.system`).
    private var ledRetryPending = false

    init(hardware: ChargingHardwareControlling, logger: HelperLogger) {
        self.hardware = hardware
        self.logger = logger
    }

    var capabilities: HardwareCapabilities { hardware.capabilities }

    func apply(_ decision: ControlDecision, to state: inout ControllerState, force: Bool) -> ActuationOutcome {
        var outcome = ActuationOutcome()
        // Order matters: re-enable the adapter before anything else so a later failure can
        // never leave the Mac discharging; when a discharge starts, inhibit charging first
        // and cut the adapter input last.
        if decision.adapterEnabled {
            applyAdapter(true, state: &state, force: force, outcome: &outcome)
            applyCharging(decision.chargingEnabled, state: &state, force: force, outcome: &outcome)
        } else {
            applyCharging(decision.chargingEnabled, state: &state, force: force, outcome: &outcome)
            applyAdapter(false, state: &state, force: force, outcome: &outcome)
        }
        applyLED(decision.led, state: &state, force: force, outcome: &outcome)
        if !outcome.writes.isEmpty {
            logger.info("applied \(outcome.writes.joined(separator: ", "))\(force ? " (forced)" : "")")
        }
        return outcome
    }

    /// macOS defaults: adapter on, charging on, LED system. Used on shutdown and reset.
    func restoreDefaults(state: inout ControllerState) {
        hardware.restoreDefaults()
        let caps = hardware.capabilities
        if caps.supportsDischarge { state.appliedAdapterEnabled = true }
        if caps.supportsChargeLimit { state.appliedChargingEnabled = true }
        if caps.hasMagSafeLED { state.appliedLED = .system }
        ledRetryPending = false

        var problems: [String] = []
        if caps.supportsDischarge, hardware.readAdapterEnabled() == false {
            state.appliedAdapterEnabled = nil
            problems.append("adapter still disabled")
        }
        if caps.supportsChargeLimit, hardware.readChargingEnabled() == false {
            state.appliedChargingEnabled = nil
            problems.append("charging still inhibited")
        }
        if problems.isEmpty {
            logger.info("restored macOS defaults (adapter on, charging on, LED system)")
        } else {
            logger.error("restoring macOS defaults failed: \(problems.joined(separator: ", "))")
        }
    }

    // MARK: Individual values

    private func applyCharging(_ enabled: Bool, state: inout ControllerState, force: Bool,
                               outcome: inout ActuationOutcome) {
        guard hardware.capabilities.supportsChargeLimit else { return }
        guard force || state.appliedChargingEnabled != enabled else { return }
        do {
            try hardware.setChargingEnabled(enabled)
            state.appliedChargingEnabled = enabled
            outcome.writes.append("charging \(Self.onOff(enabled))")
            verify("charging", expected: enabled, actual: hardware.readChargingEnabled(), outcome: &outcome)
        } catch {
            state.appliedChargingEnabled = nil
            outcome.errors.append("Could not \(enabled ? "enable" : "inhibit") charging: \(error.localizedDescription)")
        }
    }

    private func applyAdapter(_ enabled: Bool, state: inout ControllerState, force: Bool,
                              outcome: inout ActuationOutcome) {
        guard hardware.capabilities.supportsDischarge else { return }
        guard force || state.appliedAdapterEnabled != enabled else { return }
        do {
            try hardware.setAdapterEnabled(enabled)
            state.appliedAdapterEnabled = enabled
            outcome.writes.append("adapter \(Self.onOff(enabled))")
            verify("adapter", expected: enabled, actual: hardware.readAdapterEnabled(), outcome: &outcome)
        } catch {
            state.appliedAdapterEnabled = nil
            outcome.errors.append("Could not \(enabled ? "enable" : "disable") the power adapter: \(error.localizedDescription)")
        }
    }

    private func applyLED(_ desired: LEDColor, state: inout ControllerState, force: Bool,
                          outcome: inout ActuationOutcome) {
        guard hardware.capabilities.hasMagSafeLED else { return }
        let needsWrite: Bool
        if desired == .system {
            let leavingCustom = state.appliedLED.map { $0 != .system } ?? false
            needsWrite = leavingCustom || ledRetryPending
        } else {
            needsWrite = force || ledRetryPending || state.appliedLED != desired
        }
        guard needsWrite else { return }
        do {
            try hardware.setLED(desired)
            state.appliedLED = desired
            ledRetryPending = false
            outcome.writes.append("LED \(desired.rawValue)")
            // After handing the LED back (`.system`), macOS drives ACLC itself (it reads e.g.
            // 0x04/orange on battery), so a read-back can only be checked for custom colours.
            if desired != .system, let actual = hardware.readLED(), actual != desired {
                outcome.mismatches.append("LED")
                logger.warn("read-back mismatch: LED should be \(desired.rawValue) but reads \(actual.rawValue)")
            }
        } catch {
            ledRetryPending = true
            outcome.errors.append("Could not set the MagSafe LED: \(error.localizedDescription)")
        }
    }

    private func verify(_ name: String, expected: Bool, actual: Bool?, outcome: inout ActuationOutcome) {
        guard let actual, actual != expected else { return }
        outcome.mismatches.append(name)
        logger.warn("read-back mismatch: \(name) should be \(Self.onOff(expected)) but reads \(Self.onOff(actual))")
    }

    static func onOff(_ value: Bool) -> String { value ? "on" : "off" }
}

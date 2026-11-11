import Foundation
import ChargeCore
import ChargeGuardShared
import SMCKit

/// Result of one actuation pass.
struct ActuationOutcome: Equatable {
    /// Human-readable list of what was written, e.g. ["charging off", "LED green"].
    var writes: [String] = []
    /// Write failures and read-back mismatches (the affected value is retried on the next
    /// evaluation).
    var errors: [String] = []
    /// Values whose read-back after writing did not match.
    var mismatches: [String] = []
    /// Values that read differently from what ChargeGuard had applied (changed by another
    /// program) and were corrected.
    var externalChanges: [String] = []
    /// Corrections postponed because the key is contested (see `ConflictTracker`).
    var deferred: [String] = []

    var errorSummary: String? { errors.isEmpty ? nil : errors.joined(separator: "; ") }
}

/// Applies `ControlDecision`s to the charging hardware with as few SMC writes as possible.
///
/// - Diff-based: a value is written only when it differs from what was last applied
///   (`ControllerState.applied*`), unless `force` is set (startup, wake, `reapply`, sleep).
/// - Reconciled with the SMC: outside forced passes the charging and adapter keys (and the
///   LED while a custom colour is applied) are read on every pass. A value that no longer
///   matches what was applied was changed by another program (e.g. AlDente's helper) or by
///   macOS; it is logged, corrected and counted (`ConflictTracker`). A key that keeps being
///   changed is re-asserted at most every few minutes, except that re-enabling the power
///   adapter is never postponed.
/// - Every write is read back. A mismatch counts as a failed write: the value is marked
///   unknown, reported in `errors` and retried on the next pass.
/// - The MagSafe LED is left to macOS unless a custom colour is wanted; after a custom
///   colour, `.system` is written once to hand control back. On startup/reapply (or while
///   the LED owner is unknown) a colour that ChargeGuard did not set is handed back too.
final class HardwareActuator {
    /// Retry budget for the safety-critical "turn it back on" paths (sleep, shutdown).
    struct Timing {
        var retryTimeout: TimeInterval = 5
        var retryDelay: TimeInterval = 0.2

        init(retryTimeout: TimeInterval = 5, retryDelay: TimeInterval = 0.2) {
            self.retryTimeout = retryTimeout
            self.retryDelay = retryDelay
        }
    }

    let hardware: ChargingHardwareControlling
    private let logger: HelperLogger
    private let timing: Timing
    /// Name of another installed battery tool (for conflict messages), nil when none.
    private let conflictingTool: () -> String?
    /// A custom LED write failed or did not stick: write again next time (including the
    /// one-time hand-back to `.system`).
    private var ledRetryPending = false
    private(set) var conflicts = ConflictTracker()

    /// Values read from the SMC during the latest pass (nil = not readable).
    private(set) var observedChargingEnabled: Bool?
    private(set) var observedAdapterEnabled: Bool?

    init(hardware: ChargingHardwareControlling, logger: HelperLogger, timing: Timing = Timing(),
         conflictingTool: @escaping () -> String? = { nil }) {
        self.hardware = hardware
        self.logger = logger
        self.timing = timing
        self.conflictingTool = conflictingTool
    }

    var capabilities: HardwareCapabilities { hardware.capabilities }

    /// - Parameters:
    ///   - force: rewrite every value even when unchanged.
    ///   - reclaimLED: with `.system` wanted, hand ACLC back to macOS if it shows a colour.
    ///   - attributeExternalChanges: count values that differ from what was applied as another
    ///     program's change. Off around sleep, when the SMC itself may have reset them; the
    ///     values are still corrected.
    func apply(_ decision: ControlDecision, to state: inout ControllerState, force: Bool, now: Date = Date(),
               reclaimLED: Bool = false, attributeExternalChanges: Bool = true) -> ActuationOutcome {
        var outcome = ActuationOutcome()
        let pass = Pass(force: force, now: now, attribute: attributeExternalChanges)
        // Order matters: re-enable the adapter before anything else so a later failure can
        // never leave the Mac discharging; when a discharge starts, inhibit charging first
        // and cut the adapter input last.
        if decision.adapterEnabled {
            applyValue(adapterKey, desired: true, state: &state, pass: pass, outcome: &outcome)
            applyValue(chargingKey, desired: decision.chargingEnabled, state: &state, pass: pass, outcome: &outcome)
        } else {
            applyValue(chargingKey, desired: decision.chargingEnabled, state: &state, pass: pass, outcome: &outcome)
            applyValue(adapterKey, desired: false, state: &state, pass: pass, outcome: &outcome)
        }
        applyLED(decision.led, state: &state, pass: pass, reclaim: reclaimLED, outcome: &outcome)
        if !outcome.writes.isEmpty {
            logger.info("applied \(outcome.writes.joined(separator: ", "))\(force ? " (forced)" : "")")
        }
        return outcome
    }

    /// Makes sure the adapter input is on: when it does not already read enabled, keeps
    /// trying (write, read back, short pause) until it does or `Timing.retryTimeout` passes.
    /// Used before sleep, where one failed write would leave the Mac discharging for the
    /// whole night. Returns false only when the adapter could not be confirmed enabled.
    @discardableResult
    func ensureAdapterEnabled(state: inout ControllerState) -> Bool {
        guard hardware.capabilities.supportsDischarge else { return true }
        let current = hardware.readAdapterEnabled()
        observedAdapterEnabled = current
        if current == true {
            state.appliedAdapterEnabled = true
            return true
        }
        return ensureEnabled(adapterKey, state: &state)
    }

    /// macOS defaults: adapter on, charging on, LED system. Used on shutdown and reset. The
    /// adapter and charging keys are verified and retried for up to `Timing.retryTimeout`
    /// each. Returns false when the adapter or charging could not be confirmed enabled.
    @discardableResult
    func restoreDefaults(state: inout ControllerState) -> Bool {
        hardware.restoreDefaults()
        let caps = hardware.capabilities
        if caps.hasMagSafeLED { state.appliedLED = .system }
        ledRetryPending = false

        var problems: [String] = []
        if caps.supportsDischarge {
            let readBack = hardware.readAdapterEnabled()
            observedAdapterEnabled = readBack
            if readBack == true {
                state.appliedAdapterEnabled = true
            } else if !ensureEnabled(adapterKey, state: &state) {
                problems.append("adapter still disabled")
            }
        }
        if caps.supportsChargeLimit {
            let readBack = hardware.readChargingEnabled()
            observedChargingEnabled = readBack
            if readBack == true {
                state.appliedChargingEnabled = true
            } else if !ensureEnabled(chargingKey, state: &state) {
                problems.append("charging still inhibited")
            }
        }
        if problems.isEmpty {
            logger.info("restored macOS defaults (adapter on, charging on, LED system)")
        } else {
            logger.error("restoring macOS defaults failed: \(problems.joined(separator: ", "))")
        }
        return problems.isEmpty
    }

    /// A warning while another program changed the charging or adapter key recently (nil
    /// otherwise). Names AlDente when its helper is installed.
    func conflictWarning(now: Date) -> String? {
        let keys = [chargingKey, adapterKey].filter { conflicts.count($0.key, kind: .external, now: now) > 0 }
        guard !keys.isEmpty else { return nil }
        let names = keys.map(\.label).joined(separator: " and ")
        let contested = keys.contains { conflicts.isContested($0.key, now: now) }
        var message: String
        if contested {
            let minutes = Int(conflicts.backoff / 60)
            message = "Another program keeps changing the \(names) setting; ChargeGuard now re-applies it at most " +
                "every \(minutes) minutes."
        } else {
            message = "Another program changed the \(names) setting; ChargeGuard set it back."
        }
        if let tool = conflictingTool() {
            message += " \(tool)'s helper is installed: quit \(tool) and turn off its helper to avoid conflicts."
        } else {
            message += " Quit any other battery tool to avoid conflicts."
        }
        return message
    }

    // MARK: Charging and adapter keys

    private struct Pass {
        var force: Bool
        var now: Date
        var attribute: Bool
    }

    /// One boolean SMC setting (charging inhibit or adapter input).
    private struct BoolKey {
        let key: ConflictTracker.Key
        /// Short name used in write lists and logs ("charging", "adapter").
        let name: String
        /// Name used in user-facing messages, e.g. "charging inhibit (CHTE)".
        let label: String
        let isSupported: Bool
        let applied: WritableKeyPath<ControllerState, Bool?>
        let write: (Bool) throws -> Void
        let read: () -> Bool?
        let failure: (Bool) -> String
    }

    private var chargingKey: BoolKey {
        let caps = hardware.capabilities
        let hardware = self.hardware
        let smcKey = caps.chargingScheme == .ch0bch0c ? "CH0B/CH0C" : "CHTE"
        return BoolKey(key: .charging, name: "charging", label: "charging inhibit (\(smcKey))",
                       isSupported: caps.supportsChargeLimit, applied: \.appliedChargingEnabled,
                       write: { try hardware.setChargingEnabled($0) }, read: { hardware.readChargingEnabled() },
                       failure: { "Could not \($0 ? "enable" : "inhibit") charging" })
    }

    private var adapterKey: BoolKey {
        let caps = hardware.capabilities
        let hardware = self.hardware
        let smcKey = caps.adapterScheme == .ch0i ? "CH0I" : "CHIE"
        return BoolKey(key: .adapter, name: "adapter", label: "adapter input (\(smcKey))",
                       isSupported: caps.supportsDischarge, applied: \.appliedAdapterEnabled,
                       write: { try hardware.setAdapterEnabled($0) }, read: { hardware.readAdapterEnabled() },
                       failure: { "Could not \($0 ? "enable" : "disable") the power adapter" })
    }

    private func observe(_ spec: BoolKey, _ value: Bool?) {
        switch spec.key {
        case .charging: observedChargingEnabled = value
        case .adapter: observedAdapterEnabled = value
        case .led: break
        }
    }

    private func applyValue(_ spec: BoolKey, desired: Bool, state: inout ControllerState, pass: Pass,
                            outcome: inout ActuationOutcome) {
        guard spec.isSupported else { return }
        if !pass.force {
            // Reconcile with the SMC: what was applied may have been changed since.
            let live = spec.read()
            observe(spec, live)
            if let live, let applied = state[keyPath: spec.applied], live != applied {
                state[keyPath: spec.applied] = live
                if pass.attribute {
                    conflicts.record(spec.key, .external, now: pass.now)
                    outcome.externalChanges.append(spec.name)
                    logger.warn("external change detected (another battery tool?): \(spec.label) reads " +
                                "\(Self.onOff(live)) but ChargeGuard set it \(Self.onOff(applied))")
                } else {
                    logger.info("\(spec.name) reads \(Self.onOff(live)) after sleep (ChargeGuard set it " +
                                "\(Self.onOff(applied)))")
                }
            }
        }
        guard pass.force || state[keyPath: spec.applied] != desired else { return }
        // Re-enabling the adapter is never postponed: it ends a forced discharge.
        let neverPostponed = spec.key == .adapter && desired
        if !pass.force, !neverPostponed, !conflicts.mayWrite(spec.key, now: pass.now) {
            outcome.deferred.append(spec.name)
            return
        }
        do {
            try spec.write(desired)
            conflicts.noteWrite(spec.key, now: pass.now)
            outcome.writes.append("\(spec.name) \(Self.onOff(desired))")
            let readBack = spec.read()
            observe(spec, readBack)
            if let readBack, readBack != desired {
                // Treated like a failed write: unknown state, reported, retried next pass.
                state[keyPath: spec.applied] = nil
                conflicts.record(spec.key, .mismatch, now: pass.now)
                outcome.mismatches.append(spec.name)
                outcome.errors.append("\(spec.failure(desired)): \(spec.label) reads \(Self.onOff(readBack)) " +
                                      "after writing \(Self.onOff(desired))")
                logger.warn("read-back mismatch: \(spec.name) should be \(Self.onOff(desired)) but reads " +
                            "\(Self.onOff(readBack))")
            } else {
                state[keyPath: spec.applied] = desired
            }
        } catch {
            state[keyPath: spec.applied] = nil
            outcome.errors.append("\(spec.failure(desired)): \(error.localizedDescription)")
        }
    }

    /// Writes `true` until it reads back true (or the write succeeds and the key cannot be
    /// read), retrying until `Timing.retryTimeout`.
    private func ensureEnabled(_ spec: BoolKey, state: inout ControllerState) -> Bool {
        let budget = UInt64(max(timing.retryTimeout, 0) * 1e9)
        let deadline = DispatchTime.now().uptimeNanoseconds + budget
        var attempts = 0
        var problem = "unknown error"
        while true {
            attempts += 1
            do {
                try spec.write(true)
                let readBack = spec.read()
                observe(spec, readBack)
                if readBack != false {
                    state[keyPath: spec.applied] = true
                    if attempts > 1 { logger.info("\(spec.name) on after \(attempts) attempts") }
                    return true
                }
                problem = "\(spec.label) still reads off after writing on"
            } catch {
                problem = error.localizedDescription
            }
            guard DispatchTime.now().uptimeNanoseconds < deadline else { break }
            if timing.retryDelay > 0 { Thread.sleep(forTimeInterval: timing.retryDelay) }
        }
        state[keyPath: spec.applied] = nil
        logger.error("could not turn \(spec.name) back on after \(attempts) attempts: \(problem)")
        return false
    }

    // MARK: MagSafe LED

    private func applyLED(_ desired: LEDColor, state: inout ControllerState, pass: Pass, reclaim: Bool,
                          outcome: inout ActuationOutcome) {
        guard hardware.capabilities.hasMagSafeLED else { return }
        var needsWrite: Bool
        if desired == .system {
            let leavingCustom = state.appliedLED.map { $0 != .system } ?? false
            needsWrite = leavingCustom || ledRetryPending
            // A colour nobody here asked for (left by another tool or a crashed run) keeps
            // macOS from showing its own. Checked only on forced passes when the owner is
            // unknown, or on startup/reapply, so the LED is handed back at most once.
            if !needsWrite, pass.force, state.appliedLED == nil || reclaim,
               let live = hardware.readLED(), live != .system {
                logger.info("MagSafe LED shows \(live.rawValue) although ChargeGuard leaves it to macOS; handing it back")
                needsWrite = true
            }
        } else {
            if !pass.force, !ledRetryPending, state.appliedLED == desired,
               let live = hardware.readLED(), live != desired {
                // macOS or another program changed the colour: re-assert it (rate-limited).
                conflicts.record(.led, .external, now: pass.now)
                ledRetryPending = true
                logger.info("MagSafe LED reads \(live.rawValue) instead of \(desired.rawValue); re-applying")
            }
            needsWrite = pass.force || ledRetryPending || state.appliedLED != desired
            if needsWrite, !pass.force, !conflicts.mayWrite(.led, now: pass.now) {
                outcome.deferred.append("LED")
                return
            }
        }
        guard needsWrite else { return }
        do {
            try hardware.setLED(desired)
            conflicts.noteWrite(.led, now: pass.now)
            state.appliedLED = desired
            ledRetryPending = false
            outcome.writes.append("LED \(desired.rawValue)")
            // After handing the LED back (`.system`), macOS drives ACLC itself (it may read
            // e.g. 0x04/orange), so a read-back can only be checked for custom colours.
            if desired != .system, let actual = hardware.readLED(), actual != desired {
                outcome.mismatches.append("LED")
                conflicts.record(.led, .mismatch, now: pass.now)
                ledRetryPending = true
                logger.warn("read-back mismatch: LED should be \(desired.rawValue) but reads \(actual.rawValue)")
            }
        } catch {
            ledRetryPending = true
            outcome.errors.append("Could not set the MagSafe LED: \(error.localizedDescription)")
        }
    }

    static func onOff(_ value: Bool) -> String { value ? "on" : "off" }
}

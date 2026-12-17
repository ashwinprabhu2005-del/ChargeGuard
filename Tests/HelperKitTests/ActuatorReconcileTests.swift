import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// Reconciliation with the live SMC (other tools writing the same keys), read-back
/// mismatches, back-off, the LED hand-back and the retrying "turn it back on" paths.
final class ActuatorReconcileTests: XCTestCase {
    private var hardware: FakeHardware!
    private var logs: LogCapture!
    private var actuator: HardwareActuator!
    private var state: ControllerState!
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        hardware = FakeHardware()
        logs = LogCapture()
        actuator = makeActuator()
        state = ControllerState()
    }

    private func makeActuator(tool: String? = nil, retryTimeout: TimeInterval = 0.2) -> HardwareActuator {
        HardwareActuator(hardware: hardware, logger: HelperLogger(verbose: true, sink: logs.sink),
                         timing: HardwareActuator.Timing(retryTimeout: retryTimeout, retryDelay: 0.01),
                         conflictingTool: { tool })
    }

    private func decision(charging: Bool = true, adapter: Bool = true, led: LEDColor = .system) -> ControlDecision {
        ControlDecision(chargingEnabled: charging, adapterEnabled: adapter, led: led, mode: .charging, message: "")
    }

    @discardableResult
    private func apply(_ d: ControlDecision, at seconds: TimeInterval = 0, force: Bool = false,
                       reclaimLED: Bool = false, attribute: Bool = true) -> ActuationOutcome {
        actuator.apply(d, to: &state, force: force, now: t0.addingTimeInterval(seconds), reclaimLED: reclaimLED,
                       attributeExternalChanges: attribute)
    }

    // MARK: Live reconciliation

    func testSteadyStateReadsTheKeysButWritesNothing() {
        apply(decision(charging: false), force: true)
        hardware.clearWrites()
        hardware.resetReadCounts()
        let outcome = apply(decision(charging: false), at: 10)
        XCTAssertEqual(hardware.writes, [])
        XCTAssertEqual(hardware.chargingReads, 1)
        XCTAssertEqual(hardware.adapterReads, 1)
        XCTAssertEqual(hardware.ledReads, 0, "the LED is not polled while macOS owns it")
        XCTAssertEqual(outcome.externalChanges, [])
        XCTAssertEqual(actuator.observedChargingEnabled, false)
        XCTAssertEqual(actuator.observedAdapterEnabled, true)
    }

    func testChargingReEnabledByAnotherToolIsInhibitedAgain() {
        apply(decision(charging: false), force: true)   // holding at the limit
        hardware.clearWrites()
        hardware.charging = true                          // e.g. AlDente writes CHTE=0
        let outcome = apply(decision(charging: false), at: 10)
        XCTAssertEqual(hardware.writes, [.charging(false)])
        XCTAssertFalse(hardware.charging)
        XCTAssertEqual(outcome.externalChanges, ["charging"])
        XCTAssertEqual(state.appliedChargingEnabled, false)
        XCTAssertTrue(logs.contains("external change detected (another battery tool?): charging inhibit (CHTE) reads on"))
        XCTAssertTrue(actuator.conflictWarning(now: t0.addingTimeInterval(10))?.contains("set it back") ?? false)
    }

    func testAdapterDisabledByAnotherToolIsReEnabledOnTheNextPass() {
        apply(decision(), force: true)
        hardware.clearWrites()
        hardware.adapter = false                          // CHIE=0x08 written elsewhere
        let outcome = apply(decision(), at: 10)
        XCTAssertEqual(hardware.writes, [.adapter(true)])
        XCTAssertTrue(hardware.adapter)
        XCTAssertEqual(outcome.externalChanges, ["adapter"])
    }

    func testChangeToTheWantedValueIsNotRewritten() {
        apply(decision(charging: false), force: true)
        hardware.clearWrites()
        hardware.charging = true
        // The decision itself now wants charging on: nothing to write, but the change is noted.
        let outcome = apply(decision(charging: true), at: 10)
        XCTAssertEqual(hardware.writes, [])
        XCTAssertEqual(outcome.externalChanges, ["charging"])
        XCTAssertEqual(state.appliedChargingEnabled, true)
    }

    func testChangesAroundSleepAreCorrectedButNotBlamedOnAnotherTool() {
        apply(decision(charging: false), force: true)
        hardware.clearWrites()
        hardware.charging = true                          // SMC reset while asleep
        let outcome = apply(decision(charging: false), at: 10, attribute: false)
        XCTAssertEqual(hardware.writes, [.charging(false)])
        XCTAssertEqual(outcome.externalChanges, [])
        XCTAssertNil(actuator.conflictWarning(now: t0.addingTimeInterval(10)))
        XCTAssertEqual(actuator.conflicts.count(.charging, now: t0.addingTimeInterval(10)), 0)
    }

    func testRepeatedChangesBackOffAndRaiseAWarning() {
        actuator = makeActuator(tool: "AlDente")
        apply(decision(charging: false), force: true)
        // Another tool re-enables charging every 10 s.
        for tick in 1...3 {
            hardware.charging = true
            apply(decision(charging: false), at: Double(tick) * 10)
        }
        XCTAssertTrue(actuator.conflicts.isContested(.charging, now: t0.addingTimeInterval(30)))
        let warning = actuator.conflictWarning(now: t0.addingTimeInterval(30)) ?? ""
        XCTAssertTrue(warning.contains("keeps changing"), warning)
        XCTAssertTrue(warning.contains("AlDente is running"), warning)

        hardware.clearWrites()
        hardware.charging = true
        let deferred = apply(decision(charging: false), at: 40)
        XCTAssertEqual(hardware.writes, [], "contested key is not rewritten every tick")
        XCTAssertEqual(deferred.deferred, ["charging"])
        apply(decision(charging: false), at: 120)
        XCTAssertEqual(hardware.writes, [])

        apply(decision(charging: false), at: 30 + actuator.conflicts.backoff)
        XCTAssertEqual(hardware.writes, [.charging(false)], "re-applied once the back-off has passed")
    }

    func testReEnablingTheAdapterIsNeverPostponed() {
        apply(decision(), force: true)
        for tick in 1...5 {
            hardware.adapter = false
            apply(decision(), at: Double(tick) * 10)
            XCTAssertTrue(hardware.adapter, "tick \(tick)")
        }
        XCTAssertTrue(actuator.conflicts.isContested(.adapter, now: t0.addingTimeInterval(50)))
    }

    func testForcedPassesIgnoreTheBackOff() {
        apply(decision(charging: false), force: true)
        for tick in 1...3 {
            hardware.charging = true
            apply(decision(charging: false), at: Double(tick) * 10)
        }
        hardware.charging = true
        hardware.clearWrites()
        apply(decision(charging: false), at: 40, force: true)
        XCTAssertTrue(hardware.writes.contains(.charging(false)))
    }

    func testWarningClearsAfterTheWindow() {
        apply(decision(charging: false), force: true)
        hardware.charging = true
        apply(decision(charging: false), at: 10)
        XCTAssertNotNil(actuator.conflictWarning(now: t0.addingTimeInterval(10)))
        XCTAssertNil(actuator.conflictWarning(now: t0.addingTimeInterval(10 + actuator.conflicts.window + 1)))
    }

    // MARK: Read-back mismatches

    func testReadBackMismatchIsAFailedWriteThatIsReportedAndRetried() {
        hardware.chargingReadBackLies = true
        let first = apply(decision(charging: false), force: true)
        XCTAssertEqual(first.mismatches, ["charging"])
        XCTAssertNil(state.appliedChargingEnabled, "value is unknown, not assumed applied")
        XCTAssertTrue(first.errorSummary?.contains("reads on after writing off") ?? false, first.errorSummary ?? "")

        hardware.clearWrites()
        apply(decision(charging: false), at: 10)
        XCTAssertEqual(hardware.writes, [.charging(false)], "retried on the next pass")

        // Firmware that never takes the write: retried a few times, then backed off.
        apply(decision(charging: false), at: 20)
        hardware.clearWrites()
        let backedOff = apply(decision(charging: false), at: 30)
        XCTAssertEqual(hardware.writes, [])
        XCTAssertEqual(backedOff.deferred, ["charging"])
    }

    // MARK: Adapter unplugged or just plugged in

    /// The SMC reports the adapter input as it likes while the cable is out or was just moved
    /// (observed on a Mac17,2: CHIE read "off" after an unplug and the app blamed AlDente for ten
    /// minutes). That is no other program's change.
    func testAdapterInputReadingOffWhileUnpluggedIsNotAnotherProgramsChange() {
        apply(decision(), force: true)
        hardware.clearWrites()
        hardware.adapter = false
        let outcome = actuator.apply(decision(), to: &state, force: false, now: t0.addingTimeInterval(10),
                                     adapterSettled: false)
        XCTAssertEqual(outcome.externalChanges, [])
        XCTAssertTrue(outcome.errors.isEmpty, "\(outcome.errors)")
        XCTAssertNil(actuator.conflictWarning(now: t0.addingTimeInterval(10)), "no 'another program' banner")
        XCTAssertEqual(hardware.writes, [.adapter(true)], "the input is still switched back on")
        XCTAssertFalse(logs.contains("external change detected"))
    }

    func testAnAdapterWriteThatReadsBackOffWhileUnpluggedIsNotAFailedWrite() {
        hardware.adapterWriteIgnored = true
        hardware.adapter = false
        let outcome = actuator.apply(decision(), to: &state, force: true, now: t0, adapterSettled: false)
        XCTAssertEqual(outcome.mismatches, [])
        XCTAssertTrue(outcome.errors.isEmpty, "\(outcome.errors)")
        XCTAssertNil(actuator.conflictWarning(now: t0))
        XCTAssertNil(state.appliedAdapterEnabled, "unknown, so it is written and read again on the next pass")
        XCTAssertFalse(logs.contains("read-back mismatch"))

        // Once the adapter has settled the same read-back is a real problem again, if it stays.
        let first = actuator.apply(decision(), to: &state, force: false, now: t0.addingTimeInterval(60),
                                   adapterSettled: true)
        XCTAssertEqual(first.mismatches, ["adapter"])
        XCTAssertTrue(first.errors.isEmpty, "one moment is only logged: \(first.errors)")
        let later = actuator.apply(decision(), to: &state, force: false, now: t0.addingTimeInterval(70),
                                   adapterSettled: true)
        XCTAssertTrue(later.errorSummary?.contains("reads off after writing on") ?? false, later.errorSummary ?? "")
    }

    // MARK: A charger being moved (no other battery tool running)

    /// Seen on a Mac17,2: about a second after plugging in, CHIE read "off" once and the write
    /// didn't read back; a second later all was well. The app showed two errors naming AlDente.
    func testOneMomentOfTheAdapterReadingOffIsNotReported() {
        apply(decision(), force: true)
        hardware.adapter = false
        hardware.adapterWriteIgnored = true
        let glitch = apply(decision(), at: 10)
        XCTAssertEqual(glitch.externalChanges, ["adapter"])
        XCTAssertEqual(glitch.mismatches, ["adapter"])
        XCTAssertTrue(glitch.errors.isEmpty, "\(glitch.errors)")
        XCTAssertNil(actuator.conflictWarning(now: t0.addingTimeInterval(10)))
        XCTAssertFalse(logs.contains("external change detected"))
        XCTAssertFalse(logs.contains("read-back mismatch"))
        // The same moment, evaluated again at once: still one occasion.
        let again = apply(decision(), at: 10.006)
        XCTAssertTrue(again.errors.isEmpty, "\(again.errors)")

        hardware.adapterWriteIgnored = false
        let recovered = apply(decision(), at: 11)
        XCTAssertTrue(recovered.errors.isEmpty)
        XCTAssertTrue(hardware.adapter)
        XCTAssertEqual(state.appliedAdapterEnabled, true)
        XCTAssertNil(actuator.conflictWarning(now: t0.addingTimeInterval(11)))
        XCTAssertFalse(actuator.conflicts.isContested(.adapter, now: t0.addingTimeInterval(11)),
                       "a burst must not postpone the user's next discharge")

        // A later moment starts its own timing.
        hardware.adapter = false
        hardware.adapterWriteIgnored = true
        XCTAssertTrue(apply(decision(), at: 120).errors.isEmpty)
    }

    func testAnAdapterInputThatKeepsSwitchingOffIsReportedWithoutNamingAnyTool() {
        apply(decision(), force: true)
        for tick in 1...2 {
            hardware.adapter = false
            apply(decision(), at: Double(tick) * 20)
        }
        XCTAssertNil(actuator.conflictWarning(now: t0.addingTimeInterval(40)), "twice can be two replugs")
        hardware.adapter = false
        apply(decision(), at: 60)
        let warning = actuator.conflictWarning(now: t0.addingTimeInterval(60)) ?? ""
        XCTAssertTrue(warning.contains("adapter input (CHIE)"), warning)
        XCTAssertTrue(warning.contains("loose or faulty charger"), warning)
        XCTAssertFalse(warning.contains("AlDente"), warning)
        XCTAssertTrue(logs.contains("external change detected"))
    }

    func testASettledAdapterStillAttributesAnotherToolsChange() {
        actuator = makeActuator(tool: "AlDente")
        apply(decision(), force: true)
        hardware.adapter = false
        let outcome = actuator.apply(decision(), to: &state, force: false, now: t0.addingTimeInterval(10),
                                     adapterSettled: true)
        XCTAssertEqual(outcome.externalChanges, ["adapter"])
        XCTAssertNotNil(actuator.conflictWarning(now: t0.addingTimeInterval(10)))
    }

    /// Only the adapter input is affected: the charging key is another tool's business whenever it changes.
    func testTheChargingKeyIsStillAttributedWhileTheAdapterSettles() {
        apply(decision(charging: false), force: true)
        hardware.charging = true
        let outcome = actuator.apply(decision(charging: false), to: &state, force: false,
                                     now: t0.addingTimeInterval(10), adapterSettled: false)
        XCTAssertEqual(outcome.externalChanges, ["charging"])
    }

    // MARK: MagSafe LED

    func testCustomLEDChangedElsewhereIsReasserted() {
        apply(decision(led: .green), force: true)
        hardware.clearWrites()
        hardware.led = .orange
        apply(decision(led: .green), at: 10)
        XCTAssertEqual(hardware.writes, [.led(.green)])
        XCTAssertNil(actuator.conflictWarning(now: t0.addingTimeInterval(10)), "LED changes alone are not an error")
    }

    func testColourLeftByAnotherToolIsHandedBackOnceWhenTheOwnerIsUnknown() {
        hardware.led = .orange                             // e.g. left by another tool
        apply(decision(led: .system), force: true)
        XCTAssertEqual(hardware.writes.last, .led(.system))
        XCTAssertEqual(state.appliedLED, .system)

        hardware.clearWrites()
        hardware.ledReadBackOverride = .orange             // macOS now drives it
        apply(decision(led: .system), at: 10, force: true) // e.g. wake
        apply(decision(led: .system), at: 20)
        XCTAssertFalse(hardware.writes.contains(.led(.system)), "handed back at most once")
    }

    func testSystemLEDIsLeftAloneWhenItAlreadyShowsSystem() {
        apply(decision(led: .system), force: true)
        XCTAssertFalse(hardware.writes.contains(.led(.system)))
        XCTAssertNil(state.appliedLED)
    }

    func testReclaimOnStartupHandsBackAForeignColour() {
        state.appliedLED = .system
        hardware.led = .green
        apply(decision(led: .system), force: true)
        XCTAssertFalse(hardware.writes.contains(.led(.system)), "plain forced passes trust the saved owner")
        apply(decision(led: .system), force: true, reclaimLED: true)
        XCTAssertEqual(hardware.writes.last, .led(.system))
    }

    // MARK: Retrying "turn it back on"

    func testEnsureAdapterEnabledRetriesTransientFailures() {
        apply(decision(charging: false, adapter: false), force: true)
        hardware.adapterFailuresRemaining = 3
        XCTAssertTrue(actuator.ensureAdapterEnabled(state: &state))
        XCTAssertTrue(hardware.adapter)
        XCTAssertEqual(state.appliedAdapterEnabled, true)
        XCTAssertTrue(logs.contains("adapter on after 4 attempts"))
    }

    func testEnsureAdapterEnabledReportsFailureWhenTheWriteNeverSticks() {
        apply(decision(charging: false, adapter: false), force: true)
        hardware.adapterWriteIgnored = true
        let started = Date()
        XCTAssertFalse(actuator.ensureAdapterEnabled(state: &state))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertNil(state.appliedAdapterEnabled)
        XCTAssertTrue(logs.contains("could not turn adapter back on"))
    }

    func testEnsureAdapterEnabledIsANoOpWithoutDischargeSupport() {
        hardware.capabilities = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .none, hasMagSafeLED: false)
        XCTAssertTrue(actuator.ensureAdapterEnabled(state: &state))
        XCTAssertEqual(hardware.writes, [])
    }

    func testRestoreDefaultsRetriesTheAdapter() {
        apply(decision(charging: false, adapter: false), force: true)
        hardware.adapterFailuresRemaining = 2   // the one-shot restore and the first retry fail
        XCTAssertTrue(actuator.restoreDefaults(state: &state))
        XCTAssertTrue(hardware.adapter)
        XCTAssertEqual(state.appliedAdapterEnabled, true)
    }

    func testRestoreDefaultsReportsAnAdapterThatStaysDisabled() {
        apply(decision(charging: false, adapter: false), force: true)
        hardware.adapterError = FakeError(message: "kIOReturnBusy")
        XCTAssertFalse(actuator.restoreDefaults(state: &state))
        XCTAssertNil(state.appliedAdapterEnabled)
        XCTAssertTrue(hardware.charging, "charging is still restored")
        XCTAssertTrue(logs.contains("restoring macOS defaults failed: adapter still disabled"))
    }
}

final class ConflictTrackerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testThresholdWindowAndBackOff() {
        var tracker = ConflictTracker()
        tracker.record(.charging, .external, now: t0)
        tracker.record(.charging, .mismatch, now: t0.addingTimeInterval(10))
        XCTAssertFalse(tracker.isContested(.charging, now: t0.addingTimeInterval(10)))
        tracker.record(.charging, .external, now: t0.addingTimeInterval(20))
        XCTAssertTrue(tracker.isContested(.charging, now: t0.addingTimeInterval(20)))
        XCTAssertEqual(tracker.count(.charging, kind: .external, now: t0.addingTimeInterval(20)), 2)

        tracker.noteWrite(.charging, now: t0.addingTimeInterval(20))
        XCTAssertFalse(tracker.mayWrite(.charging, now: t0.addingTimeInterval(60)))
        XCTAssertTrue(tracker.mayWrite(.charging, now: t0.addingTimeInterval(20 + tracker.backoff)))
        XCTAssertTrue(tracker.mayWrite(.adapter, now: t0.addingTimeInterval(60)), "keys are independent")
        XCTAssertTrue(tracker.mayWrite(.charging, now: t0.addingTimeInterval(10)), "clock moved backwards")

        let later = t0.addingTimeInterval(20 + tracker.window + 1)
        XCTAssertFalse(tracker.isContested(.charging, now: later))
        XCTAssertTrue(tracker.mayWrite(.charging, now: later))
    }
}

import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

final class ActuatorTests: XCTestCase {
    private var hardware: FakeHardware!
    private var logs: LogCapture!
    private var actuator: HardwareActuator!
    private var state: ControllerState!

    override func setUp() {
        hardware = FakeHardware()
        logs = LogCapture()
        actuator = makeActuator()
        state = ControllerState()
    }

    private func makeActuator(tool: String? = nil) -> HardwareActuator {
        HardwareActuator(hardware: hardware, logger: HelperLogger(verbose: true, sink: logs.sink),
                         timing: HardwareActuator.Timing(retryTimeout: 0.2, retryDelay: 0.01),
                         conflictingTool: { tool })
    }

    private func decision(charging: Bool = true, adapter: Bool = true, led: LEDColor = .system) -> ControlDecision {
        ControlDecision(chargingEnabled: charging, adapterEnabled: adapter, led: led, mode: .charging, message: "")
    }

    func testFirstForcedApplyWritesChargingAndAdapterButLeavesSystemLEDAlone() {
        let outcome = actuator.apply(decision(), to: &state, force: true)
        XCTAssertEqual(hardware.writes, [.adapter(true), .charging(true)])
        XCTAssertEqual(state.appliedChargingEnabled, true)
        XCTAssertEqual(state.appliedAdapterEnabled, true)
        XCTAssertNil(state.appliedLED, "the LED stays under macOS control")
        XCTAssertEqual(outcome.writes, ["adapter on", "charging on"])
        XCTAssertTrue(logs.contains("(forced)"))
    }

    func testUnchangedDecisionWritesNothing() {
        _ = actuator.apply(decision(charging: false), to: &state, force: true)
        hardware.clearWrites()
        let outcome = actuator.apply(decision(charging: false), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [])
        XCTAssertTrue(outcome.writes.isEmpty)
    }

    func testOnlyTheChangedValueIsWritten() {
        _ = actuator.apply(decision(charging: true), to: &state, force: true)
        hardware.clearWrites()
        _ = actuator.apply(decision(charging: false), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [.charging(false)])
        XCTAssertEqual(state.appliedChargingEnabled, false)
    }

    func testForceRewritesEverythingEvenWhenUnchanged() {
        _ = actuator.apply(decision(charging: false, led: .green), to: &state, force: true)
        hardware.clearWrites()
        _ = actuator.apply(decision(charging: false, led: .green), to: &state, force: true)
        XCTAssertEqual(hardware.writes, [.adapter(true), .charging(false), .led(.green)])
    }

    func testDischargeInhibitsChargingBeforeCuttingTheAdapterAndRestoresAdapterFirst() {
        _ = actuator.apply(decision(), to: &state, force: true)
        hardware.clearWrites()
        _ = actuator.apply(decision(charging: false, adapter: false), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [.charging(false), .adapter(false)])
        hardware.clearWrites()
        _ = actuator.apply(decision(charging: true, adapter: true), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [.adapter(true), .charging(true)])
    }

    func testWriteErrorMarksValueUnknownSoTheNextPassRetries() {
        _ = actuator.apply(decision(charging: true), to: &state, force: true)
        hardware.chargingError = FakeError(message: "SMC busy")
        let failed = actuator.apply(decision(charging: false), to: &state, force: false)
        XCTAssertNil(state.appliedChargingEnabled)
        XCTAssertEqual(failed.errors.count, 1)
        XCTAssertTrue(failed.errorSummary?.contains("SMC busy") ?? false)

        hardware.chargingError = nil
        hardware.clearWrites()
        let retried = actuator.apply(decision(charging: false), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [.charging(false)])
        XCTAssertNil(retried.errorSummary)
        XCTAssertEqual(state.appliedChargingEnabled, false)
    }

    func testCustomLEDThenSystemHandsBackExactlyOnce() {
        _ = actuator.apply(decision(led: .orange), to: &state, force: true)
        XCTAssertEqual(hardware.writes.last, .led(.orange))
        hardware.clearWrites()

        _ = actuator.apply(decision(led: .orange), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [], "same colour is not rewritten")

        _ = actuator.apply(decision(led: .green), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [.led(.green)])
        hardware.clearWrites()

        _ = actuator.apply(decision(led: .system), to: &state, force: false)
        XCTAssertEqual(hardware.writes, [.led(.system)])
        hardware.clearWrites()

        _ = actuator.apply(decision(led: .system), to: &state, force: false)
        _ = actuator.apply(decision(led: .system), to: &state, force: true)
        XCTAssertFalse(hardware.writes.contains(.led(.system)), "system is written only when leaving a custom mode")
    }

    func testFailedLEDWriteIsRetried() {
        hardware.ledError = FakeError()
        let outcome = actuator.apply(decision(led: .green), to: &state, force: false)
        XCTAssertEqual(outcome.errors.count, 1)
        hardware.ledError = nil
        _ = actuator.apply(decision(led: .green), to: &state, force: false)
        XCTAssertEqual(hardware.writes.last, .led(.green))
        XCTAssertEqual(state.appliedLED, .green)
    }

    func testReadBackMismatchIsLogged() {
        hardware.chargingReadBackLies = true
        let outcome = actuator.apply(decision(charging: false), to: &state, force: true)
        XCTAssertEqual(outcome.mismatches, ["charging"])
        XCTAssertTrue(logs.contains("read-back mismatch: charging should be off but reads on"))
    }

    func testLEDHandBackToSystemIsNotReportedAsMismatch() {
        _ = actuator.apply(decision(led: .green), to: &state, force: false)
        // Once handed back, macOS drives ACLC (it reads e.g. orange on battery).
        hardware.ledReadBackOverride = .orange
        let outcome = actuator.apply(decision(led: .system), to: &state, force: false)
        XCTAssertEqual(hardware.writes.last, .led(.system))
        XCTAssertEqual(outcome.mismatches, [])
        XCTAssertFalse(logs.contains("read-back mismatch: LED"))
    }

    func testCustomLEDReadBackMismatchIsStillReported() {
        hardware.ledReadBackOverride = .orange
        let outcome = actuator.apply(decision(led: .green), to: &state, force: false)
        XCTAssertEqual(outcome.mismatches, ["LED"])
        XCTAssertTrue(logs.contains("read-back mismatch: LED should be green but reads orange"))
    }

    func testUnsupportedKeysAreNeverWritten() {
        hardware.capabilities = HardwareCapabilities(chargingScheme: .none, adapterScheme: .none, hasMagSafeLED: false)
        let outcome = actuator.apply(decision(charging: false, adapter: false, led: .green), to: &state, force: true)
        XCTAssertEqual(hardware.writes, [])
        XCTAssertTrue(outcome.errors.isEmpty)
    }

    func testRestoreDefaultsRecordsMacOSDefaults() {
        _ = actuator.apply(decision(charging: false, adapter: false, led: .orangeBlinkSlow), to: &state, force: true)
        actuator.restoreDefaults(state: &state)
        XCTAssertEqual(hardware.restoreDefaultsCount, 1)
        XCTAssertEqual(state.appliedChargingEnabled, true)
        XCTAssertEqual(state.appliedAdapterEnabled, true)
        XCTAssertEqual(state.appliedLED, .system)
        XCTAssertTrue(hardware.adapter)
        XCTAssertTrue(logs.contains("restored macOS defaults"))
    }
}

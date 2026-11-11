import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

final class EngineTests: XCTestCase {
    private var h: EngineHarness!

    override func setUpWithError() throws {
        h = try EngineHarness()
    }

    override func tearDown() {
        h.tearDown()
    }

    // MARK: Actuation through the loop

    func testStartForcesWritesAndPublishesStatus() {
        h.policy.decision = ControlDecision(chargingEnabled: false, adapterEnabled: true, led: .system,
                                            mode: .limitReached, message: "Charge limit reached (80%)")
        let engine = h.start()
        XCTAssertEqual(h.hardware.writes, [.adapter(true), .charging(false)])

        let status = engine.status
        XCTAssertEqual(status.mode, .limitReached)
        XCTAssertEqual(status.statusMessage, "Charge limit reached (80%)")
        XCTAssertFalse(status.chargingEnabled)
        XCTAssertTrue(status.adapterEnabled)
        XCTAssertEqual(status.reading?.percent, 70)
        XCTAssertEqual(status.capabilities.chargingScheme, .chte)
        XCTAssertEqual(status.helperVersion, CGConstants.helperVersion)
        XCTAssertFalse(status.dryRun)
        XCTAssertNil(status.lastError)
    }

    func testTimerEvaluationsAreDiffBased() {
        let engine = h.start()
        h.hardware.clearWrites()
        engine.evaluate(.timer)
        engine.evaluate(.timer)
        XCTAssertEqual(h.hardware.writes, [])

        h.policy.decision.chargingEnabled = false
        engine.evaluate(.timer)
        XCTAssertEqual(h.hardware.writes, [.charging(false)])
    }

    func testReapplyCommandForcesAllWrites() {
        let engine = h.start()
        h.hardware.clearWrites()
        let response = engine.handle(.run(.reapply))
        XCTAssertTrue(response.ok)
        XCTAssertEqual(h.hardware.writes, [.adapter(true), .charging(true)])
        XCTAssertTrue(h.policy.appliedCommands.isEmpty, "reapply is handled by the helper itself")
    }

    func testWriteErrorSetsLastErrorRetriesAndClears() {
        let engine = h.start()
        h.hardware.chargingError = FakeError(message: "SMC busy")
        h.policy.decision.chargingEnabled = false
        engine.evaluate(.timer)
        XCTAssertTrue(engine.status.lastError?.contains("SMC busy") ?? false)
        XCTAssertNil(engine.status.state.appliedChargingEnabled)
        engine.evaluate(.timer)
        XCTAssertEqual(h.logs.count("SMC busy"), 1, "a persistent error is logged once")

        h.hardware.chargingError = nil
        engine.evaluate(.timer)
        XCTAssertEqual(h.hardware.writes.last, .charging(false))
        XCTAssertNil(engine.status.lastError)
        XCTAssertTrue(h.logs.contains("resolved:"))
    }

    func testNoBatteryReadingAppliesMacOSDefaults() {
        h.battery.current = BatterySnapshot()   // hasBattery == false
        h.policy.decision.chargingEnabled = false
        let engine = h.start()
        XCTAssertEqual(h.policy.evaluateCount, 0)
        XCTAssertEqual(h.hardware.writes, [.adapter(true), .charging(true)])
        XCTAssertEqual(engine.status.mode, .unsupported)
        XCTAssertNil(engine.status.reading)
    }

    func testStandardPolicyWithControlDisabledRestoresDefaults() {
        var config = ChargeConfig()
        config.controlEnabled = false
        h.hardware.charging = false
        h.hardware.adapter = false
        let engine = h.start(config: config, policy: StandardChargePolicy())
        XCTAssertTrue(h.hardware.charging)
        XCTAssertTrue(h.hardware.adapter)
        XCTAssertEqual(engine.status.mode, .disabled)
    }

    func testVerboseModeLogsEveryEvaluation() {
        let engine = h.start()
        engine.evaluate(.timer)
        XCTAssertEqual(h.logs.count("eval["), 2)
        XCTAssertTrue(h.logs.contains("eval[startup, forced] 70%"))
    }

    func testPowerSourceRequestsAreCoalesced() {
        let engine = h.start()
        let before = h.policy.evaluateCount
        for _ in 0..<5 { engine.requestEvaluation(.powerSource, delay: 0.1) }
        let done = expectation(description: "coalesced evaluation")
        engine.queue.asyncAfter(deadline: .now() + 0.5) { done.fulfill() }
        wait(for: [done], timeout: 3)
        XCTAssertEqual(engine.onQueue { h.policy.evaluateCount } - before, 1)
    }

    // MARK: Shutdown, sleep and wake

    func testShutdownRestoresDefaultsReleasesAssertionAndSavesState() throws {
        h.policy.decision = ControlDecision(chargingEnabled: false, adapterEnabled: false, led: .orangeBlinkSlow,
                                            preventIdleSleep: true, mode: .discharging, message: "Discharging to 80%")
        let engine = h.start()
        XCTAssertTrue(h.assertion.isHeld)
        XCTAssertFalse(h.hardware.adapter)

        engine.shutdown(reason: "SIGTERM")
        XCTAssertEqual(h.hardware.restoreDefaultsCount, 1)
        XCTAssertTrue(h.hardware.adapter)
        XCTAssertTrue(h.hardware.charging)
        XCTAssertEqual(h.hardware.led, .system)
        XCTAssertFalse(h.assertion.isHeld)

        let saved = h.persistence.loadState()
        XCTAssertEqual(saved.appliedAdapterEnabled, true)
        XCTAssertEqual(saved.appliedLED, .system)

        engine.shutdown(reason: "again")
        XCTAssertEqual(h.hardware.restoreDefaultsCount, 1, "shutdown is idempotent")
        XCTAssertFalse(engine.handle(.status).ok, "requests are refused after shutdown")
    }

    func testWillSleepNeverLeavesTheAdapterDisabled() {
        h.policy.decision = ControlDecision(chargingEnabled: false, adapterEnabled: false, preventIdleSleep: true,
                                            mode: .discharging, message: "Discharging")
        let engine = h.start()
        XCTAssertFalse(h.hardware.adapter)
        h.hardware.clearWrites()

        // Even a (buggy) sleep decision that keeps the adapter off must be overridden.
        h.policy.sleepDecisionOverride = ControlDecision(chargingEnabled: false, adapterEnabled: false,
                                                         preventIdleSleep: true, mode: .discharging, message: "")
        engine.systemWillSleep()
        XCTAssertEqual(h.policy.sleepDecisionCount, 1)
        XCTAssertTrue(h.hardware.adapter)
        XCTAssertFalse(h.hardware.charging)
        XCTAssertTrue(h.hardware.writes.contains(.adapter(true)))
        XCTAssertFalse(h.assertion.isHeld, "assertion released before sleep")
        XCTAssertEqual(h.persistence.loadState().appliedAdapterEnabled, true, "state saved before sleep")
    }

    func testWakeForcesReapplyAndReevaluates() {
        let engine = h.start()
        h.hardware.clearWrites()
        let evaluations = h.policy.evaluateCount
        engine.systemDidWake()
        XCTAssertEqual(h.policy.evaluateCount, evaluations + 1)
        XCTAssertEqual(h.hardware.writes, [.adapter(true), .charging(true)])
        XCTAssertTrue(h.logs.contains("system woke"))
    }

    func testPowerAssertionFollowsTheDecision() {
        let engine = h.start()
        XCTAssertFalse(h.assertion.isHeld)
        h.policy.decision.preventIdleSleep = true
        engine.evaluate(.timer)
        XCTAssertTrue(h.assertion.isHeld)
        XCTAssertTrue(engine.status.sleepPrevented)
        engine.evaluate(.timer)
        XCTAssertEqual(h.assertion.acquireCount, 1)
        h.policy.decision.preventIdleSleep = false
        engine.evaluate(.timer)
        XCTAssertFalse(h.assertion.isHeld)
        XCTAssertEqual(h.assertion.releaseCount, 1)
    }

    // MARK: Schedules

    func testDueSchedulesRunAsCommands() throws {
        let engine = h.start()
        h.policy.dueEntries = [
            ScheduleEntry(hour: 8, minute: 0, action: .setLimit, value: 90, name: "Morning"),
            ScheduleEntry(hour: 8, minute: 0, action: .pauseCharging, value: 30),
            ScheduleEntry(hour: 8, minute: 0, action: .topUp),
        ]
        engine.evaluate(.timer)
        let commands = h.policy.appliedCommands.map { "\($0.command.rawValue):\($0.value.map(String.init) ?? "-")" }
        XCTAssertEqual(commands, ["setLimit:90", "pauseCharging:30", "startTopUp:-"])
        XCTAssertEqual(engine.status.config.chargeLimit, 90)
        XCTAssertTrue(engine.status.state.topUpActive)
        XCTAssertEqual(h.persistence.loadConfig().chargeLimit, 90, "config change from a schedule is saved")
        XCTAssertTrue(h.logs.contains("event: Schedule fired: Morning"))
    }

    func testScheduleActionsMapToCommands() {
        let expected: [ScheduleActionKind: HelperCommand] = [
            .setLimit: .setLimit, .topUp: .startTopUp, .discharge: .startDischarge,
            .startCalibration: .startCalibration, .enableControl: .enableControl,
            .disableControl: .disableControl, .pauseCharging: .pauseCharging, .resumeCharging: .resumeCharging,
        ]
        for action in ScheduleActionKind.allCases {
            let mapped = ScheduleCommands.command(for: ScheduleEntry(action: action, value: 42))
            XCTAssertEqual(mapped.command, expected[action], "\(action)")
            XCTAssertEqual(mapped.value, action.usesValue ? 42 : nil, "\(action)")
        }
        XCTAssertEqual(ScheduleCommands.displayName(for: ScheduleEntry(hour: 7, minute: 5, action: .topUp)),
                       "Top Up to 100% at 07:05")
    }

    // MARK: Low Power Mode

    func testLowPowerModeChangesOnlyWhenDifferentAndIsRateLimited() {
        var config = ChargeConfig()
        config.lowPowerMode = .alwaysOn
        h.policy.lowPowerTarget = true
        h.lowPower.enabled = false
        let engine = h.start(config: config)
        XCTAssertEqual(h.lowPower.setCalls, [true])
        XCTAssertEqual(engine.status.lowPowerModeEnabled, true)
        XCTAssertEqual(engine.status.state.appliedLowPowerMode, true)

        engine.evaluate(.timer)
        XCTAssertEqual(h.lowPower.setCalls, [true], "already in the target state")
        XCTAssertEqual(h.lowPower.scopes, [.all], "'always on' sets both power sources")

        // Turned off elsewhere (System Settings), and our setting does not stick: retried
        // only after the retry interval.
        h.lowPower.perSource = LowPowerModeSettings(battery: false, ac: false)
        h.lowPower.enabled = false
        h.lowPower.setTakesEffect = false
        engine.evaluate(.timer)
        XCTAssertEqual(h.lowPower.setCalls, [true, true])
        h.clock.advance(by: 60)
        engine.evaluate(.timer)
        XCTAssertEqual(h.lowPower.setCalls.count, 2)
        h.clock.advance(by: LowPowerModeManager.retryInterval)
        engine.evaluate(.timer)
        XCTAssertEqual(h.lowPower.setCalls.count, 3)
    }

    func testLowPowerModeErrorsSurfaceInStatus() {
        var config = ChargeConfig()
        config.lowPowerMode = .alwaysOff
        h.policy.lowPowerTarget = false
        h.lowPower.enabled = true
        h.lowPower.setError = FakeError(message: "pmset failed")
        let engine = h.start(config: config)
        XCTAssertTrue(engine.status.lastError?.contains("pmset failed") ?? false)
    }

    func testLowPowerModeIsNeverChangedInDryRunOrWhenUnmanaged() {
        var config = ChargeConfig()
        config.lowPowerMode = .alwaysOn
        h.policy.lowPowerTarget = true
        let engine = h.start(config: config, dryRun: true)
        engine.evaluate(.timer)
        XCTAssertEqual(h.lowPower.setCalls, [])
        XCTAssertTrue(h.logs.contains("[dry-run] would run /usr/bin/pmset -a lowpowermode 1"))

        var unmanaged = engine.status.config
        unmanaged.lowPowerMode = .unmanaged
        XCTAssertTrue(engine.handle(.set(unmanaged)).ok)
        XCTAssertEqual(h.lowPower.setCalls, [])
    }

    // MARK: Requests

    func testSetConfigValidatesPersistsAndRoutesLimitThroughController() throws {
        let engine = h.start()
        var config = ChargeConfig()
        config.chargeLimit = 5
        config.sailingRange = 99
        config.maxTemperatureC = 80
        let response = engine.handle(.set(config))
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.status?.config.chargeLimit, CGConstants.minimumChargeLimit)
        XCTAssertEqual(response.status?.config.sailingRange, 20)
        XCTAssertEqual(response.status?.config.maxTemperatureC, 50)
        XCTAssertEqual(h.policy.appliedCommands.map(\.command), [.setLimit])
        XCTAssertEqual(h.policy.appliedCommands.first?.value, CGConstants.minimumChargeLimit)
        XCTAssertEqual(h.persistence.loadConfig().chargeLimit, CGConstants.minimumChargeLimit)
        XCTAssertTrue(h.logs.contains("config updated: chargeLimit, maxTemperatureC, sailingRange"))
    }

    func testSetConfigDisablingControlRoutesThroughController() {
        let engine = h.start()
        var config = engine.status.config
        config.controlEnabled = false
        XCTAssertTrue(engine.handle(.set(config)).ok)
        XCTAssertEqual(h.policy.appliedCommands.map(\.command), [.disableControl])
        XCTAssertFalse(engine.status.config.controlEnabled)
    }

    func testCommandsAreValidatedAndRejectionsReported() {
        let engine = h.start()
        let missing = engine.handle(.run(.setLimit))
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missing.error?.contains("needs a value") ?? false)

        XCTAssertTrue(engine.handle(.run(.setLimit, value: 250)).ok)
        XCTAssertEqual(h.policy.appliedCommands.last?.value, 100, "values are clamped at the boundary")

        h.policy.commandResult = { _ in CommandResult(ok: false, message: "Discharge needs a connected adapter") }
        let rejected = engine.handle(.run(.startDischarge))
        XCTAssertFalse(rejected.ok)
        XCTAssertEqual(rejected.error, "Discharge needs a connected adapter")

        let noCommand = engine.handle(HelperRequest(kind: .command))
        XCTAssertFalse(noCommand.ok)
    }

    func testResetDefaultsRestoresHardwareAndConfig() {
        var config = ChargeConfig()
        config.chargeLimit = 60
        var state = ControllerState()
        state.topUpActive = true
        state.lastCalibrationDate = Date(timeIntervalSince1970: 1_700_000_000)
        let engine = h.start(config: config, state: state)
        let response = engine.handle(HelperRequest(kind: .resetDefaults))
        XCTAssertTrue(response.ok)
        XCTAssertEqual(h.hardware.restoreDefaultsCount, 1)
        XCTAssertEqual(response.status?.config, ChargeConfig())
        XCTAssertEqual(response.status?.state.topUpActive, false)
        XCTAssertEqual(response.status?.state.lastCalibrationDate, state.lastCalibrationDate)
        XCTAssertEqual(h.persistence.loadConfig(), ChargeConfig())
    }

    func testStateIsPersistedWhenItChanges() {
        let engine = h.start()
        XCTAssertEqual(h.persistence.loadState().appliedChargingEnabled, true)
        XCTAssertTrue(engine.handle(.run(.startTopUp)).ok)
        XCTAssertTrue(h.persistence.loadState().topUpActive)
    }

    // MARK: History & health

    func testHistoryIsSampledEveryTwoMinutes() {
        let engine = h.start()
        engine.evaluate(.timer)
        h.clock.advance(by: 60)
        engine.evaluate(.timer)
        XCTAssertEqual(h.persistence.history.samples(since: .distantPast).count, 1)
        h.clock.advance(by: 61)
        engine.evaluate(.timer)
        let samples = h.persistence.history.samples(since: .distantPast)
        XCTAssertEqual(samples.count, 2)
        XCTAssertEqual(samples.last?.percent, 70)
        XCTAssertEqual(samples.last?.mode, .charging)

        let response = engine.handle(.history(hours: 1))
        XCTAssertEqual(response.history?.count, 2)
    }

    func testHistoryCanBeDisabled() {
        var config = ChargeConfig()
        config.historyEnabled = false
        h.start(config: config)
        XCTAssertEqual(h.persistence.history.samples(since: .distantPast).count, 0)
    }

    func testHealthIsLoggedOncePerDay() throws {
        let engine = h.start()
        h.clock.advance(by: 3600)
        engine.evaluate(.timer)
        h.clock.advance(by: 24 * 3600)
        engine.evaluate(.timer)
        let text = try String(contentsOfFile: h.dir.paths.healthLogPath, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.first.map(String.init), HealthLog.header)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[1].hasSuffix(",125,6283,6249,100.5"))
    }
}

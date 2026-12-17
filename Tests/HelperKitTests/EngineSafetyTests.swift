import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// Control-loop safety: other tools changing the keys, sleep / dark wake, shutdown
/// failures, time zones and reads that must not wait for the control queue.
final class EngineSafetyTests: XCTestCase {
    private var h: EngineHarness!

    private let discharging = ControlDecision(chargingEnabled: false, adapterEnabled: false, led: .orangeBlinkSlow,
                                              preventIdleSleep: true, mode: .discharging, message: "Discharging to 80%")
    private let sleepSafe = ControlDecision(chargingEnabled: false, adapterEnabled: true, led: .off,
                                            mode: .discharging, message: "Discharging to 80%")

    override func setUpWithError() throws {
        h = try EngineHarness()
    }

    override func tearDown() {
        h.tearDown()
    }

    // MARK: Other programs changing the keys

    func testTimerCorrectsAnAdapterDisabledElsewhereAndReportsTheConflict() {
        h.conflictingTool = "AlDente"
        let engine = h.start()
        h.hardware.clearWrites()
        h.hardware.adapter = false          // another tool forces a discharge
        engine.evaluate(.timer)
        XCTAssertTrue(h.hardware.adapter)
        XCTAssertEqual(h.hardware.writes, [.adapter(true)])
        let status = engine.status
        XCTAssertTrue(status.adapterEnabled)
        XCTAssertTrue(status.lastError?.contains("Another program changed the adapter input (CHIE) setting") ?? false,
                      status.lastError ?? "nil")
        XCTAssertTrue(status.lastError?.contains("AlDente is running") ?? false)

        h.clock.advance(by: 11 * 60)
        engine.evaluate(.timer)
        XCTAssertNil(engine.status.lastError, "the warning clears once things stay quiet")
    }

    /// Pulling the cable makes the SMC report the adapter input as off: that is not another tool, and no
    /// "AlDente changed it" banner may stay for ten minutes (seen on a real Mac after an unplug).
    func testUnpluggingTheCableIsNotMistakenForAnotherTool() {
        h.conflictingTool = "AlDente"
        let engine = h.start()
        h.clock.advance(by: 60)
        h.battery.current = .preview(percent: 55, charging: false, plugged: false)
        h.hardware.adapter = false           // what the SMC reports with the cable out
        engine.evaluate(.powerSource)
        XCTAssertNil(engine.status.lastError, engine.status.lastError ?? "nil")
        XCTAssertFalse(h.logs.contains("external change detected"))
        XCTAssertFalse(h.logs.contains("read-back mismatch"))

        // Plugged in again: the reading is still unreliable for a moment ...
        h.clock.advance(by: 10)
        h.battery.current = .preview(percent: 55, charging: false, plugged: true)
        h.hardware.adapter = false
        engine.evaluate(.powerSource)
        XCTAssertNil(engine.status.lastError, engine.status.lastError ?? "nil")

        // ... but once it has settled, another program's change is reported again.
        h.clock.advance(by: HelperEngine.plugSettleTime + 1)
        engine.evaluate(.timer)
        h.hardware.adapter = false
        engine.evaluate(.timer)
        XCTAssertTrue(engine.status.lastError?.contains("Another program changed the adapter input") ?? false,
                      engine.status.lastError ?? "nil")
    }

    func testChargingReEnabledElsewhereIsInhibitedAgainAtTheLimit() {
        h.policy.decision = ControlDecision(chargingEnabled: false, mode: .limitReached, message: "Charge limit reached (80%)")
        let engine = h.start()
        h.hardware.charging = true
        engine.evaluate(.timer)
        XCTAssertFalse(h.hardware.charging)
        XCTAssertFalse(engine.status.chargingEnabled)
    }

    func testStatusShowsTheRealHardwareValueWhenAWriteDoesNotStick() {
        h.hardware.chargingReadBackLies = true
        h.policy.decision = ControlDecision(chargingEnabled: false, mode: .limitReached, message: "Charge limit reached (80%)")
        let engine = h.start()
        let status = engine.status
        XCTAssertTrue(status.chargingEnabled, "status shows what the SMC reports, not what was written")
        XCTAssertTrue(status.lastError?.contains("reads on after writing off") ?? false, status.lastError ?? "nil")
        XCTAssertNil(status.state.appliedChargingEnabled)
    }

    func testStartupWarnsAboutARunningConflictingTool() {
        h.conflictingTool = "AlDente"
        h.start()
        XCTAssertTrue(h.logs.contains("AlDente is running"))
    }

    // MARK: Sleep

    func testWillSleepRetriesTheAdapterUntilItIsBackOn() {
        h.policy.decision = discharging
        let engine = h.start()
        XCTAssertFalse(h.hardware.adapter)
        h.hardware.adapterFailuresRemaining = 2   // transient kIOReturnBusy
        engine.systemWillSleep()
        XCTAssertTrue(h.hardware.adapter, "the Mac must not sleep with the adapter disabled")
        XCTAssertNil(engine.status.lastError)
    }

    func testWillSleepTurnsTheAdapterOnBeforeReadingTheBattery() {
        h.policy.decision = discharging
        let engine = h.start()
        let readsBefore = h.battery.readCount
        var readsAtFirstAdapterWrite: Int?
        h.hardware.onAdapterWrite = { [unowned h = h!] _ in
            if readsAtFirstAdapterWrite == nil { readsAtFirstAdapterWrite = h.battery.readCount }
        }
        engine.systemWillSleep()
        XCTAssertEqual(readsAtFirstAdapterWrite, readsBefore)
    }

    func testWillSleepReportsAnAdapterThatCannotBeTurnedBackOn() {
        h.policy.decision = discharging
        let engine = h.start()
        h.hardware.adapterError = FakeError(message: "kIOReturnBusy")
        engine.systemWillSleep()
        XCTAssertFalse(h.hardware.adapter)
        XCTAssertTrue(engine.status.lastError?.contains("Could not turn the power adapter back on before sleep") ?? false,
                      engine.status.lastError ?? "nil")
        XCTAssertTrue(h.logs.contains("could not turn adapter back on"))
        XCTAssertTrue(h.logs.contains("adapter NOT CONFIRMED ON"))
    }

    func testEvaluationsBetweenWillSleepAndWakeStaySleepSafe() {
        h.policy.decision = discharging
        h.policy.sleepDecisionOverride = sleepSafe
        let engine = h.start()
        engine.systemWillSleep()
        let sleepDecisions = h.policy.sleepDecisionCount
        // A timer tick or power-source event that runs after the sleep acknowledgement.
        engine.evaluate(.timer)
        engine.evaluate(.powerSource)
        XCTAssertTrue(h.hardware.adapter, "never re-disable the adapter while going to sleep")
        XCTAssertFalse(h.assertion.isHeld)
        XCTAssertEqual(h.policy.sleepDecisionCount, sleepDecisions + 2)
    }

    func testDarkWakeKeepsTheAdapterOnUntilAFullWake() {
        h.policy.decision = discharging
        h.policy.sleepDecisionOverride = sleepSafe
        let engine = h.start()
        engine.systemWillSleep()
        h.hardware.clearWrites()

        h.powerState.fullWake = false
        engine.systemDidWake()
        XCTAssertTrue(h.hardware.adapter, "no forced discharge in a maintenance wake")
        XCTAssertFalse(h.assertion.isHeld, "no sleep prevention in a maintenance wake")
        XCTAssertEqual(h.hardware.writes, [], "nothing rewritten: the sleep values are still in place")
        XCTAssertTrue(h.logs.contains("dark wake (maintenance)"))
        engine.evaluate(.timer)
        XCTAssertTrue(h.hardware.adapter)

        // Lid opened: the dark wake becomes a full wake without another wake message.
        h.powerState.fullWake = true
        engine.evaluate(.timer)
        XCTAssertFalse(h.hardware.adapter, "discharge resumes on a full wake")
        XCTAssertTrue(h.assertion.isHeld)
        XCTAssertTrue(h.logs.contains("system is fully awake"))
    }

    func testSleepingAgainAfterADarkWakeWritesOnlyDifferences() {
        h.policy.decision = discharging
        h.policy.sleepDecisionOverride = sleepSafe
        let engine = h.start()
        engine.systemWillSleep()
        h.powerState.fullWake = false
        engine.systemDidWake()
        h.hardware.clearWrites()
        engine.systemWillSleep()
        XCTAssertEqual(h.hardware.writes, [], "maintenance cycles do not rewrite the SMC every 15 minutes")
        XCTAssertTrue(h.hardware.adapter)
    }

    func testOrdinarySleepWritesTheAdapterOnce() {
        let engine = h.start()
        h.hardware.clearWrites()
        engine.systemWillSleep()
        XCTAssertEqual(h.hardware.writes.filter { $0 == .adapter(true) }.count, 1)
    }

    func testFullWakeReappliesEverything() {
        h.policy.decision = discharging
        h.policy.sleepDecisionOverride = sleepSafe
        let engine = h.start()
        engine.systemWillSleep()
        h.hardware.clearWrites()
        engine.systemDidWake()
        XCTAssertEqual(h.hardware.writes, [.charging(false), .adapter(false), .led(.orangeBlinkSlow)])
        XCTAssertTrue(h.assertion.isHeld)
    }

    func testDarkWakeCorrectsValuesTheSMCResetWithoutBlamingAnotherTool() {
        h.policy.decision = discharging
        h.policy.sleepDecisionOverride = sleepSafe
        let engine = h.start()
        engine.systemWillSleep()
        h.hardware.charging = true                 // reset while asleep
        h.powerState.fullWake = false
        engine.systemDidWake()
        XCTAssertFalse(h.hardware.charging)
        XCTAssertNil(engine.status.lastError)
    }

    func testMissedWakeNotificationFallsBackToTheWakeState() {
        h.policy.decision = discharging
        h.policy.sleepDecisionOverride = sleepSafe
        let engine = h.start()
        engine.systemWillSleep()
        for _ in 1..<HelperEngine.missedWakeEvaluations {
            engine.evaluate(.timer)
            XCTAssertTrue(h.hardware.adapter)
        }
        engine.evaluate(.timer)
        XCTAssertFalse(h.hardware.adapter, "resumes once the wake state shows a full wake")
        XCTAssertTrue(h.logs.contains("no wake notification"))
    }

    // MARK: Automatically ended discharge / calibration

    func testStalledDischargeIsReportedUntilItExpires() {
        let engine = h.start()
        var stalled = h.policy.decision
        stalled.events = [.dischargeStalled(85)]
        h.policy.decision = stalled
        engine.evaluate(.timer)
        XCTAssertTrue(engine.status.lastError?.contains("Discharge stopped: the battery level stayed at 85%") ?? false,
                      engine.status.lastError ?? "nil")
        h.policy.decision.events = []
        h.clock.advance(by: 30 * 60)
        engine.evaluate(.timer)
        XCTAssertNotNil(engine.status.lastError, "still shown half an hour later")
        h.clock.advance(by: HelperEngine.progressNoticeDuration)
        engine.evaluate(.timer)
        XCTAssertNil(engine.status.lastError)
    }

    func testAutomaticCalibrationCancelClearsWhenANewDischargeStarts() {
        let engine = h.start()
        h.policy.decision.events = [.calibrationCancelled("the battery level stopped dropping at 40%")]
        engine.evaluate(.timer)
        XCTAssertEqual(engine.status.lastError, "Calibration cancelled: the battery level stopped dropping at 40%")
        h.policy.decision.events = []
        var state = ControllerState()
        state.dischargeActive = true
        engine.onQueue { engine.state = state }
        engine.evaluate(.timer)
        XCTAssertNil(engine.status.lastError)
    }

    // MARK: Shutdown

    func testShutdownReportsDefaultsThatCouldNotBeRestored() {
        h.policy.decision = discharging
        let engine = h.start()
        h.hardware.adapterError = FakeError(message: "kIOReturnBusy")
        XCTAssertFalse(engine.shutdown(reason: "SIGTERM"))
        XCTAssertTrue(h.logs.contains("SHUTDOWN WITHOUT macOS DEFAULTS"))
        XCTAssertFalse(h.assertion.isHeld)
    }

    /// A SIGTERM that arrives before the first evaluation still restores the defaults: a
    /// previous instance that crashed may have left the adapter disabled.
    func testShutdownBeforeStartStillRestoresDefaults() {
        let engine = HelperEngine(environment: h.environment(), persistence: h.persistence,
                                  config: ChargeConfig(), state: ControllerState())
        h.hardware.adapter = false
        h.hardware.charging = false
        XCTAssertTrue(engine.shutdown(reason: "SIGTERM"))
        XCTAssertTrue(h.hardware.adapter)
        XCTAssertTrue(h.hardware.charging)
        XCTAssertTrue(h.logs.contains("stopping before the first evaluation"))
        engine.start()
        XCTAssertFalse(engine.isRunning, "a stopped engine never starts")
    }

    func testShutdownRetriesATransientAdapterFailure() {
        h.policy.decision = discharging
        let engine = h.start()
        h.hardware.adapterFailuresRemaining = 3
        XCTAssertTrue(engine.shutdown(reason: "SIGTERM"))
        XCTAssertTrue(h.hardware.adapter)
    }

    // MARK: Time zone

    func testSchedulesUseTheTimeZoneAtEvaluationTime() throws {
        let engine = h.start()
        XCTAssertEqual(h.policy.lastCalendar?.timeZone, TimeZone(identifier: "UTC"))
        h.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        engine.evaluate(.timer)
        XCTAssertEqual(h.policy.lastCalendar?.timeZone.identifier, "Asia/Tokyo")
    }

    /// What the time-zone notification handler does: reset Foundation's cached system zone;
    /// the calendar built for the next evaluation then uses the new zone.
    func testSystemCalendarFollowsASystemTimeZoneChange() throws {
        let saved = ProcessInfo.processInfo.environment["TZ"]
        defer {
            if let saved { setenv("TZ", saved, 1) } else { unsetenv("TZ") }
            NSTimeZone.resetSystemTimeZone()
        }
        for zone in ["Asia/Tokyo", "Europe/Paris"] {
            setenv("TZ", zone, 1)
            NSTimeZone.resetSystemTimeZone()
            XCTAssertEqual(HelperEnvironment.systemCalendar().timeZone.identifier, zone)
        }
    }

    func testTimeZoneChangeIsLogged() {
        let engine = h.start()
        engine.timeZoneDidChange()
        XCTAssertTrue(h.logs.contains("time zone is now"))
    }

    // MARK: Reads off the control queue

    func testStatusAndHistoryDoNotWaitForTheControlQueue() {
        let engine = h.start()
        let release = DispatchSemaphore(value: 0)
        let blocked = DispatchSemaphore(value: 0)
        engine.queue.async {
            blocked.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        blocked.wait()
        defer { release.signal() }
        let started = Date()
        XCTAssertTrue(engine.handle(.status).ok)
        XCTAssertTrue(engine.handle(.history(hours: 1)).ok)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
    }

    func testReadsAreRefusedAfterShutdown() {
        let engine = h.start()
        engine.shutdown(reason: "test")
        XCTAssertEqual(engine.handle(.status).error, "The helper is shutting down")
        XCTAssertEqual(engine.handle(.history(hours: 1)).error, "The helper is shutting down")
    }

    func testReadsBeforeStartAreRefused() {
        let engine = HelperEngine(environment: h.environment(), persistence: h.persistence, config: ChargeConfig(),
                                  state: ControllerState())
        XCTAssertEqual(engine.handle(.status).error, "The helper is not running")
    }

    func testSleepHandlingUnavailableIsReported() {
        let engine = h.start()
        engine.sleepHandlingUnavailable()
        XCTAssertTrue(engine.status.lastError?.contains("Sleep/wake notifications are unavailable") ?? false)
    }
}

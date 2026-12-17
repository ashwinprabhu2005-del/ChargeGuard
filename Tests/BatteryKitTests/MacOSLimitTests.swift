import XCTest
@testable import BatteryKit
import ChargeGuardShared

/// A fake macOS: stored settings plus what PowerUIAgent enforces. Reloading makes the enforced
/// limits follow the stored limit, like the real thing (unless a test says macOS ignores it).
private final class FakeMacOS: MacOSLimitControlling {
    var supported = true
    var storedLimit: Int?
    var storedFeature: Int?
    var active: [Int]? = []
    var reloadTakesEffect = true
    var writeError: Error?
    private(set) var writes: [(limit: StoredChange, feature: StoredChange)] = []
    private(set) var reloads = 0
    private(set) var activeReads = 0

    func isSupported() -> Bool { supported }

    func stored() -> StoredLimit { StoredLimit(limit: storedLimit, featureState: storedFeature) }

    func setStored(limit: StoredChange, featureState: StoredChange) throws {
        if let writeError { throw writeError }
        writes.append((limit, featureState))
        switch limit {
        case .leave: break
        case .remove: storedLimit = nil
        case .set(let value): storedLimit = value
        }
        switch featureState {
        case .leave: break
        case .remove: storedFeature = nil
        case .set(let value): storedFeature = value
        }
    }

    func postReload() {
        reloads += 1
        if reloadTakesEffect { active = storedLimit.map { [$0, $0] } ?? [] }
    }

    func activeLimits() -> [Int]? {
        activeReads += 1
        return active
    }

    var lastLimitWrite: StoredChange? { writes.last?.limit }
}

private struct Boom: Error, LocalizedError {
    var errorDescription: String? { "boom" }
}

final class MacOSLimitTests: XCTestCase {
    private var macOS: FakeMacOS!
    private var dir: URL!
    private var infos: [String] = []
    private var warnings: [String] = []
    private var legacy: LegacyLimitMemory?
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        macOS = FakeMacOS()
        macOS.storedLimit = 100
        macOS.storedFeature = 1
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cg-macoslimit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        infos = []
        warnings = []
        legacy = nil
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private var memoryPath: String { dir.appendingPathComponent("macos-limit.json").path }

    private func manager(dryRun: Bool = false, memory: Bool = true) -> MacOSLimitManager {
        MacOSLimitManager(controller: macOS, memoryPath: memory ? memoryPath : nil, dryRun: dryRun,
                          info: { [unowned self] in infos.append($0) }, warn: { [unowned self] in warnings.append($0) },
                          findLegacy: { [unowned self] in legacy })
    }

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    // MARK: Setting the limit

    func testSetsTheLimitSwitchesTheFeatureOnAndTellsMacOSToReload() {
        macOS.storedFeature = 0
        let m = manager()
        m.update(wanted: 60, now: at(0))
        XCTAssertEqual(macOS.storedLimit, 60)
        XCTAssertEqual(macOS.storedFeature, 1)
        XCTAssertEqual(macOS.reloads, 1)
        XCTAssertFalse(m.status.verified, "not verified until macOS lists it")
        XCTAssertNil(m.problem)

        m.update(wanted: 60, now: at(10))
        XCTAssertTrue(m.status.verified)
        XCTAssertEqual(m.status.wanted, 60)
        XCTAssertEqual(m.status.active, [60, 60])
        XCTAssertTrue(m.status.managed)
        XCTAssertTrue(infos.contains { $0.contains("now enforces the 60%") }, "\(infos)")
    }

    func testTheUsersOwnLimitIsRememberedBeforeTheFirstChange() throws {
        macOS.storedLimit = 90
        macOS.storedFeature = 1
        manager().update(wanted: 60, now: at(0))
        let memory = MacOSLimitMemoryStore(path: memoryPath).load()
        XCTAssertEqual(memory, MacOSLimitMemory(managed: true, originalLimit: 90, originalFeatureState: 1))
    }

    func testNothingIsWrittenAgainWhileMacOSHoldsTheLimit() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(10))
        let writes = macOS.writes.count
        let reads = macOS.activeReads
        for step in stride(from: 20.0, to: 110.0, by: 10) { m.update(wanted: 60, now: at(step)) }
        XCTAssertEqual(macOS.writes.count, writes)
        XCTAssertEqual(macOS.activeReads, reads, "no subprocess on every evaluation")
    }

    func testAChangeMadeBehindItsBackIsHealedAtTheNextCheck() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(10))
        macOS.storedLimit = 80                      // moved in System Settings
        macOS.active = [80, 80]
        m.update(wanted: 60, now: at(10 + MacOSLimitManager.recheckInterval + 1))
        XCTAssertEqual(macOS.storedLimit, 60)
        XCTAssertEqual(macOS.reloads, 2)
    }

    func testANewLimitIsWrittenAtOnce() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(10))
        m.update(wanted: 50, now: at(20))
        XCTAssertEqual(macOS.storedLimit, 50)
        m.update(wanted: 50, now: at(30))
        XCTAssertTrue(m.status.verified)
        XCTAssertEqual(m.status.active, [50, 50])
    }

    func testTopUpLiftsTheLimitAndItComesBack() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(10))
        m.update(wanted: 100, now: at(20))
        XCTAssertEqual(macOS.storedLimit, 100)
        m.update(wanted: 100, now: at(30))
        XCTAssertTrue(m.status.verified, "100% is verified by the absence of a lower limit")
        m.update(wanted: 60, now: at(40))
        XCTAssertEqual(macOS.storedLimit, 60)
    }

    // MARK: Verification

    func testALimitMacOSNeverListsIsReportedAndRetriedLater() {
        macOS.reloadTakesEffect = false
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(30))
        XCTAssertEqual(macOS.reloads, 2, "the reload signal is sent again partway through")
        XCTAssertNil(m.problem)

        // macOS applies a changed limit at its next battery event: five minutes on a 20 W charger. Not an error yet.
        for minutes in [1.0, 2, 5, 9, 14] {
            m.update(wanted: 60, now: at(minutes * 60))
            XCTAssertNil(m.problem, "still pending after \(minutes) min: \(String(describing: m.problem))")
            XCTAssertFalse(m.status.verified)
        }
        XCTAssertEqual(warnings.count, 0)

        m.update(wanted: 60, now: at(MacOSLimitManager.verifyTimeout + 1))
        XCTAssertTrue(m.problem?.contains("hasn't applied the 60%") ?? false, "\(String(describing: m.problem))")
        XCTAssertFalse(m.status.verified)
        XCTAssertEqual(warnings.count, 1)

        let writes = macOS.writes.count
        m.update(wanted: 60, now: at(MacOSLimitManager.verifyTimeout + 100))
        XCTAssertEqual(macOS.writes.count, writes, "no new attempt before the retry interval")
        XCTAssertEqual(warnings.count, 1, "the problem is logged once")

        macOS.reloadTakesEffect = true
        m.update(wanted: 60, now: at(MacOSLimitManager.verifyTimeout + MacOSLimitManager.retryInterval + 2))
        XCTAssertGreaterThan(macOS.writes.count, writes)
        m.update(wanted: 60, now: at(MacOSLimitManager.verifyTimeout + MacOSLimitManager.retryInterval + 12))
        XCTAssertTrue(m.status.verified)
        XCTAssertNil(m.problem)
    }

    /// While macOS recalibrates the gauge it suspends the limit to charge to full: that is not a
    /// limit macOS failed to apply, and the wait starts over when it is done.
    func testALimitSuspendedForARecalibrationIsNotReportedAsMissing() {
        macOS.reloadTakesEffect = false
        let m = manager()
        m.update(wanted: 60, now: at(0))
        for hours in [0.5, 1, 2, 3] {
            m.update(wanted: 60, suspendedByMacOS: true, now: at(hours * 3600))
            XCTAssertNil(m.problem, "suspended after \(hours) h: \(String(describing: m.problem))")
        }
        XCTAssertEqual(warnings.count, 0)
        let end = 3 * 3600 + 60.0
        m.update(wanted: 60, now: at(end + MacOSLimitManager.verifyTimeout - 120))
        XCTAssertNil(m.problem, "macOS gets the full wait again after the recalibration")
        m.update(wanted: 60, now: at(end + MacOSLimitManager.verifyTimeout + 60))
        XCTAssertTrue(m.problem?.contains("hasn't applied the 60%") ?? false, "\(String(describing: m.problem))")
        XCTAssertFalse(m.problem?.contains("battery power instead") ?? true, "nothing switches to battery power")
    }

    /// Every look at the enforced limits runs `pmset`: a limit macOS takes minutes to apply is checked
    /// less often after the first minute, and is still noticed promptly once it is listed.
    func testAPendingLimitIsCheckedLessOftenAfterTheFirstMinute() {
        macOS.reloadTakesEffect = false
        let m = manager()
        m.update(wanted: 60, now: at(0))
        for second in stride(from: 10.0, through: 60, by: 10) { m.update(wanted: 60, now: at(second)) }
        let afterFirstMinute = macOS.activeReads
        for second in stride(from: 70.0, through: 370, by: 10) { m.update(wanted: 60, now: at(second)) }
        XCTAssertLessThanOrEqual(macOS.activeReads - afterFirstMinute, 11,
                                 "\(macOS.activeReads - afterFirstMinute) looks in five minutes")
        XCTAssertNil(m.problem)

        macOS.active = [60, 60]                 // macOS applies it at its next battery event
        for second in stride(from: 380.0, through: 420, by: 10) { m.update(wanted: 60, now: at(second)) }
        XCTAssertTrue(m.status.verified)
        XCTAssertNil(m.problem)
    }

    func testAWriteFailureIsReportedAndBacksOff() {
        macOS.writeError = Boom()
        let m = manager()
        m.update(wanted: 60, now: at(0))
        XCTAssertTrue(m.problem?.contains("boom") ?? false)
        m.update(wanted: 60, now: at(30))
        XCTAssertEqual(warnings.count, 1)
        macOS.writeError = nil
        m.update(wanted: 60, now: at(MacOSLimitManager.retryInterval + 1))
        XCTAssertEqual(macOS.storedLimit, 60)
    }

    func testUnsupportedMacOSIsReportedWhenWantedAndQuietOtherwise() {
        macOS.supported = false
        let m = manager()
        m.update(wanted: 60, now: at(0))
        XCTAssertFalse(m.status.supported)
        XCTAssertNotNil(m.problem)
        XCTAssertTrue(macOS.writes.isEmpty)
        m.update(wanted: nil, now: at(10))
        XCTAssertNil(m.problem)
    }

    func testSupportIsCheckedAgainLater() {
        macOS.supported = false
        let m = manager()
        m.update(wanted: nil, now: at(0))
        macOS.supported = true
        m.update(wanted: nil, now: at(10))
        XCTAssertFalse(m.status.supported, "not asked again straight away")
        m.update(wanted: nil, now: at(MacOSLimitManager.supportRecheckInterval + 1))
        XCTAssertTrue(m.status.supported)
    }

    // MARK: No charger visible to macOS

    /// ChargeGuard's own discharge / pause / heat protection cut the adapter input; macOS then
    /// sees no charger and drops its limit. That is not a failure.
    func testAHiddenChargerIsNotAProblem() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(10))
        XCTAssertTrue(m.status.verified)

        macOS.active = []                                   // macOS dropped it: it sees no charger
        let reads = macOS.activeReads
        let writes = macOS.writes.count
        for step in stride(from: 20.0, through: 400.0, by: 10) {
            m.update(wanted: 60, chargerVisible: false, now: at(step))
        }
        XCTAssertNil(m.problem)
        XCTAssertTrue(m.status.waitingForCharger)
        XCTAssertFalse(m.status.verified)
        XCTAssertTrue(warnings.isEmpty, "\(warnings)")
        XCTAssertEqual(macOS.activeReads, reads, "nothing to verify, so no subprocess")
        XCTAssertEqual(macOS.writes.count, writes, "the stored limit is already right")
    }

    func testTheLimitIsStillWrittenWhileTheChargerIsHidden() {
        let m = manager()
        m.update(wanted: 60, chargerVisible: false, now: at(0))
        XCTAssertEqual(macOS.storedLimit, 60, "macOS reads it when the charger is back")
        XCTAssertEqual(macOS.storedFeature, 1)
        XCTAssertEqual(macOS.reloads, 0, "no reload signal: there is nothing for macOS to apply yet")
        XCTAssertTrue(m.status.waitingForCharger)
        XCTAssertTrue(m.status.managed, "the user's own limit was remembered before the write")
        XCTAssertEqual(m.status.originalLimit, 100)
    }

    func testWhenTheChargerIsBackMacOSIsNudgedAndVerified() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(10))
        macOS.active = []
        macOS.reloadTakesEffect = false                     // macOS only re-engages after the nudge below
        m.update(wanted: 60, chargerVisible: false, now: at(20))
        let reloads = macOS.reloads

        m.update(wanted: 60, chargerVisible: true, now: at(30))      // charger back: check at once
        XCTAssertEqual(macOS.reloads, reloads + 1, "the reload signal is sent again")
        XCTAssertFalse(m.status.waitingForCharger)
        XCTAssertNil(m.problem, "still within the time macOS is given")
        macOS.active = [60, 60]                              // macOS picks it up
        m.update(wanted: 60, chargerVisible: true, now: at(40))
        XCTAssertTrue(m.status.verified)
        XCTAssertNil(m.problem)
    }

    func testAMacOSThatDoesNotComeBackWithTheChargerIsStillReported() {
        macOS.reloadTakesEffect = false
        let m = manager()
        m.update(wanted: 60, chargerVisible: false, now: at(0))
        m.update(wanted: 60, chargerVisible: true, now: at(10))
        m.update(wanted: 60, chargerVisible: true, now: at(10 + MacOSLimitManager.verifyTimeout + 1))
        XCTAssertTrue(m.problem?.contains("hasn't applied") ?? false)
        XCTAssertFalse(m.status.waitingForCharger)
    }

    func testAnEarlierFailureDoesNotSurviveAHiddenCharger() {
        macOS.reloadTakesEffect = false
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(MacOSLimitManager.verifyTimeout + 1))
        XCTAssertNotNil(m.problem)
        m.update(wanted: 60, chargerVisible: false, now: at(MacOSLimitManager.verifyTimeout + 20))
        XCTAssertNil(m.problem)
        macOS.reloadTakesEffect = true
        m.update(wanted: 60, chargerVisible: true, now: at(MacOSLimitManager.verifyTimeout + 30))   // not blocked by the old back-off
        m.update(wanted: 60, chargerVisible: true, now: at(MacOSLimitManager.verifyTimeout + 40))
        XCTAssertTrue(m.status.verified)
    }

    func testRestoringDoesNotNeedAVisibleCharger() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: nil, chargerVisible: false, now: at(10))
        XCTAssertEqual(macOS.storedLimit, 100)
    }

    // MARK: Giving it back

    func testBypassEndingPutsTheUsersLimitBack() {
        macOS.storedLimit = 90
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: 60, now: at(10))
        m.update(wanted: nil, now: at(20))
        XCTAssertEqual(macOS.storedLimit, 90)
        XCTAssertEqual(macOS.storedFeature, 1)
        XCTAssertFalse(m.status.managed)
        XCTAssertEqual(MacOSLimitMemoryStore(path: memoryPath).load(), MacOSLimitMemory(), "nothing owed any more")
        XCTAssertFalse(FileManager.default.fileExists(atPath: memoryPath))
        XCTAssertTrue(infos.contains { $0.contains("restored macOS's Charge Limit to 90%") }, "\(infos)")
    }

    func testKeysThatDidNotExistAreRemovedAgain() {
        macOS.storedLimit = nil
        macOS.storedFeature = nil
        let m = manager()
        m.update(wanted: 60, now: at(0))
        m.update(wanted: nil, now: at(10))
        XCTAssertNil(macOS.storedLimit)
        XCTAssertNil(macOS.storedFeature)
    }

    func testNeverTouchesALimitItDidNotTakeOver() {
        let m = manager()
        m.update(wanted: nil, now: at(0))
        m.update(wanted: nil, now: at(10))
        XCTAssertTrue(macOS.writes.isEmpty)
        XCTAssertEqual(macOS.reloads, 0)
    }

    func testAFailedRestoreIsRetriedAndKeepsTheMemory() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        macOS.writeError = Boom()
        m.update(wanted: nil, now: at(10))
        XCTAssertTrue(m.problem?.contains("restore") ?? false)
        XCTAssertTrue(MacOSLimitMemoryStore(path: memoryPath).load().managed, "the next attempt must still restore")
        macOS.writeError = nil
        m.update(wanted: nil, now: at(10 + MacOSLimitManager.retryInterval + 1))
        XCTAssertEqual(macOS.storedLimit, 100)
        XCTAssertFalse(m.status.managed)
    }

    func testTheMemorySurvivesARestartOfTheHelper() {
        macOS.storedLimit = 85
        manager().update(wanted: 60, now: at(0))
        let restarted = manager()
        restarted.update(wanted: 60, now: at(30))
        XCTAssertEqual(restarted.status.originalLimit, 85, "the original is not replaced by ChargeGuard's own 60%")
        restarted.update(wanted: nil, now: at(40))
        XCTAssertEqual(macOS.storedLimit, 85)
    }

    func testAnExplicitResetRestoresAtOnce() {
        let m = manager()
        m.update(wanted: 60, now: at(0))
        macOS.writeError = Boom()
        m.update(wanted: nil, now: at(10))                       // fails, backs off
        macOS.writeError = nil
        m.restoreOriginal(reason: "reset", now: at(11), force: true)
        XCTAssertEqual(macOS.storedLimit, 100)
    }

    // MARK: Dry run

    func testDryRunOnlyLogs() {
        let m = manager(dryRun: true)
        m.update(wanted: 60, now: at(0))
        XCTAssertTrue(macOS.writes.isEmpty)
        XCTAssertEqual(macOS.reloads, 0)
        XCTAssertTrue(infos.contains { $0.contains("[dry-run] would set macOS's Charge Limit to 60%") }, "\(infos)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: memoryPath))
    }

    // MARK: ChargeGuard 1.2

    func testAnOldNoteFromTheAppIsAdopted() throws {
        let note = dir.appendingPathComponent("native-limit.json")
        try Data(#"{"managed":true,"original":100}"#.utf8).write(to: note)
        legacy = LegacyLimitMemory(original: 100, path: note.path)
        macOS.storedLimit = 80                                    // what the 1.2 app had set
        let m = manager()
        m.update(wanted: 60, now: at(0))
        XCTAssertEqual(m.status.originalLimit, 100, "the user's own limit, not the 80% the old app set")
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path), "the old note is consumed")
        m.update(wanted: nil, now: at(10))
        XCTAssertEqual(macOS.storedLimit, 100)
    }

    func testResetRestoresAnOldNoteEvenIfBypassIsOff() throws {
        let note = dir.appendingPathComponent("native-limit.json")
        try Data(#"{"managed":true,"original":100}"#.utf8).write(to: note)
        legacy = LegacyLimitMemory(original: 100, path: note.path)
        macOS.storedLimit = 80
        manager().restoreOriginal(reason: "removing ChargeGuard", now: at(0), force: true)
        XCTAssertEqual(macOS.storedLimit, 100)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
    }

    func testOldNotesAreFoundInAnyUsersHome() throws {
        let users = dir.appendingPathComponent("Users")
        let folder = users.appendingPathComponent("someone/Library/Application Support/ChargeGuard")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let other = users.appendingPathComponent("other/Library/Application Support/ChargeGuard")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(#"{"managed":false,"original":70}"#.utf8).write(to: other.appendingPathComponent("native-limit.json"))
        XCTAssertNil(LegacyLimitMemory.find(usersDirectory: users.path))

        try Data(#"{"managed":true,"original":90}"#.utf8).write(to: folder.appendingPathComponent("native-limit.json"))
        let found = LegacyLimitMemory.find(usersDirectory: users.path)
        XCTAssertEqual(found?.original, 90)
        XCTAssertTrue(found?.path.hasSuffix("someone/Library/Application Support/ChargeGuard/native-limit.json") ?? false)
        XCTAssertNil(LegacyLimitMemory.find(usersDirectory: users.appendingPathComponent("missing").path))
    }

    // MARK: What the limit should be

    private func config(limit: Int, bypass: Bool = true, control: Bool = true) -> ChargeConfig {
        var c = ChargeConfig()
        c.chargeLimit = limit
        c.bypassMode = bypass
        c.controlEnabled = control
        return c
    }

    private let adapterOnly = HardwareCapabilities(chargingScheme: .adapterOnly, adapterScheme: .chie, hasMagSafeLED: true,
                                                   isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac17,2")
    private let withChargingKey = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .chie, hasMagSafeLED: true,
                                                       isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac17,2")

    func testWantedIsTheChargeLimit() {
        for limit in [20, 50, 60, 80, 95, 99] {
            XCTAssertEqual(MacOSLimitPolicy.wanted(config: config(limit: limit), state: ControllerState(),
                                                   capabilities: adapterOnly), limit)
        }
    }

    func testTopUpAndCalibrationLiftTheLimit() {
        var state = ControllerState()
        state.topUpActive = true
        XCTAssertEqual(MacOSLimitPolicy.wanted(config: config(limit: 60), state: state, capabilities: adapterOnly), 100)
        state.topUpActive = false
        state.calibration = CalibrationState(startedAt: t0, stepStartedAt: t0)
        XCTAssertEqual(MacOSLimitPolicy.wanted(config: config(limit: 60), state: state, capabilities: adapterOnly), 100)
    }

    func testNothingIsWantedWithoutBypass() {
        let state = ControllerState()
        XCTAssertNil(MacOSLimitPolicy.wanted(config: config(limit: 60, bypass: false), state: state, capabilities: adapterOnly))
        XCTAssertNil(MacOSLimitPolicy.wanted(config: config(limit: 60, control: false), state: state, capabilities: adapterOnly))
        XCTAssertNil(MacOSLimitPolicy.wanted(config: config(limit: 100), state: state, capabilities: adapterOnly), "no limit")
        XCTAssertNil(MacOSLimitPolicy.wanted(config: config(limit: 60), state: state, capabilities: withChargingKey),
                     "Macs with a charging key don't need it")
    }

    func testMatching() {
        XCTAssertTrue(MacOSLimitPolicy.matches(60, active: [60, 60]))
        XCTAssertTrue(MacOSLimitPolicy.matches(60, active: [80, 60]))
        XCTAssertFalse(MacOSLimitPolicy.matches(60, active: [80, 80]))
        XCTAssertFalse(MacOSLimitPolicy.matches(60, active: []))
        XCTAssertFalse(MacOSLimitPolicy.matches(60, active: nil))
        XCTAssertTrue(MacOSLimitPolicy.matches(100, active: []))
        XCTAssertTrue(MacOSLimitPolicy.matches(100, active: [100, 100]))
        XCTAssertFalse(MacOSLimitPolicy.matches(100, active: [80]))
        XCTAssertFalse(MacOSLimitPolicy.matches(100, active: nil))
    }

    // MARK: pmset output

    func testListedLimitsAreParsed() {
        let output = """
        Battery level limits:
        (
                {
                Terminated = 0;
                chargeSocLimitDrain = 1;
                chargeSocLimitOwner = 666;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 79;
            },
                {
                Terminated = 0;
                chargeSocLimitOwner = 0;
                chargeSocLimitSoc = 79;
            },
                {
                Terminated = 1;
                chargeSocLimitSoc = 50;
            }
        )
        """
        XCTAssertEqual(SystemChargeLimitParser.limits(fromPMSetOutput: output), [79, 79], "terminated entries don't count")
        XCTAssertEqual(SystemChargeLimitParser.limits(fromPMSetOutput: "No battery level limits set\n"), [])
        XCTAssertNil(SystemChargeLimitParser.limits(fromPMSetOutput: "pmset: unknown option 'battlimit'"))
        XCTAssertEqual(SystemChargeLimitParser.effectiveLimit(fromPMSetOutput: output), 79)
    }
}

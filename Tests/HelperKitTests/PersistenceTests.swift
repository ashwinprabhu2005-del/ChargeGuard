import XCTest
import ChargeGuardShared
@testable import HelperKit

final class PersistenceTests: XCTestCase {
    private var dir: TempDir!
    private var logs: LogCapture!
    private var persistence: HelperPersistence!

    override func setUpWithError() throws {
        dir = try TempDir()
        logs = LogCapture()
        persistence = HelperPersistence(paths: dir.paths, logger: HelperLogger(verbose: true, sink: logs.sink))
    }

    override func tearDown() {
        dir.remove()
    }

    func testConfigRoundtrip() throws {
        var config = ChargeConfig()
        config.chargeLimit = 72
        config.sailingMode = true
        config.ledMode = .chargeAware
        config.lowPowerMode = .onBatteryBelowThreshold
        config.schedules = [ScheduleEntry(weekdays: [2, 6], hour: 22, minute: 30, action: .pauseCharging, value: 90,
                                          name: "Night")]
        try persistence.saveConfig(config)
        XCTAssertEqual(persistence.loadConfig(), config)
    }

    func testUnreadableScheduleEntriesAreLoggedAndTheRestKept() throws {
        var config = ChargeConfig()
        config.schedules = [ScheduleEntry(hour: 7, minute: 0, action: .topUp, name: "Morning")]
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONFileStore<ChargeConfig>.encoder.encode(config))
                                 as? [String: Any])
        var schedules = try XCTUnwrap(json["schedules"] as? [[String: Any]])
        schedules.append(["id": "not-a-uuid", "action": "warpDrive"])
        json["schedules"] = schedules
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: dir.paths.configPath))

        XCTAssertEqual(persistence.loadConfig().schedules.map(\.name), ["Morning"])
        XCTAssertTrue(logs.contains("ignored 1 schedule entry this version cannot read"), logs.lines.joined(separator: "\n"))
    }

    func testStateRoundtripKeepsDatesAndCalibration() throws {
        var state = ControllerState()
        state.dischargeActive = true
        state.calibration = CalibrationState(step: .holdAtFull, startedAt: Date(timeIntervalSince1970: 1_700_000_000.25),
                                             stepStartedAt: Date(timeIntervalSince1970: 1_700_003_600),
                                             holdStartedAt: Date(timeIntervalSince1970: 1_700_003_700))
        state.pauseChargingUntil = Date(timeIntervalSince1970: 1_800_000_123.5)
        state.appliedLED = .green
        state.lastScheduleFire = ["abc": Date(timeIntervalSince1970: 1_700_000_042)]
        try persistence.saveState(state)
        XCTAssertEqual(persistence.loadState(), state)
    }

    func testMissingFilesUseDefaultsWithoutBackups() {
        XCTAssertEqual(persistence.loadConfig(), ChargeConfig())
        XCTAssertEqual(persistence.loadState(), ControllerState())
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.paths.configPath + ".bak"))
        XCTAssertTrue(logs.contains("config.json not found"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.paths.configPath), "defaults are written on first start")
    }

    func testCorruptConfigIsBackedUpAndReplacedByDefaults() throws {
        try Data("{ \"chargeLimit\": ".utf8).write(to: URL(fileURLWithPath: dir.paths.configPath))
        XCTAssertEqual(persistence.loadConfig(), ChargeConfig())
        let backup = try String(contentsOfFile: dir.paths.configPath + ".bak", encoding: .utf8)
        XCTAssertEqual(backup, "{ \"chargeLimit\": ")
        XCTAssertTrue(logs.contains("config.json is corrupt (invalid JSON)"))
        // The defaults were written right away, so the next load is clean.
        XCTAssertEqual(JSONFileStore<ChargeConfig>(path: dir.paths.configPath).load(default: ChargeConfig()).outcome, .loaded)
    }

    func testCorruptStateIsBackedUpAndReplacedByDefaults() throws {
        try Data("[1,2,3]".utf8).write(to: URL(fileURLWithPath: dir.paths.statePath))
        XCTAssertEqual(persistence.loadState(), ControllerState())
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.paths.statePath + ".bak"))
        XCTAssertTrue(logs.contains("state.json is corrupt"))
    }

    func testEmptyFileCountsAsCorrupt() throws {
        FileManager.default.createFile(atPath: dir.paths.statePath, contents: Data())
        let store = JSONFileStore<ControllerState>(path: dir.paths.statePath)
        XCTAssertEqual(store.load(default: ControllerState()).outcome, .recovered(reason: "file is empty"))
    }

    func testLoadedConfigIsClamped() throws {
        try Data(#"{"chargeLimit": 3, "lowPowerThreshold": 400}"#.utf8).write(to: URL(fileURLWithPath: dir.paths.configPath))
        let config = persistence.loadConfig()
        XCTAssertEqual(config.chargeLimit, CGConstants.minimumChargeLimit)
        XCTAssertEqual(config.lowPowerThreshold, 95)
    }

    func testFileAndDirectoryModes() throws {
        let support = dir.path + "/support/nested"
        let paths = HelperPaths(supportDirectory: support, logDirectory: dir.path + "/logs", socketPath: dir.path + "/s.sock")
        let p = HelperPersistence(paths: paths, logger: HelperLogger(verbose: false, sink: { _ in }))
        let oldMask = umask(0o077)   // a restrictive umask must not leak into the modes
        defer { umask(oldMask) }
        try p.prepareDirectories()
        try p.saveConfig(ChargeConfig())
        try p.saveState(ControllerState())
        XCTAssertEqual(try mode(of: support), 0o755)
        XCTAssertEqual(try mode(of: paths.logDirectory), 0o755)
        XCTAssertEqual(try mode(of: paths.configPath), 0o644)
        XCTAssertEqual(try mode(of: paths.statePath), 0o644)
    }

    func testAtomicWriteReplacesContentAndLeavesNoTemporaryFiles() throws {
        let path = dir.file("data.json")
        try AtomicFile.write(Data("one".utf8), to: path)
        try AtomicFile.write(Data("two".utf8), to: path)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "two")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".tmp") }
        XCTAssertEqual(leftovers, [])
    }

    func testAtomicWriteDoesNotFollowASymlinkedTemporaryName() throws {
        // The final path may be replaced, but a pre-existing symlink is never written through.
        let target = dir.file("victim")
        try Data("keep".utf8).write(to: URL(fileURLWithPath: target))
        let link = dir.file("config.json")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        try AtomicFile.write(Data("new".utf8), to: link)
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "keep")
        XCTAssertEqual(try String(contentsOfFile: link, encoding: .utf8), "new")
    }

    private func mode(of path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}

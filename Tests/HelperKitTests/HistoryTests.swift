import XCTest
import ChargeGuardShared
@testable import HelperKit

final class HistoryTests: XCTestCase {
    private var dir: TempDir!
    private var store: HistoryStore!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        dir = try TempDir()
        store = HistoryStore(path: dir.file("history.csv"))
    }

    override func tearDown() {
        dir.remove()
    }

    private func sample(_ secondsAgo: TimeInterval, percent: Int = 50) -> HistorySample {
        HistorySample(time: now.addingTimeInterval(-secondsAgo), percent: percent, hardwarePercent: Double(percent) - 1.5,
                      temperatureC: 30.2, batteryPowerW: -4.25, systemPowerW: 9.5, pluggedIn: false, mode: .onBattery)
    }

    func testAppendCreatesHeaderAndRoundtrips() throws {
        try store.append(sample(60, percent: 61))
        try store.append(sample(0, percent: 60))
        let text = try String(contentsOfFile: store.path, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(HistorySample.csvHeader + "\n"))
        let samples = store.samples(since: .distantPast)
        XCTAssertEqual(samples.map(\.percent), [61, 60])
        XCTAssertEqual(samples.last?.mode, .onBattery)
        XCTAssertEqual(samples.last?.systemPowerW, 9.5)
        XCTAssertEqual(store.lastSampleTime(), now)
    }

    func testPrepareCreatesHeaderOnlyFileOnce() throws {
        try store.prepare()
        try store.append(sample(0))
        try store.prepare()
        XCTAssertEqual(store.samples(since: .distantPast).count, 1)
    }

    func testSamplesSinceFilters() throws {
        for minutes in stride(from: 300, through: 0, by: -60) { try store.append(sample(Double(minutes) * 60)) }
        XCTAssertEqual(store.samples(since: now.addingTimeInterval(-3 * 3600)).count, 4)
    }

    func testTrimRemovesOldAndMalformedLines() throws {
        let day: TimeInterval = 24 * 3600
        try store.append(sample(20 * day, percent: 20))
        try store.append(sample(15 * day, percent: 15))
        try store.append(sample(13 * day, percent: 13))
        try AtomicFile.append(Data("garbage,line\n".utf8), to: store.path)
        try store.append(sample(0, percent: 1))
        let removed = try store.trim(now: now)
        XCTAssertEqual(removed, 3)
        XCTAssertEqual(store.samples(since: .distantPast).map(\.percent), [13, 1])
        let text = try String(contentsOfFile: store.path, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(HistorySample.csvHeader + "\n"))
        XCTAssertFalse(text.contains("garbage"))
    }

    func testTrimWithNothingToRemoveLeavesTheFileAlone() throws {
        try store.append(sample(60))
        let before = try FileManager.default.attributesOfItem(atPath: store.path)[.systemFileNumber] as? NSNumber
        XCTAssertEqual(try store.trim(now: now), 0)
        let after = try FileManager.default.attributesOfItem(atPath: store.path)[.systemFileNumber] as? NSNumber
        XCTAssertEqual(before, after, "no rewrite (same inode)")
    }

    func testMissingFileIsEmpty() throws {
        XCTAssertEqual(store.samples(since: .distantPast).count, 0)
        XCTAssertNil(store.lastSampleTime())
        XCTAssertEqual(try store.trim(now: now), 0)
    }

    func testThinningKeepsNewestAndEvenSpacing() {
        let samples = (0..<1000).map { sample(Double(1000 - $0), percent: $0 % 100) }
        let thinned = HistoryStore.thin(samples, to: 100)
        XCTAssertEqual(thinned.count, 100)
        XCTAssertEqual(thinned.first?.time, samples.first?.time)
        XCTAssertEqual(thinned.last?.time, samples.last?.time)
        XCTAssertEqual(HistoryStore.thin(samples, to: 5000).count, 1000)
    }

    func testHealthLogWritesOnePerDayAndRemembersAcrossRestarts() throws {
        let path = dir.file("health.csv")
        let snapshot = BatterySnapshot.preview()
        let log = HealthLog(path: path)
        XCTAssertTrue(try log.recordIfNeeded(snapshot, now: now, calendar: .utcGregorian))
        XCTAssertFalse(try log.recordIfNeeded(snapshot, now: now.addingTimeInterval(3600), calendar: .utcGregorian))

        let restarted = HealthLog(path: path)
        XCTAssertEqual(restarted.lastLoggedDay, "2027-01-15")
        XCTAssertFalse(try restarted.recordIfNeeded(snapshot, now: now.addingTimeInterval(7200), calendar: .utcGregorian))
        XCTAssertTrue(try restarted.recordIfNeeded(snapshot, now: now.addingTimeInterval(24 * 3600), calendar: .utcGregorian))

        let lines = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, [HealthLog.header, "2027-01-15,125,6283,6249,100.5", "2027-01-16,125,6283,6249,100.5"])
    }

    func testHealthLogSkipsSnapshotsWithoutBattery() throws {
        let log = HealthLog(path: dir.file("health.csv"))
        XCTAssertFalse(try log.recordIfNeeded(BatterySnapshot(), now: now, calendar: .utcGregorian))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.file("health.csv")))
    }
}

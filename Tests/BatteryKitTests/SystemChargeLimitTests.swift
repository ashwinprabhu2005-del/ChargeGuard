import XCTest
@testable import BatteryKit

final class SystemChargeLimitParserTests: XCTestCase {
    /// `pmset -g battlimit` on the target M5 / macOS 26.6.2 (limit back at 100%).
    static let m5Output = """
    Battery level limits:
    (
            {
            Terminated = 0;
            chargeSocLimitDrain = 1;
            chargeSocLimitIsEOC = 1;
            chargeSocLimitNoChargeToFull = 0;
            chargeSocLimitOwner = 413;
            chargeSocLimitReason = manualChargeLimit;
            chargeSocLimitSoc = 100;
        }
    )

    """

    private func parse(_ text: String) -> Int? { SystemChargeLimitParser.effectiveLimit(fromPMSetOutput: text) }

    func testLimitAt100MeansNoLimit() {
        XCTAssertEqual(parse(Self.m5Output), 100)
    }

    func testManualLimitBelow100() {
        XCTAssertEqual(parse(Self.m5Output.replacingOccurrences(of: "chargeSocLimitSoc = 100", with: "chargeSocLimitSoc = 80")), 80)
    }

    func testLowestActiveEntryWinsAndTerminatedEntriesAreIgnored() {
        let text = """
        Battery level limits:
        (
                {
                Terminated = 0;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 90;
            },
                {
                Terminated = 1;
                chargeSocLimitReason = somethingElse;
                chargeSocLimitSoc = 50;
            },
                {
                Terminated = 0;
                chargeSocLimitReason = "optimized charging";
                chargeSocLimitSoc = 85;
            }
        )
        """
        XCTAssertEqual(parse(text), 85)
    }

    func testEmptyListMeansNoLimit() {
        XCTAssertEqual(parse("Battery level limits:\n(\n)\n"), 100)
    }

    func testImplausibleValuesAreIgnored() {
        let text = "Battery level limits:\n(\n {\n Terminated = 0;\n chargeSocLimitSoc = 0;\n },\n {\n chargeSocLimitSoc = 250;\n }\n)\n"
        XCTAssertEqual(parse(text), 100)
    }

    func testUnrecognisedOutputIsUnknown() {
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("pmset: unknown argument battlimit\nusage: pmset <options>"))
        XCTAssertNil(parse("Battery level limits:\n( { this is = not a plist"))
    }
}

final class SystemChargeLimitMonitorTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var output: String?
        func next() -> String? { lock.lock(); value += 1; lock.unlock(); return output }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    func testRefreshesInTheBackgroundAndCaches() {
        let queue = DispatchQueue(label: "test.battlimit")
        let counter = Counter()
        counter.output = SystemChargeLimitParserTests.m5Output.replacingOccurrences(of: "= 100;", with: "= 80;")
        let monitor = SystemChargeLimitMonitor(isAvailable: true, queue: queue, fetch: { counter.next() })
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertNil(monitor.currentLimit(now: t0), "never blocks: nothing known yet")
        queue.sync {}
        XCTAssertEqual(monitor.currentLimit(now: t0.addingTimeInterval(1)), 80)
        XCTAssertEqual(monitor.currentLimit(now: t0.addingTimeInterval(200)), 80)
        queue.sync {}
        XCTAssertEqual(counter.count, 1, "cached within the refresh interval")

        counter.output = SystemChargeLimitParserTests.m5Output
        XCTAssertEqual(monitor.currentLimit(now: t0.addingTimeInterval(SystemChargeLimitMonitor.refreshInterval)), 80)
        queue.sync {}
        XCTAssertEqual(counter.count, 2)
        XCTAssertEqual(monitor.currentLimit(now: t0.addingTimeInterval(SystemChargeLimitMonitor.refreshInterval + 1)), 100)
    }

    func testFailedReadIsUnknown() {
        let queue = DispatchQueue(label: "test.battlimit.fail")
        let monitor = SystemChargeLimitMonitor(isAvailable: true, queue: queue, fetch: { nil })
        _ = monitor.currentLimit()
        queue.sync {}
        XCTAssertNil(monitor.currentLimit())
    }

    func testNotAskedOnOlderMacOS() {
        let counter = Counter()
        let queue = DispatchQueue(label: "test.battlimit.old")
        let monitor = SystemChargeLimitMonitor(isAvailable: false, queue: queue, fetch: { counter.next() })
        XCTAssertNil(monitor.currentLimit())
        queue.sync {}
        XCTAssertEqual(counter.count, 0)
    }

    /// Read-only: `pmset -g battlimit` on the machine running the tests.
    func testLivePMSetOutputParses() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26, "needs macOS 26")
        guard let output = SystemChargeLimitMonitor.runPMSet() else { throw XCTSkip("pmset -g battlimit unavailable") }
        guard output.contains("(") else { throw XCTSkip("no battery level limits on this Mac") }
        let limit = try XCTUnwrap(SystemChargeLimitParser.effectiveLimit(fromPMSetOutput: output))
        XCTAssertTrue((1...100).contains(limit))
    }

    /// Read-only: the lid state of the machine running the tests.
    func testLiveClamshellStateIsReadable() throws {
        let snapshot = BatteryReader.snapshot()
        try XCTSkipUnless(snapshot.hasBattery, "No battery (and probably no lid) in this Mac")
        XCTAssertNotNil(Clamshell.isClosed(), "AppleClamshellState is published on laptops")
        XCTAssertNotNil(snapshot.lidClosed)
    }
}

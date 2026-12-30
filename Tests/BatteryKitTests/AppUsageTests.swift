import XCTest
@testable import BatteryKit

final class AppUsageTests: XCTestCase {
    private typealias CPU = ProcessCPUTimes.Entry
    private typealias GPU = ProcessGPUTimes.Entry
    private let claude = "/Applications/Claude.app"

    private func seconds(_ text: String) -> Double? { ProcessCPUTimes.seconds(fromTime: text.utf8) }

    // MARK: Reading `ps`

    func testParsesPsLinesAndSkipsJunk() {
        let parsed = ProcessCPUTimes.parse(Array("    1   0:23.14\n  419 123:45.50\ngarbage\n    0   9:99.99\n   12   x:yy\n".utf8))
        XCTAssertEqual(parsed.map(\.pid), [1, 419])
        XCTAssertEqual(parsed[0].seconds, 23.14, accuracy: 1e-9)
        XCTAssertEqual(parsed[1].seconds, 7425.5, accuracy: 1e-9)
    }

    func testTimeFormats() throws {
        XCTAssertEqual(try XCTUnwrap(seconds("0:01.50")), 1.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(seconds("0:01.05")), 1.05, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(seconds("1:02:03.50")), 3723.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(seconds("2-01:00:00")), 176_400, accuracy: 1e-9)
        XCTAssertNil(seconds("abc"))
        XCTAssertNil(seconds(""))
        XCTAssertNil(seconds("1.2.3"))
        XCTAssertNil(seconds(String(repeating: "9", count: 40)))
    }

    // MARK: Differences

    func testCPUDifferences() {
        let old: [Int32: CPU] = [1: CPU(seconds: 10), 2: CPU(seconds: 5, started: 7), 3: CPU(seconds: 1, started: 8), 4: CPU(seconds: 9)]
        let new: [Int32: CPU] = [1: CPU(seconds: 10.5),
                                 2: CPU(seconds: 6, started: 99), // reused PID, known by its start time
                                 3: CPU(seconds: 1, started: 8),  // idle
                                 4: CPU(seconds: 0.25),           // reused PID, known by the lower time
                                 5: CPU(seconds: 0.125)]          // new
        XCTAssertEqual(ProcessCPUTimes.used(from: old, to: new), [1: 0.5, 2: 6, 4: 0.25, 5: 0.125])
    }

    func testGPUDifferencesAddUpAProcessesClients() {
        let old: [UInt64: GPU] = [10: GPU(pid: 1, seconds: 5), 11: GPU(pid: 1, seconds: 2), 12: GPU(pid: 2, seconds: 3)]
        let new: [UInt64: GPU] = [10: GPU(pid: 1, seconds: 5.5), 11: GPU(pid: 1, seconds: 2.25),
                                  12: GPU(pid: 2, seconds: 1), // a queue was closed
                                  13: GPU(pid: 3, seconds: 0.5)]
        XCTAssertEqual(ProcessGPUTimes.used(from: old, to: new), [1: 0.75, 3: 0.5])
    }

    func testGPURegistryValues() {
        XCTAssertEqual(ProcessGPUTimes.pid(fromCreator: "pid 419, WindowServer"), 419)
        XCTAssertNil(ProcessGPUTimes.pid(fromCreator: "WindowServer"))
        let usage: [[String: Any]] = [["API": "Metal", "accumulatedGPUTime": NSNumber(value: 1_500_000_000)],
                                      ["API": "Metal", "accumulatedGPUTime": NSNumber(value: 500_000_000)], [:]]
        XCTAssertEqual(ProcessGPUTimes.seconds(fromUsage: usage as CFArray), 2)
        XCTAssertNil(ProcessGPUTimes.seconds(fromUsage: [] as CFArray))
    }

    // MARK: Per app

    func testGroupsHelpersIntoTheirAppAndRanks() {
        let paths: [Int32: String] = [
            1: "/usr/sbin/WindowServer", 2: "\(claude)/Contents/MacOS/Claude",
            3: "\(claude)/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper", 4: "/usr/libexec/tiny",
        ]
        func usage(limit: Int) -> [AppUsage] {
            AppUsageSampler.usage(cpu: [1: 0.2, 2: 0.1, 3: 0.4, 4: 0.0001, 5: 9], gpu: [1: 0.5, 3: 0.1],
                                  elapsed: 2, limit: limit, path: { paths[$0] },
                                  bundle: { EnergyAppAggregator.outermostAppBundle(containing: $0) }, bundleName: { _ in "Claude" })
        }
        XCTAssertEqual(usage(limit: 8), [
            AppUsage(id: "/usr/sbin/WindowServer", name: "WindowServer", cpuPercent: 10, gpuPercent: 25, bundlePath: nil),
            AppUsage(id: claude, name: "Claude", cpuPercent: 25, gpuPercent: 5, bundlePath: claude),
        ])
        XCTAssertEqual(usage(limit: 1).count, 1)
    }

    // MARK: Live

    func testQuickCommand() {
        XCTAssertEqual(QuickCommand.output(of: "/bin/echo", ["a b"], timeout: 2), Array("a b\n".utf8))
        XCTAssertNil(QuickCommand.output(of: "/nonexistent", [], timeout: 2))
        let start = Date()
        XCTAssertNil(QuickCommand.output(of: "/bin/sleep", ["5"], timeout: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2, "a tool that hangs is killed")
    }

    func testReadsOwnAndSystemProcesses() throws {
        var reader = ProcessCPUTimes()
        _ = reader.read()
        let times = try XCTUnwrap(reader.read(), "also once the refused PIDs are remembered")
        XCTAssertNotNil(times[getpid()], "own processes come from the kernel")
        XCTAssertGreaterThan(times[1]?.seconds ?? 0, 0, "launchd belongs to root and comes from ps")

        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let expected = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        XCTAssertEqual(times[getpid()]?.seconds ?? 0, expected, accuracy: 0.1, "ticks are converted to seconds")
    }

    func testLiveSampling() async throws {
        let sampler = AppUsageSampler(kinds: [.cpu, .gpu])
        let first = await sampler.sample(limit: 8)
        XCTAssertNil(first, "the first call only sets the baseline")
        // Something measurable to find: this test process itself.
        let end = Date().addingTimeInterval(0.4)
        var x = 0.0
        while Date() < end { x += sin(x) }
        let sampled = await sampler.sample(limit: 500)
        let second = try XCTUnwrap(sampled)
        let totals = second.map { $0.cpuPercent + $0.gpuPercent }
        XCTAssertEqual(totals, totals.sorted(by: >))
        XCTAssertNotNil(second.first { $0.cpuPercent > 5 }, "x=\(x)")
    }
}

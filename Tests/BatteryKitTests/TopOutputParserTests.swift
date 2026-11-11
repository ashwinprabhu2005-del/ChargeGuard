import XCTest
@testable import BatteryKit

final class TopOutputParserTests: XCTestCase {

    /// Captured from `top -l 2 -s 1 -o power -stats pid,command,power -n 6` on macOS 26
    /// (trailing spaces preserved as top prints them).
    static let fixture = """
    Processes: 703 total, 2 running, 701 sleeping, 3040 threads
    2026/11/11 13:08:36
    Load Avg: 1.92, 3.04, 2.71
    CPU usage: 3.42% user, 8.21% sys, 88.35% idle
    SharedLibs: 703M resident, 166M data, 118M linkedit.
    MemRegions: 209513 total, 3888M resident, 245M private, 1751M shared.
    PhysMem: 14G used (2069M wired, 1946M compressor), 1340M unused.
    VM: 295T vsize, 6144M framework vsize, 0(0) swapins, 0(0) swapouts.
    Networks: packets: 1803242/2104M in, 365930/117M out.
    Disks: 1220197/31G read, 854627/21G written.

    PID    COMMAND          POWER
    62604  top              0.0
    403    WindowServer     0.0
    59870  Claude Helper (R 0.0
    27248  com.apple.WebKit 0.0
    52737  Stats            0.0
    0      kernel_task      0.0
    Processes: 703 total, 5 running, 698 sleeping, 3036 threads
    2026/11/11 13:08:37
    Load Avg: 2.00, 3.04, 2.71
    CPU usage: 1.48% user, 1.67% sys, 96.83% idle
    SharedLibs: 703M resident, 166M data, 118M linkedit.
    MemRegions: 0 total, 0B resident, 245M private, 1751M shared.
    PhysMem: 14G used (2224M wired, 1946M compressor), 1283M unused.
    VM: 295T vsize, 6144M framework vsize, 0(0) swapins, 0(0) swapouts.
    Networks: packets: 1803281/2104M in, 365956/117M out.
    Disks: 1220206/31G read, 854629/21G written.

    PID    COMMAND          POWER
    62604  top              6.0
    403    WindowServer     4.9
    59870  Claude Helper (R 12.5
    27248  com.apple.WebKit 2.5
    52737  Stats            1.5
    0      kernel_task      30.1

    """

    func testParsesOnlyTheLastSample() {
        let rows = TopOutputParser.lastSample(in: Self.fixture)
        XCTAssertEqual(rows.count, 6)
        XCTAssertEqual(rows.first, TopProcess(pid: 62604, command: "top", power: 6.0))
        XCTAssertEqual(rows.map(\.power), [6.0, 4.9, 12.5, 2.5, 1.5, 30.1])
    }

    func testCommandNamesWithSpacesAndDots() {
        let rows = TopOutputParser.lastSample(in: Self.fixture)
        XCTAssertEqual(rows[2], TopProcess(pid: 59870, command: "Claude Helper (R", power: 12.5))
        XCTAssertEqual(rows[3].command, "com.apple.WebKit")
        XCTAssertEqual(rows[5].pid, 0)
    }

    func testCommandsEndingInDigits() {
        XCTAssertEqual(TopOutputParser.parseRow("812    python3          7.25"),
                       TopProcess(pid: 812, command: "python3", power: 7.25))
        XCTAssertEqual(TopOutputParser.parseRow("99 Foo 2 3.0"), TopProcess(pid: 99, command: "Foo 2", power: 3.0))
    }

    func testLocalizedDecimalAndMarkers() {
        XCTAssertEqual(TopOutputParser.parseRow("10 Music 3,5")?.power, 3.5)
        XCTAssertEqual(TopOutputParser.parseRow("10 Music 3.5*")?.power, 3.5)
    }

    func testRejectsMalformedRows() {
        XCTAssertNil(TopOutputParser.parseRow(""))
        XCTAssertNil(TopOutputParser.parseRow("62604"))
        XCTAssertNil(TopOutputParser.parseRow("62604 6.0"))
        XCTAssertNil(TopOutputParser.parseRow("abc top 6.0"))
        XCTAssertNil(TopOutputParser.parseRow("12 top n/a"))
        XCTAssertNil(TopOutputParser.parseRow("-5 top 1.0"))
        XCTAssertNil(TopOutputParser.parseRow("12 top -1.0"))
    }

    func testHeaderDetection() {
        XCTAssertTrue(TopOutputParser.isHeader("PID    COMMAND          POWER"))
        XCTAssertFalse(TopOutputParser.isHeader("PID    COMMAND          %CPU"))
        XCTAssertFalse(TopOutputParser.isHeader("Processes: 703 total"))
    }

    func testEmptyAndHeaderlessInput() {
        XCTAssertEqual(TopOutputParser.lastSample(in: ""), [])
        XCTAssertEqual(TopOutputParser.lastSample(in: "Processes: 1 total\n62604 top 6.0\n"), [],
                       "Rows before any header are ignored")
    }

    func testTruncatedSecondSampleStillParses() {
        // Output cut off by the timeout in the middle of the second table.
        let cut = Self.fixture.components(separatedBy: "52737  Stats            1.5").first ?? ""
        let rows = TopOutputParser.lastSample(in: cut)
        XCTAssertEqual(rows.map(\.pid), [62604, 403, 59870, 27248])
    }

    func testSingleSample() {
        let single = "PID COMMAND POWER\n1 launchd 0.4\n"
        XCTAssertEqual(TopOutputParser.lastSample(in: single), [TopProcess(pid: 1, command: "launchd", power: 0.4)])
    }
}

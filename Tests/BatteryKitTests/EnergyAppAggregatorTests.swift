import XCTest
@testable import BatteryKit

final class EnergyAppAggregatorTests: XCTestCase {

    private struct FakeInspector: ProcessInspecting {
        var paths: [Int32: String] = [:]
        var names: [String: String] = [:]
        var mainExecutables: [String: String] = [:]
        var running: [String: Int32] = [:]

        func executablePath(pid: Int32) -> String? { paths[pid] }
        func displayName(ofBundle bundlePath: String) -> String? { names[bundlePath] }
        func mainExecutablePath(ofBundle bundlePath: String) -> String? { mainExecutables[bundlePath] }
        func pid(runningExecutable path: String) -> Int32? { running[path] }
    }

    private let claude = "/Applications/Claude.app"
    private let xcode = "/Applications/Xcode.app"

    private func inspector() -> FakeInspector {
        FakeInspector(
            paths: [
                100: "\(claude)/Contents/MacOS/Claude",
                101: "\(claude)/Contents/Frameworks/Claude Helper (Renderer).app/Contents/MacOS/Claude Helper (Renderer)",
                102: "\(claude)/Contents/Frameworks/Claude Helper (GPU).app/Contents/MacOS/Claude Helper (GPU)",
                200: "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/Resources/WindowServer",
                300: "\(xcode)/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend",
                400: "/usr/libexec/somedaemonwithaverylongname",
            ],
            names: [claude: "Claude", xcode: "Xcode"],
            mainExecutables: [claude: "\(claude)/Contents/MacOS/Claude", xcode: "\(xcode)/Contents/MacOS/Xcode"],
            running: ["\(xcode)/Contents/MacOS/Xcode": 299]
        )
    }

    private let rows = [
        TopProcess(pid: 101, command: "Claude Helper (R", power: 12.5),
        TopProcess(pid: 100, command: "Claude", power: 1.2),
        TopProcess(pid: 102, command: "Claude Helper (G", power: 3.1),
        TopProcess(pid: 200, command: "WindowServer", power: 4.9),
        TopProcess(pid: 300, command: "swift-frontend", power: 22.0),
        TopProcess(pid: 400, command: "somedaemonwithav", power: 6.0),
        TopProcess(pid: 0, command: "kernel_task", power: 40.0),
        TopProcess(pid: 999, command: "top", power: 6.0),
        TopProcess(pid: 500, command: "ghost", power: 0.4),
    ]

    func testMergesHelpersIntoParentAppAndSorts() {
        let apps = EnergyAppAggregator.aggregate(rows, threshold: 0, limit: 10, excludingPIDs: [999], inspector: inspector())
        XCTAssertEqual(apps.map(\.name), ["Xcode", "Claude", "somedaemonwithaverylongname", "WindowServer", "ghost"])

        let claudeApp = apps[1]
        XCTAssertEqual(claudeApp.pid, 100, "Main app process, not the busiest helper")
        XCTAssertEqual(claudeApp.energyImpact, 16.8)
        XCTAssertEqual(claudeApp.bundlePath, claude)

        let xcodeApp = apps[0]
        XCTAssertEqual(xcodeApp.pid, 299, "Main process found by scanning running processes")
        XCTAssertEqual(xcodeApp.bundlePath, xcode)
    }

    func testStandaloneProcessesUseFullExecutableName() {
        let apps = EnergyAppAggregator.aggregate(rows, threshold: 0, limit: 10, excludingPIDs: [999], inspector: inspector())
        let daemon = apps.first { $0.pid == 400 }
        XCTAssertEqual(daemon?.name, "somedaemonwithaverylongname")
        XCTAssertNil(daemon?.bundlePath)
        let ghost = apps.first { $0.pid == 500 }
        XCTAssertEqual(ghost?.name, "ghost", "No path available: keep top's command name")
    }

    func testExcludesKernelTaskAndOwnSampler() {
        let apps = EnergyAppAggregator.aggregate(rows, threshold: 0, limit: 10, excludingPIDs: [999], inspector: inspector())
        XCTAssertFalse(apps.contains { $0.pid == 0 })
        XCTAssertFalse(apps.contains { $0.pid == 999 })
    }

    func testThresholdAppliesToMergedTotal() {
        // No single Claude process reaches 15, but the app as a whole does (16.8).
        let apps = EnergyAppAggregator.aggregate(rows, threshold: 15, limit: 10, excludingPIDs: [999], inspector: inspector())
        XCTAssertEqual(apps.map(\.name), ["Xcode", "Claude"])
        XCTAssertTrue(apps.allSatisfy { $0.energyImpact >= 15 })
    }

    func testLimit() {
        XCTAssertEqual(EnergyAppAggregator.aggregate(rows, threshold: 0, limit: 2, excludingPIDs: [], inspector: inspector()).count, 2)
        XCTAssertEqual(EnergyAppAggregator.aggregate(rows, threshold: 0, limit: 0, excludingPIDs: [], inspector: inspector()), [])
    }

    func testBundleNameFallsBackToFolderName() {
        var fake = inspector()
        fake.names = [:]
        fake.mainExecutables = [:]
        let apps = EnergyAppAggregator.aggregate([TopProcess(pid: 101, command: "Claude Helper (R", power: 9)],
                                                 threshold: 0, limit: 5, excludingPIDs: [], inspector: fake)
        XCTAssertEqual(apps, [EnergyApp(pid: 101, name: "Claude", energyImpact: 9, bundlePath: claude)])
    }

    func testOutermostAppBundle() {
        XCTAssertEqual(EnergyAppAggregator.outermostAppBundle(
            containing: "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"),
            "/Applications/Claude.app")
        XCTAssertEqual(EnergyAppAggregator.outermostAppBundle(
            containing: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"),
            "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        XCTAssertEqual(EnergyAppAggregator.outermostAppBundle(containing: "/Applications/Utilities/My Tool.APP/Contents/MacOS/x"),
                       "/Applications/Utilities/My Tool.APP")
        XCTAssertNil(EnergyAppAggregator.outermostAppBundle(containing: "/usr/sbin/bluetoothd"))
        XCTAssertNil(EnergyAppAggregator.outermostAppBundle(containing: "/Users/me/backup.app.old/tool"))
        XCTAssertNil(EnergyAppAggregator.outermostAppBundle(containing: "relative/Foo.app/bin"))
        XCTAssertNil(EnergyAppAggregator.outermostAppBundle(containing: "/opt/.app/bin"))
    }
}

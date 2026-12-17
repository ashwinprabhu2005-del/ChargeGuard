import XCTest
@testable import ChargeGuardShared

/// AlDente matters while it runs, or can start again; the helper files a removed AlDente leaves
/// behind change nothing and must not raise a warning.
final class ConflictingToolTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-conflict-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Applications"),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var plist: String { root.appendingPathComponent("com.apphousekitchen.aldente-pro.helper.plist").path }

    private func installed() -> Bool {
        ConflictingTool.isInstalled(helperPlists: [plist],
                                    applicationFolders: [root.appendingPathComponent("Applications").path,
                                                         root.appendingPathComponent("missing").path])
    }

    private func add(app name: String) throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Applications/\(name)"),
                                                withIntermediateDirectories: true)
    }

    func testLeftoverHelperFilesAloneAreNotAnInstalledTool() throws {
        XCTAssertFalse(installed())
        try Data().write(to: URL(fileURLWithPath: plist))
        XCTAssertFalse(installed(), "no app left: nothing can start the helper's charging control")
        try add(app: "Safari.app")
        XCTAssertFalse(installed())
    }

    func testTheAppTogetherWithItsHelperCounts() throws {
        try add(app: "AlDente.app")
        XCTAssertFalse(installed(), "the app without its helper changes nothing yet")
        try Data().write(to: URL(fileURLWithPath: plist))
        XCTAssertTrue(installed())
    }

    func testProcessPathsOfAlDenteAreRecognised() {
        XCTAssertTrue(ConflictingTool.isAlDentePath("/Applications/AlDente.app/Contents/MacOS/AlDente"))
        XCTAssertTrue(ConflictingTool.isAlDentePath("/Library/PrivilegedHelperTools/com.apphousekitchen.aldente-pro.helper"))
        XCTAssertFalse(ConflictingTool.isAlDentePath("/Applications/ChargeGuard.app/Contents/MacOS/ChargeGuard"))
        XCTAssertFalse(ConflictingTool.isAlDentePath("/Library/PrivilegedHelperTools/com.chargeguard.helper"))
    }
}

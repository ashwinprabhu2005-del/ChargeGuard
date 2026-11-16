import XCTest

/// scripts/uninstall-helper.sh against a fake root (see ScriptSandbox).
final class UninstallScriptTests: XCTestCase {
    private var box: ScriptSandbox!

    override func setUpWithError() throws {
        try XCTSkipIf(geteuid() == 0, "script tests never run as root")
        box = try ScriptSandbox()
    }

    override func tearDown() {
        box = nil
    }

    private var installedFiles: [URL] { [box.helperDest, box.plistDest, box.cliDest] }

    func testRestoresAndVerifiesBeforeRemovingAnything() throws {
        try box.installOldHelper()
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 0, result.output)
        for file in installedFiles { XCTAssertFalse(box.exists(file), file.path) }
        XCTAssertTrue(result.output.contains("back under macOS control"), result.output)

        let calls = box.calls
        XCTAssertFalse(calls.contains("RESTORE-WHILE-LOADED"), "\(calls)")
        let bootout = try XCTUnwrap(calls.firstIndex { $0.hasPrefix("launchctl bootout") })
        let restore = try XCTUnwrap(calls.firstIndex(of: "cli restore-defaults --macos-limit"))
        XCTAssertLessThan(bootout, restore)
    }

    func testRestoresEvenWhenTheHelperIsNotRunning() throws {
        // Crash loop, throttled job or a helper that never loaded: SIGTERM restores nothing.
        try box.installOldHelper(running: false)
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(box.calls.contains("cli restore-defaults --macos-limit"))
        for file in installedFiles { XCTAssertFalse(box.exists(file), file.path) }
    }

    func testFailedRestoreRemovesNothingAndRestartsTheHelper() throws {
        try box.installOldHelper()
        box.set("restore_exit", "1")
        let result = try box.run(.uninstall, ["--purge"])
        XCTAssertEqual(result.status, 1, result.output)
        for file in installedFiles { XCTAssertTrue(box.exists(file), file.path) }
        XCTAssertTrue(box.exists(box.logDir), "--purge must not delete the log that explains the failure")
        XCTAssertTrue(box.has("loaded"), "the helper should be managing charging again\n\(result.output)")
        XCTAssertTrue(result.output.contains("Nothing was removed"), result.output)
        XCTAssertFalse(result.output.contains("macOS manages charging again"))
    }

    func testForceRemovesDespiteAFailedRestoreAndSaysSo() throws {
        try box.installOldHelper()
        box.set("restore_exit", "1")
        let result = try box.run(.uninstall, ["--force"])
        XCTAssertEqual(result.status, 0, result.output)
        for file in installedFiles { XCTAssertFalse(box.exists(file), file.path) }
        XCTAssertTrue(result.output.contains("could not be confirmed"), result.output)
        XCTAssertFalse(result.output.contains("back under macOS control"), result.output)
    }

    func testWaitsForASlowHelper() throws {
        try box.installOldHelper()
        box.set("slow_exit_polls", "4")
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertFalse(box.calls.contains("RESTORE-WHILE-LOADED"))
    }

    func testHelperThatNeverUnloadsKeepsEverything() throws {
        try box.installOldHelper()
        box.set("slow_exit_polls", "1000000")
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 1, result.output)
        for file in installedFiles { XCTAssertTrue(box.exists(file), file.path) }
        XCTAssertFalse(box.calls.contains("cli restore-defaults --macos-limit"))
    }

    func testFallsBackToTheInstalledCLI() throws {
        try box.installOldHelper()
        try FileManager.default.removeItem(at: box.resources.appendingPathComponent("chargeguard"))
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(box.calls.contains("cli restore-defaults --macos-limit"))
    }

    func testWithoutAnyRestoreToolNothingIsRemoved() throws {
        try box.installOldHelper()
        try FileManager.default.removeItem(at: box.resources.appendingPathComponent("chargeguard"))
        try FileManager.default.removeItem(at: box.cliDest)
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(box.exists(box.helperDest))
        XCTAssertTrue(result.output.contains("no ChargeGuard command-line tool"), result.output)
    }

    func testUnsignedToolIsNotTrusted() throws {
        try box.installOldHelper()
        try FileManager.default.removeItem(at: box.cliDest)
        try "#!/bin/bash\nexit 0\n".write(to: box.resources.appendingPathComponent("chargeguard"), atomically: true, encoding: .utf8)
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(box.exists(box.helperDest))
    }

    func testLeavesAForeignCLIInPlace() throws {
        try box.installOldHelper()
        try "#!/bin/bash\n# someone else's tool\n".write(to: box.cliDest, atomically: true, encoding: .utf8)
        let result = try box.run(.uninstall)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(box.exists(box.cliDest))
        XCTAssertFalse(box.exists(box.helperDest))
    }
}

import XCTest

/// scripts/install-helper.sh against a fake root (see ScriptSandbox).
final class InstallScriptTests: XCTestCase {
    private var box: ScriptSandbox!

    override func setUpWithError() throws {
        try XCTSkipIf(geteuid() == 0, "script tests never run as root")
        box = try ScriptSandbox()
    }

    override func tearDown() {
        box = nil
    }

    private func install() throws -> ScriptSandbox.Result {
        try box.run(.install, [box.app.path])
    }

    private func plistDictionary(_ url: URL) throws -> NSDictionary {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary)
    }

    /// Resources/com.chargeguard.helper.plist with its paths moved into the sandbox.
    private func expectedPlist() throws -> NSDictionary {
        let reference = try plistDictionary(ScriptSandbox.repoRoot.appendingPathComponent("Resources/com.chargeguard.helper.plist"))
        let expected = try XCTUnwrap(reference.mutableCopy() as? NSMutableDictionary)
        expected["ProgramArguments"] = [box.helperDest.path, "--daemon"]
        expected["StandardOutPath"] = box.logDir.appendingPathComponent("helper.log").path
        expected["StandardErrorPath"] = box.logDir.appendingPathComponent("helper.log").path
        return expected
    }

    func testFreshInstallWritesTheFixedPlistAndWaitsForAnAnswer() throws {
        let result = try install()
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("installed and running"), result.output)
        XCTAssertEqual(try plistDictionary(box.plistDest), try expectedPlist())
        XCTAssertTrue(box.contents(box.helperDest).contains("VERSION=new"))
        XCTAssertTrue(box.contents(box.cliDest).contains("VERSION=new"))

        let calls = box.calls
        // No kickstart -k: RunAtLoad already started the helper; -k would restart it at once.
        XCTAssertFalse(calls.contains { $0.contains("kickstart") }, "\(calls)")
        XCTAssertEqual(calls.filter { $0.hasPrefix("launchctl bootstrap") }.count, 1)
        // The defaults are reset before the new helper is loaded, and the helper is pinged after.
        let restore = try XCTUnwrap(calls.firstIndex(of: "cli restore-defaults"))
        let bootstrap = try XCTUnwrap(calls.firstIndex { $0.hasPrefix("launchctl bootstrap") })
        let ping = try XCTUnwrap(calls.firstIndex(of: "cli status"))
        XCTAssertLessThan(restore, bootstrap)
        XCTAssertLessThan(bootstrap, ping)
    }

    func testBundledPlistIsNotWhatGetsInstalled() throws {
        // A modified bundle cannot add Program / EnvironmentVariables to the root LaunchDaemon.
        let bundled = box.resources.appendingPathComponent("com.chargeguard.helper.plist")
        let tampered = try XCTUnwrap(try plistDictionary(bundled).mutableCopy() as? NSMutableDictionary)
        tampered["Program"] = "/Users/Shared/evil"
        tampered["EnvironmentVariables"] = ["DYLD_INSERT_LIBRARIES": "/Users/Shared/evil.dylib"]
        try PropertyListSerialization.data(fromPropertyList: tampered, format: .xml, options: 0).write(to: bundled)

        let result = try install()
        XCTAssertEqual(result.status, 0, result.output)
        let installed = try plistDictionary(box.plistDest)
        XCTAssertNil(installed["Program"])
        XCTAssertNil(installed["EnvironmentVariables"])
        XCTAssertEqual(installed, try expectedPlist())
    }

    func testReinstallWaitsForTheOldHelperToUnload() throws {
        try box.installOldHelper()
        box.set("slow_exit_polls", "4")   // bootout returns at once; the job is gone ~1 s later
        let result = try install()
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(box.contents(box.helperDest).contains("VERSION=new"))
        let calls = box.calls
        XCTAssertFalse(calls.contains("RESTORE-WHILE-LOADED"), "\(calls)")
        // The first bootstrap succeeds: no "already loaded" failure and retry.
        XCTAssertEqual(calls.filter { $0.hasPrefix("launchctl bootstrap") }.count, 1, "\(calls)")
    }

    func testReinstallChangesNothingWhileTheOldHelperIsStillLoaded() throws {
        try box.installOldHelper()
        box.set("slow_exit_polls", "1000000")   // never unloads within UNLOAD_TIMEOUT
        let result = try install()
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(result.output.contains("did not stop"), result.output)
        XCTAssertTrue(box.contents(box.helperDest).contains("VERSION=old"))
        XCTAssertTrue(box.contents(box.cliDest).contains("VERSION=old"))
        let calls = box.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("launchctl bootstrap") }, "\(calls)")
        XCTAssertFalse(calls.contains("cli restore-defaults"), "\(calls)")
    }

    func testFailureAfterStoppingTheOldHelperStartsItAgain() throws {
        try box.installOldHelper()
        box.set("install_fail")   // writing the new plist fails (disk full)
        let result = try install()
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(box.has("loaded"), "the previously installed helper must be running again\n\(result.output)")
        XCTAssertTrue(result.output.contains("started again"), result.output)
    }

    func testBootstrapFailureLeavesTheMacOSDefaults() throws {
        try box.installOldHelper()
        box.set("bootstrap_failures", "10")
        let result = try install()
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(result.output.contains("launchctl bootstrap failed: Bootstrap failed: 5"), result.output)
        XCTAssertFalse(box.has("loaded"))
        // Once before bootstrapping, and once more by the recovery after the failure.
        let calls = box.calls
        XCTAssertEqual(calls.filter { $0 == "cli restore-defaults" }.count, 2, "\(calls)")
        XCTAssertEqual(calls.last, "cli restore-defaults", "\(calls)")
        XCTAssertTrue(result.output.contains("back at the macOS defaults"), result.output)
    }

    func testBootstrapRetryWaitsInsteadOfSleepingBlindly() throws {
        box.set("bootstrap_failures", "1")
        let result = try install()
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(box.calls.filter { $0.hasPrefix("launchctl bootstrap") }.count, 2)
    }

    func testHelperThatNeverAnswersIsReported() throws {
        box.set("helper_never_answers")
        let result = try install()
        XCTAssertEqual(result.status, 3, result.output)
        XCTAssertTrue(result.output.contains("did not answer"), result.output)
        XCTAssertTrue(box.calls.contains("cli status"))
    }

    func testOversizedLogIsMovedAside() throws {
        try box.installOldHelper()
        let log = box.logDir.appendingPathComponent("helper.log")
        try Data(count: 5 * 1024 * 1024 + 1).write(to: log)
        let result = try install()
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertFalse(box.exists(log))
        XCTAssertTrue(box.exists(box.logDir.appendingPathComponent("helper.log.1")))
    }

    func testUnsignedBundleIsRejectedBeforeTheOldHelperIsStopped() throws {
        try box.installOldHelper()
        try "#!/bin/bash\nexit 0\n".write(to: box.resources.appendingPathComponent("chargeguard-helper"),
                                          atomically: true, encoding: .utf8)
        let result = try install()
        XCTAssertEqual(result.status, 2, result.output)
        XCTAssertTrue(box.has("loaded"))
        XCTAssertFalse(box.calls.contains { $0.hasPrefix("launchctl bootout") })
    }
}

/// The LaunchDaemon definition and the timing constants the scripts depend on.
final class LaunchDaemonPlistTests: XCTestCase {
    private func reference() throws -> [String: Any] {
        let url = ScriptSandbox.repoRoot.appendingPathComponent("Resources/com.chargeguard.helper.plist")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func scriptConstant(_ name: String, in script: String) throws -> Int {
        let text = try String(contentsOf: ScriptSandbox.repoRoot.appendingPathComponent("scripts/\(script)"), encoding: .utf8)
        let line = try XCTUnwrap(text.components(separatedBy: "\n").first { $0.hasPrefix("\(name)=") }, "\(name) in \(script)")
        return try XCTUnwrap(Int(line.dropFirst(name.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: "\""))))
    }

    func testPlistHasOnlyTheExpectedKeys() throws {
        let plist = try reference()
        XCTAssertEqual(Set(plist.keys), ["Label", "ProgramArguments", "RunAtLoad", "KeepAlive", "ThrottleInterval",
                                         "ExitTimeOut", "StandardOutPath", "StandardErrorPath"])
        XCTAssertEqual(plist["Label"] as? String, "com.chargeguard.helper")
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/Library/PrivilegedHelperTools/com.chargeguard.helper", "--daemon"])
    }

    func testExitTimeOutLeavesTimeForTheRestore() throws {
        // launchd's default is 5 s, then SIGKILL, and a SIGKILL skips the restore.
        let exitTimeOut = try XCTUnwrap(try reference()["ExitTimeOut"] as? Int)
        XCTAssertGreaterThanOrEqual(exitTimeOut, 20)
        XCTAssertEqual(try scriptConstant("EXIT_TIMEOUT", in: "install-helper.sh"), exitTimeOut)
        // The scripts must wait longer than launchd does before it kills the helper.
        for script in ["install-helper.sh", "uninstall-helper.sh"] {
            XCTAssertGreaterThanOrEqual(try scriptConstant("UNLOAD_TIMEOUT", in: script), exitTimeOut + 5, script)
        }
    }

    func testBuildScriptSignsRootBinariesWithHardenedRuntime() throws {
        let text = try String(contentsOf: ScriptSandbox.repoRoot.appendingPathComponent("scripts/build_app.sh"), encoding: .utf8)
        for identifier in ["HELPER_ID", "CLI_ID"] {
            XCTAssertTrue(text.contains("--options runtime --identifier \"$\(identifier)\""), identifier)
        }
    }
}

import Foundation
import AppKit
import ChargeGuardShared

// Helper installation / removal and detection of conflicting battery tools.
extension AppModel {
    static let installScriptName = "install-helper.sh"
    static let uninstallScriptName = "uninstall-helper.sh"
    static let unbundledInstallMessage =
        "The helper can only be installed from the app bundle. Build it with scripts/build_app.sh and open build/ChargeGuard.app."

    // MARK: Install

    func installHelperImpl() async -> Bool {
        guard !helperOperationInProgress else { return false }
        guard let script = PrivilegedScriptRunner.bundledScript(named: Self.installScriptName) else {
            reportError(Self.unbundledInstallMessage, autoClearAfter: 20)
            return false
        }
        let rt = runtime
        helperOperationInProgress = true
        rt.expectingHelperDowntime = true
        defer {
            helperOperationInProgress = false
            rt.expectingHelperDowntime = false
        }
        lastError = nil

        let outcome = await PrivilegedScriptRunner.run(
            scriptPath: script, arguments: [Bundle.main.bundlePath],
            prompt: "ChargeGuard wants to install its background helper so it can manage battery charging.")
        switch outcome {
        case .cancelled:
            // The user closed the password dialog: nothing happened, nothing to report.
            return false
        case .failure(let message):
            reportError("Installing the helper failed: \(message)", autoClearAfter: 30)
            await refreshImpl()
            return false
        case .success:
            break
        }

        let reachable = await waitForHelper(reachable: true, timeout: 10)
        await refreshImpl()
        if !reachable {
            reportError("The helper was installed but did not answer within 10 seconds. See \(CGConstants.helperLogPath) for details.",
                        autoClearAfter: 30)
        }
        return reachable
    }

    // MARK: Uninstall

    func uninstallHelperImpl() async -> Bool {
        guard !helperOperationInProgress else { return false }
        guard let script = PrivilegedScriptRunner.bundledScript(named: Self.uninstallScriptName) else {
            reportError("The helper can only be removed from the app bundle (Contents/Resources/uninstall-helper.sh is missing).",
                        autoClearAfter: 20)
            return false
        }
        let rt = runtime
        helperOperationInProgress = true
        rt.expectingHelperDowntime = true
        defer {
            helperOperationInProgress = false
            rt.expectingHelperDowntime = false
        }
        lastError = nil

        // The helper restores macOS defaults (charging + adapter on, LED system) when launchd
        // stops it, so the uninstall script does not need any extra hardware step.
        let outcome = await PrivilegedScriptRunner.run(
            scriptPath: script, arguments: [],
            prompt: "ChargeGuard wants to remove its background helper and restore default charging.")
        switch outcome {
        case .cancelled:
            return false
        case .failure(let message):
            reportError("Removing the helper failed: \(message)", autoClearAfter: 30)
            await refreshImpl()
            return false
        case .success:
            break
        }

        _ = await waitForHelper(reachable: false, timeout: 5)
        helperStatus = nil
        helperConnection = .notInstalled
        rt.consecutiveFailures = 0
        if let local = rt.localCapabilities { capabilities = local }
        await refreshImpl()
        return true
    }

    /// Polls the socket until the helper answers a ping (or stops answering).
    func waitForHelper(reachable: Bool, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let client = HelperClient(timeout: 1)
        while Date() < deadline {
            let answered = (try? await client.sendAsync(.ping)) != nil
            if answered == reachable { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    // MARK: Conflicting tools

    /// AlDente installs a root helper that writes the same SMC keys; both tools would fight
    /// over charging. We only detect and warn — never touch the other tool.
    func checkForConflictingTools(force: Bool = false) {
        let rt = runtime
        let now = Date()
        guard force || now.timeIntervalSince(rt.lastConflictCheck) > 10 else { return }
        rt.lastConflictCheck = now
        let detected = Self.detectConflictingTool()
        if detected != conflictingToolDetected { conflictingToolDetected = detected }
    }

    static func detectConflictingTool() -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: CGConstants.alDenteHelperPlist) || fm.fileExists(atPath: CGConstants.alDenteHelperPlistFree) {
            return true
        }
        return NSWorkspace.shared.runningApplications.contains { app in
            app.bundleIdentifier?.lowercased().contains("aldente") == true
        }
    }
}

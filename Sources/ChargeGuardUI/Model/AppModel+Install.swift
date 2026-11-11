import Foundation
import AppKit
import ChargeGuardShared
import SMCKit

// Helper installation / removal and detection of conflicting battery tools.
extension AppModel {
    static let installScriptName = "install-helper.sh"
    static let uninstallScriptName = "uninstall-helper.sh"
    static let unbundledInstallMessage =
        "The helper can only be installed from the app bundle. Build it with scripts/build_app.sh and open build/ChargeGuard.app."
    /// install-helper.sh: installed, but the helper's socket did not appear within 10 s.
    static let installedButSlowExitCode = 3
    /// UserDefaults key: cdhash of a build for which the user turned off the
    /// "folder your account can change" warning.
    static let writableBundleWarningSuppressedKey = "install.writableWarningSuppressedFor"

    // MARK: Install

    func installHelperImpl() async -> Bool {
        guard !helperOperationInProgress else { return false }
        guard PrivilegedScriptRunner.bundledScript(named: Self.installScriptName) != nil else {
            reportError(Self.unbundledInstallMessage, autoClearAfter: 20)
            return false
        }
        guard let cdhash = preparePrivilegedRun(action: "install the helper") else { return false }
        let rt = runtime
        helperOperationInProgress = true
        rt.expectingHelperDowntime = true
        defer {
            helperOperationInProgress = false
            rt.expectingHelperDowntime = false
        }
        lastError = nil

        let outcome = await PrivilegedScriptRunner.run(
            bundlePath: Bundle.main.bundlePath, cdhash: cdhash, scriptName: Self.installScriptName,
            passStagedBundle: true, arguments: [],
            prompt: "ChargeGuard wants to install its background helper so it can manage battery charging.")
        var startTimeout: TimeInterval = 10
        switch outcome {
        case .cancelled:
            // The user closed the password dialog: nothing happened, nothing to report.
            return false
        case .failure(_, let code) where code == Self.installedButSlowExitCode:
            // Installed; launchd is still starting it. Keep waiting (the UI keeps showing
            // "Installing…" meanwhile) instead of reporting a failure.
            startTimeout = 30
        case .failure(let message, _):
            reportError("Installing the helper failed: \(PrivilegedScriptRunner.conciseMessage(message))", autoClearAfter: 30)
            await refreshImpl()
            return false
        case .success:
            // The script's own AlDente note is covered by `checkForConflictingTools`.
            break
        }

        let reachable = await waitForHelper(reachable: true, timeout: startTimeout)
        await refreshImpl()
        checkForConflictingTools(force: true)
        if !reachable {
            reportError("The helper was installed but isn't answering yet. See \(CGConstants.helperLogPath) for details.",
                        autoClearAfter: 30)
        }
        return reachable
    }

    // MARK: Uninstall

    func uninstallHelperImpl() async -> Bool {
        await uninstallHelper(purgeData: false)
    }

    /// Removes the helper. With `purgeData`, settings, history and logs are deleted too —
    /// but only after reading back that charging and the adapter are enabled again, so the
    /// log survives when something went wrong.
    func uninstallHelper(purgeData: Bool) async -> Bool {
        guard !isPreview else { return true }
        guard !helperOperationInProgress else { return false }
        guard PrivilegedScriptRunner.bundledScript(named: Self.uninstallScriptName) != nil else {
            reportError("The helper can only be removed from the app bundle (Contents/Resources/uninstall-helper.sh is missing).",
                        autoClearAfter: 20)
            return false
        }
        guard let cdhash = preparePrivilegedRun(action: "remove the helper") else { return false }
        let rt = runtime
        helperOperationInProgress = true
        rt.expectingHelperDowntime = true
        defer {
            helperOperationInProgress = false
            rt.expectingHelperDowntime = false
        }
        lastError = nil

        // The helper restores macOS defaults (charging + adapter on, LED system) when launchd
        // stops it; the script then runs `chargeguard restore-defaults` itself, reads the
        // values back, and removes nothing unless they are confirmed (its "failed:" line says
        // what to do next). No bundle argument: the script uses the CLI of the bundle it runs
        // from, which is the root-only staged copy verified against our cdhash.
        let outcome = await PrivilegedScriptRunner.run(
            bundlePath: Bundle.main.bundlePath, cdhash: cdhash, scriptName: Self.uninstallScriptName,
            passStagedBundle: false, arguments: [],
            prompt: "ChargeGuard wants to remove its background helper and restore default charging.")
        switch outcome {
        case .cancelled:
            return false
        case .failure(let message, _):
            reportError("Removing the helper failed: \(PrivilegedScriptRunner.conciseMessage(message))", autoClearAfter: 30)
            await refreshImpl()
            return false
        case .success:
            break
        }

        _ = await waitForHelper(reachable: false, timeout: 5)
        helperStatus = nil
        helperConnection = .notInstalled
        rt.consecutiveFailures = 0
        rt.helperConfig = nil
        if let local = rt.localCapabilities { capabilities = local }

        if purgeData {
            await purgeHelperData(cdhash: cdhash)
        }
        await refreshImpl()
        return true
    }

    /// Second step of "Remove Helper and Data". Administrator rights from the first step are
    /// normally still cached, so this rarely shows a second password prompt.
    private func purgeHelperData(cdhash: String) async {
        let restored = await Task.detached(priority: .userInitiated) { () -> Bool in
            // Read-only: a dry-run ChargingHardware never writes.
            let hardware = ChargingHardware(smc: SMC.shared, dryRun: true)
            return hardware.readChargingEnabled() != false && hardware.readAdapterEnabled() != false
        }.value
        guard restored else {
            reportError("The helper was removed, but charging did not read back as enabled, so its settings and logs were kept for troubleshooting (\(CGConstants.helperLogPath)). Restarting the Mac resets charging.",
                        autoClearAfter: 60)
            return
        }
        let outcome = await PrivilegedScriptRunner.run(
            bundlePath: Bundle.main.bundlePath, cdhash: cdhash, scriptName: Self.uninstallScriptName,
            passStagedBundle: false, arguments: ["--purge"],
            prompt: "ChargeGuard wants to delete its settings, history and logs.")
        if case .failure(let message, _) = outcome {
            reportError("The helper was removed, but deleting its data failed: \(PrivilegedScriptRunner.conciseMessage(message))",
                        autoClearAfter: 30)
        }
        clearPendingEdits()
    }

    /// Checks the bundle before anything runs as administrator. Returns the cdhash to pin, or
    /// nil (after telling the user why) when nothing should run.
    private func preparePrivilegedRun(action: String) -> String? {
        let cdhash: String
        switch BundleIntegrity.verifyRunningApp() {
        case .broken(let reason):
            reportError(reason, autoClearAfter: 60)
            return nil
        case .intact(let hash):
            cdhash = hash
        }
        guard let writable = BundleIntegrity.writableLocation(bundlePath: Bundle.main.bundlePath) else { return cdhash }
        if UserDefaults.standard.string(forKey: Self.writableBundleWarningSuppressedKey) == cdhash { return cdhash }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "ChargeGuard is in a folder your account can change"
        alert.informativeText = """
            To \(action), ChargeGuard runs files from this app as administrator. “\(writable)” can be changed by any program running under your account, and this copy isn't signed with a Developer ID, so macOS can't vouch for where it came from.

            ChargeGuard checks that the files are exactly the ones running now. Continue only if you built or downloaded this copy yourself. For stronger protection, copy it into /Applications as an administrator (for example with “sudo ditto”).
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't warn again for this build"
        NSApp.activate()
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        if alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(cdhash, forKey: Self.writableBundleWarningSuppressedKey)
        }
        return cdhash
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
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) { Self.detectConflict() }.value
            guard let self else { return }
            let detected = found.installed || found.running
            if detected != self.conflictingToolDetected { self.conflictingToolDetected = detected }
            if found.running != self.conflictingToolRunning { self.conflictingToolRunning = found.running }
            if found.plistDate != self.conflictPlistDate { self.conflictPlistDate = found.plistDate }
        }
    }

    struct ConflictScan: Sendable {
        var installed = false
        var running = false
        /// Modification date of the other tool's LaunchDaemon plist.
        var plistDate: Date?
    }

    nonisolated static func detectConflict() -> ConflictScan {
        var scan = ConflictScan()
        let fm = FileManager.default
        for path in [CGConstants.alDenteHelperPlist, CGConstants.alDenteHelperPlistFree] where fm.fileExists(atPath: path) {
            scan.installed = true
            let date = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date
            if let date, date > (scan.plistDate ?? .distantPast) { scan.plistDate = date }
        }
        scan.running = isConflictingProcessRunning()
        return scan
    }

    /// The other tool's app or its root helper is running (process paths are readable for
    /// every process; nothing is signalled or changed).
    nonisolated static func isConflictingProcessRunning() -> Bool {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return false }
        var pids = [Int32](repeating: 0, count: Int(capacity) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(Int(count)) where pid > 0 {
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            let path = String(cString: buffer).lowercased()
            if path.contains("aldente") { return true }
        }
        return false
    }

    /// Kept for callers that only need a yes/no answer.
    nonisolated static func detectConflictingTool() -> Bool {
        let scan = detectConflict()
        return scan.installed || scan.running
    }

    /// The installed-but-not-running note was dismissed for the current plist.
    var conflictNoteDismissed: Bool {
        guard let date = conflictPlistDate, let dismissed = prefs.dismissedConflictNoteForPlistDate else { return false }
        return abs(date.timeIntervalSince1970 - dismissed) < 1
    }

    func dismissConflictNote() {
        guard let date = conflictPlistDate else { return }
        prefs.dismissedConflictNoteForPlistDate = date.timeIntervalSince1970
    }
}

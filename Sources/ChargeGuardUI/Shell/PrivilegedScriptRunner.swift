import Foundation
import Security

/// Runs one of the app bundle's maintenance scripts as root through the standard macOS
/// administrator password prompt (`do shell script … with administrator privileges`).
///
/// The bundle is usually writable by the logged-in user (build/ or a plain copy in
/// /Applications), so the root shell never runs anything straight from it. Instead the root
/// command copies the whole bundle into a fresh root-only folder, checks with `codesign`
/// that the copy is exactly the code that is running right now (its cdhash, which the app
/// read from its own kernel-validated signature and pinned in the command), and only then
/// runs the script from that copy, against that copy. A script or helper swapped while the
/// app is open — even during the password prompt — fails the check and nothing runs.
///
/// What this cannot prove without a Developer ID signature: that the bundle was not
/// modified (and re-signed ad hoc) before the app was launched. `bundleWritableLocation`
/// detects copies that other programs running as the user could have changed, so the app
/// can warn before asking for the password.
enum PrivilegedScriptRunner {
    enum Outcome: Equatable {
        case success(output: String)
        /// The user dismissed the password dialog (AppleScript error -128).
        case cancelled
        /// `code` is the script's exit status (or the AppleScript error number).
        case failure(message: String, code: Int)
    }

    /// AppleScript's "User canceled." error number.
    static let userCancelledError = -128
    /// Exit status of the staging step when the copy does not match the running app.
    static let bundleChangedExitCode = 4

    /// Path of a bundled script in Contents/Resources, or nil when running unbundled
    /// (`swift run` / `.build/debug`), where no scripts are available.
    static func bundledScript(named name: String) -> String? {
        guard let resources = Bundle.main.resourcePath else { return nil }
        let path = (resources as NSString).appendingPathComponent(name)
        return FileManager.default.isReadableFile(atPath: path) ? path : nil
    }

    /// Runs `Contents/Resources/<scriptName>` of `bundlePath` as root (see the type comment).
    /// `passStagedBundle` appends the staged bundle's path as the script's first argument.
    static func run(bundlePath: String, cdhash: String, scriptName: String, passStagedBundle: Bool,
                    arguments: [String], prompt: String) async -> Outcome {
        let command = stagedCommand(bundlePath: bundlePath, cdhash: cdhash, scriptName: scriptName,
                                    passStagedBundle: passStagedBundle, arguments: arguments)
        let source = appleScriptSource(command: command, prompt: prompt)
        return await withCheckedContinuation { continuation in
            // NSAppleScript blocks until the script finishes (including the password dialog,
            // which is presented by the system security agent). Run it on a private serial
            // queue so the UI stays responsive; each NSAppleScript instance is created and used
            // on that one queue only.
            queue.async {
                continuation.resume(returning: execute(source))
            }
        }
    }

    private static let queue = DispatchQueue(label: "com.chargeguard.app.privileged-script", qos: .userInitiated)

    private static func execute(_ source: String) -> Outcome {
        guard let script = NSAppleScript(source: source) else {
            return .failure(message: "Could not prepare the installer script.", code: 0)
        }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let number = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            if number == userCancelledError { return .cancelled }
            let message = (errorInfo[NSAppleScript.errorMessage] as? String)
                ?? (errorInfo[NSAppleScript.errorBriefMessage] as? String)
                ?? "Unknown error (\(number))"
            return .failure(message: message.trimmingCharacters(in: .whitespacesAndNewlines), code: number)
        }
        return .success(output: result.stringValue ?? "")
    }

    // MARK: Command

    /// The root shell command (POSIX sh, one line). See the type comment.
    /// `architecture` selects the slice whose cdhash was pinned (the running one).
    static func stagedCommand(bundlePath: String, cdhash: String, scriptName: String, passStagedBundle: Bool,
                              arguments: [String], architecture: String = BundleIntegrity.runningArchitecture,
                              tempRoot: String = "/private/tmp") -> String {
        let bundleName = "ChargeGuard.app"
        let requirement = "cdhash H\"\(cdhash)\""
        let changed = "ChargeGuard.app changed after it was opened, so nothing was run as administrator. "
            + "Quit ChargeGuard, make sure the copy you use is the one you built or downloaded, and open it again."
        let scriptArgs = (passStagedBundle ? ["\"$d/\(bundleName)\""] : []) + arguments.map(shellQuoted)
        let steps = [
            "set -e",
            "umask 077",
            "d=$(/usr/bin/mktemp -d \(shellQuoted(tempRoot + "/chargeguard-run.XXXXXX")))",
            "trap '/bin/rm -rf \"$d\"' EXIT",
            "/usr/bin/ditto \(shellQuoted(bundlePath)) \"$d/\(bundleName)\"",
            "/usr/sbin/chown -R 0:0 \"$d/\(bundleName)\" 2>/dev/null || true",
            "if ! /usr/bin/codesign --verify --deep --strict --arch \(shellQuoted(architecture)) -R=\(shellQuoted(requirement)) \"$d/\(bundleName)\" 2>/dev/null; then "
                + "printf '%s\\n' \(shellQuoted(changed)) >&2; exit \(bundleChangedExitCode); fi",
            (["/bin/bash", "\"$d/\(bundleName)/Contents/Resources/\(scriptName)\""] + scriptArgs).joined(separator: " "),
        ]
        return steps.joined(separator: "; ")
    }

    static func appleScriptSource(command: String, prompt: String) -> String {
        "do shell script \(appleScriptLiteral(command)) with prompt \(appleScriptLiteral(prompt)) with administrator privileges"
    }

    /// The most useful line of a script's error text: the "… failed: reason" line when there
    /// is one (scripts print progress to stdout, which AppleScript reports when stderr is
    /// empty), otherwise the last non-empty line.
    static func conciseMessage(_ message: String) -> String {
        let lines = message.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let chosen = lines.last(where: { $0.localizedCaseInsensitiveContains("failed:") }) ?? lines.last ?? message
        return chosen.count > 400 ? String(chosen.prefix(400)) + "…" : chosen
    }

    // MARK: Quoting

    /// POSIX single-quote quoting: 'it'\''s' → it's.
    static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// AppleScript string literal: backslashes and double quotes escaped.
    static func appleScriptLiteral(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }
}

/// `csops(2)`: code-signing status of a process, as the kernel sees it (libsystem_kernel;
/// not in the public SDK headers).
@_silgen_name("csops")
private func csops(_ pid: pid_t, _ ops: UInt32, _ useraddr: UnsafeMutableRawPointer?, _ usersize: Int) -> Int32

/// Checks on the app's own bundle before anything runs as administrator.
enum BundleIntegrity {
    enum Verdict: Equatable {
        /// The bundle on disk is intact and identical to the running code.
        case intact(cdhash: String)
        case broken(String)
    }

    /// Validates the running app against its bundle on disk: the signature (strict,
    /// including every sealed resource and nested code) must be valid, and the on-disk code
    /// must be the same code the kernel loaded at launch. Returns that code's cdhash.
    static func verifyRunningApp(bundleURL: URL = Bundle.main.bundleURL) -> Verdict {
        guard let cdhash = runningCDHash() else {
            return .broken("ChargeGuard couldn't read its own code signature, so it won't run anything as administrator.")
        }
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
              SecRequirementCreateWithString("cdhash H\"\(cdhash)\"" as CFString, [], &requirement) == errSecSuccess else {
            return .broken("ChargeGuard couldn't read its own code signature, so it won't run anything as administrator.")
        }
        // The running slice only: the pinned cdhash belongs to it (a universal build has one
        // cdhash per architecture). Resources are sealed by every slice.
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(staticCode, flags, requirement)
        guard status == errSecSuccess else {
            let reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "error \(status)"
            return .broken("ChargeGuard.app was changed after it was opened or is damaged (\(reason)), so nothing was run as administrator. Quit ChargeGuard and open a fresh copy.")
        }
        return .intact(cdhash: cdhash)
    }

    /// The cdhash the kernel validated when this process started (immune to later changes
    /// of the files on disk), as lowercase hex.
    static func runningCDHash() -> String? {
        var buffer = [UInt8](repeating: 0, count: 20)
        let rc = buffer.withUnsafeMutableBytes { csops(getpid(), csOpsCDHash, $0.baseAddress, 20) }
        guard rc == 0, buffer.contains(where: { $0 != 0 }) else { return nil }
        return buffer.map { String(format: "%02x", $0) }.joined()
    }

    /// `codesign --arch` name of the slice this process runs.
    static var runningArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "arm64"
        #endif
    }

    /// `CS_OPS_CDHASH` from <sys/codesign.h>.
    private static let csOpsCDHash: UInt32 = 5

    /// The first path (the bundle, the files that run as root, or a parent folder) that a
    /// non-root process could change, or nil when the copy is protected (owned by root and
    /// not writable by group/others — e.g. installed with `sudo ditto` or a package).
    /// `/Applications` itself is accepted: it is admin-writable by design and macOS guards
    /// the apps inside it.
    static func writableLocation(bundlePath: String, fileManager fm: FileManager = .default) -> String? {
        let bundle = (bundlePath as NSString).standardizingPath
        let resources = (bundle as NSString).appendingPathComponent("Contents/Resources")
        var paths = [bundle, (bundle as NSString).appendingPathComponent("Contents"), resources,
                     (bundle as NSString).appendingPathComponent("Contents/MacOS")]
        for name in ["install-helper.sh", "uninstall-helper.sh", "chargeguard-helper", "chargeguard",
                     "com.chargeguard.helper.plist"] {
            paths.append((resources as NSString).appendingPathComponent(name))
        }
        var parent = (bundle as NSString).deletingLastPathComponent
        while !parent.isEmpty {
            paths.append(parent)
            if parent == "/" { break }
            parent = (parent as NSString).deletingLastPathComponent
        }
        for path in paths {
            guard let attrs = try? fm.attributesOfItem(atPath: path) else { continue }
            let owner = (attrs[.ownerAccountID] as? NSNumber)?.intValue ?? -1
            let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
            if path == "/Applications" && owner == 0 { continue }
            if owner != 0 || mode & 0o022 != 0 { return path }
        }
        return nil
    }
}

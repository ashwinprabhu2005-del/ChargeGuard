import Foundation
import XCTest

/// Runs scripts/install-helper.sh or scripts/uninstall-helper.sh against a fake root in a
/// temporary directory. The scripts' path and tool constants are rewritten to point into the
/// sandbox, and launchctl, codesign, install and id are stub scripts. The real system
/// (/Library, /usr/local, /var/run, launchd, the SMC) is never touched. `assertConfined()`
/// checks this before anything runs.
///
/// The fake launchd is a set of flag files in `state/`:
///   loaded, running                  the job is loaded / the helper answers status requests
///   slow_exit_polls (N)              bootout returns at once, and the job unloads after N polls
///   bootstrap_failures (N)           the next N bootstraps fail
///   helper_never_answers             bootstrap loads the job but the helper never answers
///   install_fail                     installing the plist fails (for example, a full disk)
///   restore_exit (N)                 exit status of `chargeguard restore-defaults`
/// Every launchctl and CLI call is appended to state/calls.log.
///
/// The stubs are written once per test process and find the sandbox through the
/// CG_FAKE_STATE environment variable: macOS checks every new executable file on its first
/// run (about 0.15 s each), so fresh stubs for every test would make the suite slow.
final class ScriptSandbox {
    enum Script: String {
        case install = "install-helper.sh"
        case uninstall = "uninstall-helper.sh"
    }

    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    let base: URL
    let root: URL
    let state: URL
    let app: URL
    var unloadTimeout = 3
    var startTimeout = 2

    var helperDir: URL { root.appendingPathComponent("Library/PrivilegedHelperTools") }
    var helperDest: URL { helperDir.appendingPathComponent("com.chargeguard.helper") }
    var launchdDir: URL { root.appendingPathComponent("Library/LaunchDaemons") }
    var plistDest: URL { launchdDir.appendingPathComponent("com.chargeguard.helper.plist") }
    var cliDir: URL { root.appendingPathComponent("usr/local/bin") }
    var cliDest: URL { cliDir.appendingPathComponent("chargeguard") }
    var supportDir: URL { root.appendingPathComponent("Library/Application Support/ChargeGuard") }
    var logDir: URL { root.appendingPathComponent("Library/Logs/ChargeGuard") }
    var socket: URL { root.appendingPathComponent("var/run/com.chargeguard.helper.sock") }
    var resources: URL { app.appendingPathComponent("Contents/Resources") }

    init() throws {
        let fm = FileManager.default
        base = fm.temporaryDirectory.appendingPathComponent("cg-scripts-\(UUID().uuidString.prefix(8))")
        root = base.appendingPathComponent("root")
        state = base.appendingPathComponent("state")
        app = base.appendingPathComponent("App/ChargeGuard.app")
        for dir in [root, state, base.appendingPathComponent("tmp"), root.appendingPathComponent("var/run"),
                    helperDir, launchdDir, cliDir, app.appendingPathComponent("Contents/Resources")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Self.writeStubsOnce()
        try writeBundle()
    }

    deinit {
        try? FileManager.default.removeItem(at: base)
    }

    // MARK: State

    func set(_ flag: String, _ value: String = "") {
        try? value.write(to: state.appendingPathComponent(flag), atomically: true, encoding: .utf8)
    }

    func has(_ flag: String) -> Bool {
        FileManager.default.fileExists(atPath: state.appendingPathComponent(flag).path)
    }

    var calls: [String] {
        let text = (try? String(contentsOf: state.appendingPathComponent("calls.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func contents(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    /// A previously installed, running helper (old version) with its plist and CLI.
    func installOldHelper(running: Bool = true) throws {
        try Self.writeExecutable(fakeBinary(identifier: "com.chargeguard.helper", version: "old"), to: helperDest)
        try FileManager.default.copyItem(at: ScriptSandbox.repoRoot.appendingPathComponent("Resources/com.chargeguard.helper.plist"),
                                         to: plistDest)
        try Self.writeExecutable(fakeCLI(version: "old"), to: cliDest)
        try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        try "log\n".write(to: logDir.appendingPathComponent("helper.log"), atomically: true, encoding: .utf8)
        if running {
            set("loaded")
            set("running")
        }
    }

    // MARK: Running

    struct Result {
        let status: Int32
        let output: String
    }

    func run(_ script: Script, _ arguments: [String] = []) throws -> Result {
        let scriptURL = resources.appendingPathComponent(script.rawValue)
        try preparedScript(script).write(to: scriptURL, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [scriptURL.path] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": base.path, "LANG": "en_US.UTF-8",
                               "CG_FAKE_STATE": state.path]
        process.currentDirectoryURL = base
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    /// The script with every system path and tool redirected into the sandbox.
    func preparedScript(_ script: Script) throws -> String {
        let source = try String(contentsOf: ScriptSandbox.repoRoot.appendingPathComponent("scripts/\(script.rawValue)"),
                                encoding: .utf8)
        let stub = Self.stubDir
        var overrides: [String: String] = [
            "export PATH": "\(stub.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "HELPER_DIR": helperDir.path,
            "LAUNCHD_DIR": launchdDir.path,
            "CLI_DIR": cliDir.path,
            "SUPPORT_DIR": supportDir.path,
            "LOG_DIR": logDir.path,
            "SOCKET": socket.path,
            "TMP_ROOT": base.appendingPathComponent("tmp").path,
            "LAUNCHCTL": stub.appendingPathComponent("launchctl").path,
            "CODESIGN": stub.appendingPathComponent("codesign").path,
            "UNLOAD_TIMEOUT": String(unloadTimeout),
        ]
        if script == .install {
            overrides["INSTALL"] = stub.appendingPathComponent("install").path
            overrides["START_TIMEOUT"] = String(startTimeout)
        }
        let rewritten = try Self.rewrite(source, overrides)
        try Self.assertConfined(rewritten)
        return rewritten
    }

    /// Replaces each `NAME=…` line (at column 0) with `NAME="value"`. Every override must apply.
    static func rewrite(_ source: String, _ overrides: [String: String]) throws -> String {
        var applied = Set<String>()
        let lines = source.components(separatedBy: "\n").map { line -> String in
            for (name, value) in overrides where line.hasPrefix("\(name)=") {
                applied.insert(name)
                return "\(name)=\"\(value)\""
            }
            return line
        }
        let missing = Set(overrides.keys).subtracting(applied)
        if !missing.isEmpty {
            throw NSError(domain: "ScriptSandbox", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "script has no line for \(missing.sorted())"])
        }
        return lines.joined(separator: "\n")
    }

    /// Fails if any non-comment line still refers to a real system location or tool.
    static func assertConfined(_ script: String) throws {
        let forbidden = ["/Library", "/var/run", "/usr/local", "/bin/launchctl", "/usr/bin/codesign", "/usr/bin/install",
                         "\"/tmp", "sudo", "pmset"]
        for line in script.components(separatedBy: "\n") {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("#") { continue }
            for word in forbidden where code.contains(word) {
                // Allowed: lines that were rewritten into the sandbox.
                if code.contains("/cg-scripts-") { continue }
                throw NSError(domain: "ScriptSandbox", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "unconfined line (\(word)): \(code)"])
            }
        }
    }

    // MARK: Stubs

    private static func writeExecutable(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func fakeBinary(identifier: String, version: String) -> String {
        """
        #!/bin/bash
        # SIGNED
        # IDENT=\(identifier)
        # VERSION=\(version)
        exit 0
        """
    }

    func fakeCLI(version: String) -> String {
        """
        #!/bin/bash
        # SIGNED
        # IDENT=com.chargeguard.cli
        # VERSION=\(version)
        S="$CG_FAKE_STATE"
        echo "cli $*" >> "$S/calls.log"
        case "$1" in
            restore-defaults)
                [[ -f "$S/loaded" ]] && echo "RESTORE-WHILE-LOADED" >> "$S/calls.log"
                echo "Charging controls are at the macOS defaults."
                exit "$(cat "$S/restore_exit" 2>/dev/null || echo 0)" ;;
            status)
                [[ -f "$S/running" ]] && exit 0
                exit 3 ;;
            *) exit 2 ;;
        esac
        """
    }

    private func writeBundle() throws {
        try Self.writeExecutable(fakeBinary(identifier: "com.chargeguard.helper", version: "new"),
                            to: resources.appendingPathComponent("chargeguard-helper"))
        try Self.writeExecutable(fakeCLI(version: "new"), to: resources.appendingPathComponent("chargeguard"))
        try FileManager.default.copyItem(at: ScriptSandbox.repoRoot.appendingPathComponent("Resources/com.chargeguard.helper.plist"),
                                         to: resources.appendingPathComponent("com.chargeguard.helper.plist"))
    }

    /// Shared by every sandbox in this test process; removed when the process exits.
    static let stubDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("cg-scripts-stubs-\(ProcessInfo.processInfo.processIdentifier)")
    private static var stubsWritten = false
    private static let stubLock = NSLock()

    private static func writeStubsOnce() throws {
        stubLock.lock(); defer { stubLock.unlock() }
        guard !stubsWritten else { return }
        let stub = stubDir
        try? FileManager.default.removeItem(at: stub)
        try FileManager.default.createDirectory(at: stub, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: ScriptSandbox.stubDir) }

        try Self.writeExecutable("""
            #!/bin/bash
            S="$CG_FAKE_STATE"
            echo "launchctl $*" >> "$S/calls.log"
            unload() { rm -f "$S/loaded" "$S/running" "$S/unload_countdown"; }
            case "$1" in
                print)
                    [[ -f "$S/loaded" ]] || exit 113
                    if [[ -f "$S/unload_countdown" ]]; then
                        n=$(cat "$S/unload_countdown")
                        if (( n <= 0 )); then unload; exit 113; fi
                        echo $((n - 1)) > "$S/unload_countdown"
                    fi
                    echo "state = running"
                    exit 0 ;;
                bootout)
                    [[ -f "$S/loaded" ]] || { echo "Boot-out failed: 3: No such process" >&2; exit 3; }
                    rm -f "$S/running"
                    if [[ -f "$S/slow_exit_polls" ]]; then
                        cp "$S/slow_exit_polls" "$S/unload_countdown"
                        echo "Boot-out failed: 36: Operation now in progress" >&2
                        exit 36
                    fi
                    unload
                    exit 0 ;;
                bootstrap)
                    if [[ -f "$S/loaded" ]]; then echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; fi
                    if [[ -f "$S/bootstrap_failures" ]]; then
                        n=$(cat "$S/bootstrap_failures")
                        if (( n > 0 )); then
                            echo $((n - 1)) > "$S/bootstrap_failures"
                            echo "Bootstrap failed: 5: Input/output error" >&2
                            exit 5
                        fi
                    fi
                    touch "$S/loaded"
                    cp "$3" "$S/bootstrapped.plist"
                    [[ -f "$S/helper_never_answers" ]] || touch "$S/running"
                    exit 0 ;;
                *) exit 0 ;;
            esac
            """, to: stub.appendingPathComponent("launchctl"))

        try Self.writeExecutable("""
            #!/bin/bash
            file="${!#}"
            case "$1" in
                --verify) grep -q '^# SIGNED$' "$file" 2>/dev/null ;;
                --display)
                    id="$(sed -n 's/^# IDENT=//p' "$file" 2>/dev/null)"
                    if [[ -z "$id" ]]; then echo "$file: code object is not signed at all" >&2; exit 1; fi
                    echo "Executable=$file" >&2
                    echo "Identifier=$id" >&2 ;;
                *) exit 1 ;;
            esac
            """, to: stub.appendingPathComponent("codesign"))

        // install(1) without -o/-g (we are not root), and an optional failure for the plist.
        try Self.writeExecutable("""
            #!/bin/bash
            args=()
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    -o|-g) shift 2 ;;
                    *) args+=("$1"); shift ;;
                esac
            done
            last="${args[${#args[@]}-1]}"
            if [[ -f "$CG_FAKE_STATE/install_fail" && "$last" == *.plist ]]; then
                echo "install: $last: No space left on device" >&2
                exit 71
            fi
            exec /usr/bin/install "${args[@]}"
            """, to: stub.appendingPathComponent("install"))

        try Self.writeExecutable("""
            #!/bin/bash
            if [[ "${1:-}" == "-u" ]]; then echo 0; exit 0; fi
            exec /usr/bin/id "$@"
            """, to: stub.appendingPathComponent("id"))
        stubsWritten = true
    }
}

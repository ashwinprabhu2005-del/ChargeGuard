import Foundation

/// Runs one of the app bundle's maintenance scripts as root through the standard macOS
/// administrator password prompt (`do shell script … with administrator privileges`).
///
/// Only scripts shipped inside the app bundle are ever run; the arguments are shell-quoted
/// and the whole command is escaped as an AppleScript string literal.
enum PrivilegedScriptRunner {
    enum Outcome: Equatable {
        case success(output: String)
        /// The user dismissed the password dialog (AppleScript error -128).
        case cancelled
        case failure(String)
    }

    /// AppleScript's "User canceled." error number.
    static let userCancelledError = -128

    /// Path of a bundled script in Contents/Resources, or nil when running unbundled
    /// (`swift run` / `.build/debug`), where no scripts are available.
    static func bundledScript(named name: String) -> String? {
        guard let resources = Bundle.main.resourcePath else { return nil }
        let path = (resources as NSString).appendingPathComponent(name)
        return FileManager.default.isReadableFile(atPath: path) ? path : nil
    }

    static func run(scriptPath: String, arguments: [String], prompt: String) async -> Outcome {
        let source = appleScriptSource(scriptPath: scriptPath, arguments: arguments, prompt: prompt)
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
            return .failure("Could not prepare the installer script.")
        }
        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let number = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            if number == userCancelledError { return .cancelled }
            let message = (errorInfo[NSAppleScript.errorMessage] as? String)
                ?? (errorInfo[NSAppleScript.errorBriefMessage] as? String)
                ?? "Unknown error (\(number))"
            return .failure(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return .success(output: result.stringValue ?? "")
    }

    // MARK: Quoting

    static func appleScriptSource(scriptPath: String, arguments: [String], prompt: String) -> String {
        let command = ([scriptPath] + arguments).map(shellQuoted).joined(separator: " ")
        return "do shell script \(appleScriptLiteral(command)) with prompt \(appleScriptLiteral(prompt)) with administrator privileges"
    }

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

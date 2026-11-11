import Foundation
import ChargeGuardShared

/// Process exit codes. Documented in `chargeguard help` and docs/USER_GUIDE.md — keep in sync.
enum ExitCode: Int32 {
    case success = 0
    /// Unexpected runtime failure (I/O error, malformed reply, …).
    case failure = 1
    /// Invalid command line (unknown command, bad value, missing argument).
    case usage = 2
    /// The helper is not installed, not running or not responding.
    case helperUnavailable = 3
    /// The helper understood the request but refused it (permissions, unsupported hardware,
    /// command not applicable right now).
    case rejected = 4
    /// The AppleSMC could not be opened (only relevant for `smc`).
    case hardwareUnavailable = 5
}

/// Errors surfaced to the user. Each case carries a complete, friendly message.
enum CLIError: Error {
    case usage(String, command: String?)
    case helperUnavailable(String)
    case rejected(String)
    case failure(String)
    case hardwareUnavailable(String)

    var exitCode: ExitCode {
        switch self {
        case .usage: return .usage
        case .helperUnavailable: return .helperUnavailable
        case .rejected: return .rejected
        case .failure: return .failure
        case .hardwareUnavailable: return .hardwareUnavailable
        }
    }

    var message: String {
        switch self {
        case .usage(let m, _), .helperUnavailable(let m), .rejected(let m), .failure(let m),
             .hardwareUnavailable(let m):
            return m
        }
    }

    /// Translates a socket-client error into a user-facing error with guidance.
    init(_ error: HelperClientError) {
        switch error {
        case .notInstalled:
            self = .helperUnavailable(HelperInstallation.unavailableExplanation())
        case .connectionFailed(let reason):
            self = .helperUnavailable(HelperInstallation.unavailableExplanation(reason: "Could not connect to the helper (\(reason))."))
        case .timeout:
            self = .helperUnavailable(HelperInstallation.unavailableExplanation(reason: "The helper did not respond in time."))
        case .protocolError(let detail):
            self = .failure("Unexpected reply from the helper (\(detail)).\n"
                + "The helper and this CLI may be different versions — reinstall the helper from the ChargeGuard app.")
        case .helperError(let message):
            self = .rejected(message)
        }
    }
}

/// Knowledge about the installed helper, used to explain *why* it is unreachable.
enum HelperInstallation {
    static var launchDaemonInstalled: Bool {
        FileManager.default.fileExists(atPath: CGConstants.launchDaemonPlistPath)
    }

    static var helperBinaryInstalled: Bool {
        FileManager.default.fileExists(atPath: CGConstants.helperInstallPath)
    }

    /// Another battery tool's privileged helper is registered with launchd.
    static var conflictingHelperInstalled: Bool {
        FileManager.default.fileExists(atPath: CGConstants.alDenteHelperPlist)
            || FileManager.default.fileExists(atPath: CGConstants.alDenteHelperPlistFree)
    }

    static var socketOverridden: Bool {
        ProcessInfo.processInfo.environment["CHARGEGUARD_SOCKET"] != nil
    }

    /// Multi-line explanation of how to get the helper running.
    static func unavailableExplanation(reason: String? = nil) -> String {
        var lines: [String] = []
        if socketOverridden {
            lines.append(reason ?? "No helper is listening on \(CGConstants.socketPath) (set by CHARGEGUARD_SOCKET).")
            return lines.joined(separator: "\n")
        }
        if launchDaemonInstalled || helperBinaryInstalled {
            lines.append(reason ?? "The ChargeGuard helper is installed but not responding.")
            lines.append("Check its log at \(CGConstants.defaultLogDirectory)/helper.log, or reinstall it:")
            lines.append("open ChargeGuard, go to Settings and choose Reinstall Helper.")
        } else {
            lines.append(reason ?? "The ChargeGuard helper is not installed.")
            lines.append("Charge control needs the helper. To install it, open ChargeGuard.app and")
            lines.append("follow the setup steps (or go to Settings and choose Install Helper).")
        }
        lines.append("Read-only commands such as `chargeguard battery` and `chargeguard smc` work without it.")
        return lines.joined(separator: "\n")
    }
}

import Foundation
import ChargeGuardShared

/// Reads and changes macOS Low Power Mode.
protocol LowPowerModeControlling: AnyObject {
    /// Current effective state, or nil when unknown.
    func isEnabled() -> Bool?
    func setEnabled(_ enabled: Bool) throws
}

struct LowPowerModeError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Live implementation. Reading uses `ProcessInfo.isLowPowerModeEnabled` (system-wide,
/// no subprocess); writing runs `/usr/bin/pmset -a lowpowermode 0|1`, which needs root.
final class PMSetLowPowerMode: LowPowerModeControlling {
    static let pmsetPath = "/usr/bin/pmset"
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    func isEnabled() -> Bool? { ProcessInfo.processInfo.isLowPowerModeEnabled }

    func setEnabled(_ enabled: Bool) throws {
        let arguments = Self.arguments(enabled: enabled)
        let result = try Self.run(Self.pmsetPath, arguments, timeout: timeout)
        guard result.status == 0 else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw LowPowerModeError(message: "pmset exited with status \(result.status)\(detail.isEmpty ? "" : ": \(detail)")")
        }
    }

    static func arguments(enabled: Bool) -> [String] { ["-a", "lowpowermode", enabled ? "1" : "0"] }

    /// Runs a short-lived tool and returns its exit status and combined output. The child is
    /// terminated if it does not finish within `timeout`.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 2)
            throw LowPowerModeError(message: "\(path) did not finish within \(Int(timeout)) s")
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// Decides when to touch Low Power Mode.
///
/// Only acts when the policy is not `.unmanaged` and a battery reading exists; reads the
/// current state first and runs pmset only when it differs from the target. A target that
/// did not stick is retried at most every `retryInterval`, so a failing pmset can never run
/// on every evaluation. In dry-run mode the intended change is only logged.
final class LowPowerModeManager {
    static let retryInterval: TimeInterval = 300

    private let controller: LowPowerModeControlling
    private let dryRun: Bool
    private let logger: HelperLogger
    private var lastAttempt: (target: Bool, at: Date)?

    /// Last observed Low Power Mode state (for `HelperStatus.lowPowerModeEnabled`).
    private(set) var currentState: Bool?
    /// Present while the last pmset attempt failed.
    private(set) var lastError: String?

    init(controller: LowPowerModeControlling, dryRun: Bool, logger: HelperLogger) {
        self.controller = controller
        self.dryRun = dryRun
        self.logger = logger
    }

    func update(config: ChargeConfig, reading: BatteryReading?, policy: ChargePolicy, state: inout ControllerState,
                now: Date) {
        currentState = controller.isEnabled()
        guard config.lowPowerMode != .unmanaged, let reading,
              let target = policy.lowPowerModeTarget(config: config, reading: reading) else {
            lastAttempt = nil
            lastError = nil
            return
        }
        if currentState == target {
            lastAttempt = nil
            lastError = nil
            return
        }
        if let last = lastAttempt, last.target == target, now.timeIntervalSince(last.at) < Self.retryInterval {
            return
        }
        lastAttempt = (target, now)
        let command = "\(PMSetLowPowerMode.pmsetPath) \(PMSetLowPowerMode.arguments(enabled: target).joined(separator: " "))"
        let current = currentState.map { $0 ? "on" : "off" } ?? "unknown"
        if dryRun {
            logger.info("[dry-run] would run \(command) (Low Power Mode is \(current), policy \(config.lowPowerMode.rawValue))")
            return
        }
        do {
            try controller.setEnabled(target)
            state.appliedLowPowerMode = target
            currentState = target
            lastError = nil
            logger.info("Low Power Mode \(target ? "on" : "off") (policy \(config.lowPowerMode.rawValue))")
        } catch {
            lastError = "Could not change Low Power Mode: \(error.localizedDescription)"
        }
    }
}

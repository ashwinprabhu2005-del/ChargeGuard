import Foundation
import ChargeGuardShared

/// Per-power-source Low Power Mode settings, as `pmset -g custom` lists them under
/// "Battery Power" and "AC Power" (nil = unknown / not listed).
struct LowPowerModeSettings: Codable, Equatable, Sendable, CustomStringConvertible {
    var battery: Bool?
    var ac: Bool?

    init(battery: Bool? = nil, ac: Bool? = nil) {
        self.battery = battery
        self.ac = ac
    }

    var description: String {
        func text(_ value: Bool?) -> String { value.map { $0 ? "on" : "off" } ?? "?" }
        return "battery \(text(battery)), AC \(text(ac))"
    }
}

/// The pmset profile a change applies to (`-a` all, `-b` battery, `-c` charger/AC).
enum LowPowerModeScope: String, Sendable {
    case all = "-a"
    case battery = "-b"
    case ac = "-c"
}

/// Reads and changes macOS Low Power Mode.
protocol LowPowerModeControlling: AnyObject {
    /// Current effective state, or nil when unknown.
    func isEnabled() -> Bool?
    /// Per-power-source settings, or nil when they cannot be read.
    func settings() -> LowPowerModeSettings?
    func setEnabled(_ enabled: Bool, scope: LowPowerModeScope) throws
}

struct LowPowerModeError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Live implementation. The effective state comes from `ProcessInfo.isLowPowerModeEnabled`
/// (no subprocess); the per-source settings from `/usr/bin/pmset -g custom` (read-only);
/// changes run `/usr/bin/pmset -a|-b|-c lowpowermode 0|1`, which needs root.
final class PMSetLowPowerMode: LowPowerModeControlling {
    static let pmsetPath = "/usr/bin/pmset"
    private let timeout: TimeInterval

    init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    func isEnabled() -> Bool? { ProcessInfo.processInfo.isLowPowerModeEnabled }

    func settings() -> LowPowerModeSettings? {
        guard let result = try? Self.run(Self.pmsetPath, ["-g", "custom"], timeout: timeout),
              result.status == 0 else { return nil }
        let parsed = Self.parseCustomSettings(result.output)
        return parsed.battery == nil && parsed.ac == nil ? nil : parsed
    }

    func setEnabled(_ enabled: Bool, scope: LowPowerModeScope) throws {
        let result = try Self.run(Self.pmsetPath, Self.arguments(enabled: enabled, scope: scope), timeout: timeout)
        guard result.status == 0 else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw LowPowerModeError(message: "pmset exited with status \(result.status)\(detail.isEmpty ? "" : ": \(detail)")")
        }
    }

    static func arguments(enabled: Bool, scope: LowPowerModeScope = .all) -> [String] {
        [scope.rawValue, "lowpowermode", enabled ? "1" : "0"]
    }

    /// Parses `pmset -g custom`: section headers ("Battery Power:", "AC Power:") at column
    /// zero, settings indented below them (" lowpowermode         1").
    static func parseCustomSettings(_ output: String) -> LowPowerModeSettings {
        var result = LowPowerModeSettings()
        var section = ""
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = line.first, !first.isWhitespace, trimmed.hasSuffix(":") {
                section = String(trimmed.dropLast()).lowercased()
                continue
            }
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[0].lowercased() == "lowpowermode", let value = Int(parts[1]) else { continue }
            switch section {
            case "battery power": result.battery = value != 0
            case "ac power": result.ac = value != 0
            default: break
            }
        }
        return result
    }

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
        // pmset's output (~1 KB) fits in the pipe buffer, so waiting before reading is safe
        // and keeps the timeout effective even if the child never closes its output.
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
/// - Only acts when the policy is not `.unmanaged` and a battery reading exists.
/// - Works per power source: the wanted state is computed for "on battery" and "on AC"
///   (`ChargePolicy.lowPowerModeTarget`), and only the pmset profiles that differ are
///   changed. "On battery only" therefore becomes `-b 1 -c 0` once, after which macOS
///   switches by itself on plug/unplug; "always on/off" uses `-a`.
/// - Before the first change the user's own per-source settings are saved
///   (`lowpowermode-baseline.json`); they are put back when the policy becomes
///   "Don't manage", on reset and when the helper stops (uninstall).
/// - Cheap check each evaluation: the effective state (`isEnabled()`) against the wanted
///   value for the current power source. Only a mismatch re-reads the settings (pmset
///   subprocess), and attempts for the same target are spaced by `retryInterval`, so a
///   failing or ignored pmset never runs on every evaluation.
/// - In dry-run mode the intended change is only logged.
final class LowPowerModeManager {
    static let retryInterval: TimeInterval = 300

    private let controller: LowPowerModeControlling
    private let dryRun: Bool
    private let logger: HelperLogger
    private let baselineStore: JSONFileStore<LowPowerModeSettings>?
    private var lastAttempt: (key: String, at: Date)?
    /// Per-source settings as last read or written (nil = read them again).
    private var known: LowPowerModeSettings?

    /// The user's own per-source settings from before ChargeGuard first changed them.
    private(set) var baseline: LowPowerModeSettings?
    /// Last observed Low Power Mode state (for `HelperStatus.lowPowerModeEnabled`).
    private(set) var currentState: Bool?
    /// Present while the last pmset attempt failed.
    private(set) var lastError: String?

    init(controller: LowPowerModeControlling, dryRun: Bool, logger: HelperLogger, baselinePath: String? = nil) {
        self.controller = controller
        self.dryRun = dryRun
        self.logger = logger
        baselineStore = baselinePath.map { JSONFileStore(path: $0) }
        if let store = baselineStore {
            let (value, outcome) = store.load(default: LowPowerModeSettings())
            if outcome == .loaded, value != LowPowerModeSettings() { baseline = value }
        }
    }

    func update(config: ChargeConfig, reading: BatteryReading?, policy: ChargePolicy, state: inout ControllerState,
                now: Date) {
        currentState = controller.isEnabled()
        guard config.lowPowerMode != .unmanaged else {
            restoreUserSettings(now: now, reason: "policy is Don't manage", force: false)
            return
        }
        guard let reading else {
            lastAttempt = nil
            lastError = nil
            return
        }
        var onBattery = reading
        onBattery.pluggedIn = false
        var onAC = reading
        onAC.pluggedIn = true
        let wanted = LowPowerModeSettings(battery: policy.lowPowerModeTarget(config: config, reading: onBattery),
                                          ac: policy.lowPowerModeTarget(config: config, reading: onAC))
        let effective = reading.pluggedIn ? wanted.ac : wanted.battery
        let effectiveMatches = effective == nil || currentState == nil || currentState == effective
        if let known, Self.changes(from: known, to: wanted).isEmpty, effectiveMatches {
            lastAttempt = nil
            lastError = nil
            return
        }

        let attemptKey = "manage \(wanted)"
        if let last = lastAttempt, last.key == attemptKey, abs(now.timeIntervalSince(last.at)) < Self.retryInterval {
            return
        }
        lastAttempt = (attemptKey, now)

        // The settings may have been changed elsewhere (System Settings); read them first.
        guard let current = controller.settings() else {
            known = nil
            lastError = "Could not read the Low Power Mode settings (pmset -g custom)"
            return
        }
        known = current
        let changes = Self.changes(from: current, to: wanted)
        guard !changes.isEmpty else {
            lastError = nil   // settings are right; the effective state may lag a plug event
            return
        }
        let policyName = config.lowPowerMode.rawValue
        if dryRun {
            for change in changes {
                logger.info("[dry-run] would run \(Self.commandLine(change)) (Low Power Mode is " +
                            "\(currentState.map { $0 ? "on" : "off" } ?? "unknown"), policy \(policyName))")
            }
            return
        }
        if baseline == nil {
            baseline = current
            saveBaseline()
        }
        do {
            for change in changes { try controller.setEnabled(change.enabled, scope: change.scope) }
            known = LowPowerModeSettings(battery: wanted.battery ?? current.battery, ac: wanted.ac ?? current.ac)
            currentState = controller.isEnabled() ?? effective
            if let effective { state.appliedLowPowerMode = effective }
            lastError = nil
            logger.info("Low Power Mode set to \(wanted) (policy \(policyName))")
        } catch {
            known = nil
            lastError = "Could not change Low Power Mode: \(error.localizedDescription)"
        }
    }

    /// Puts the user's own per-source settings back, if ChargeGuard changed them. Used when
    /// management ends and when the helper stops. `force` skips the retry spacing.
    func restoreUserSettings(now: Date, reason: String, force: Bool) {
        guard let baseline else {
            lastAttempt = nil
            lastError = nil
            return
        }
        let attemptKey = "restore"
        if !force, let last = lastAttempt, last.key == attemptKey,
           abs(now.timeIntervalSince(last.at)) < Self.retryInterval {
            return
        }
        lastAttempt = (attemptKey, now)
        guard let current = controller.settings() else {
            lastError = "Could not read the Low Power Mode settings to restore them (pmset -g custom)"
            return
        }
        let changes = Self.changes(from: current, to: baseline)
        if dryRun {
            for change in changes { logger.info("[dry-run] would run \(Self.commandLine(change)) (\(reason))") }
            return
        }
        do {
            for change in changes {
                try controller.setEnabled(change.enabled, scope: change.scope)
            }
            self.baseline = nil
            known = nil
            lastError = nil
            removeBaseline()
            currentState = controller.isEnabled()
            logger.info("Low Power Mode settings restored to the user's own (\(baseline)): \(reason)")
        } catch {
            lastError = "Could not restore Low Power Mode: \(error.localizedDescription)"
        }
    }

    // MARK: Helpers

    struct Change: Equatable {
        var enabled: Bool
        var scope: LowPowerModeScope
    }

    /// pmset calls that turn `current` into `wanted` (nil fields in `wanted` are left alone).
    /// One `-a` call when both profiles change to the same value.
    static func changes(from current: LowPowerModeSettings, to wanted: LowPowerModeSettings) -> [Change] {
        let battery = wanted.battery.flatMap { $0 == current.battery ? nil : $0 }
        let ac = wanted.ac.flatMap { $0 == current.ac ? nil : $0 }
        if let battery, let ac, battery == ac { return [Change(enabled: battery, scope: .all)] }
        return [battery.map { Change(enabled: $0, scope: .battery) }, ac.map { Change(enabled: $0, scope: .ac) }]
            .compactMap { $0 }
    }

    static func commandLine(_ change: Change) -> String {
        "\(PMSetLowPowerMode.pmsetPath) \(PMSetLowPowerMode.arguments(enabled: change.enabled, scope: change.scope).joined(separator: " "))"
    }

    private func saveBaseline() {
        guard let baselineStore, let baseline else { return }
        do {
            try baselineStore.save(baseline)
        } catch {
            logger.warn("could not save the Low Power Mode baseline: \(error.localizedDescription)")
        }
    }

    private func removeBaseline() {
        guard let baselineStore else { return }
        unlink(baselineStore.path)
    }
}

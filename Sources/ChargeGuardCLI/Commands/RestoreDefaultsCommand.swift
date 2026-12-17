import Foundation
import ChargeGuardShared
import BatteryKit
import SMCKit

/// The SMC operations `DefaultsRestorer` needs. `SMC` provides them; tests use a fake.
protocol SMCKeyAccess: AnyObject {
    /// The key's size in bytes. Throws `SMCError.keyNotFound` when the key does not exist.
    func dataSize(_ key: String) throws -> Int
    func readBytes(_ key: String) throws -> [UInt8]
    func write(_ key: String, bytes: [UInt8]) throws
}

extension SMC: SMCKeyAccess {
    func dataSize(_ key: String) throws -> Int { try keyInfo(key).dataSize }
}

/// Puts every charging control back to the macOS default and checks the result by reading it
/// back: adapter input enabled (CHIE / CH0I = 0), charging allowed (CHTE / CH0B / CH0C = 0) and
/// the MagSafe LED under system control (ACLC = 0).
///
/// Unlike `ChargingHardware.restoreDefaults()`, this does not depend on a capability scheme
/// detected earlier: each key that exists is handled on its own, and each one gets several
/// attempts. The uninstaller and installer use it as root once the helper has stopped. A
/// crashed, hung or killed helper skips its own restore on exit, and this covers that case.
struct DefaultsRestorer {
    enum Role: String, Encodable, Sendable {
        case adapter, charging, led
    }

    struct Target: Sendable {
        let key: String
        let role: Role
        let purpose: String
    }

    /// The adapter input goes back on first, then charging, then the LED. This is the order
    /// `ChargingHardware.restoreDefaults()` uses.
    static let targets: [Target] = [
        Target(key: "CHIE", role: .adapter, purpose: "Adapter input"),
        Target(key: "CH0I", role: .adapter, purpose: "Adapter input (older firmware)"),
        Target(key: "CHTE", role: .charging, purpose: "Charging"),
        Target(key: "CH0B", role: .charging, purpose: "Charging (older firmware)"),
        Target(key: "CH0C", role: .charging, purpose: "Charging, second key (older firmware)"),
        Target(key: "ACLC", role: .led, purpose: "MagSafe LED"),
    ]

    enum Outcome: String, Encodable, Sendable {
        /// The key does not exist on this Mac.
        case notPresent
        /// The key already read as the default, so nothing was written.
        case alreadyDefault
        /// The key was written and reads back as the default.
        case restored
        /// The key differs from the default and writing was not allowed (check mode or not root).
        case notDefault
        /// The key could not be read, written or confirmed.
        case failed
    }

    struct KeyResult: Encodable, Equatable, Sendable {
        let key: String
        let role: Role
        let purpose: String
        let outcome: Outcome
        /// Raw bytes (hex) before and after; nil when they could not be read.
        let before: String?
        let after: String?
        let error: String?

        /// The adapter and charging keys must end at their defaults. The LED is cosmetic:
        /// macOS can report its own colour in ACLC, so a mismatch there is only a warning.
        var required: Bool { role != .led }
        var atDefault: Bool { outcome == .notPresent || outcome == .alreadyDefault || outcome == .restored }
    }

    let smc: SMCKeyAccess
    /// false means read and report only (check mode, or not running as root).
    let mayWrite: Bool
    var attempts = 5
    var retryDelay: TimeInterval = 1
    var sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }

    func run() -> [KeyResult] {
        Self.targets.map(restore)
    }

    static func isDefault(_ bytes: [UInt8]) -> Bool {
        !bytes.isEmpty && bytes.allSatisfy { $0 == 0 }
    }

    static func hex(_ bytes: [UInt8]?) -> String? {
        bytes.map { $0.map { String(format: "%02x", $0) }.joined(separator: " ") }
    }

    func restore(_ target: Target) -> KeyResult {
        var before: [UInt8]?
        var last: [UInt8]?
        var lastError: String?
        var wrote = false

        func result(_ outcome: Outcome, error: String? = nil) -> KeyResult {
            KeyResult(key: target.key, role: target.role, purpose: target.purpose, outcome: outcome,
                      before: Self.hex(before), after: Self.hex(last), error: error)
        }

        for attempt in 0..<max(1, attempts) {
            if attempt > 0 { sleep(retryDelay) }

            let size: Int
            do {
                size = try smc.dataSize(target.key)
            } catch SMCError.keyNotFound {
                // Missing on this firmware, unless an earlier attempt saw the key (then it is a glitch).
                if before == nil && !wrote { return result(.notPresent) }
                lastError = "the key stopped answering"
                continue
            } catch {
                lastError = error.localizedDescription
                continue
            }
            guard (1...32).contains(size) else {
                return result(.failed, error: "unexpected size \(size)")
            }

            do {
                let current = try smc.readBytes(target.key)
                if before == nil { before = current }
                last = current
                if Self.isDefault(current) {
                    let changed = wrote || !Self.isDefault(before ?? current)
                    return result(changed ? .restored : .alreadyDefault)
                }
                guard mayWrite else { return result(.notDefault) }

                let zeros = [UInt8](repeating: 0, count: size)
                try smc.write(target.key, bytes: zeros)
                wrote = true
                let after = try smc.readBytes(target.key)
                last = after
                if Self.isDefault(after) { return result(.restored) }
                lastError = "reads back \(Self.hex(after) ?? "?") after writing \(Self.hex(zeros) ?? "?")"
            } catch let error as SMCError {
                // Retrying cannot help without root.
                if case .notPrivileged = error { return result(.failed, error: error.localizedDescription) }
                lastError = error.localizedDescription
            } catch {
                lastError = error.localizedDescription
            }
        }
        return result(.failed, error: lastError ?? "unknown error")
    }

    /// The exit status for a finished run. Only the adapter and charging keys count.
    static func exitCode(for results: [KeyResult], checkOnly: Bool) -> ExitCode {
        let required = results.filter(\.required)
        if required.allSatisfy(\.atDefault) { return .success }
        if checkOnly { return .failure }
        if required.contains(where: { $0.outcome == .failed }) { return .failure }
        return .rejected   // values differ, but we were not allowed to write (not root)
    }
}

/// `chargeguard restore-defaults`: a recovery command that sets the charging controls back to
/// the macOS defaults without the helper.
enum RestoreDefaultsCommand {
    static let command = Command(
        name: "restore-defaults",
        synopsis: "restore-defaults [--check] [--json]",
        summary: "Reset charging, adapter and LED to the macOS defaults (root)",
        details: """
        Sets the SMC charging controls straight back to what macOS uses without ChargeGuard:
        charging allowed, adapter input enabled, MagSafe LED under system control. It then reads
        each value back. The uninstaller runs it after it stops the helper, so the defaults are
        restored even if the helper crashed, hung or was not running.

        Run it only while the helper is stopped; it refuses if the helper answers. Writing needs
        root (sudo chargeguard restore-defaults). Keys that are already at their defaults are not
        written, so without root it only reports.

          --check        Only read and report; exit status 1 if charging or the adapter is not
                         at the default.
          --macos-limit  Also put macOS's own Charge Limit back to what it was before
                         ChargeGuard's Bypass changed it (the uninstaller passes this; a helper
                         update must not, so the limit keeps holding meanwhile).

        Exit status: 0 charging and adapter at the defaults (a LED that cannot be reset is only
        a warning), 1 not at the defaults or a write failed, 4 refused (the helper is running,
        or root is needed), 5 the SMC could not be opened.
        """,
        group: .other, flags: ["check", "macos-limit"],
        run: run)

    struct Report: Encodable {
        let ok: Bool
        let checkOnly: Bool
        let wrote: Bool
        let keys: [DefaultsRestorer.KeyResult]
        /// What happened to macOS's Charge Limit (only with --macos-limit).
        let macOSLimit: String?
    }

    @Sendable static func run(_ inv: Invocation) throws -> ExitCode {
        let checkOnly = inv.args.switches.contains("check")
        if !checkOnly, let reason = helperAnswers(inv.session.client) {
            throw CLIError.rejected("""
                The ChargeGuard helper is running (\(reason)). It manages charging and would apply its \
                settings again. To give charging back to macOS, run `chargeguard disable` or remove the \
                helper in the app. Use restore-defaults only while the helper is stopped.
                """)
        }
        guard let smc = openSMC() else {
            throw CLIError.hardwareUnavailable("Could not open the AppleSMC service, so the charging controls cannot be read.")
        }

        let isRoot = geteuid() == 0
        let restorer = DefaultsRestorer(smc: smc, mayWrite: isRoot && !checkOnly)
        let results = restorer.run()
        let code = DefaultsRestorer.exitCode(for: results, checkOnly: checkOnly)

        // Not part of the exit status: the charging controls decide whether it is safe to remove the helper.
        var macOSLimit: String?
        if inv.args.switches.contains("macos-limit"), !checkOnly {
            macOSLimit = restoreMacOSLimit(isRoot: isRoot)
        }

        if inv.json {
            try Output.json(Report(ok: code == .success, checkOnly: checkOnly,
                                   wrote: results.contains { $0.outcome == .restored },
                                   keys: results, macOSLimit: macOSLimit))
        } else {
            render(results, checkOnly: checkOnly)
            if let macOSLimit { Output.line("  \(macOSLimit)") }
        }

        switch code {
        case .success:
            if let led = results.first(where: { !$0.required && $0.outcome == .failed }) {
                Output.warning("the MagSafe LED could not be handed back to macOS (\(led.error ?? "unknown error")). This does not affect charging.")
            }
            return .success
        case .rejected:
            throw CLIError.rejected("Charging or the adapter input is not at the macOS default. Resetting it needs root: sudo chargeguard restore-defaults")
        default:
            if checkOnly {
                if !inv.json {
                    let unreadable = results.contains { $0.required && $0.outcome == .failed }
                    Output.line(unreadable ? "Some charging controls could not be read."
                                           : "Charging or the adapter input is not at the macOS default.")
                }
                return .failure
            }
            throw CLIError.failure("Could not confirm that charging and the adapter input are back at the macOS defaults.")
        }
    }

    /// Puts macOS's own Charge Limit back to what it was before Bypass changed it. Returns a
    /// one-line report.
    static func restoreMacOSLimit(isRoot: Bool) -> String {
        guard isRoot else { return "macOS Charge Limit: not changed (needs root)" }
        var lines: [String] = []
        let manager = MacOSLimitManager(controller: SystemMacOSLimit(),
                                        memoryPath: CGConstants.supportDirectory + "/macos-limit.json",
                                        dryRun: false,
                                        info: { lines.append($0) }, warn: { lines.append("warning: " + $0) })
        manager.restoreOriginal(reason: "removing ChargeGuard", now: Date(), force: true)
        // The setting that kept macOS from ordering full charges goes with ChargeGuard.
        let gauge = GaugeCheckManager(controller: SystemGaugeCheck(),
                                      memoryPath: CGConstants.supportDirectory + "/full-charge-setting.json",
                                      dryRun: false, info: { _ in }, warn: { lines.append("warning: " + $0) })
        gauge.update(wanted: false, now: Date())
        if let problem = manager.problem ?? gauge.status.problem { return "macOS Charge Limit: \(problem)" }
        return "macOS Charge Limit: " + (lines.last ?? "nothing to put back")
    }

    /// Why we think the helper is running, or nil when nothing answers on its socket.
    static func helperAnswers(_ client: HelperClient) -> String? {
        var quick = client
        quick.timeout = 2
        do {
            _ = try quick.send(.ping)
            return "it answers on \(quick.socketPath)"
        } catch HelperClientError.notInstalled, HelperClientError.connectionFailed {
            return nil
        } catch HelperClientError.timeout {
            return "something accepted a connection on \(quick.socketPath) but did not answer"
        } catch {
            // helperError / protocolError: something answered, so a helper is there.
            return "it answers on \(quick.socketPath)"
        }
    }

    /// Opens a fresh SMC connection, with retries. `SMC.shared` keeps a failed open forever.
    static func openSMC(attempts: Int = 5, delay: TimeInterval = 1) -> SMC? {
        for attempt in 0..<attempts {
            if attempt > 0 { Thread.sleep(forTimeInterval: delay) }
            if let smc = try? SMC() { return smc }
        }
        return nil
    }

    static func stateText(_ result: DefaultsRestorer.KeyResult, atDefault: Bool) -> String {
        switch result.role {
        case .adapter: return atDefault ? "enabled" : "disabled"
        case .charging: return atDefault ? "allowed" : "inhibited"
        case .led: return atDefault ? "system" : "overridden"
        }
    }

    static func render(_ results: [DefaultsRestorer.KeyResult], checkOnly: Bool) {
        let present = results.filter { $0.outcome != .notPresent }
        let missing = results.filter { $0.outcome == .notPresent }.map(\.key)

        let required = results.filter(\.required)
        let headline: String
        if required.allSatisfy(\.atDefault) {
            headline = results.contains { $0.outcome == .restored }
                ? "Charging controls reset to the macOS defaults."
                : "Charging controls are at the macOS defaults."
        } else {
            headline = checkOnly ? "Charging controls differ from the macOS defaults." : "Charging controls could not all be reset."
        }
        Output.line(Output.bold(headline))

        guard !present.isEmpty else {
            Output.line("  No charging controls found on this Mac; nothing to do.")
            return
        }
        var table = TextTable([.init(header: "Key"), .init(header: "Control"), .init(header: "State"), .init(header: "Detail")])
        for r in present {
            let state: String
            let detail: String
            switch r.outcome {
            case .alreadyDefault:
                state = stateText(r, atDefault: true); detail = "unchanged"
            case .restored:
                state = stateText(r, atDefault: true); detail = "reset (was \(r.before ?? "?"))"
            case .notDefault:
                state = stateText(r, atDefault: false); detail = "value \(r.after ?? "?")"
            case .failed:
                state = r.after.map { _ in stateText(r, atDefault: false) } ?? "unknown"
                detail = "failed: \(r.error ?? "unknown error")"
            case .notPresent:
                state = ""; detail = ""
            }
            table.append([r.key, r.purpose, state, detail])
        }
        Output.line(table.render())
        if !missing.isEmpty {
            Output.line(Output.dim("  Not present on this Mac: \(missing.joined(separator: ", "))"))
        }
    }
}

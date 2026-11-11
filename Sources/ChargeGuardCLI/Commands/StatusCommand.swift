import Foundation
import ChargeGuardShared
import BatteryKit
import SMCKit

enum StatusCommand {
    static let command = Command(
        name: "status",
        synopsis: "status [--json]",
        summary: "Show what ChargeGuard is doing right now",
        details: """
        Asks the helper for its live status: mode, charge limit, hardware state, settings and
        anything in progress (top up, discharge, calibration, pause).

        Without a running helper, a local battery reading is shown instead and the command
        exits with status 3, so scripts can tell that charge control is not active.

        --json prints the helper's status object exactly as it is sent over the socket. When
        the helper is unavailable the JSON object has "helperAvailable": false, a "battery"
        snapshot and the locally detected "capabilities".
        """,
        group: .information,
        run: run)

    /// JSON shape used when no helper answers.
    struct LocalStatus: Encodable {
        let helperAvailable = false
        let helperInstalled: Bool
        let message: String
        let battery: BatterySnapshot
        let capabilities: HardwareCapabilities
        let conflictingHelperDetected: Bool
    }

    @Sendable static func run(_ inv: Invocation) throws -> ExitCode {
        switch inv.session.statusIfAvailable() {
        case .success(let status):
            if inv.json {
                try Output.json(status)
                return .success
            }
            let snapshot = BatteryReader.snapshot()
            Output.line(StatusRenderer.headline(status))
            Output.line()
            Output.line(StatusRenderer.report(status, battery: snapshot).render())
            printConflictWarningIfNeeded()
            return .success

        case .failure(let error):
            // Helper errors other than "unavailable" (e.g. permission problems) are real errors.
            guard case .helperUnavailable(let explanation) = error else { throw error }
            let snapshot = BatteryReader.snapshot()
            let capabilities = ChargingHardware.detectCapabilities(smc: SMC.shared)
            let installed = HelperInstallation.launchDaemonInstalled || HelperInstallation.helperBinaryInstalled
            if inv.json {
                try Output.json(LocalStatus(helperInstalled: installed, message: explanation, battery: snapshot,
                                            capabilities: capabilities,
                                            conflictingHelperDetected: HelperInstallation.conflictingHelperInstalled))
                return .helperUnavailable
            }
            Output.line(Output.bold("ChargeGuard — helper \(installed ? "not running" : "not installed")"))
            Output.line("Charge control is inactive; macOS manages charging.")
            Output.line()
            var report = Report()
            report.add("Battery", BatteryRenderer.summaryRows(snapshot))
            report.add("This Mac", [("Hardware", Format.capabilities(capabilities))])
            Output.line(report.render())
            Output.line()
            Output.line(explanation)
            printConflictWarningIfNeeded()
            return .helperUnavailable
        }
    }

    static func printConflictWarningIfNeeded() {
        guard HelperInstallation.conflictingHelperInstalled else { return }
        Output.line()
        Output.line(Output.bold("Warning: ") + "AlDente's privileged helper is installed. Two tools that control charging")
        Output.line("will fight over the same settings. Quit AlDente and disable its helper while you use ChargeGuard.")
    }
}

enum BatteryCommand {
    static let command = Command(
        name: "battery",
        synopsis: "battery [--json]",
        summary: "Show a detailed battery and power reading",
        details: """
        Reads the battery directly (no helper needed): charge, health, cycle count, capacity,
        temperature, voltage, current, power flow and adapter details.
        --json prints the full BatterySnapshot object.
        """,
        group: .information,
        run: run)

    @Sendable static func run(_ inv: Invocation) throws -> ExitCode {
        let snapshot = BatteryReader.snapshot()
        if inv.json {
            try Output.json(snapshot)
            return .success
        }
        guard snapshot.hasBattery else {
            Output.line(BatteryRenderer.noBatteryMessage)
            return .success
        }
        Output.line(BatteryRenderer.report(snapshot).render())
        return .success
    }
}

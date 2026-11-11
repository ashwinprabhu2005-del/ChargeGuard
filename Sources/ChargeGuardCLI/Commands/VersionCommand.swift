import Foundation
import ChargeGuardShared

enum VersionCommand {
    static let command = Command(
        name: "version",
        synopsis: "version [--json]",
        summary: "Show the CLI and helper versions",
        group: .other,
        run: run)

    struct VersionReport: Encodable {
        let cliVersion: String
        let protocolVersion: Int
        let helperVersion: String?
        let helperProtocolVersion: Int?
        let helperDryRun: Bool?
    }

    @Sendable static func run(_ inv: Invocation) throws -> ExitCode {
        let status = try? inv.session.status()
        if inv.json {
            try Output.json(VersionReport(cliVersion: CGConstants.appVersion, protocolVersion: CGConstants.protocolVersion,
                                          helperVersion: status?.helperVersion,
                                          helperProtocolVersion: status?.protocolVersion,
                                          helperDryRun: status?.dryRun))
            return .success
        }
        Output.line("chargeguard \(CGConstants.appVersion) (protocol \(CGConstants.protocolVersion))")
        if let status {
            Output.line("helper      \(status.helperVersion) (protocol \(status.protocolVersion))\(status.dryRun ? " — dry run" : "")")
        } else {
            Output.line("helper      not running")
        }
        return .success
    }
}

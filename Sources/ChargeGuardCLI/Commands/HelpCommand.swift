import Foundation
import ChargeGuardShared

enum HelpCommand {
    static let command = Command(
        name: "help",
        synopsis: "help [command]",
        summary: "Show help for all commands or one command",
        group: .other, arguments: 0...1,
        run: { inv in
            guard let name = inv.positional(0) else {
                printOverview()
                return .success
            }
            guard let target = CLI.find(name) else {
                throw CLIError.usage("Unknown command '\(name)'.", command: nil)
            }
            printDetails(for: target)
            return .success
        })

    static func printOverview() {
        var lines: [String] = [
            Output.bold("chargeguard") + " — command-line control for ChargeGuard \(CGConstants.appVersion)",
            "",
            Output.bold("Usage"),
            "  chargeguard <command> [arguments] [--json]",
        ]
        let width = CLI.commands.map(\.synopsis.count).max().map { min($0, 34) } ?? 24
        for group in Command.Group.allCases {
            let commands = CLI.commands.filter { $0.group == group }
            guard !commands.isEmpty else { continue }
            lines.append("")
            lines.append(Output.bold(group.rawValue))
            for command in commands {
                let synopsis = command.synopsis.replacingOccurrences(of: " [--json]", with: "")
                if synopsis.count > width {
                    lines.append("  \(synopsis)")
                    lines.append("  " + String(repeating: " ", count: width) + "  \(command.summary)")
                } else {
                    lines.append("  \(synopsis.padding(toLength: width, withPad: " ", startingAt: 0))  \(command.summary)")
                }
            }
        }
        lines += [
            "",
            Output.bold("Options"),
            "  --json      Print machine-readable JSON (same encoding the helper uses)",
            "  -h, --help  Show help; `chargeguard help <command>` explains one command",
            "",
            Output.bold("Exit status"),
            "  0 success   1 error   2 invalid usage   3 helper not available",
            "  4 request refused by the helper   5 SMC unavailable",
            "",
            Output.bold("Notes"),
            "  Commands that change settings need the ChargeGuard helper (install it from the app)",
            "  and an administrator account. battery, smc, version and help work without it, and",
            "  so does restore-defaults (a root-only recovery command for when the helper is stopped).",
            "  CHARGEGUARD_SOCKET overrides the helper socket (default \(CGConstants.defaultSocketPath)).",
        ]
        Output.line(lines.joined(separator: "\n"))
    }

    static func printDetails(for command: Command) {
        var lines = [Output.bold("Usage: ") + "chargeguard \(command.synopsis)", "", command.summary + "."]
        if let details = command.details {
            lines.append("")
            lines.append(details)
        }
        if !command.aliases.isEmpty {
            lines.append("")
            lines.append("Also available as: " + command.aliases.joined(separator: ", "))
        }
        if command.mutates {
            lines.append("")
            lines.append(Output.dim("Changes require the ChargeGuard helper and an administrator account."))
        }
        Output.line(lines.joined(separator: "\n"))
    }
}

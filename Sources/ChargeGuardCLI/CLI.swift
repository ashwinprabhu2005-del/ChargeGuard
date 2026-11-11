import Foundation
import ChargeGuardShared

/// One `chargeguard` subcommand.
struct Command: Sendable {
    enum Group: String, CaseIterable, Sendable {
        case information = "Information"
        case charging = "Charging"
        case settings = "Settings"
        case other = "Other"
    }

    let name: String
    var aliases: [String] = []
    /// Usage line without the program name, e.g. "limit [20-100]".
    let synopsis: String
    let summary: String
    /// Extra help shown by `chargeguard help <command>`.
    var details: String? = nil
    let group: Group
    /// Command-specific switches/options (besides --json and --help).
    var flags: Set<String> = []
    /// Allowed number of positional arguments.
    var arguments: ClosedRange<Int> = 0...0
    /// Whether the command talks to the helper and may change its configuration.
    var mutates: Bool = false
    let run: @Sendable (Invocation) throws -> ExitCode
}

/// Everything a command needs to run.
struct Invocation {
    let command: Command
    let args: ParsedArguments
    let session: HelperSession

    var json: Bool { args.json }
    var positionals: [String] { args.positionals }

    func positional(_ index: Int) -> String? {
        index < positionals.count ? positionals[index] : nil
    }
}

enum CLI {
    static let commands: [Command] = [
        StatusCommand.command,
        BatteryCommand.command,
        HistoryCommand.command,
        ScheduleCommand.command,
        SMCCommand.command,
    ] + ControlCommands.all + SettingCommands.all + [
        RestoreDefaultsCommand.command,
        VersionCommand.command,
        HelpCommand.command,
    ]

    static func find(_ name: String) -> Command? {
        let key = name.lowercased()
        return commands.first { $0.name == key || $0.aliases.contains(key) }
    }

    /// Runs the CLI and returns the process exit status.
    static func run(_ argv: [String]) -> Int32 {
        guard let first = argv.first else {
            HelpCommand.printOverview()
            return ExitCode.success.rawValue
        }
        let rest = Array(argv.dropFirst())
        let name: String
        switch first {
        case "-h", "--help": name = "help"
        case "-V", "--version": name = "version"
        default: name = first
        }
        let wantsJSON = rest.contains("--json")

        guard let command = find(name) else {
            var message = "Unknown command '\(first)'."
            if let suggestion = closestCommand(to: first) { message += " Did you mean '\(suggestion)'?" }
            report(CLIError.usage(message, command: nil), json: wantsJSON)
            return ExitCode.usage.rawValue
        }

        do {
            let args = try ParsedArguments(rest, command: command.name)
            if args.wantsHelp && command.name != HelpCommand.command.name {
                HelpCommand.printDetails(for: command)
                return ExitCode.success.rawValue
            }
            try args.validate(for: command)
            let invocation = Invocation(command: command, args: args, session: HelperSession())
            return try command.run(invocation).rawValue
        } catch let error as CLIError {
            report(error, json: wantsJSON)
            return error.exitCode.rawValue
        } catch {
            report(CLIError.failure(error.localizedDescription), json: wantsJSON)
            return ExitCode.failure.rawValue
        }
    }

    /// Error shape for `--json` callers (stdout), mirroring the helper's failure response.
    private struct ErrorReport: Encodable {
        let ok = false
        let error: String
        let exitCode: Int32
    }

    private static func report(_ error: CLIError, json: Bool) {
        if json {
            try? Output.json(ErrorReport(error: error.message, exitCode: error.exitCode.rawValue))
        }
        Output.error(error.message)
        if case .usage(_, let command) = error {
            let target = command.map { "help \($0)" } ?? "help"
            FileHandle.standardError.write(Data("  Run 'chargeguard \(target)' for usage.\n".utf8))
        }
    }

    /// Nearest command name by edit distance (typo help), if reasonably close.
    private static func closestCommand(to input: String) -> String? {
        let names = commands.flatMap { [$0.name] + $0.aliases }
        let scored = names.map { ($0, editDistance($0, input.lowercased())) }
        // Allow roughly one typo per three characters so short inputs do not match everything.
        guard let best = scored.min(by: { $0.1 < $1.1 }), best.1 <= min(2, max(1, input.count / 3)) else { return nil }
        return find(best.0)?.name
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}

import Foundation
import ChargeGuardShared

enum ScheduleCommand {
    static let command = Command(
        name: "schedule", aliases: ["schedules"],
        synopsis: "schedule list [--json]",
        summary: "List scheduled automations",
        details: """
        Schedules run inside the helper, even when the app is closed. Create and edit them in
        the ChargeGuard app (Automations › Schedule). If the helper is not running, the saved
        configuration file is shown instead.
        """,
        group: .information, arguments: 0...1,
        run: run)

    @Sendable static func run(_ inv: Invocation) throws -> ExitCode {
        if let sub = inv.positional(0), sub.lowercased() != "list" {
            throw CLIError.usage("Unknown schedule action '\(sub)'. Only 'schedule list' is available; edit schedules in the app.",
                                 command: "schedule")
        }
        let schedules: [ScheduleEntry]
        var note: String?
        switch inv.session.statusIfAvailable() {
        case .success(let status):
            schedules = status.config.schedules
        case .failure(let error):
            guard case .helperUnavailable = error, let saved = SavedData.config() else { throw error }
            schedules = saved.schedules
            note = "The helper is not running — showing the saved configuration."
        }

        if inv.json {
            try Output.json(schedules)
            return .success
        }
        if let note { Output.line(Output.dim(note)) }
        guard !schedules.isEmpty else {
            Output.line("No schedules. Add them in the ChargeGuard app under Automations › Schedule.")
            return .success
        }
        Output.line(Output.bold("Schedules (\(schedules.count))"))
        var table = TextTable([
            .init(header: "#", alignment: .right), .init(header: "On"), .init(header: "Time"),
            .init(header: "Days"), .init(header: "Action"), .init(header: "Name"),
        ])
        for (index, entry) in schedules.enumerated() {
            table.append([
                "\(index + 1)",
                entry.enabled ? "yes" : "no",
                String(format: "%02d:%02d", entry.hour, entry.minute),
                Format.weekdays(entry.weekdays),
                Format.scheduleAction(entry),
                entry.name,
            ])
        }
        Output.line(table.render())
        return .success
    }
}

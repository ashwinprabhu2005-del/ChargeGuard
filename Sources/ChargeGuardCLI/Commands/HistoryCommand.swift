import Foundation
import ChargeGuardShared

enum HistoryCommand {
    /// The helper keeps 14 days of samples.
    static let maxHours = 14 * 24
    /// Rows shown in the human-readable table unless --all is given.
    static let tableRows = 48

    static let command = Command(
        name: "history",
        synopsis: "history [hours] [--csv | --json] [--all]",
        summary: "Show recorded battery history (default: last 24 hours)",
        details: """
        The helper records a sample every two minutes and keeps 14 days (hours: 1–\(maxHours)).
        The table shows up to \(tableRows) evenly spaced samples; --all shows every sample.
        --csv prints every sample in the history.csv format (time is a Unix timestamp).
        If the helper is not running, the history file is read directly.
        """,
        group: .information, flags: ["csv", "all"], arguments: 0...1,
        run: run)

    @Sendable static func run(_ inv: Invocation) throws -> ExitCode {
        let hours = try inv.positional(0).map {
            try ArgumentValue.integer($0.lowercased().hasSuffix("h") ? String($0.dropLast()) : $0,
                                      name: "Hours", range: 1...maxHours, command: "history")
        } ?? 24
        if inv.json && inv.args.switches.contains("csv") {
            throw CLIError.usage("Choose either --csv or --json.", command: "history")
        }

        let samples: [HistorySample]
        var note: String?
        do {
            samples = try inv.session.history(hours: hours).sorted { $0.time < $1.time }
        } catch CLIError.helperUnavailable(let explanation) {
            guard let saved = SavedData.history(hours: hours) else { throw CLIError.helperUnavailable(explanation) }
            samples = saved
            note = "The helper is not running — reading \(CGConstants.historyPath) directly."
        }

        if inv.json {
            try Output.json(samples)
            return .success
        }
        if inv.args.switches.contains("csv") {
            Output.line(HistorySample.csvHeader)
            for sample in samples { Output.line(sample.csvLine) }
            return .success
        }

        if let note { Output.line(Output.dim(note)) }
        guard let first = samples.first, let last = samples.last else {
            Output.line("No history recorded in the last \(hours) h. (History recording can be turned off in the app.)")
            return .success
        }
        Output.line(summary(samples, hours: hours, first: first, last: last).render())
        Output.line()

        let shown = inv.args.switches.contains("all") ? samples : evenlySpaced(samples, count: tableRows)
        Output.line(table(shown).render())
        if shown.count < samples.count {
            Output.line()
            Output.line(Output.dim("Showing \(shown.count) of \(samples.count) samples. Use --all or --csv for every sample."))
        }
        return .success
    }

    static func summary(_ samples: [HistorySample], hours: Int, first: HistorySample, last: HistorySample) -> Report {
        let percents = samples.map(\.percent)
        let temps = samples.map(\.temperatureC)
        let plugged = samples.filter(\.pluggedIn).count
        var report = Report()
        report.add("History — last \(hours) h", [
            ("Samples", "\(samples.count)"),
            ("From", "\(Format.dateTime(first.time)) to \(Format.dateTime(last.time))"),
            ("Charge", "now \(last.percent)% · lowest \(percents.min() ?? 0)% · highest \(percents.max() ?? 0)%"),
            ("Temperature", "average \(Format.temperature(temps.reduce(0, +) / Double(temps.count))) · highest \(Format.temperature(temps.max() ?? 0))"),
            ("Plugged in", "\(Int((Double(plugged) / Double(samples.count) * 100).rounded()))% of samples"),
        ])
        return report
    }

    static func table(_ samples: [HistorySample]) -> TextTable {
        var table = TextTable([
            .init(header: "Time"), .init(header: "Charge", alignment: .right), .init(header: "HW %", alignment: .right),
            .init(header: "Temp", alignment: .right), .init(header: "Battery", alignment: .right),
            .init(header: "System", alignment: .right), .init(header: "Power"), .init(header: "Mode"),
        ])
        for s in samples {
            table.append([
                Format.tableTime(s.time),
                "\(s.percent)%",
                String(format: "%.1f", s.hardwarePercent),
                Format.temperature(s.temperatureC),
                Format.watts(s.batteryPowerW, signed: true),
                s.systemPowerW.map { Format.watts($0) } ?? "–",
                s.pluggedIn ? "adapter" : "battery",
                s.mode?.title ?? "–",
            ])
        }
        return table
    }

    /// Picks `count` samples spread evenly over the range, always including the newest.
    static func evenlySpaced<T>(_ items: [T], count: Int) -> [T] {
        guard items.count > count, count > 1 else { return items }
        let step = Double(items.count - 1) / Double(count - 1)
        return (0..<count).map { items[Int((Double($0) * step).rounded())] }
    }
}

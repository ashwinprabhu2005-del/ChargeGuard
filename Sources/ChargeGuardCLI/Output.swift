import Foundation
import ChargeGuardShared

/// Writing to stdout/stderr, JSON emission and light terminal styling.
enum Output {
    /// Bold headings only when writing to an interactive terminal that wants colour
    /// (honours the NO_COLOR convention and TERM=dumb).
    static let styled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return isatty(STDOUT_FILENO) == 1 && env["NO_COLOR"] == nil && env["TERM"] != "dumb"
    }()

    static func line(_ text: String = "") {
        print(text)
    }

    static func error(_ text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var out = ""
        for (i, l) in lines.enumerated() {
            out += (i == 0 ? "chargeguard: " : "  ") + l + "\n"
        }
        FileHandle.standardError.write(Data(out.utf8))
    }

    static func warning(_ text: String) {
        FileHandle.standardError.write(Data("warning: \(text)\n".utf8))
    }

    static func bold(_ text: String) -> String {
        styled ? "\u{1B}[1m\(text)\u{1B}[0m" : text
    }

    static func dim(_ text: String) -> String {
        styled ? "\u{1B}[2m\(text)\u{1B}[0m" : text
    }

    /// Pretty, key-sorted JSON using the IPC encoder (dates as seconds since 1970), so the
    /// CLI's JSON matches what the helper sends over its socket.
    static func json<T: Encodable>(_ value: T) throws {
        let encoder = IPCCodec.encoder
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(value)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        } catch {
            throw CLIError.failure("Could not encode JSON output: \(error.localizedDescription)")
        }
    }
}

/// Key/value report rendered in aligned sections:
///
///     Battery
///       Charge          80%
///       Temperature     30.5 °C
struct Report {
    struct Section {
        var title: String?
        var rows: [(String, String)]
    }

    private(set) var sections: [Section] = []

    mutating func add(_ title: String?, _ rows: [(String, String)]) {
        guard !rows.isEmpty else { return }
        sections.append(Section(title: title, rows: rows))
    }

    func render() -> String {
        // One key column width for the whole report keeps every section aligned.
        let width = sections.flatMap(\.rows).map(\.0.count).max() ?? 0
        var out: [String] = []
        for (index, section) in sections.enumerated() {
            if index > 0 { out.append("") }
            let indent = section.title == nil ? "" : "  "
            if let title = section.title { out.append(Output.bold(title)) }
            for (key, value) in section.rows {
                let padded = key.padding(toLength: width, withPad: " ", startingAt: 0)
                let valueLines = value.split(separator: "\n", omittingEmptySubsequences: false)
                let continuation = String(repeating: " ", count: indent.count + width + 3)
                for (i, v) in valueLines.enumerated() {
                    out.append(i == 0 ? "\(indent)\(padded)   \(v)" : "\(continuation)\(v)")
                }
            }
        }
        return out.joined(separator: "\n")
    }
}

/// Simple column table with per-column alignment.
struct TextTable {
    enum Alignment { case left, right }

    struct Column {
        var header: String
        var alignment: Alignment = .left
    }

    var columns: [Column]
    var rows: [[String]] = []

    init(_ columns: [Column]) { self.columns = columns }

    mutating func append(_ row: [String]) { rows.append(row) }

    func render(indent: Int = 2) -> String {
        var widths = columns.map(\.header.count)
        for row in rows {
            for (i, cell) in row.enumerated() where i < widths.count { widths[i] = max(widths[i], cell.count) }
        }
        let pad = String(repeating: " ", count: indent)
        func format(_ cells: [String]) -> String {
            var parts: [String] = []
            for (i, column) in columns.enumerated() {
                let cell = i < cells.count ? cells[i] : ""
                let fill = String(repeating: " ", count: max(0, widths[i] - cell.count))
                // Do not pad the last left-aligned column (avoids trailing whitespace).
                if i == columns.count - 1 && column.alignment == .left { parts.append(cell) }
                else { parts.append(column.alignment == .left ? cell + fill : fill + cell) }
            }
            return pad + parts.joined(separator: "  ")
        }
        var lines = [Output.bold(format(columns.map(\.header)))]
        lines += rows.map(format)
        return lines.joined(separator: "\n")
    }
}

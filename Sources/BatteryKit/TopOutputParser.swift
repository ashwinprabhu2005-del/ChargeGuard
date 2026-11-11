import Foundation

/// One row of `top -stats pid,command,power`.
struct TopProcess: Equatable, Sendable {
    var pid: Int32
    /// Command name as printed by top: truncated to the column width (16 characters) and may
    /// contain spaces, e.g. "Claude Helper (R".
    var command: String
    /// Energy impact (same scale as Activity Monitor's Energy tab).
    var power: Double
}

/// Parses the logging-mode output of
/// `top -l 2 -s 1 -o power -stats pid,command,power -n 40`.
///
/// Each sample starts with a "Processes: …" summary block followed by a
/// `PID COMMAND POWER` header and one row per process. The first sample has no previous
/// measurement to compare against, so all of its POWER values are 0.0; only the LAST sample
/// is meaningful.
enum TopOutputParser {

    static func lastSample(in text: String) -> [TopProcess] {
        var samples: [[TopProcess]] = []
        var inTable = false
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if isHeader(line) {
                samples.append([])
                inTable = true
                continue
            }
            guard inTable, !line.isEmpty else { continue }
            if line.hasPrefix("Processes:") {
                inTable = false
                continue
            }
            if let row = parseRow(line) {
                samples[samples.count - 1].append(row)
            }
        }
        return samples.last ?? []
    }

    static func isHeader(_ line: String) -> Bool {
        let tokens = line.split(whereSeparator: \.isWhitespace)
        return tokens.first == "PID" && tokens.contains("COMMAND") && tokens.last == "POWER"
    }

    /// "<pid> <command possibly with spaces> <power>": the PID is the first token, the power the
    /// last one, and everything in between is the command.
    static func parseRow(_ line: String) -> TopProcess? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let firstGap = trimmed.firstIndex(where: \.isWhitespace),
              let lastGap = trimmed.lastIndex(where: \.isWhitespace),
              firstGap < lastGap else { return nil }
        guard let pid = Int32(trimmed[..<firstGap]), pid >= 0 else { return nil }

        // Accept a decimal comma (localized output) and ignore top's change markers ("*", "+").
        let powerText = trimmed[trimmed.index(after: lastGap)...]
            .trimmingCharacters(in: CharacterSet(charactersIn: "*+"))
            .replacingOccurrences(of: ",", with: ".")
        guard let power = Double(powerText), power.isFinite, power >= 0 else { return nil }

        let command = trimmed[firstGap..<lastGap].trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return nil }
        return TopProcess(pid: pid, command: command, power: power)
    }
}

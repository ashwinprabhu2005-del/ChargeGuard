import Foundation

/// The command line after the command name, split into positionals, switches and options.
///
/// Syntax: `--switch`, `--option value`, `--option=value`, `-h`. `--` ends option parsing.
struct ParsedArguments {
    /// Options that take a value. Everything else starting with `--` is a boolean switch.
    static let valueOptions: Set<String> = ["blink", "indicate", "sleep-off"]

    var positionals: [String] = []
    var switches: Set<String> = []
    var options: [String: String] = [:]

    var json: Bool { switches.contains("json") }
    var wantsHelp: Bool { switches.contains("help") }

    init(_ tokens: [String], command: String?) throws {
        var iterator = tokens.makeIterator()
        var optionsEnded = false
        while let token = iterator.next() {
            if optionsEnded || !token.hasPrefix("-") || token == "-" {
                positionals.append(token)
                continue
            }
            if token == "--" { optionsEnded = true; continue }
            if token == "-h" { switches.insert("help"); continue }
            guard token.hasPrefix("--") else {
                throw CLIError.usage("Unknown option '\(token)'.", command: command)
            }
            var name = String(token.dropFirst(2))
            var inlineValue: String?
            if let eq = name.firstIndex(of: "=") {
                inlineValue = String(name[name.index(after: eq)...])
                name = String(name[..<eq])
            }
            guard !name.isEmpty else { throw CLIError.usage("Unknown option '\(token)'.", command: command) }
            if Self.valueOptions.contains(name) {
                guard let value = inlineValue ?? iterator.next() else {
                    throw CLIError.usage("Option --\(name) needs a value.", command: command)
                }
                options[name] = value
            } else {
                if inlineValue != nil {
                    throw CLIError.usage("Option --\(name) does not take a value.", command: command)
                }
                switches.insert(name)
            }
        }
    }

    /// Rejects switches/options the command does not understand and enforces the
    /// positional-argument count.
    func validate(for command: Command) throws {
        let allowed = command.flags.union(["json", "help"])
        for name in switches.union(options.keys) where !allowed.contains(name) {
            throw CLIError.usage("'\(command.name)' does not accept --\(name).", command: command.name)
        }
        if !command.arguments.contains(positionals.count) {
            if positionals.count > command.arguments.upperBound {
                let extra = positionals[command.arguments.upperBound...].joined(separator: " ")
                throw CLIError.usage("Unexpected argument(s): \(extra)", command: command.name)
            }
            throw CLIError.usage("Missing argument. Usage: chargeguard \(command.synopsis)", command: command.name)
        }
    }
}

/// Parsers for argument values. Errors name the argument so the user knows what to fix.
enum ArgumentValue {
    static func integer(_ text: String, name: String, range: ClosedRange<Int>, command: String) throws -> Int {
        let trimmed = text.hasSuffix("%") ? String(text.dropLast()) : text
        guard let value = Int(trimmed) else {
            throw CLIError.usage("\(name) must be a whole number, got '\(text)'.", command: command)
        }
        guard range.contains(value) else {
            throw CLIError.usage("\(name) must be between \(range.lowerBound) and \(range.upperBound), got \(value).",
                                 command: command)
        }
        return value
    }

    static func decimal(_ text: String, name: String, range: ClosedRange<Double>, command: String) throws -> Double {
        let trimmed = text.replacingOccurrences(of: "°", with: "").replacingOccurrences(of: "C", with: "")
        guard let value = Double(trimmed), value.isFinite else {
            throw CLIError.usage("\(name) must be a number, got '\(text)'.", command: command)
        }
        guard range.contains(value) else {
            throw CLIError.usage("\(name) must be between \(Format.number(range.lowerBound)) and \(Format.number(range.upperBound)), got \(Format.number(value)).",
                                 command: command)
        }
        return value
    }

    static func onOff(_ text: String, name: String, command: String) throws -> Bool {
        switch text.lowercased() {
        case "on", "true", "yes", "1", "enable", "enabled": return true
        case "off", "false", "no", "0", "disable", "disabled": return false
        default: throw CLIError.usage("\(name) must be 'on' or 'off', got '\(text)'.", command: command)
        }
    }

    /// Matches `text` against a fixed list of keywords (case-insensitive).
    static func choice<T>(_ text: String, _ choices: [(String, T)], name: String, command: String) throws -> T {
        if let match = choices.first(where: { $0.0 == text.lowercased() }) { return match.1 }
        let list = choices.map(\.0).joined(separator: ", ")
        throw CLIError.usage("\(name) must be one of: \(list) (got '\(text)').", command: command)
    }
}

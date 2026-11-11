import Foundation
import ChargeGuardShared
import SMCKit

/// Read-only dump of the SMC keys involved in charge control. Never writes anything.
enum SMCCommand {
    /// Keys shown by default, with what they mean on Apple Silicon.
    static let defaultKeys: [(key: String, description: String)] = [
        ("CHTE", "Charging inhibit (current firmware)"),
        ("CH0B", "Charging inhibit (older firmware)"),
        ("CH0C", "Charging inhibit, second key (older firmware)"),
        ("CHIE", "Adapter input disable (current firmware)"),
        ("CH0I", "Adapter input disable (older firmware)"),
        ("ACLC", "MagSafe LED"),
        ("BRSC", "Battery charge, hardware"),
        ("TB0T", "Battery temperature"),
        ("B0AC", "Battery current"),
        ("B0AV", "Battery voltage"),
    ]

    static let command = Command(
        name: "smc",
        synopsis: "smc [KEY ...] [--json]",
        summary: "Read the charging-related SMC keys (read-only)",
        details: """
        Prints the raw and decoded values of the SMC keys ChargeGuard uses. Keys missing on
        this Mac (older or newer firmware) are listed as "not present". Pass four-character
        key names to read other keys, e.g. chargeguard smc PSTR PDTR. This command only reads;
        it never changes any SMC value.
        """,
        group: .information, arguments: 0...32,
        run: run)

    struct KeyReport: Encodable {
        let key: String
        let description: String?
        let present: Bool
        let type: String?
        let size: Int?
        let bytes: String?
        let value: Double?
        let meaning: String?
        let error: String?
    }

    struct DumpReport: Encodable {
        let capabilities: HardwareCapabilities
        let keys: [KeyReport]
    }

    @Sendable static func run(_ inv: Invocation) throws -> ExitCode {
        let requested = try inv.positionals.map { key -> String in
            guard key.utf8.count == 4, key.allSatisfy({ $0.isASCII }) else {
                throw CLIError.usage("SMC keys are exactly four ASCII characters, got '\(key)'.", command: "smc")
            }
            return key
        }
        guard let smc = SMC.shared else {
            throw CLIError.hardwareUnavailable("Could not open the AppleSMC service. SMC readings are unavailable on this Mac.")
        }
        let keys: [(key: String, description: String?)] = requested.isEmpty
            ? defaultKeys.map { ($0.key, Optional($0.description)) }
            : requested.map { k in (k, defaultKeys.first { $0.key == k }?.description) }
        let reports = keys.map { read($0.key, description: $0.description, smc: smc) }
        let capabilities = ChargingHardware.detectCapabilities(smc: smc)

        if inv.json {
            try Output.json(DumpReport(capabilities: capabilities, keys: reports))
            return .success
        }

        Output.line(Output.bold("SMC charging keys") + Output.dim("  (read-only)"))
        var table = TextTable([
            .init(header: "Key"), .init(header: "Purpose"), .init(header: "Type"), .init(header: "Raw"),
            .init(header: "Decoded"),
        ])
        for r in reports {
            let purpose = r.description ?? ""
            if r.present {
                let decoded = r.meaning ?? r.value.map { Format.number($0, decimals: 2) } ?? "–"
                table.append([r.key, purpose, r.type ?? "", r.bytes ?? "", decoded])
            } else {
                table.append([r.key, purpose, "–", "–", r.error.map { "unreadable: \($0)" } ?? "not present"])
            }
        }
        Output.line(table.render())
        Output.line()
        var report = Report()
        report.add(nil, [("Detected", Format.capabilities(capabilities))])
        Output.line(report.render())
        return .success
    }

    static func read(_ key: String, description: String?, smc: SMC) -> KeyReport {
        do {
            let value = try smc.read(key)
            return KeyReport(key: key, description: description, present: true,
                             type: value.info.dataType.trimmingCharacters(in: .whitespaces),
                             size: value.info.dataSize, bytes: value.hexString, value: value.doubleValue,
                             meaning: interpret(value), error: nil)
        } catch SMCError.keyNotFound {
            return KeyReport(key: key, description: description, present: false, type: nil, size: nil, bytes: nil,
                             value: nil, meaning: nil, error: nil)
        } catch {
            return KeyReport(key: key, description: description, present: false, type: nil, size: nil, bytes: nil,
                             value: nil, meaning: nil, error: error.localizedDescription)
        }
    }

    /// Decodes the known keys into plain words (values per SMCKit/ChargingHardware.swift).
    static func interpret(_ value: SMCValue) -> String? {
        guard let number = value.intValue ?? value.doubleValue.map({ Int($0) }) else { return nil }
        switch value.key {
        case "CHTE":
            return number == 0 ? "charging allowed" : "charging inhibited"
        case "CH0B", "CH0C":
            switch number {
            case 0: return "charging allowed"
            case 2: return "charging inhibited"
            default: return "unrecognised value"
            }
        case "CHIE":
            // Bit 3 (0x08) switches the adapter input off.
            return number & 0x08 != 0 ? "adapter input disabled" : "adapter input enabled"
        case "CH0I":
            return number == 0 ? "adapter input enabled" : "adapter input disabled"
        case "ACLC":
            guard let color = LEDColor(smcValue: UInt8(truncatingIfNeeded: number)) else { return "unrecognised value" }
            return "LED " + Format.ledColor(color).lowercased()
        case "BRSC":
            return "\(number)%"
        case "TB0T", "TB1T", "TB2T":
            return value.doubleValue.map { Format.temperature($0) }
        case "B0AC":
            return number > 0 ? "\(number) mA into battery" : number < 0 ? "\(-number) mA out of battery" : "idle"
        case "B0AV":
            return String(format: "%.2f V", Double(number) / 1000)
        default:
            return nil
        }
    }
}

import Foundation

/// The format a charging-control key must have before ChargingHardware writes to it.
///
/// Firmware reuses key names with other meanings: on the M5, `CH0J` is a read-only 8-byte
/// ui64, whereas tools written for older Macs expect a writable 1-byte ui8. Writing a value
/// meant for one format into another is at best useless and at worst does something else, so
/// a key is only used when its size, type (where it is known) and write attribute match.
///
/// Formats verified on a Mac17,2 (M5) / macOS 26.6.2 and matching Battery-Toolkit and batt:
/// CHTE ui32/4, CHIE hex_/1, ACLC ui8/1, all with attributes 0xD4. The older CH0B/CH0C/CH0I
/// keys are only known to be 1 byte, so their type is not enforced.
struct ControlKeySpec: Equatable {
    let key: String
    let size: Int
    /// Four-character type code, or nil when any type is accepted.
    let type: String?

    static let chte = ControlKeySpec(key: "CHTE", size: 4, type: "ui32")
    static let ch0b = ControlKeySpec(key: "CH0B", size: 1, type: nil)
    static let ch0c = ControlKeySpec(key: "CH0C", size: 1, type: nil)
    static let chie = ControlKeySpec(key: "CHIE", size: 1, type: "hex_")
    static let ch0i = ControlKeySpec(key: "CH0I", size: 1, type: nil)
    static let aclc = ControlKeySpec(key: "ACLC", size: 1, type: "ui8 ")

    func evaluate(_ probe: SMCKeyProbe) -> ControlKeyStatus {
        switch probe {
        case .absent: return .absent
        case .placeholder: return .placeholder
        case .accessDenied: return .accessDenied
        case .failed(let why): return .failed(why)
        case .present(let info):
            let typeMatches = type.map { $0 == info.dataType } ?? true
            guard info.dataSize == size, typeMatches, info.isWritable else { return .unexpectedFormat(info) }
            return .usable(info)
        }
    }

    /// "ui32, 4 bytes, writable"
    var expectedSummary: String {
        let typeText = type.map { "\($0.trimmingCharacters(in: .whitespaces)), " } ?? ""
        return "\(typeText)\(size == 1 ? "1 byte" : "\(size) bytes"), writable"
    }
}

/// Outcome of checking one control key.
enum ControlKeyStatus: Equatable {
    case usable(SMCKeyInfo)
    case absent
    /// Present with a data size of zero (macOS 26.7 / 27 firmware placeholders).
    case placeholder
    /// The SMC refused even to describe the key.
    case accessDenied
    case unexpectedFormat(SMCKeyInfo)
    case failed(String)

    var isUsable: Bool {
        if case .usable = self { return true }
        return false
    }

    /// Log line for keys that exist in some form but cannot be used (nil otherwise).
    func diagnostic(for key: String) -> String? {
        switch self {
        case .usable, .absent:
            return nil
        case .placeholder:
            return "\(key) is an empty placeholder (size 0) on this firmware — not used"
        case .accessDenied:
            return "access to \(key) is denied by macOS — not used"
        case .unexpectedFormat(let info):
            let spec = [ControlKeySpec.chte, .ch0b, .ch0c, .chie, .ch0i, .aclc].first { $0.key == key }
            let expected = spec.map { " (expected \($0.expectedSummary))" } ?? ""
            return "\(key) has an unexpected format: \(info.summary)\(expected) — not used"
        case .failed(let why):
            return "\(key) could not be checked: \(why) — not used"
        }
    }

    /// Why charge limiting is unavailable, given the charging keys that were checked. nil when
    /// they are simply absent (an Intel Mac or a model without these keys).
    static func unsupportedReason(for keys: [(key: String, status: ControlKeyStatus)]) -> String? {
        if let blocked = keys.first(where: { $0.status == .placeholder || $0.status == .accessDenied }) {
            let detail = blocked.status == .placeholder ? "\(blocked.key) is an empty placeholder"
                                                       : "access to \(blocked.key) is denied"
            return "Charge limiting is blocked by this macOS/firmware version (\(detail))"
        }
        if let odd = keys.first(where: { if case .unexpectedFormat = $0.status { return true }; return false }),
           case .unexpectedFormat(let info) = odd.status {
            return "Charge limiting is turned off for safety: the charging key \(odd.key) has an unexpected format (\(info.summary))"
        }
        if let failed = keys.first(where: { if case .failed = $0.status { return true }; return false }),
           case .failed(let why) = failed.status {
            return "Charge limiting is unavailable: the charging key \(failed.key) could not be checked (\(why))"
        }
        return nil
    }
}

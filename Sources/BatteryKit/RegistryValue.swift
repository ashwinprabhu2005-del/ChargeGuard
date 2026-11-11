import Foundation

/// Typed accessors for values found in IORegistry / IOPowerSources property dictionaries.
///
/// The kernel publishes battery numbers as `OSNumber`s. Depending on who serialises them they
/// reach us as `NSNumber` (`IORegistryEntryCreateCFProperties`), as Swift integers (tests,
/// decoded plists) or occasionally as strings. Signed quantities such as `Amperage` are stored
/// as 64-bit two's complement in an *unsigned* OSNumber, so `ioreg` prints
/// `18446744073709551204` for −412 mA. These helpers normalise all of that.
enum RegistryValue {

    /// Integer value as a 64-bit pattern. Unsigned values above `Int64.max` keep their bit
    /// pattern (i.e. become negative), which is exactly the two's-complement reinterpretation
    /// signed battery quantities need.
    static func int64(_ any: Any?) -> Int64? {
        guard let any else { return nil }
        switch any {
        case let v as Int: return Int64(v)
        case let v as Int64: return v
        case let v as Int32: return Int64(v)
        case let v as Int16: return Int64(v)
        case let v as Int8: return Int64(v)
        case let v as UInt64: return Int64(bitPattern: v)
        case let v as UInt: return Int64(bitPattern: UInt64(v))
        case let v as UInt32: return Int64(v)
        case let v as UInt16: return Int64(v)
        case let v as UInt8: return Int64(v)
        case let v as Bool: return v ? 1 : 0
        case let v as Double: return finiteInteger(v)
        case let v as Float: return finiteInteger(Double(v))
        case let n as NSNumber:
            if CFNumberIsFloatType(n) { return finiteInteger(n.doubleValue) }
            // For unsigned 64-bit storage `int64Value` is the bit-pattern reinterpretation.
            return n.int64Value
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespaces)
            if let v = Int64(t) { return v }
            if let v = UInt64(t) { return Int64(bitPattern: v) }
            return nil
        default:
            return nil
        }
    }

    static func int(_ any: Any?) -> Int? { int64(any).map { Int(truncatingIfNeeded: $0) } }

    /// A physically bounded signed quantity (current in mA, power in mW).
    ///
    /// Handles both 64-bit two's complement (the normal AppleSmartBattery encoding) and 32-bit
    /// two's complement stored in a 64-bit number (seen in some gauge sub-dictionaries): a
    /// value between 2³¹ and 2³² cannot be a real milliamp/milliwatt reading.
    static func signedQuantity(_ any: Any?) -> Int? {
        guard let raw = int64(any) else { return nil }
        if raw > Int64(Int32.max) && raw <= Int64(UInt32.max) {
            return Int(Int32(truncatingIfNeeded: raw))
        }
        return Int(truncatingIfNeeded: raw)
    }

    static func double(_ any: Any?) -> Double? {
        guard let any else { return nil }
        switch any {
        case let v as Double: return v.isFinite ? v : nil
        case let v as Float: return v.isFinite ? Double(v) : nil
        case let n as NSNumber:
            let d = n.doubleValue
            return d.isFinite ? d : nil
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
        default: return int64(any).map(Double.init)
        }
    }

    static func bool(_ any: Any?) -> Bool? {
        guard let any else { return nil }
        switch any {
        case let v as Bool: return v
        case let s as String:
            switch s.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return nil
            }
        default: return int64(any).map { $0 != 0 }
        }
    }

    /// Non-empty, trimmed string.
    static func string(_ any: Any?) -> String? {
        guard let s = any as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func dictionary(_ any: Any?) -> [String: Any]? {
        if let d = any as? [String: Any] { return d }
        if let d = any as? NSDictionary { return d as? [String: Any] }
        return nil
    }

    static func array(_ any: Any?) -> [Any]? {
        if let a = any as? [Any] { return a }
        if let a = any as? NSArray { return a as? [Any] }
        return nil
    }

    static func intArray(_ any: Any?) -> [Int]? {
        array(any)?.compactMap { int($0) }
    }

    /// Minutes from a gauge/power-source time field. The gauge reports 65535 (0xFFFF) for
    /// "unknown", IOPowerSources reports −1 while it is still calculating; zero means "no
    /// estimate" in both places. All of those become nil.
    static func minutes(_ any: Any?) -> Int? {
        guard let v = int(any), v > 0, v < 0xFFFF else { return nil }
        return v
    }

    private static func finiteInteger(_ d: Double) -> Int64? {
        guard d.isFinite, d.magnitude < 9.0e18 else { return nil }
        return Int64(d.rounded())
    }
}

import Foundation
import IOKit
import CSMC

public enum SMCError: Error, LocalizedError, Equatable {
    case serviceUnavailable(Int32)
    case invalidKey(String)
    case keyNotFound(String)
    case callFailed(key: String, code: Int32)
    case smcResult(key: String, code: UInt8)
    /// A write was refused for lack of privileges (the helper must run as root).
    case notPrivileged(String)
    /// Reading the key (or its key info) was refused (`kIOReturnNotPrivileged` on a read):
    /// a read-protected key, or one gated by macOS/firmware even for root.
    case accessDenied(String)
    case sizeMismatch(key: String, expected: Int, got: Int)

    public var errorDescription: String? {
        switch self {
        case .serviceUnavailable(let kr): return "AppleSMC service unavailable (kern_return \(kr))"
        case .invalidKey(let k): return "Invalid SMC key '\(k)'"
        case .keyNotFound(let k): return "SMC key '\(k)' not found on this Mac"
        case .callFailed(let k, let c): return "SMC call for '\(k)' failed (kern_return 0x\(String(UInt32(bitPattern: c), radix: 16)))"
        case .smcResult(let k, let c): return "SMC returned error 0x\(String(c, radix: 16)) for '\(k)'"
        case .notPrivileged(let k): return "Writing SMC key '\(k)' requires root privileges"
        case .accessDenied(let k): return "Reading SMC key '\(k)' is not permitted (read-protected or blocked by macOS)"
        case .sizeMismatch(let k, let e, let g): return "SMC key '\(k)' expects \(e) bytes, got \(g)"
        }
    }
}

public struct SMCKeyInfo: Equatable, Sendable {
    public let key: String
    public let dataSize: Int
    /// Four-character type code, e.g. "ui8 ", "flt ", "hex_".
    public let dataType: String
    public let attributes: UInt8

    public init(key: String, dataSize: Int, dataType: String, attributes: UInt8) {
        self.key = key
        self.dataSize = dataSize
        self.dataType = dataType
        self.attributes = attributes
    }

    /// Attribute bit: the key can be written. CHTE/CHIE/ACLC read 0xD4 on the M5; read-only
    /// keys such as CH0J (0x84) and CHLS (0x94) lack it.
    public static let writableAttribute: UInt8 = 0x40

    public var isWritable: Bool { attributes & SMCKeyInfo.writableAttribute != 0 }

    /// "ui32, 4 bytes, attributes 0xd4" (for logs and diagnostics).
    public var summary: String {
        let type = dataType.trimmingCharacters(in: .whitespaces)
        let bytes = dataSize == 1 ? "1 byte" : "\(dataSize) bytes"
        return "\(type.isEmpty ? "?" : type), \(bytes), attributes 0x\(String(format: "%02x", attributes))"
    }
}

/// What the SMC says about a key, without collapsing unusual answers into "not found".
public enum SMCKeyProbe: Equatable, Sendable {
    /// The key exists with a non-zero size.
    case present(SMCKeyInfo)
    /// The key exists but its data size is zero (a firmware placeholder).
    case placeholder(SMCKeyInfo)
    /// The key info lookup was refused (`kIOReturnNotPrivileged`).
    case accessDenied
    /// No such key.
    case absent
    /// Any other failure (description for logs).
    case failed(String)
}

/// A raw SMC value with typed decoding helpers.
public struct SMCValue: Equatable, Sendable {
    public let info: SMCKeyInfo
    public let bytes: [UInt8]

    public var key: String { info.key }

    /// Apple Silicon SMC stores numbers little-endian; Intel SMC big-endian.
    public static var littleEndian: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// Keys whose integer payload is big-endian even on Apple Silicon.
    ///
    /// `#KEY` (the key count) keeps the legacy Intel byte order: on an M5 / macOS 26 it reads
    /// `00 00 0a db` = 2779 keys (see docs/smc-keys-M5-macOS26.txt), whereas decoding it
    /// little-endian would yield ~3.7 billion and make `allKeys()` loop practically forever.
    static let bigEndianKeys: Set<String> = ["#KEY"]

    private var isLittleEndian: Bool {
        SMCValue.littleEndian && !SMCValue.bigEndianKeys.contains(info.key)
    }

    private func unsigned(_ count: Int) -> UInt64? {
        guard bytes.count >= count else { return nil }
        var v: UInt64 = 0
        if isLittleEndian {
            for i in (0..<count).reversed() { v = (v << 8) | UInt64(bytes[i]) }
        } else {
            for i in 0..<count { v = (v << 8) | UInt64(bytes[i]) }
        }
        return v
    }

    /// Integer value for ui*/si*/flag/hex_ types (hex_ up to 8 bytes, treated as unsigned).
    public var intValue: Int? {
        switch info.dataType {
        case "ui8 ", "flag": return unsigned(1).map { Int($0) }
        case "ui16": return unsigned(2).map { Int($0) }
        case "ui32": return unsigned(4).map { Int($0) }
        case "ui64": return unsigned(8).map { Int(truncatingIfNeeded: $0) }
        case "si8 ": return unsigned(1).map { Int(Int8(truncatingIfNeeded: $0)) }
        case "si16": return unsigned(2).map { Int(Int16(truncatingIfNeeded: $0)) }
        case "si32": return unsigned(4).map { Int(Int32(truncatingIfNeeded: $0)) }
        case "si64": return unsigned(8).map { Int(Int64(bitPattern: $0)) }
        case "hex_": return bytes.count <= 8 ? unsigned(bytes.count).map { Int(truncatingIfNeeded: $0) } : nil
        default: return nil
        }
    }

    /// Floating-point value for flt/sp78/fpe2 and integer types.
    public var doubleValue: Double? {
        switch info.dataType {
        case "flt ":
            guard let raw = unsigned(4) else { return nil }
            return Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw)))
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            // sp78 is always big-endian signed 8.8 fixed point.
            let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
            return Double(raw) / 256.0
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            let raw = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            return Double(raw) / 4.0
        default:
            return intValue.map(Double.init)
        }
    }

    public var hexString: String { bytes.map { String(format: "%02x", $0) }.joined(separator: " ") }
}

/// Thin, thread-safe wrapper around the AppleSMC user client.
///
/// Reading works for any user. Writing requires root (the helper daemon).
public final class SMC: @unchecked Sendable {
    private var connection: io_connect_t = 0
    private let lock = NSLock()
    private var infoCache: [UInt32: SMCKeyInfo] = [:]

    public init() throws {
        var conn: io_connect_t = 0
        let kr = csmc_open(&conn)
        guard kr == KERN_SUCCESS, conn != 0 else { throw SMCError.serviceUnavailable(kr) }
        connection = conn
    }

    deinit {
        if connection != 0 { _ = csmc_close(connection) }
    }

    /// Shared read-only instance for UI/CLI convenience (nil if AppleSMC unavailable).
    public static let shared: SMC? = try? SMC()

    // MARK: FourCC helpers

    public static func fourCC(_ key: String) throws -> UInt32 {
        let scalars = Array(key.utf8)
        guard scalars.count == 4 else { throw SMCError.invalidKey(key) }
        return scalars.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public static func string(fromFourCC v: UInt32) -> String {
        let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Low level

    /// One SMC call. `kIOReturnNotPrivileged` means different things for writes (not root)
    /// and for key-info/read/index commands (a read-protected or OS-gated key), so it is
    /// reported per command.
    private func call(_ input: inout CSMCParam, key: String) throws -> CSMCParam {
        var output = CSMCParam()
        let kr = csmc_call(connection, &input, &output)
        if kr == kIOReturnNotPrivileged {
            if input.data8 == UInt8(CSMC_CMD_WRITE_BYTES) { throw SMCError.notPrivileged(key) }
            throw SMCError.accessDenied(key)
        }
        guard kr == KERN_SUCCESS else { throw SMCError.callFailed(key: key, code: kr) }
        return output
    }

    public func keyInfo(_ key: String) throws -> SMCKeyInfo {
        let code = try SMC.fourCC(key)
        lock.lock(); defer { lock.unlock() }
        return try keyInfoLocked(code, key: key)
    }

    private func keyInfoLocked(_ code: UInt32, key: String) throws -> SMCKeyInfo {
        if let cached = infoCache[code] { return cached }
        let info = try rawKeyInfoLocked(code, key: key)
        // A zero-size key is a firmware placeholder (reported for CHTE/CH0B/CH0C with the
        // macOS 26.7 / 27 firmware): unusable, so it counts as missing.
        guard info.dataSize > 0 else { throw SMCError.keyNotFound(key) }
        infoCache[code] = info
        return info
    }

    /// Key info exactly as the SMC reports it (zero sizes included). Not cached.
    private func rawKeyInfoLocked(_ code: UInt32, key: String) throws -> SMCKeyInfo {
        var input = CSMCParam()
        input.key = code
        input.data8 = UInt8(CSMC_CMD_READ_KEYINFO)
        let out = try call(&input, key: key)
        if out.result == 0x84 { throw SMCError.keyNotFound(key) }
        guard out.result == 0 else { throw SMCError.smcResult(key: key, code: out.result) }
        return SMCKeyInfo(key: key, dataSize: Int(out.keyInfo.dataSize),
                          dataType: SMC.string(fromFourCC: out.keyInfo.dataType),
                          attributes: out.keyInfo.dataAttributes)
    }

    public func hasKey(_ key: String) -> Bool { (try? keyInfo(key)) != nil }

    /// Distinguishes a missing key from a placeholder, a refused lookup and other failures
    /// (capability detection and diagnostics). Read-only.
    public func probe(_ key: String) -> SMCKeyProbe {
        let code: UInt32
        do { code = try SMC.fourCC(key) } catch { return .failed("invalid key name") }
        lock.lock(); defer { lock.unlock() }
        if let cached = infoCache[code] { return .present(cached) }
        do {
            let info = try rawKeyInfoLocked(code, key: key)
            guard info.dataSize > 0 else { return .placeholder(info) }
            infoCache[code] = info
            return .present(info)
        } catch SMCError.keyNotFound {
            return .absent
        } catch SMCError.accessDenied {
            return .accessDenied
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public func read(_ key: String) throws -> SMCValue {
        let code = try SMC.fourCC(key)
        lock.lock(); defer { lock.unlock() }
        let info = try keyInfoLocked(code, key: key)
        var input = CSMCParam()
        input.key = code
        input.keyInfo.dataSize = UInt32(info.dataSize)
        input.data8 = UInt8(CSMC_CMD_READ_BYTES)
        let out = try call(&input, key: key)
        if out.result == 0x84 { throw SMCError.keyNotFound(key) }
        guard out.result == 0 else { throw SMCError.smcResult(key: key, code: out.result) }
        var bytes = withUnsafeBytes(of: out.bytes) { Array($0) }
        bytes = Array(bytes.prefix(min(info.dataSize, 32)))
        return SMCValue(info: info, bytes: bytes)
    }

    public func readBytes(_ key: String) throws -> [UInt8] { try read(key).bytes }

    /// Convenience: numeric value or nil if the key is missing/undecodable.
    public func number(_ key: String) -> Double? { (try? read(key))?.doubleValue }

    /// Writes raw bytes. `bytes.count` must equal the key's data size. Requires root.
    public func write(_ key: String, bytes: [UInt8]) throws {
        let code = try SMC.fourCC(key)
        lock.lock(); defer { lock.unlock() }
        let info = try keyInfoLocked(code, key: key)
        guard bytes.count == info.dataSize else {
            throw SMCError.sizeMismatch(key: key, expected: info.dataSize, got: bytes.count)
        }
        var input = CSMCParam()
        input.key = code
        input.keyInfo.dataSize = UInt32(info.dataSize)
        input.data8 = UInt8(CSMC_CMD_WRITE_BYTES)
        withUnsafeMutableBytes(of: &input.bytes) { raw in
            for (i, b) in bytes.enumerated() where i < raw.count { raw[i] = b }
        }
        let out = try call(&input, key: key)
        if out.result == 0x84 { throw SMCError.keyNotFound(key) }
        guard out.result == 0 else {
            // Non-root writes typically come back as a non-zero SMC result.
            if geteuid() != 0 { throw SMCError.notPrivileged(key) }
            throw SMCError.smcResult(key: key, code: out.result)
        }
    }

    // MARK: Enumeration

    public func keyCount() throws -> Int {
        guard let n = try read("#KEY").intValue else { return 0 }
        return n
    }

    public func key(at index: Int) throws -> String {
        lock.lock(); defer { lock.unlock() }
        var input = CSMCParam()
        input.data8 = UInt8(CSMC_CMD_READ_INDEX)
        input.data32 = UInt32(index)
        let out = try call(&input, key: "#\(index)")
        guard out.result == 0 else { throw SMCError.smcResult(key: "#\(index)", code: out.result) }
        return SMC.string(fromFourCC: out.key)
    }

    public func allKeys() throws -> [String] {
        let n = try keyCount()
        var keys: [String] = []
        keys.reserveCapacity(n)
        for i in 0..<n { if let k = try? key(at: i) { keys.append(k) } }
        return keys
    }
}

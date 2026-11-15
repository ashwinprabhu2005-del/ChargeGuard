import Foundation
import IOKit
import ChargeGuardShared

/// Abstraction over the SMC keys that control charging, the adapter input and the MagSafe LED.
/// The helper talks to this protocol so the control loop can be tested with a fake.
public protocol ChargingHardwareControlling: AnyObject {
    var capabilities: HardwareCapabilities { get }
    var dryRun: Bool { get }
    func setChargingEnabled(_ enabled: Bool) throws
    func setAdapterEnabled(_ enabled: Bool) throws
    func setLED(_ color: LEDColor) throws
    func readChargingEnabled() -> Bool?
    func readAdapterEnabled() -> Bool?
    func readLED() -> LEDColor?
    /// Best effort: charging on, adapter on, LED system. Never throws.
    func restoreDefaults()
}

/// Real implementation backed by the AppleSMC.
///
/// Key schemes (values are little-endian on Apple Silicon):
///  - CHTE (ui32, 4 bytes): 01 00 00 00 = inhibit charging, 00 00 00 00 = allow.  (macOS 15 – 26.6 firmware)
///  - CH0B + CH0C (1 byte each): 0x02 = inhibit, 0x00 = allow.                     (older firmware)
///  - CHIE (hex_, 1 byte): 0x08 = adapter input disabled (forced discharge), 0x00 = enabled.
///  - CH0I (1 byte): 0x01 = adapter disabled, 0x00 = enabled.                        (older firmware)
///  - ACLC (ui8): MagSafe LED, see `LEDColor.smcValue`.
///
/// A key is only used when its size, type and write attribute match what these values were
/// verified against (see `ControlKeySpec`). The macOS 26.7 / 27 firmware is reported to turn
/// CHTE/CH0B/CH0C into zero-size placeholders; that is detected and explained in
/// `HardwareCapabilities.unsupportedReason` instead of a generic "unsupported".
public final class ChargingHardware: ChargingHardwareControlling, @unchecked Sendable {
    public let smc: SMC?
    public let dryRun: Bool
    public let capabilities: HardwareCapabilities
    /// Human-readable findings of the key detection (unusable keys and why), for logs and
    /// the debug file. Empty when every key found is usable.
    public let keyDiagnostics: [String]
    private let log: (String) -> Void
    /// The `.ch0bch0c` scheme also writes CH0C (only when that key is present and usable).
    private let writesCH0C: Bool

    /// Dry-run mirror of what would have been written, so reads stay consistent.
    private var dryCharging: Bool = true
    private var dryAdapter: Bool = true
    private var dryLED: LEDColor = .system

    public init(smc: SMC?, dryRun: Bool, log: @escaping (String) -> Void = { _ in }) {
        self.smc = smc
        self.dryRun = dryRun
        self.log = log
        let detection = ChargingHardware.detect(smc: smc)
        capabilities = detection.capabilities
        keyDiagnostics = detection.diagnostics
        writesCH0C = detection.writesCH0C
        log(ChargingHardware.environmentSummary(detection))
        for note in detection.diagnostics { log("SMC: \(note)") }
    }

    public static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(cString: buf)
    }

    /// System firmware version, e.g. "mBoot-18000.161.10" (`IODeviceTree:/chosen`
    /// `system-firmware-version`). The charging keys depend on it, so the helper logs it.
    public static func firmwareVersion() -> String? {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen")
        guard entry != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(entry) }
        guard let value = IORegistryEntryCreateCFProperty(entry, "system-firmware-version" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        let text: String?
        if let data = value as? Data {
            text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        } else {
            text = value as? String
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    public static func detectCapabilities(smc: SMC?) -> HardwareCapabilities {
        detect(smc: smc).capabilities
    }

    // MARK: Detection

    /// Result of probing the control keys.
    struct Detection {
        var capabilities: HardwareCapabilities
        var diagnostics: [String]
        var writesCH0C: Bool
        /// Key → format summary of the keys in use (for the startup log line).
        var usedKeys: [String]
    }

    private static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    static func detect(smc: SMC?) -> Detection {
        guard let smc else {
            return Detection(capabilities: HardwareCapabilities(chargingScheme: .none, adapterScheme: .none,
                                                                hasMagSafeLED: false, isAppleSilicon: isAppleSilicon,
                                                                canWrite: geteuid() == 0,
                                                                modelIdentifier: modelIdentifier()),
                             diagnostics: ["AppleSMC is not available"], writesCH0C: false, usedKeys: [])
        }
        return detect(probe: smc.probe, isAppleSilicon: isAppleSilicon, canWrite: geteuid() == 0,
                      modelIdentifier: modelIdentifier())
    }

    /// Pure detection over a key lookup (unit-tested with fake key tables).
    static func detect(probe: (String) -> SMCKeyProbe, isAppleSilicon: Bool, canWrite: Bool,
                       modelIdentifier: String) -> Detection {
        var diagnostics: [String] = []
        var usedKeys: [String] = []
        var statuses: [String: ControlKeyStatus] = [:]
        func status(_ spec: ControlKeySpec) -> ControlKeyStatus {
            if let known = statuses[spec.key] { return known }
            let result = spec.evaluate(probe(spec.key))
            statuses[spec.key] = result
            if let note = result.diagnostic(for: spec.key) { diagnostics.append(note) }
            if case .usable(let info) = result { usedKeys.append("\(spec.key) \(info.summary)") }
            return result
        }

        // Charging inhibit: CHTE first (current firmware), then CH0B (+ CH0C) on older firmware.
        var charging = ChargingKeyScheme.none
        var writesCH0C = false
        if status(.chte).isUsable {
            charging = .chte
        } else if status(.ch0b).isUsable {
            charging = .ch0bch0c
            writesCH0C = status(.ch0c).isUsable
        }

        // Adapter input disable: CHIE, then CH0I.
        var adapter = AdapterKeyScheme.none
        if status(.chie).isUsable { adapter = .chie }
        else if status(.ch0i).isUsable { adapter = .ch0i }

        let led = status(.aclc).isUsable

        // macOS 26.7 / 27 firmware removed or locked every charging-inhibit key. The adapter
        // input key still works, so the limit can be held by cutting the adapter at the limit
        // and restoring it a few percent lower ("adapter mode").
        var unsupportedReason: String?
        if charging == .none {
            if adapter != .none {
                charging = .adapterOnly
                diagnostics.append("no charging-inhibit key on this firmware: holding the limit with the adapter input (adapter mode)")
            } else {
                let chargingKeys = [ControlKeySpec.chte, .ch0b, .ch0c].compactMap { spec in
                    statuses[spec.key].map { (key: spec.key, status: $0) }
                }
                unsupportedReason = ControlKeyStatus.unsupportedReason(for: chargingKeys)
            }
        }

        let capabilities = HardwareCapabilities(chargingScheme: charging, adapterScheme: adapter, hasMagSafeLED: led,
                                                isAppleSilicon: isAppleSilicon, canWrite: canWrite,
                                                modelIdentifier: modelIdentifier,
                                                unsupportedReason: unsupportedReason)
        return Detection(capabilities: capabilities, diagnostics: diagnostics, writesCH0C: writesCH0C,
                         usedKeys: usedKeys)
    }

    /// "model Mac17,2, firmware mBoot-18000.161.10, macOS 26.6.2 (25G83); control keys: …"
    private static func environmentSummary(_ detection: Detection) -> String {
        let caps = detection.capabilities
        let os = ProcessInfo.processInfo.operatingSystemVersionString
            .replacingOccurrences(of: "Version ", with: "")
            .replacingOccurrences(of: "Build ", with: "")
        let keys = detection.usedKeys.isEmpty ? "none usable" : detection.usedKeys.joined(separator: "; ")
        return "SMC: model \(caps.modelIdentifier.isEmpty ? "unknown" : caps.modelIdentifier), " +
            "firmware \(firmwareVersion() ?? "unknown"), macOS \(os); control keys: \(keys)"
    }

    // MARK: Writing

    private func write(_ key: String, _ bytes: [UInt8]) throws {
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        if dryRun {
            log("[dry-run] would write \(key)=\(hex)")
            return
        }
        guard let smc else { throw SMCError.serviceUnavailable(-1) }
        try smc.write(key, bytes: bytes)
        log("wrote \(key)=\(hex)")
    }

    public func setChargingEnabled(_ enabled: Bool) throws {
        switch capabilities.chargingScheme {
        case .chte:
            try write("CHTE", enabled ? [0x00, 0x00, 0x00, 0x00] : [0x01, 0x00, 0x00, 0x00])
        case .ch0bch0c:
            let v: UInt8 = enabled ? 0x00 : 0x02
            try write("CH0B", [v])
            if writesCH0C { try write("CH0C", [v]) }
        case .adapterOnly:
            // No charging key on this firmware: the limit is held through the adapter input
            // (see `setAdapterEnabled`), so there is nothing to write here.
            break
        case .none:
            throw SMCError.keyNotFound("CHTE/CH0B")
        }
        if dryRun { dryCharging = enabled }
    }

    public func setAdapterEnabled(_ enabled: Bool) throws {
        switch capabilities.adapterScheme {
        case .chie:
            try write("CHIE", [enabled ? 0x00 : 0x08])
        case .ch0i:
            try write("CH0I", [enabled ? 0x00 : 0x01])
        case .none:
            throw SMCError.keyNotFound("CHIE/CH0I")
        }
        if dryRun { dryAdapter = enabled }
    }

    public func setLED(_ color: LEDColor) throws {
        guard capabilities.hasMagSafeLED else { throw SMCError.keyNotFound("ACLC") }
        try write("ACLC", [color.smcValue])
        if dryRun { dryLED = color }
    }

    // MARK: Reading back

    public func readChargingEnabled() -> Bool? {
        if dryRun { return dryCharging }
        guard let smc else { return nil }
        switch capabilities.chargingScheme {
        case .chte:
            guard let b = try? smc.readBytes("CHTE"), let first = b.first else { return nil }
            return first == 0x00 && b.allSatisfy { $0 == 0 }
        case .ch0bch0c:
            guard let b = try? smc.readBytes("CH0B"), let first = b.first else { return nil }
            return first == 0x00
        case .adapterOnly, .none:
            return nil
        }
    }

    public func readAdapterEnabled() -> Bool? {
        if dryRun { return dryAdapter }
        guard let smc else { return nil }
        switch capabilities.adapterScheme {
        case .chie:
            guard let b = try? smc.readBytes("CHIE"), let first = b.first else { return nil }
            return first == 0x00
        case .ch0i:
            guard let b = try? smc.readBytes("CH0I"), let first = b.first else { return nil }
            return first == 0x00
        case .none:
            return nil
        }
    }

    public func readLED() -> LEDColor? {
        if dryRun { return dryLED }
        guard let smc, let b = try? smc.readBytes("ACLC"), let first = b.first else { return nil }
        return LEDColor(smcValue: first)
    }

    public func restoreDefaults() {
        if capabilities.adapterScheme != .none {
            do { try setAdapterEnabled(true) } catch { log("restoreDefaults: adapter: \(error.localizedDescription)") }
        }
        if capabilities.hasChargingKey {
            do { try setChargingEnabled(true) } catch { log("restoreDefaults: charging: \(error.localizedDescription)") }
        }
        if capabilities.hasMagSafeLED {
            do { try setLED(.system) } catch { log("restoreDefaults: led: \(error.localizedDescription)") }
        }
    }
}

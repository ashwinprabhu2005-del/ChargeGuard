import Foundation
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
///  - CHTE (ui32, 4 bytes): 01 00 00 00 = inhibit charging, 00 00 00 00 = allow.  (macOS 15+/new firmware)
///  - CH0B + CH0C (1 byte each): 0x02 = inhibit, 0x00 = allow.                     (older firmware)
///  - CHIE (hex_, 1 byte): 0x08 = adapter input disabled (forced discharge), 0x00 = enabled.
///  - CH0I (1 byte): 0x01 = adapter disabled, 0x00 = enabled.                        (older firmware)
///  - ACLC (ui8): MagSafe LED, see `LEDColor.smcValue`.
public final class ChargingHardware: ChargingHardwareControlling, @unchecked Sendable {
    public let smc: SMC?
    public let dryRun: Bool
    public let capabilities: HardwareCapabilities
    private let log: (String) -> Void

    /// Dry-run mirror of what would have been written, so reads stay consistent.
    private var dryCharging: Bool = true
    private var dryAdapter: Bool = true
    private var dryLED: LEDColor = .system

    public init(smc: SMC?, dryRun: Bool, log: @escaping (String) -> Void = { _ in }) {
        self.smc = smc
        self.dryRun = dryRun
        self.log = log
        self.capabilities = ChargingHardware.detectCapabilities(smc: smc)
    }

    public static func modelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(cString: buf)
    }

    public static func detectCapabilities(smc: SMC?) -> HardwareCapabilities {
        #if arch(arm64)
        let appleSilicon = true
        #else
        let appleSilicon = false
        #endif
        guard let smc else {
            return HardwareCapabilities(chargingScheme: .none, adapterScheme: .none, hasMagSafeLED: false,
                                        isAppleSilicon: appleSilicon, canWrite: geteuid() == 0,
                                        modelIdentifier: modelIdentifier())
        }
        let charging: ChargingKeyScheme
        if smc.hasKey("CHTE") { charging = .chte }
        else if smc.hasKey("CH0B") && smc.hasKey("CH0C") { charging = .ch0bch0c }
        else if smc.hasKey("CH0B") { charging = .ch0bch0c }
        else { charging = .none }

        let adapter: AdapterKeyScheme
        if smc.hasKey("CHIE") { adapter = .chie }
        else if smc.hasKey("CH0I") { adapter = .ch0i }
        else { adapter = .none }

        return HardwareCapabilities(chargingScheme: charging, adapterScheme: adapter,
                                    hasMagSafeLED: smc.hasKey("ACLC"), isAppleSilicon: appleSilicon,
                                    canWrite: geteuid() == 0, modelIdentifier: modelIdentifier())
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
            if smc?.hasKey("CH0C") == true || dryRun { try write("CH0C", [v]) }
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
        case .none:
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
        if capabilities.chargingScheme != .none {
            do { try setChargingEnabled(true) } catch { log("restoreDefaults: charging: \(error.localizedDescription)") }
        }
        if capabilities.hasMagSafeLED {
            do { try setLED(.system) } catch { log("restoreDefaults: led: \(error.localizedDescription)") }
        }
    }
}

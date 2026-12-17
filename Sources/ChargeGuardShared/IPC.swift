import Foundation

// Wire format between the app/CLI and the root helper.
//
// Transport: AF_UNIX stream socket at `CGConstants.socketPath`.
// One request per connection: the client connects, writes ONE JSON object followed by "\n",
// the server replies with ONE JSON object followed by "\n" and closes the connection.
// Encoding: `IPCCodec.encoder` / `IPCCodec.decoder` (dates as seconds since 1970).
// Max message size: `IPCCodec.maxMessageBytes`.
//
// Security: the helper only exposes whitelisted, validated, high-level operations (no raw
// SMC writes, no file paths, no shell commands). Mutating requests are only accepted from
// root or members of the `admin` group (checked with getpeereid).

/// Commands that change runtime behaviour.
public enum HelperCommand: String, Codable, CaseIterable, Sendable {
    case startTopUp
    case stopTopUp
    case startDischarge
    case stopDischarge
    case startCalibration
    case cancelCalibration
    case enableControl
    case disableControl
    /// `value` = charge limit percent.
    case setLimit
    /// `value` = minutes (1...1440).
    case pauseCharging
    case resumeCharging
    /// Re-apply hardware state right now (e.g. after wake).
    case reapply
}

public struct HelperRequest: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case ping          // -> ok + status
        case getStatus     // -> status
        case setConfig     // config -> status
        case command       // command (+ value) -> status
        case getHistory    // historyHours -> history
        case resetDefaults // restore default config & release hardware -> status
    }

    public var kind: Kind
    public var protocolVersion: Int
    public var config: ChargeConfig?
    public var command: HelperCommand?
    public var value: Int?
    public var historyHours: Int?

    public init(kind: Kind, config: ChargeConfig? = nil, command: HelperCommand? = nil, value: Int? = nil,
                historyHours: Int? = nil) {
        self.kind = kind
        self.protocolVersion = CGConstants.protocolVersion
        self.config = config
        self.command = command
        self.value = value
        self.historyHours = historyHours
    }

    public static let ping = HelperRequest(kind: .ping)
    public static let status = HelperRequest(kind: .getStatus)
    public static func set(_ config: ChargeConfig) -> HelperRequest { HelperRequest(kind: .setConfig, config: config) }
    public static func run(_ command: HelperCommand, value: Int? = nil) -> HelperRequest {
        HelperRequest(kind: .command, command: command, value: value)
    }
    public static func history(hours: Int) -> HelperRequest { HelperRequest(kind: .getHistory, historyHours: hours) }
}

public struct HelperResponse: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var status: HelperStatus?
    public var history: [HistorySample]?

    public init(ok: Bool, error: String? = nil, status: HelperStatus? = nil, history: [HistorySample]? = nil) {
        self.ok = ok
        self.error = error
        self.status = status
        self.history = history
    }

    public static func failure(_ message: String) -> HelperResponse { HelperResponse(ok: false, error: message) }
}

/// The helper's view of the setting that keeps macOS from ordering full charges.
public struct FullChargeSkipStatus: Codable, Equatable, Sendable {
    /// The setting is stored for macOS.
    public var stored: Bool
    /// It was changed after the Mac last started: macOS reads it only when it starts.
    public var needsRestart: Bool
    /// Why it could not be stored or removed (nil = fine).
    public var problem: String?

    public init(stored: Bool = false, needsRestart: Bool = false, problem: String? = nil) {
        self.stored = stored
        self.needsRestart = needsRestart
        self.problem = problem
    }
}

/// ChargeGuard's view of macOS's own Charge Limit (System Settings › Battery), which Bypass uses
/// to hold the battery at the limit while the Mac runs on the adapter.
public struct MacOSLimitStatus: Codable, Equatable, Sendable {
    /// This Mac's macOS has a Charge Limit the helper can drive.
    public var supported: Bool
    /// The limit ChargeGuard wants macOS to hold; nil when it is not managing it.
    public var wanted: Int?
    /// The limits macOS reports enforcing right now; nil when they could not be read.
    public var active: [Int]?
    /// macOS enforces the wanted limit.
    public var verified: Bool
    /// ChargeGuard changed macOS's limit and will put the previous one back.
    public var managed: Bool
    /// The limit macOS had stored before ChargeGuard took over (nil = none).
    public var originalLimit: Int?
    /// Why the wanted limit is not in force (nil when it is, or when not managing it).
    public var problem: String?
    /// macOS sees no charger (ChargeGuard has the adapter input cut, or the cable is out): it drops
    /// its limit meanwhile and takes it up again when the charger is back, so nothing is verified.
    public var waitingForCharger: Bool

    public init(supported: Bool = false, wanted: Int? = nil, active: [Int]? = nil, verified: Bool = false,
                managed: Bool = false, originalLimit: Int? = nil, problem: String? = nil,
                waitingForCharger: Bool = false) {
        self.supported = supported
        self.wanted = wanted
        self.active = active
        self.verified = verified
        self.managed = managed
        self.originalLimit = originalLimit
        self.problem = problem
        self.waitingForCharger = waitingForCharger
    }

    enum CodingKeys: String, CodingKey {
        case supported, wanted, active, verified, managed, originalLimit, problem, waitingForCharger
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        supported = try c.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        wanted = try c.decodeIfPresent(Int.self, forKey: .wanted)
        active = try c.decodeIfPresent([Int].self, forKey: .active)
        verified = try c.decodeIfPresent(Bool.self, forKey: .verified) ?? false
        managed = try c.decodeIfPresent(Bool.self, forKey: .managed) ?? false
        originalLimit = try c.decodeIfPresent(Int.self, forKey: .originalLimit)
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        waitingForCharger = try c.decodeIfPresent(Bool.self, forKey: .waitingForCharger) ?? false
    }
}

/// Everything the UI needs to know about the helper's view of the world.
public struct HelperStatus: Codable, Equatable, Sendable {
    public var helperVersion: String
    public var protocolVersion: Int
    /// Dry-run: decisions are computed and logged but never written to the SMC.
    public var dryRun: Bool
    public var capabilities: HardwareCapabilities
    public var config: ChargeConfig
    public var state: ControllerState
    public var mode: ControlMode
    /// Human-readable one-liner, e.g. "Charge limit reached (80%)".
    public var statusMessage: String
    /// Hardware state as last applied.
    public var chargingEnabled: Bool
    public var adapterEnabled: Bool
    public var led: LEDColor
    /// The helper currently holds a power assertion preventing idle sleep.
    public var sleepPrevented: Bool
    public var lowPowerModeEnabled: Bool?
    public var reading: BatteryReading?
    public var lastError: String?
    /// macOS's own Charge Limit as the helper sees it (nil from helpers older than 1.3.0).
    public var macOSLimit: MacOSLimitStatus?
    /// nil from helpers older than 1.4.0.
    public var fullChargeSkip: FullChargeSkipStatus?
    public var startedAt: Date
    public var updatedAt: Date

    public init(helperVersion: String = CGConstants.helperVersion, protocolVersion: Int = CGConstants.protocolVersion,
                dryRun: Bool = false, capabilities: HardwareCapabilities = HardwareCapabilities(),
                config: ChargeConfig = ChargeConfig(), state: ControllerState = ControllerState(),
                mode: ControlMode = .disabled, statusMessage: String = "", chargingEnabled: Bool = true,
                adapterEnabled: Bool = true, led: LEDColor = .system, sleepPrevented: Bool = false,
                lowPowerModeEnabled: Bool? = nil, reading: BatteryReading? = nil, lastError: String? = nil,
                macOSLimit: MacOSLimitStatus? = nil, fullChargeSkip: FullChargeSkipStatus? = nil,
                startedAt: Date = Date(), updatedAt: Date = Date()) {
        self.helperVersion = helperVersion
        self.protocolVersion = protocolVersion
        self.dryRun = dryRun
        self.capabilities = capabilities
        self.config = config
        self.state = state
        self.mode = mode
        self.statusMessage = statusMessage
        self.chargingEnabled = chargingEnabled
        self.adapterEnabled = adapterEnabled
        self.led = led
        self.sleepPrevented = sleepPrevented
        self.lowPowerModeEnabled = lowPowerModeEnabled
        self.reading = reading
        self.lastError = lastError
        self.macOSLimit = macOSLimit
        self.fullChargeSkip = fullChargeSkip
        self.startedAt = startedAt
        self.updatedAt = updatedAt
    }

    public static func preview(mode: ControlMode = .limitReached, limit: Int = 80) -> HelperStatus {
        var cfg = ChargeConfig()
        cfg.chargeLimit = limit
        var status = HelperStatus(dryRun: false,
                                  capabilities: HardwareCapabilities(chargingScheme: .chte, adapterScheme: .chie,
                                                                     hasMagSafeLED: true, isAppleSilicon: true,
                                                                     canWrite: true, modelIdentifier: "Mac17,2"),
                                  config: cfg, mode: mode, statusMessage: previewMessage(mode: mode, config: cfg),
                                  chargingEnabled: mode == .charging || mode == .topUp,
                                  adapterEnabled: mode != .discharging,
                                  led: .system, reading: BatterySnapshot.preview(percent: limit).reading)
        // Keep the operation flags consistent with the mode so previews show active states.
        status.state.dischargeActive = mode == .discharging
        status.state.topUpActive = mode == .topUp
        status.state.heatHold = mode == .heatProtection
        status.state.lastMode = mode
        return status
    }

    private static func previewMessage(mode: ControlMode, config: ChargeConfig) -> String {
        switch mode {
        case .limitReached: return "Charge limit reached (\(config.chargeLimit)%)"
        case .resting: return "Resting — macOS isn't charging, the Mac runs on adapter power"
        case .lowering: return "Lowering to \(config.chargeLimit)% — macOS runs the Mac on battery until it gets there"
        case .weakAdapter: return "This adapter can't keep up right now — the battery is helping"
        case .charging: return "Charging to \(config.chargeLimit)%"
        case .discharging: return "Discharging to \(config.chargeLimit)%"
        case .topUp: return "Topping up to 100%"
        case .sailing: return "Sailing — charging resumes at \(config.sailingLowerBound)%"
        case .heatProtection: return "Battery hot — charging paused"
        case .paused: return "Charging paused"
        case .calibrating: return "Calibration 1/5 — charging to 100%"
        case .full: return "Fully charged"
        case .onBattery: return "On battery"
        case .disabled: return "Charge control is off"
        case .unsupported: return "Charge control is not supported on this Mac"
        }
    }
}

public enum IPCCodec {
    public static let maxMessageBytes = 8 * 1024 * 1024

    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }

    /// Encodes a value as one line (JSON + "\n").
    public static func line<T: Encodable>(_ value: T) throws -> Data {
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }
}

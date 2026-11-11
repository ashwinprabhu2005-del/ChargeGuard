import Foundation
import ChargeCore
import ChargeGuardShared
import SMCKit
@testable import HelperKit

struct FakeError: Error, LocalizedError {
    var message = "simulated failure"
    var errorDescription: String? { message }
}

/// Records every write; simulates the SMC values so read-back works.
final class FakeHardware: ChargingHardwareControlling {
    enum Write: Equatable {
        case charging(Bool)
        case adapter(Bool)
        case led(LEDColor)
    }

    private let lock = NSLock()
    var capabilities: HardwareCapabilities
    var dryRun = false

    private var _writes: [Write] = []
    private(set) var restoreDefaultsCount = 0
    var charging = true
    var adapter = true
    var led: LEDColor = .system

    var chargingError: Error?
    var adapterError: Error?
    var ledError: Error?
    /// Simulates firmware that ignores charging writes (read-back returns the opposite).
    var chargingReadBackLies = false
    /// Simulates macOS driving the MagSafe LED itself: ACLC reads this colour regardless of writes.
    var ledReadBackOverride: LEDColor?

    init(capabilities: HardwareCapabilities = FakeHardware.fullCapabilities) {
        self.capabilities = capabilities
    }

    static let fullCapabilities = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .chie, hasMagSafeLED: true,
                                                       isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac17,2")

    var writes: [Write] { lock.lock(); defer { lock.unlock() }; return _writes }

    func clearWrites() { lock.lock(); _writes.removeAll(); lock.unlock() }

    private func record(_ write: Write) { lock.lock(); _writes.append(write); lock.unlock() }

    func setChargingEnabled(_ enabled: Bool) throws {
        if let chargingError { throw chargingError }
        record(.charging(enabled))
        charging = enabled
    }

    func setAdapterEnabled(_ enabled: Bool) throws {
        if let adapterError { throw adapterError }
        record(.adapter(enabled))
        adapter = enabled
    }

    func setLED(_ color: LEDColor) throws {
        if let ledError { throw ledError }
        record(.led(color))
        led = color
    }

    func readChargingEnabled() -> Bool? {
        guard capabilities.supportsChargeLimit else { return nil }
        return chargingReadBackLies ? !charging : charging
    }

    func readAdapterEnabled() -> Bool? { capabilities.supportsDischarge ? adapter : nil }
    func readLED() -> LEDColor? { capabilities.hasMagSafeLED ? (ledReadBackOverride ?? led) : nil }

    func restoreDefaults() {
        lock.lock()
        restoreDefaultsCount += 1
        lock.unlock()
        charging = true
        adapter = true
        led = .system
    }
}

final class FakeBattery: BatteryProviding {
    var current: BatterySnapshot
    private(set) var readCount = 0

    init(_ snapshot: BatterySnapshot = .preview(percent: 70, charging: true, plugged: true)) {
        current = snapshot
    }

    func snapshot() -> BatterySnapshot {
        readCount += 1
        return current
    }
}

final class ManualClock: HelperClock {
    var now: Date

    init(_ now: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.now = now
    }

    func advance(by seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// A policy whose decisions are set by the test; records commands it receives.
final class ScriptedPolicy: ChargePolicy {
    var decision = ControlDecision(chargingEnabled: true, adapterEnabled: true, led: .system, preventIdleSleep: false,
                                   mode: .charging, message: "Charging to 80%")
    var sleepDecisionOverride: ControlDecision?
    var commandResult: (HelperCommand) -> CommandResult = { _ in CommandResult(ok: true) }
    var dueEntries: [ScheduleEntry] = []
    var lowPowerTarget: Bool?
    private(set) var appliedCommands: [(command: HelperCommand, value: Int?)] = []
    private(set) var evaluateCount = 0
    private(set) var sleepDecisionCount = 0

    func evaluate(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                  capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        evaluateCount += 1
        state.wasPluggedIn = reading.pluggedIn
        return decision
    }

    func apply(_ command: HelperCommand, value: Int?, config: inout ChargeConfig, state: inout ControllerState,
               reading: BatteryReading?, capabilities: HardwareCapabilities, now: Date) -> CommandResult {
        appliedCommands.append((command, value))
        let result = commandResult(command)
        guard result.ok else { return result }
        switch command {
        case .setLimit: config.chargeLimit = value ?? config.chargeLimit
        case .enableControl: config.controlEnabled = true
        case .disableControl: config.controlEnabled = false
        case .startTopUp: state.topUpActive = true
        case .stopTopUp: state.topUpActive = false
        case .pauseCharging: state.pauseChargingUntil = now.addingTimeInterval(Double(value ?? 60) * 60)
        default: break
        }
        return result
    }

    func sleepDecision(config: ChargeConfig, state: inout ControllerState, reading: BatteryReading,
                       capabilities: HardwareCapabilities, now: Date) -> ControlDecision {
        sleepDecisionCount += 1
        return sleepDecisionOverride ?? decision
    }

    func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date, calendar: Calendar) -> [ScheduleEntry] {
        defer { dueEntries = [] }
        return dueEntries
    }

    func lowPowerModeTarget(config: ChargeConfig, reading: BatteryReading) -> Bool? { lowPowerTarget }
}

final class FakeAssertion: PowerAssertionControlling {
    private(set) var isHeld = false
    private(set) var acquireCount = 0
    private(set) var releaseCount = 0
    var acquireError: Error?

    func acquire(reason: String) throws {
        if let acquireError { throw acquireError }
        guard !isHeld else { return }
        isHeld = true
        acquireCount += 1
    }

    func release() {
        guard isHeld else { return }
        isHeld = false
        releaseCount += 1
    }
}

final class FakeLowPowerMode: LowPowerModeControlling {
    var enabled: Bool? = false
    private(set) var setCalls: [Bool] = []
    var setError: Error?
    /// When false, a successful set does not change the reported state (setting ignored).
    var setTakesEffect = true

    func isEnabled() -> Bool? { enabled }

    func setEnabled(_ value: Bool) throws {
        setCalls.append(value)
        if let setError { throw setError }
        if setTakesEffect { enabled = value }
    }
}

struct AllowAll: PeerAuthorizing { func mayMutate(_ peer: PeerCredentials) -> Bool { true } }
struct DenyAll: PeerAuthorizing { func mayMutate(_ peer: PeerCredentials) -> Bool { false } }

/// Collects log lines.
final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = []

    var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
    var sink: (String) -> Void { { [weak self] line in self?.append(line) } }

    private func append(_ line: String) { lock.lock(); _lines.append(line); lock.unlock() }

    func contains(_ text: String) -> Bool { lines.contains { $0.contains(text) } }
    func count(_ text: String) -> Int { lines.filter { $0.contains(text) }.count }
    func clear() { lock.lock(); _lines.removeAll(); lock.unlock() }
}

/// Short temporary directory under /tmp (sun_path is limited to 104 bytes, so the long
/// per-user temporary directory is not usable for sockets).
final class TempDir {
    let path: String

    init() throws {
        path = "/tmp/cg-" + UUID().uuidString.prefix(8).lowercased()
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    var paths: HelperPaths { HelperPaths(supportDirectory: path, logDirectory: path, socketPath: path + "/s.sock") }

    func file(_ name: String) -> String { path + "/" + name }

    func remove() { try? FileManager.default.removeItem(atPath: path) }
}

extension Calendar {
    static let utcGregorian: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
}

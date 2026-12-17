import Foundation
import ChargeCore
import ChargeGuardShared
import SMCKit
import BatteryKit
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
    /// The next N adapter writes fail (transient kIOReturnBusy), then writes work again.
    var adapterFailuresRemaining = 0
    /// Adapter writes "succeed" but the SMC keeps its value (firmware ignores the write).
    var adapterWriteIgnored = false
    /// Simulates firmware that ignores charging writes (read-back returns the opposite).
    var chargingReadBackLies = false
    /// Simulates macOS driving the MagSafe LED itself: ACLC reads this colour regardless of writes.
    var ledReadBackOverride: LEDColor?
    /// Reads of each key (to check how often the SMC is polled).
    private(set) var chargingReads = 0
    private(set) var adapterReads = 0
    private(set) var ledReads = 0

    init(capabilities: HardwareCapabilities = FakeHardware.fullCapabilities) {
        self.capabilities = capabilities
    }

    static let fullCapabilities = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .chie, hasMagSafeLED: true,
                                                       isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac17,2")

    var writes: [Write] { lock.lock(); defer { lock.unlock() }; return _writes }

    func clearWrites() { lock.lock(); _writes.removeAll(); lock.unlock() }

    func resetReadCounts() {
        chargingReads = 0
        adapterReads = 0
        ledReads = 0
    }

    private func record(_ write: Write) { lock.lock(); _writes.append(write); lock.unlock() }

    func setChargingEnabled(_ enabled: Bool) throws {
        if let chargingError { throw chargingError }
        record(.charging(enabled))
        charging = enabled
    }

    /// Called before every adapter write attempt (to check ordering against other work).
    var onAdapterWrite: ((Bool) -> Void)?

    func setAdapterEnabled(_ enabled: Bool) throws {
        onAdapterWrite?(enabled)
        try writeAdapter(enabled)
        record(.adapter(enabled))
    }

    private func writeAdapter(_ enabled: Bool) throws {
        if let adapterError { throw adapterError }
        if adapterFailuresRemaining > 0 {
            adapterFailuresRemaining -= 1
            throw FakeError(message: "kIOReturnBusy")
        }
        if !adapterWriteIgnored { adapter = enabled }
    }

    func setLED(_ color: LEDColor) throws {
        if let ledError { throw ledError }
        record(.led(color))
        led = color
    }

    func readChargingEnabled() -> Bool? {
        guard capabilities.supportsChargeLimit else { return nil }
        chargingReads += 1
        return chargingReadBackLies ? !charging : charging
    }

    func readAdapterEnabled() -> Bool? {
        guard capabilities.supportsDischarge else { return nil }
        adapterReads += 1
        return adapter
    }

    func readLED() -> LEDColor? {
        guard capabilities.hasMagSafeLED else { return nil }
        ledReads += 1
        return ledReadBackOverride ?? led
    }

    /// Like the real implementation: one best-effort attempt per key, errors swallowed.
    func restoreDefaults() {
        lock.lock()
        restoreDefaultsCount += 1
        lock.unlock()
        onAdapterWrite?(true)
        try? writeAdapter(true)
        if chargingError == nil { charging = true }
        if ledError == nil { led = .system }
    }
}

/// Full wake vs. dark wake, set by the test.
final class FakePowerState: SystemPowerStateReading {
    var fullWake: Bool? = true
    private(set) var reads = 0

    func isFullWake() -> Bool? {
        reads += 1
        return fullWake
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

    /// Calendar passed to the latest `dueSchedules` call.
    private(set) var lastCalendar: Calendar?

    func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date, calendar: Calendar) -> [ScheduleEntry] {
        lastCalendar = calendar
        defer { dueEntries = [] }
        return dueEntries
    }

    /// When set, decides the Low Power Mode target per reading (e.g. per power source).
    var lowPowerTargetForReading: ((BatteryReading) -> Bool?)?

    func lowPowerModeTarget(config: ChargeConfig, reading: BatteryReading) -> Bool? {
        lowPowerTargetForReading?(reading) ?? lowPowerTarget
    }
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

/// pmset stand-in: per-source settings plus the effective state for the current source.
final class FakeLowPowerMode: LowPowerModeControlling {
    /// Effective state (`ProcessInfo.isLowPowerModeEnabled`).
    var enabled: Bool? = false
    /// Per-source settings; nil = both equal to `enabled`.
    var perSource: LowPowerModeSettings?
    /// Which profile is active, for the effective state after a change.
    var onAC = true
    private(set) var setCalls: [Bool] = []
    private(set) var scopes: [LowPowerModeScope] = []
    private(set) var settingsReads = 0
    var setError: Error?
    var settingsUnavailable = false
    /// When false, a successful set does not change anything (setting ignored).
    var setTakesEffect = true

    var currentSettings: LowPowerModeSettings { perSource ?? LowPowerModeSettings(battery: enabled, ac: enabled) }

    func isEnabled() -> Bool? { enabled }

    func settings() -> LowPowerModeSettings? {
        settingsReads += 1
        return settingsUnavailable ? nil : currentSettings
    }

    func setEnabled(_ value: Bool, scope: LowPowerModeScope) throws {
        setCalls.append(value)
        scopes.append(scope)
        if let setError { throw setError }
        guard setTakesEffect else { return }
        var settings = currentSettings
        switch scope {
        case .all: settings = LowPowerModeSettings(battery: value, ac: value)
        case .battery: settings.battery = value
        case .ac: settings.ac = value
        }
        perSource = settings
        enabled = onAC ? settings.ac : settings.battery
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


/// A fake macOS Charge Limit: stored settings plus the limits macOS "enforces". A reload makes
/// the enforced limits follow the stored one (unless `reloadTakesEffect` is false).
final class FakeMacOSLimit: MacOSLimitControlling {
    var supported = true
    var storedLimit: Int? = 100
    var storedFeature: Int? = 1
    var active: [Int]? = []
    var reloadTakesEffect = true
    private(set) var writes: [Int?] = []
    private(set) var reloads = 0

    func isSupported() -> Bool { supported }

    func stored() -> StoredLimit { StoredLimit(limit: storedLimit, featureState: storedFeature) }

    func setStored(limit: StoredChange, featureState: StoredChange) throws {
        switch limit {
        case .leave: break
        case .remove: storedLimit = nil; writes.append(nil)
        case .set(let value): storedLimit = value; writes.append(value)
        }
        switch featureState {
        case .leave: break
        case .remove: storedFeature = nil
        case .set(let value): storedFeature = value
        }
    }

    func postReload() {
        reloads += 1
        if reloadTakesEffect { active = storedLimit.map { [$0, $0] } ?? [] }
    }

    func activeLimits() -> [Int]? { active }
}

/// A fake of the stored stand-in dates for macOS's battery check.
final class FakeGaugeCheck: GaugeCheckControlling {
    var storedValue = false
    var boot: Date? = Date(timeIntervalSince1970: 1_799_000_000)
    var error: Error?
    private(set) var writes: [Bool] = []

    func isStored() -> Bool { storedValue }

    func setStored(_ stored: Bool) throws {
        if let error { throw error }
        storedValue = stored
        writes.append(stored)
    }

    func bootDate() -> Date? { boot }
}

import Foundation
import Darwin
import ChargeGuardShared

// macOS's power daemon (powerd) orders a charge to 100% over any Charge Limit when the battery
// gauge's last measurement at rest is 3 days old, or its capacity estimate 14 days old, and
// (whatever this does) when the battery has not been full for 21 days. For the first two it
// accepts stand-in dates from its own preference domain, meant for testing and read only when
// powerd starts. A date far in the future keeps those rules from ever asking.
//
// Found by reading powerd on macOS 27.2 (`-[BatteryPackChargePolicy _chargeToFullDueToDOD0:time:]`
// and `…DueToQMax:`); undocumented, so a macOS update may stop honouring it. powerd logs
// "(Test) Last DOD0 change … too recent" while it does.

/// Names of the stored stand-in dates.
public enum GaugeCheckKeys {
    public static let domain = "com.apple.powerd.batterygauging"
    public static let restMeasurement = "testDOD0UpdateDate"
    public static let capacityMeasurement = "testQmaxUpdateDate"
    /// 1 January 2100.
    public static let farFuture = Date(timeIntervalSince1970: 4_102_444_800)
}

/// Stores and removes the stand-in dates. Replaceable so the logic can be tested.
public protocol GaugeCheckControlling: AnyObject {
    /// Both dates are stored.
    func isStored() -> Bool
    /// Stores or removes both. Needs root.
    func setStored(_ stored: Bool) throws
    /// When the Mac last started (nil when unknown).
    func bootDate() -> Date?
}

/// Live implementation: CFPreferences on powerd's root-owned domain.
public final class SystemGaugeCheck: GaugeCheckControlling {
    private static let keys = [GaugeCheckKeys.restMeasurement, GaugeCheckKeys.capacityMeasurement]

    public init() {}

    public func isStored() -> Bool {
        Self.keys.allSatisfy { key in
            CFPreferencesCopyValue(key as CFString, GaugeCheckKeys.domain as CFString,
                                   kCFPreferencesCurrentUser, kCFPreferencesAnyHost) is Date
        }
    }

    public func setStored(_ stored: Bool) throws {
        // As any other user this would write that user's own domain, which powerd never reads.
        guard geteuid() == 0 else { throw MacOSLimitError("changing macOS's battery check needs root") }
        let domain = GaugeCheckKeys.domain as CFString
        for key in Self.keys {
            CFPreferencesSetValue(key as CFString, stored ? GaugeCheckKeys.farFuture as CFDate : nil, domain,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw MacOSLimitError("could not save the setting for macOS's battery check")
        }
    }

    public func bootDate() -> Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
    }
}

/// For environments without one (tests that don't care): never stored, never writes.
public final class UnavailableGaugeCheck: GaugeCheckControlling {
    public init() {}
    public func isStored() -> Bool { false }
    public func setStored(_ stored: Bool) throws { throw MacOSLimitError("not available") }
    public func bootDate() -> Date? { nil }
}

/// Keeps the stored setting in line with what is wanted, and remembers when it last changed so
/// that "restart your Mac" is said until a restart has happened.
public final class GaugeCheckManager {
    private struct Memory: Codable {
        var changedAt: Date
    }

    private let controller: GaugeCheckControlling
    private let memoryPath: String
    private let dryRun: Bool
    private let info: (String) -> Void
    private let warn: (String) -> Void
    private var memory: Memory?
    private var failure: String?
    private var dryRunNoted: Bool?

    public init(controller: GaugeCheckControlling, memoryPath: String, dryRun: Bool,
                info: @escaping (String) -> Void, warn: @escaping (String) -> Void) {
        self.controller = controller
        self.memoryPath = memoryPath
        self.dryRun = dryRun
        self.info = info
        self.warn = warn
        if let data = FileManager.default.contents(atPath: memoryPath) {
            memory = try? JSONDecoder().decode(Memory.self, from: data)
        }
    }

    public func update(wanted: Bool, now: Date) {
        guard controller.isStored() != wanted else {
            failure = nil
            return
        }
        // Nothing was ever stored by ChargeGuard: leave a setting it didn't make alone.
        guard wanted || memory != nil else { return }
        if dryRun {
            if dryRunNoted != wanted {
                dryRunNoted = wanted
                info("[dry-run] would \(wanted ? "store" : "remove") the setting that keeps macOS from ordering full charges")
            }
            return
        }
        do {
            try controller.setStored(wanted)
            failure = nil
            memory = Memory(changedAt: now)
            save()
            info("\(wanted ? "stored" : "removed") the setting that keeps macOS from ordering full charges " +
                 "(macOS reads it at its next start)")
        } catch {
            let message = "Could not \(wanted ? "store" : "remove") the full-charge setting: \(error.localizedDescription)"
            if failure != message { warn(message) }
            failure = message
        }
    }

    public var status: FullChargeSkipStatus {
        var needsRestart = false
        if let changedAt = memory?.changedAt, let boot = controller.bootDate() { needsRestart = changedAt > boot }
        return FullChargeSkipStatus(stored: controller.isStored(), needsRestart: needsRestart, problem: failure)
    }

    private func save() {
        guard let memory, let data = try? JSONEncoder().encode(memory) else { return }
        do {
            try data.write(to: URL(fileURLWithPath: memoryPath), options: .atomic)
        } catch {
            warn("could not save \(memoryPath): \(error.localizedDescription)")
        }
    }
}

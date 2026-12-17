import Foundation
import Darwin
import notify
import ChargeGuardShared

// macOS's own Charge Limit (System Settings › Battery, macOS 26.4+), used by Bypass.
//
// When the limit is reached macOS stops charging and keeps the Mac on the adapter, which
// ChargeGuard's adapter mode cannot do. Settings only offers 80–100%, but the limit is kept as an
// ordinary stored setting that PowerUIAgent (a root daemon) turns into a limit macOS enforces
// itself. Only the request that Settings uses checks the 80% minimum; a lower value written to
// the stored setting is picked up unchecked when PowerUIAgent is told to reload (this is what
// batt v0.9+ and a Battery Toolkit macOS 27 fork do, and it was verified on this Mac: 79% was
// listed within seconds and macOS ran the Mac on battery to get there).
//
// This is private and undocumented, so everything here verifies instead of assuming: the
// limit counts as set only when `pmset -g battlimit` lists it, and a limit macOS doesn't apply
// is reported. (While Bypass is on ChargeGuard never switches the Mac to battery power by
// itself, not even when the battery charges past the limit; see the engine.)

/// Names macOS uses for its stored Charge Limit.
public enum MacOSLimitKeys {
    /// Root-owned preference domain of PowerUIAgent's smart-charging state.
    public static let domain = "com.apple.smartcharging.topoffprotection"
    /// The manual limit, in percent.
    public static let limitKey = "mclLimitValue"
    /// 1 once the manual Charge Limit is switched on.
    public static let featureKey = "MCLFeatureState"
    /// Darwin notification that makes PowerUIAgent reload the stored settings.
    public static let reloadNotification = "com.apple.smartcharging.defaultschanged"
}

/// The stored settings (nil = key not present).
public struct StoredLimit: Equatable, Sendable {
    public var limit: Int?
    public var featureState: Int?

    public init(limit: Int? = nil, featureState: Int? = nil) {
        self.limit = limit
        self.featureState = featureState
    }
}

/// What to do with one stored key.
public enum StoredChange: Equatable, Sendable {
    case leave
    case remove
    case set(Int)
}

public struct MacOSLimitError: Error, LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Reads and changes macOS's Charge Limit. Replaceable so the logic can be tested.
public protocol MacOSLimitControlling: AnyObject {
    /// macOS has a Charge Limit this controller can drive.
    func isSupported() -> Bool
    func stored() -> StoredLimit
    /// Writes the stored settings. Needs root.
    func setStored(limit: StoredChange, featureState: StoredChange) throws
    /// Tells PowerUIAgent to reload the stored settings.
    func postReload()
    /// The limits macOS enforces right now (`pmset -g battlimit`); nil when they cannot be read.
    func activeLimits() -> [Int]?
}

/// Live implementation: CFPreferences on the root-owned domain, a Darwin notification, and
/// `/usr/bin/pmset -g battlimit` to see what macOS enforces.
public final class SystemMacOSLimit: MacOSLimitControlling {
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 4) {
        self.timeout = timeout
    }

    public func isSupported() -> Bool {
        FileManager.default.fileExists(atPath: "/usr/libexec/PowerUIAgent") && activeLimits() != nil
    }

    public func stored() -> StoredLimit {
        StoredLimit(limit: Self.read(MacOSLimitKeys.limitKey), featureState: Self.read(MacOSLimitKeys.featureKey))
    }

    public func setStored(limit: StoredChange, featureState: StoredChange) throws {
        // As any other user this would write that user's own domain, which macOS never reads.
        guard geteuid() == 0 else { throw MacOSLimitError("changing macOS's Charge Limit needs root") }
        try Self.write(MacOSLimitKeys.limitKey, limit)
        try Self.write(MacOSLimitKeys.featureKey, featureState)
        let domain = MacOSLimitKeys.domain as CFString
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw MacOSLimitError("could not save macOS's stored Charge Limit")
        }
    }

    public func postReload() {
        _ = notify_post(MacOSLimitKeys.reloadNotification)
    }

    public func activeLimits() -> [Int]? {
        guard let result = ProcessRunner.run(executable: "/usr/bin/pmset", arguments: ["-g", "battlimit"],
                                             timeout: timeout),
              !result.timedOut, result.terminationStatus == 0 else { return nil }
        return SystemChargeLimitParser.limits(fromPMSetOutput: String(decoding: result.output, as: UTF8.self))
    }

    private static func read(_ key: String) -> Int? {
        let value = CFPreferencesCopyValue(key as CFString, MacOSLimitKeys.domain as CFString,
                                           kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (value as? NSNumber)?.intValue
    }

    private static func write(_ key: String, _ change: StoredChange) throws {
        let value: CFPropertyList?
        switch change {
        case .leave: return
        case .remove: value = nil
        case .set(let number): value = number as CFNumber
        }
        CFPreferencesSetValue(key as CFString, value, MacOSLimitKeys.domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}

/// What ChargeGuard changed in macOS's stored Charge Limit, so it can be put back.
public struct MacOSLimitMemory: Codable, Equatable, Sendable {
    /// ChargeGuard took the limit over and owes a restore.
    public var managed = false
    /// The stored limit before ChargeGuard took over (nil = no such key).
    public var originalLimit: Int?
    public var originalFeatureState: Int?

    public init(managed: Bool = false, originalLimit: Int? = nil, originalFeatureState: Int? = nil) {
        self.managed = managed
        self.originalLimit = originalLimit
        self.originalFeatureState = originalFeatureState
    }
}

/// `macos-limit.json` in the helper's support directory.
public struct MacOSLimitMemoryStore: Sendable {
    public let path: String

    public init(path: String) { self.path = path }

    public func load() -> MacOSLimitMemory {
        guard let data = FileManager.default.contents(atPath: path),
              let memory = try? JSONDecoder().decode(MacOSLimitMemory.self, from: data) else { return MacOSLimitMemory() }
        return memory
    }

    public func save(_ memory: MacOSLimitMemory) throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(memory).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    public func remove() { unlink(path) }
}

/// ChargeGuard 1.2 kept this in the user's home (the app set the limit then). A helper
/// that finds it takes over the "put the previous limit back" duty from there.
public struct LegacyLimitMemory: Sendable {
    public var original: Int?
    public var path: String

    /// The first managed memory file of any user, or nil.
    public static func find(usersDirectory: String = "/Users") -> LegacyLimitMemory? {
        struct File: Decodable { var managed: Bool?; var original: Int? }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: usersDirectory)) ?? []
        for name in names.sorted() {
            let path = "\(usersDirectory)/\(name)/Library/Application Support/ChargeGuard/native-limit.json"
            guard let data = FileManager.default.contents(atPath: path),
                  let file = try? JSONDecoder().decode(File.self, from: data), file.managed == true else { continue }
            return LegacyLimitMemory(original: file.original, path: path)
        }
        return nil
    }
}

public enum MacOSLimitPolicy {
    /// The limit macOS should enforce, or nil when it is not ChargeGuard's to manage.
    ///
    /// Bypass holds the charge limit, except while Top Up or calibration need a full battery:
    /// then macOS's limit is lifted so it doesn't stop them.
    public static func wanted(config: ChargeConfig, state: ControllerState, capabilities: HardwareCapabilities) -> Int? {
        guard capabilities.limitsViaAdapter, config.bypassActive else { return nil }
        return state.topUpActive || state.calibration != nil ? 100 : config.chargeLimit
    }

    /// Whether the limits macOS reports enforce `wanted`. 100 means "no limit": nothing below it.
    public static func matches(_ wanted: Int, active: [Int]?) -> Bool {
        guard let active else { return false }
        if wanted >= 100 { return active.allSatisfy { $0 >= 100 } }
        return active.contains(wanted)
    }
}

/// Sets, checks and restores macOS's Charge Limit for Bypass.
///
/// - `update(wanted:)` runs on every helper evaluation and is cheap when nothing changed: the
///   stored values and `pmset -g battlimit` are only read when the wanted limit changed, while a
///   change waits to be picked up, and every `recheckInterval` (somebody may have moved the
///   slider in System Settings).
/// - Before the first change the user's own stored limit is saved (`macos-limit.json`); it is put
///   back when Bypass ends or the helper is told to restore defaults (not when it merely stops:
///   macOS keeps holding the limit while the helper restarts or is updated).
/// - A limit counts as set only when macOS lists it. macOS applies a changed limit at its next
///   battery event (a percentage change, a plug event), not when it is told: with a 20 W charger
///   that took five minutes. So a limit that is not listed yet is just "pending" for
///   `verifyTimeout`; only after that is it reported as a problem and another attempt follows
///   after `retryInterval`. While macOS itself suspends the limit to charge to full (its gauge
///   recalibration) nothing is overdue.
/// - In dry-run mode the intended change is only logged.
/// - Confined to one queue by its caller.
public final class MacOSLimitManager {
    /// How long a written limit may stay unlisted before it counts as a problem.
    public static let verifyTimeout: TimeInterval = 15 * 60
    /// The reload signal is sent once more this long after the first.
    public static let reloadAgainAfter: TimeInterval = 20
    /// A pending limit is checked on every evaluation for this long, then every `pendingCheckInterval`.
    public static let pendingFastPhase: TimeInterval = 60
    public static let pendingCheckInterval: TimeInterval = 30
    public static let recheckInterval: TimeInterval = 120
    public static let retryInterval: TimeInterval = 300
    public static let supportRecheckInterval: TimeInterval = 300

    private let controller: MacOSLimitControlling
    private let store: MacOSLimitMemoryStore?
    private let dryRun: Bool
    private let info: (String) -> Void
    private let warn: (String) -> Void
    private let findLegacy: () -> LegacyLimitMemory?

    private var memory: MacOSLimitMemory
    private var supported: Bool?
    private var supportCheckedAt: Date?
    private var pending: (wanted: Int, since: Date, reloadedAgain: Bool)?
    private var lastCheck: Date?
    private var lastFailure: Date?
    private var reportedProblem: String?
    private var lastChargerVisible: Bool?

    public private(set) var status = MacOSLimitStatus()

    public init(controller: MacOSLimitControlling, memoryPath: String?, dryRun: Bool,
                info: @escaping (String) -> Void, warn: @escaping (String) -> Void,
                findLegacy: @escaping () -> LegacyLimitMemory? = { LegacyLimitMemory.find() }) {
        self.controller = controller
        store = memoryPath.map(MacOSLimitMemoryStore.init(path:))
        self.dryRun = dryRun
        self.info = info
        self.warn = warn
        self.findLegacy = findLegacy
        memory = store?.load() ?? MacOSLimitMemory()
        status = MacOSLimitStatus(managed: memory.managed, originalLimit: memory.originalLimit)
    }

    /// A problem worth showing next to the Bypass setting; nil when all is well.
    public var problem: String? { status.problem }

    // MARK: Update

    /// `chargerVisible`: macOS sees a charger. It does not while ChargeGuard has the adapter input
    /// cut (discharge, pause, heat protection) or the cable is out; macOS then drops its limit
    /// (about five minutes later, as observed) and takes it up again when the charger is back, so
    /// the limit is only written meanwhile, never verified or reported as a problem.
    /// `suspendedByMacOS`: macOS is charging to full over the limit, so a limit it doesn't list
    /// meanwhile is not overdue.
    public func update(wanted: Int?, chargerVisible: Bool = true, suspendedByMacOS: Bool = false, now: Date) {
        guard checkSupported(now: now) else {
            status = MacOSLimitStatus(supported: false, wanted: wanted, managed: memory.managed,
                                      originalLimit: memory.originalLimit,
                                      problem: wanted == nil ? nil : "macOS's Charge Limit isn't available on this Mac")
            return
        }
        guard let wanted else {
            if memory.managed {
                restoreOriginal(reason: "Bypass is off", now: now, force: false)
            } else {
                pending = nil
                lastCheck = nil
                status = MacOSLimitStatus(supported: true)
            }
            return
        }
        apply(wanted, chargerVisible: chargerVisible, suspendedByMacOS: suspendedByMacOS, now: now)
    }

    private func apply(_ wanted: Int, chargerVisible: Bool, suspendedByMacOS: Bool, now: Date) {
        let chargerChanged = lastChargerVisible != chargerVisible
        lastChargerVisible = chargerVisible
        if chargerVisible, !chargerChanged, let failure = lastFailure, now >= failure,
           now.timeIntervalSince(failure) < Self.retryInterval {
            status.wanted = wanted
            return
        }
        let wantedChanged = status.wanted != wanted
        // A pending limit is looked at on every evaluation for the first minute, then every half
        // minute: each look runs `pmset`, and macOS may need many minutes.
        let pendingDue: Bool = {
            guard let pending else { return false }
            let spacing = now.timeIntervalSince(pending.since) < Self.pendingFastPhase ? 0 : Self.pendingCheckInterval
            return lastCheck.map { now < $0 || now.timeIntervalSince($0) >= spacing } ?? true
        }()
        let due = pendingDue || wantedChanged || chargerChanged
            || (lastCheck.map { now < $0 || now.timeIntervalSince($0) >= Self.recheckInterval } ?? true)
        guard due else { return }
        lastCheck = now

        if !chargerVisible {
            hiddenChargerUpdate(wanted, now: now)
            return
        }

        takeOver(now: now)
        let stored = controller.stored()
        let active = controller.activeLimits()
        let storedRight = stored.limit == wanted && (wanted >= 100 || stored.featureState == 1)

        if storedRight, MacOSLimitPolicy.matches(wanted, active: active) {
            if pending != nil || lastFailure != nil { info("macOS now enforces the \(wanted)% Charge Limit") }
            pending = nil
            lastFailure = nil
            reportedProblem = nil
            status = MacOSLimitStatus(supported: true, wanted: wanted, active: active, verified: true,
                                      managed: memory.managed, originalLimit: memory.originalLimit)
            return
        }

        if storedRight, suspendedByMacOS, pending?.wanted == wanted {
            // The wait for macOS starts over when it has finished charging to full.
            pending?.since = now
        }

        if storedRight, let waiting = pending, waiting.wanted == wanted {
            // Written, not listed yet: macOS applies it at its next battery event (minutes on a slow charger).
            let waited = now.timeIntervalSince(waiting.since)
            if waited >= Self.verifyTimeout {
                pending = nil
                lastFailure = now
                fail("macOS still hasn't applied the \(wanted)% Charge Limit, so the battery may charge past it " +
                     "(ChargeGuard keeps asking)", wanted: wanted, active: active)
                return
            }
            if waited >= Self.reloadAgainAfter, !waiting.reloadedAgain {
                pending?.reloadedAgain = true
                if !dryRun { controller.postReload() }
            }
            status = MacOSLimitStatus(supported: true, wanted: wanted, active: active, verified: false,
                                      managed: memory.managed, originalLimit: memory.originalLimit)
            return
        }

        // The stored limit differs (first time, changed limit, or someone else changed it), or
        // macOS lists something else although the stored value is right: write and reload.
        if dryRun {
            info("[dry-run] would set macOS's Charge Limit to \(wanted)% " +
                 "(stored \(stored.limit.map(String.init) ?? "none"), enforced \(active.map { "\($0)" } ?? "unknown"))")
            status = MacOSLimitStatus(supported: true, wanted: wanted, active: active, verified: false,
                                      managed: memory.managed, originalLimit: memory.originalLimit)
            return
        }
        do {
            let feature: StoredChange = wanted < 100 && stored.featureState != 1 ? .set(1) : .leave
            try controller.setStored(limit: .set(wanted), featureState: feature)
            controller.postReload()
            pending = (wanted, now, false)
            lastFailure = nil
            reportedProblem = nil
            info("set macOS's Charge Limit to \(wanted)% (was \(stored.limit.map { "\($0)%" } ?? "not set"))")
            status = MacOSLimitStatus(supported: true, wanted: wanted, active: active, verified: false,
                                      managed: memory.managed, originalLimit: memory.originalLimit)
        } catch {
            lastFailure = now
            pending = nil
            fail("Could not set macOS's Charge Limit: \(error.localizedDescription)", wanted: wanted, active: active)
        }
    }

    /// No charger for macOS to see: make sure the stored limit is right (macOS reads it when the
    /// charger is back) and wait, without verifying anything or reporting a problem.
    private func hiddenChargerUpdate(_ wanted: Int, now: Date) {
        pending = nil
        lastFailure = nil
        reportedProblem = nil
        takeOver(now: now)
        let stored = controller.stored()
        let storedRight = stored.limit == wanted && (wanted >= 100 || stored.featureState == 1)
        if !storedRight {
            if dryRun {
                info("[dry-run] would set macOS's Charge Limit to \(wanted)% (no charger visible to macOS right now)")
            } else {
                do {
                    let feature: StoredChange = wanted < 100 && stored.featureState != 1 ? .set(1) : .leave
                    try controller.setStored(limit: .set(wanted), featureState: feature)
                    info("set macOS's Charge Limit to \(wanted)% (was \(stored.limit.map { "\($0)%" } ?? "not set"); " +
                         "macOS applies it when the charger is back)")
                } catch {
                    lastFailure = now
                    fail("Could not set macOS's Charge Limit: \(error.localizedDescription)", wanted: wanted, active: nil)
                    return
                }
            }
        }
        status = MacOSLimitStatus(supported: true, wanted: wanted, active: nil, verified: false,
                                  managed: memory.managed, originalLimit: memory.originalLimit,
                                  waitingForCharger: true)
    }

    /// Remembers the user's own limit before the first change (or adopts the 1.2 app's note).
    private func takeOver(now: Date) {
        guard !memory.managed else { return }
        let stored = controller.stored()
        var original = stored.limit
        var legacy: LegacyLimitMemory?
        if memory == MacOSLimitMemory(), let found = findLegacy() {
            legacy = found
            original = found.original
            info("taking over macOS's Charge Limit from ChargeGuard 1.2 (the limit to restore is \(original.map { "\($0)%" } ?? "none"))")
        }
        memory = MacOSLimitMemory(managed: true, originalLimit: original, originalFeatureState: stored.featureState)
        if !dryRun {
            do {
                try store?.save(memory)
                if let legacy { unlink(legacy.path) }
            } catch {
                warn("could not save macos-limit.json: \(error.localizedDescription)")
            }
        }
    }

    private func fail(_ message: String, wanted: Int, active: [Int]?) {
        status = MacOSLimitStatus(supported: true, wanted: wanted, active: active, verified: false,
                                  managed: memory.managed, originalLimit: memory.originalLimit, problem: message)
        if reportedProblem != message {
            reportedProblem = message
            warn(message)
        }
    }

    // MARK: Restore

    /// Puts the user's own stored limit back, if ChargeGuard changed it. `force` skips the
    /// retry spacing (explicit reset, uninstall).
    public func restoreOriginal(reason: String, now: Date, force: Bool) {
        // A note left by ChargeGuard 1.2 (the app set the limit then) is honoured as well.
        var legacy: LegacyLimitMemory?
        if !memory.managed {
            guard let found = findLegacy() else { return }
            legacy = found
            memory = MacOSLimitMemory(managed: true, originalLimit: found.original,
                                      originalFeatureState: controller.stored().featureState)
        }
        if !force, let failure = lastFailure, now >= failure, now.timeIntervalSince(failure) < Self.retryInterval {
            return
        }
        if dryRun {
            info("[dry-run] would restore macOS's Charge Limit to \(memory.originalLimit.map { "\($0)%" } ?? "not set") (\(reason))")
            return
        }
        do {
            try controller.setStored(limit: memory.originalLimit.map { .set($0) } ?? .remove,
                                     featureState: memory.originalFeatureState.map { .set($0) } ?? .remove)
            controller.postReload()
            info("restored macOS's Charge Limit to \(memory.originalLimit.map { "\($0)%" } ?? "not set") (\(reason))")
            memory = MacOSLimitMemory()
            store?.remove()
            if let legacy { unlink(legacy.path) }
            pending = nil
            lastFailure = nil
            reportedProblem = nil
            lastCheck = nil
            status = MacOSLimitStatus(supported: true)
        } catch {
            lastFailure = now
            let message = "Could not restore macOS's Charge Limit: \(error.localizedDescription)"
            status = MacOSLimitStatus(supported: true, managed: true, originalLimit: memory.originalLimit, problem: message)
            if reportedProblem != message {
                reportedProblem = message
                warn(message)
            }
        }
    }

    // MARK: Support

    private func checkSupported(now: Date) -> Bool {
        if supported == true { return true }
        if let checked = supportCheckedAt, now >= checked, now.timeIntervalSince(checked) < Self.supportRecheckInterval {
            return supported ?? false
        }
        supportCheckedAt = now
        supported = controller.isSupported()
        return supported ?? false
    }
}

/// For environments without macOS's Charge Limit (tests, dry runs on other Macs).
public final class UnavailableMacOSLimit: MacOSLimitControlling {
    public init() {}
    public func isSupported() -> Bool { false }
    public func stored() -> StoredLimit { StoredLimit() }
    public func setStored(limit: StoredChange, featureState: StoredChange) throws {
        throw MacOSLimitError("macOS's Charge Limit is not available")
    }
    public func postReload() {}
    public func activeLimits() -> [Int]? { nil }
}

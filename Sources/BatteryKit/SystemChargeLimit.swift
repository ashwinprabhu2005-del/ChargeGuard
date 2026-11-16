import Foundation

/// Parses `pmset -g battlimit` (macOS 26.4+), which lists the battery level limits powerd
/// enforces — most notably the user's Charge Limit from System Settings › Battery, owned by
/// PowerUIAgent. Sample output on the target M5 (limit set back to 100%):
///
///     Battery level limits:
///     (
///             {
///             Terminated = 0;
///             chargeSocLimitDrain = 1;
///             chargeSocLimitIsEOC = 1;
///             chargeSocLimitNoChargeToFull = 0;
///             chargeSocLimitOwner = 413;
///             chargeSocLimitReason = manualChargeLimit;
///             chargeSocLimitSoc = 100;
///         }
///     )
///
/// When such a limit is below 100%, macOS stops charging there (and may drain toward it),
/// which ChargeGuard cannot override: Top Up and calibration would wait forever.
enum SystemChargeLimitParser {
    /// The lowest limit among the active (not terminated) entries, 100 when none is below
    /// 100 or the list is empty, nil when the output cannot be understood.
    static func effectiveLimit(fromPMSetOutput output: String) -> Int? {
        entries(in: output).map { $0.min() ?? 100 }
    }

    /// Every active (not terminated) limit macOS lists, in order. Empty when it says that no
    /// limits are set, nil when the output cannot be understood (e.g. macOS before 26.4).
    static func limits(fromPMSetOutput output: String) -> [Int]? {
        if output.contains("No battery level limits set") { return [] }
        return entries(in: output)
    }

    private static func entries(in output: String) -> [Int]? {
        guard let open = output.firstIndex(of: "("), let close = output.lastIndex(of: ")"), open < close else {
            return nil
        }
        let list = String(output[open...close])
        guard let data = list.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let entries = plist as? [Any] else { return nil }

        var limits: [Int] = []
        for case let entry as [String: Any] in entries {
            if RegistryValue.bool(entry["Terminated"]) == true { continue }
            guard let soc = RegistryValue.int(entry["chargeSocLimitSoc"]), (1...100).contains(soc) else { continue }
            limits.append(soc)
        }
        return limits
    }
}

/// Caches the macOS Charge Limit, refreshing it in the background at most every few minutes,
/// so `BatteryReader.snapshot()` never waits for a subprocess (it also runs in the helper's
/// sleep handler).
final class SystemChargeLimitMonitor: @unchecked Sendable {
    static let shared = SystemChargeLimitMonitor()

    /// How long a value is used before it is refreshed.
    static let refreshInterval: TimeInterval = 5 * 60

    private let lock = NSLock()
    private var cached: Int?
    private var refreshedAt: Date?
    private var refreshing = false

    private let isAvailable: Bool
    private let queue: DispatchQueue
    private let fetch: @Sendable () -> String?

    /// The Charge Limit exists from macOS 26.4; earlier versions are never asked.
    init(isAvailable: Bool = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26,
         queue: DispatchQueue = DispatchQueue(label: "com.chargeguard.battlimit", qos: .utility),
         fetch: @escaping @Sendable () -> String? = { SystemChargeLimitMonitor.runPMSet() }) {
        self.isAvailable = isAvailable
        self.queue = queue
        self.fetch = fetch
    }

    /// The most recently read limit (nil until the first read finished or when unknown).
    /// Starts a background refresh when the value is missing or older than
    /// `refreshInterval`; never blocks.
    func currentLimit(now: Date = Date()) -> Int? {
        guard isAvailable else { return nil }
        lock.lock()
        let stale = refreshedAt.map { now < $0 || now.timeIntervalSince($0) >= Self.refreshInterval } ?? true
        let startRefresh = stale && !refreshing
        if startRefresh { refreshing = true }
        let value = cached
        lock.unlock()

        if startRefresh {
            queue.async { [self] in
                let limit = fetch().flatMap(SystemChargeLimitParser.effectiveLimit(fromPMSetOutput:))
                lock.lock()
                cached = limit
                refreshedAt = now
                refreshing = false
                lock.unlock()
            }
        }
        return value
    }

    /// Read-only `pmset -g battlimit` (fixed absolute path and arguments).
    static func runPMSet() -> String? {
        guard let result = ProcessRunner.run(executable: "/usr/bin/pmset", arguments: ["-g", "battlimit"], timeout: 5),
              !result.timedOut, result.terminationStatus == 0 else { return nil }
        return String(decoding: result.output, as: UTF8.self)
    }
}

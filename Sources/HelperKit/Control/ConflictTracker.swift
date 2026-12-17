import Foundation

/// Remembers when a hardware value was found different from what ChargeGuard applied, and
/// decides when to stop re-asserting it on every evaluation.
///
/// Two kinds of disagreement are counted: an *external change* (the key was correct after
/// ChargeGuard's write and later read something else: another battery tool such as
/// AlDente, or macOS) and a *mismatch* (the key did not read back what was just written).
/// A key that disagreed on `threshold` separate occasions inside `window` is *contested*:
/// corrections are then written at most every `backoff`, so two tools never fight every 10 s.
struct ConflictTracker {
    enum Key: String, CaseIterable {
        case charging, adapter, led
    }

    enum Kind {
        case external, mismatch
    }

    /// Disagreements older than this are forgotten.
    var window: TimeInterval = 10 * 60
    /// Disagreements inside `window` that make a key contested.
    var threshold = 3
    /// While a key is contested, it is rewritten at most this often.
    var backoff: TimeInterval = 5 * 60
    /// Disagreements closer together than this are one episode: moving a charger makes the SMC
    /// disagree several times within a second.
    var episodeGap: TimeInterval = 5

    private var events: [Key: [(at: Date, kind: Kind)]] = [:]
    private var lastWrite: [Key: Date] = [:]

    mutating func record(_ key: Key, _ kind: Kind, now: Date) {
        events[key] = recent(key, now: now) + [(now, kind)]
    }

    /// Disagreements (of any kind, or of `kind`) inside the window.
    func count(_ key: Key, kind: Kind? = nil, now: Date) -> Int {
        recent(key, now: now).filter { kind == nil || $0.kind == kind }.count
    }

    /// Separate occasions (see `episodeGap`) on which the key disagreed inside the window, in
    /// any way or as `kind`.
    func episodes(_ key: Key, kind: Kind? = nil, now: Date) -> Int {
        let times = recent(key, now: now).filter { kind == nil || $0.kind == kind }.map(\.at).sorted()
        var count = 0
        var previous: Date?
        for time in times {
            if previous.map({ time.timeIntervalSince($0) >= episodeGap }) ?? true { count += 1 }
            previous = time
        }
        return count
    }

    func isContested(_ key: Key, now: Date) -> Bool { episodes(key, now: now) >= threshold }

    /// False while `key` is contested and was written less than `backoff` ago. A clock that
    /// moved backwards never blocks a write.
    func mayWrite(_ key: Key, now: Date) -> Bool {
        guard isContested(key, now: now), let last = lastWrite[key] else { return true }
        let elapsed = now.timeIntervalSince(last)
        return elapsed < 0 || elapsed >= backoff
    }

    mutating func noteWrite(_ key: Key, now: Date) { lastWrite[key] = now }

    /// Disagreements inside the window; entries "in the future" (clock moved backwards by
    /// more than the window) are dropped too.
    private func recent(_ key: Key, now: Date) -> [(at: Date, kind: Kind)] {
        (events[key] ?? []).filter { abs(now.timeIntervalSince($0.at)) <= window }
    }
}

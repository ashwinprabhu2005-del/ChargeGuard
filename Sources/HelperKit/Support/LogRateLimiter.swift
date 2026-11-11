import Foundation

/// Limits repetitive log lines per key (e.g. per peer uid), so an unprivileged process
/// cannot grow the root-owned helper.log at will: the first `burst` lines of each `window`
/// are written, the rest are counted and summarised in one line when the window ends.
final class LogRateLimiter: @unchecked Sendable {
    let burst: Int
    let window: TimeInterval
    private let now: () -> Date
    private let lock = NSLock()
    private var buckets: [String: Bucket] = [:]
    /// Keys kept at most (older ones are dropped first, so memory stays bounded).
    private let maxKeys = 256

    private struct Bucket {
        var start: Date
        var count = 0
        var suppressed = 0
    }

    init(burst: Int = 5, window: TimeInterval = 60, now: @escaping () -> Date = { Date() }) {
        self.burst = max(1, burst)
        self.window = window
        self.now = now
    }

    /// Logs `message` as a warning unless `key` already used its burst in this window.
    func warn(_ logger: HelperLogger, key: String, _ message: @autoclosure () -> String) {
        let (allowed, suppressedBefore) = check(key)
        if suppressedBefore > 0 {
            logger.warn("suppressed \(suppressedBefore) similar warnings (\(key)) in the last \(Int(window)) s")
        }
        if allowed { logger.warn(message()) }
    }

    /// Whether to log now, and how many lines of the previous window were suppressed.
    func check(_ key: String) -> (allowed: Bool, suppressedBefore: Int) {
        let t = now()
        lock.lock()
        defer { lock.unlock() }
        var bucket = buckets[key] ?? Bucket(start: t)
        var suppressedBefore = 0
        if abs(t.timeIntervalSince(bucket.start)) >= window {
            suppressedBefore = bucket.suppressed
            bucket = Bucket(start: t)
        }
        bucket.count += 1
        let allowed = bucket.count <= burst
        if !allowed { bucket.suppressed += 1 }
        buckets[key] = bucket
        if buckets.count > maxKeys {
            let expired = buckets.filter { abs(t.timeIntervalSince($0.value.start)) >= window }.map(\.key)
            expired.forEach { buckets.removeValue(forKey: $0) }
            if buckets.count > maxKeys { buckets = [key: bucket] }
        }
        return (allowed, suppressedBefore)
    }
}

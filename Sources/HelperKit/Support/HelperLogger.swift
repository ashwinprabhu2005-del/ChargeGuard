import Foundation

/// Terse, timestamped log lines for the helper daemon.
///
/// The daemon writes to stderr; launchd redirects stderr of `com.chargeguard.helper` to
/// `helper.log`, so there is no log-file handling here. Every line looks like
/// `2026-11-11 14:30:05.123 info  Charge limit reached (80%)`.
final class HelperLogger: @unchecked Sendable {
    enum Level: String {
        case debug, info, warn, error

        var padded: String { rawValue.padding(toLength: 5, withPad: " ", startingAt: 0) }
    }

    /// When false, `debug` lines (one per evaluation, IPC reads, …) are dropped.
    let verbose: Bool
    private let sink: (String) -> Void
    private let lock = NSLock()
    private let formatter: DateFormatter

    /// - Parameter sink: receives complete lines without a trailing newline. Defaults to stderr.
    init(verbose: Bool, sink: ((String) -> Void)? = nil) {
        self.verbose = verbose
        self.sink = sink ?? HelperLogger.standardErrorSink
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        formatter = f
    }

    static let standardErrorSink: (String) -> Void = { line in
        fputs(line + "\n", stderr)
    }

    func debug(_ message: @autoclosure () -> String) {
        guard verbose else { return }
        write(.debug, message())
    }

    func info(_ message: @autoclosure () -> String) { write(.info, message()) }
    func warn(_ message: @autoclosure () -> String) { write(.warn, message()) }
    func error(_ message: @autoclosure () -> String) { write(.error, message()) }

    private func write(_ level: Level, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        // DateFormatter is used under the lock, so a single instance is safe to share.
        sink("\(formatter.string(from: Date())) \(level.padded) \(message)")
    }

    /// Timestamps follow a new system time zone (call after `NSTimeZone.resetSystemTimeZone()`).
    func timeZoneDidChange() {
        lock.lock()
        formatter.timeZone = TimeZone.current
        lock.unlock()
    }

    /// Runs `body` while no line is being written (used to swap the log file underneath).
    func withOutputPaused<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

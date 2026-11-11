import Foundation

/// Keeps the daemon's main thread alive until `stop()` is called.
///
/// All helper work runs on dispatch queues, but the main run loop is still serviced: some
/// IOKit notification sources (e.g. power-source run-loop sources) and the main dispatch
/// queue are drained by it. A long keep-alive timer guarantees the run loop always has a
/// source, so `run(mode:before:)` blocks instead of spinning.
final class MainRunLoop: @unchecked Sendable {
    private let lock = NSLock()
    private var stopRequested = false
    private var runLoop: CFRunLoop?

    init() {}

    /// Blocks the calling thread until `stop()` is called (from any thread).
    func run() {
        lock.lock()
        runLoop = CFRunLoopGetCurrent()
        lock.unlock()

        let keepAlive = Timer(timeInterval: 3600, repeats: true) { _ in }
        RunLoop.current.add(keepAlive, forMode: .default)
        defer { keepAlive.invalidate() }

        while !isStopRequested {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 1))
        }
    }

    /// Thread-safe; may be called before `run()` (which then returns immediately).
    func stop() {
        lock.lock()
        stopRequested = true
        let loop = runLoop
        lock.unlock()
        if let loop {
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }

    private var isStopRequested: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopRequested
    }
}

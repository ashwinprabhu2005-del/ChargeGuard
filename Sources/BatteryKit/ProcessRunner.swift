import Foundation

/// Runs a short-lived command-line tool and captures its standard output, with a hard timeout.
enum ProcessRunner {

    struct Result: Sendable {
        var output: Data
        /// PID of the child (lets callers exclude it from process listings).
        var pid: Int32
        var terminationStatus: Int32
        var timedOut: Bool
    }

    /// Blocks the calling thread until the tool exits or `timeout` elapses. On timeout the child
    /// gets SIGTERM, then SIGKILL one second later if it is still alive; whatever it printed so
    /// far is returned. Returns nil when the tool cannot be launched.
    static func run(executable: String, arguments: [String], environment: [String: String]? = nil,
                    timeout: TimeInterval) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do { try process.run() } catch { return nil }
        let pid = process.processIdentifier

        let timedOut = TimeoutFlag()
        let watchdog = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut.set()
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                // Only ever our own child, identified by the PID we just launched.
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)

        // Reading to EOF before waiting avoids a deadlock when the output exceeds the pipe buffer.
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return Result(output: data, pid: pid, terminationStatus: process.terminationStatus,
                      timedOut: timedOut.value)
    }

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }
}

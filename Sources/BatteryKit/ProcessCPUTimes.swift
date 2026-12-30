import Foundation

/// The CPU time every process has used so far, gathered as cheaply as possible.
///
/// The user's own processes are read straight from the kernel (`proc_pid_rusage`, about 1 µs
/// each). The kernel refuses that for other users' processes, and WindowServer and the system
/// daemons are exactly the interesting ones, so the refused PIDs — and only those — go to
/// `ps`, which is setuid root. Being refused costs the kernel more than answering, so refused
/// PIDs are remembered. Measured on an M5 with 776 processes: about 3 ms per call, against
/// 27 ms for a `ps` listing of everything started through `Process`.
struct ProcessCPUTimes {
    struct Entry: Equatable {
        var seconds: Double
        /// Tells a reused PID apart; 0 when unknown (processes read through `ps`).
        var started: UInt64 = 0
    }

    private var refused: Set<Int32> = []

    /// Blocks for a few milliseconds. nil when nothing could be read.
    mutating func read() -> [Int32: Entry]? {
        let pids = Self.allPIDs()
        guard !pids.isEmpty else { return nil }
        var times: [Int32: Entry] = [:]
        times.reserveCapacity(pids.count)
        var stillRefused: Set<Int32> = []
        stillRefused.reserveCapacity(refused.count + 16)
        for pid in pids where pid > 0 {
            // Should the PID meanwhile belong to a process of the user, `ps` reads that as well.
            if refused.contains(pid) {
                stillRefused.insert(pid)
                continue
            }
            var info = rusage_info_v0()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) }
            }
            if status == 0 {
                times[pid] = Entry(seconds: Double(info.ri_user_time + info.ri_system_time) * Self.secondsPerTick,
                                   started: info.ri_proc_start_abstime)
            } else if errno == EPERM {
                stillRefused.insert(pid)
            }
        }
        refused = stillRefused // processes that quit are forgotten
        if !refused.isEmpty {
            let list = refused.map(String.init).joined(separator: ",")
            if let output = QuickCommand.output(of: "/bin/ps", ["-o", "pid=,time=", "-p", list], timeout: 2) {
                for (pid, seconds) in Self.parse(output) { times[pid] = Entry(seconds: seconds) }
            }
        }
        return times
    }

    /// CPU seconds used per process between two readings; idle processes are left out.
    static func used(from old: [Int32: Entry], to new: [Int32: Entry]) -> [Int32: Double] {
        var used: [Int32: Double] = [:]
        for (pid, entry) in new {
            // Not there before, or the PID now belongs to another process: all of it is new.
            var base = 0.0
            if let before = old[pid], before.started == entry.started, before.seconds <= entry.seconds {
                base = before.seconds
            }
            if entry.seconds > base { used[pid] = entry.seconds - base }
        }
        return used
    }

    /// Lines of "<pid> <time>"; anything else is skipped. Works on the bytes in place: this
    /// runs every two seconds, and turning each line into strings cost more than `ps` launching.
    static func parse(_ output: [UInt8]) -> [(pid: Int32, seconds: Double)] {
        let space = UInt8(ascii: " "), newline = UInt8(ascii: "\n")
        var parsed: [(pid: Int32, seconds: Double)] = []
        parsed.reserveCapacity(output.count / 16)
        output.withUnsafeBufferPointer { bytes in
            var index = 0
            while index < bytes.count {
                var end = index
                while end < bytes.count, bytes[end] != newline { end += 1 }
                defer { index = end + 1 }
                while index < end, bytes[index] == space { index += 1 }
                var pid: Int32 = 0
                while index < end, let digit = digit(bytes[index]), pid < 100_000_000 {
                    pid = pid * 10 + Int32(digit)
                    index += 1
                }
                guard pid > 0, index < end, bytes[index] == space else { continue }
                while index < end, bytes[index] == space { index += 1 }
                while end > index, bytes[end - 1] == space { end -= 1 }
                if let seconds = seconds(fromTime: bytes[index..<end]) { parsed.append((pid, seconds)) }
            }
        }
        return parsed
    }

    /// "0:23.14", "123:45.67", "1:02:03.50" or "2-01:02:03" → seconds.
    static func seconds<S: Sequence>(fromTime text: S) -> Double? where S.Element == UInt8 {
        var days = 0, total = 0, field = 0, scale = 1, digits = 0
        var inFraction = false
        for byte in text {
            if let digit = digit(byte) {
                guard digits < 17 else { return nil }
                digits += 1
                field = field * 10 + digit
                if inFraction { scale *= 10 }
            } else if byte == UInt8(ascii: "."), !inFraction {
                inFraction = true
            } else if byte == UInt8(ascii: ":"), !inFraction {
                total = (total + field) * 60
                field = 0
            } else if byte == UInt8(ascii: "-"), days == 0, !inFraction {
                days = field
                field = 0
            } else {
                return nil
            }
        }
        // `field` holds the seconds including the fraction's digits, as an integer.
        return digits > 0 ? Double(days * 86_400 + total) + Double(field) / Double(scale) : nil
    }

    @inline(__always)
    private static func digit(_ byte: UInt8) -> Int? {
        byte >= 48 && byte <= 57 ? Int(byte) - 48 : nil
    }

    // MARK: - Private

    /// Kernel CPU times are in Mach ticks (125/3 ns each on Apple Silicon).
    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(max(info.denom, 1)) / 1_000_000_000
    }()

    private static func allPIDs() -> ArraySlice<Int32> {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(capacity) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return pids.prefix(max(0, Int(count)))
    }
}

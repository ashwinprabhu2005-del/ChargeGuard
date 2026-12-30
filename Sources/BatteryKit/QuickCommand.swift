import Foundation

/// Runs a small system tool that finishes within milliseconds. `Process` spends far longer on
/// setting up and tearing down than such a tool runs, which matters for one started every
/// couple of seconds; `ProcessRunner` stays the choice for everything else.
enum QuickCommand {
    /// Standard output, or nil when the tool cannot start or exceeds `timeout` (it is killed).
    /// The child gets no input, no inherited descriptors and a fixed locale. Blocks.
    static func output(of path: String, _ arguments: [String], timeout: TimeInterval) -> [UInt8]? {
        var pipeEnds: [Int32] = [-1, -1]
        guard pipe(&pipeEnds) == 0 else { return nil }
        let (readEnd, writeEnd) = (pipeEnds[0], pipeEnds[1])
        defer { close(readEnd) }
        // Another thread may start a process of its own meanwhile; it must not hold our pipe open.
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        var environment: [UnsafeMutablePointer<CChar>?] = [strdup("LC_ALL=C"), nil]
        defer { (argv + environment).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, path, &actions, &attributes, &argv, &environment)
        close(writeEnd)
        guard status == 0 else { return nil }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        var output: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var finished = false
        while !finished {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            var descriptor = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32((deadline - now) / 1_000_000) + 1)
            if ready < 0, errno != EINTR { break }
            guard ready > 0 else { continue }
            let count = Darwin.read(readEnd, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                finished = true
            } else if errno != EINTR {
                break
            }
        }
        // Only ever our own child, not yet reaped, so the PID cannot belong to anything else.
        if !finished { kill(pid, SIGKILL) }
        var exitStatus: Int32 = 0
        while waitpid(pid, &exitStatus, 0) < 0, errno == EINTR {}
        return finished ? output : nil
    }
}

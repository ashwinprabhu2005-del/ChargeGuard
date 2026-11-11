import Foundation
import ChargeGuardShared
#if canImport(Darwin)
import Darwin
#endif

/// AF_UNIX stream server: one JSON request line in, one JSON response line out, close.
///
/// The socket is world-connectable (0666) on purpose so the unprivileged app and CLI can
/// read status; every connection is identified with `getpeereid()` and mutating requests
/// are authorised by the request handler.
///
/// Hostile local clients are contained by:
/// - a size limit and one overall deadline for reading the request and another for
///   writing the response (`IPCConnection`), so a slot is held for a bounded time;
/// - a cap on simultaneous connections, plus slots reserved for privileged peers (root and
///   administrators, who can stop a discharge), so unprivileged clients can never starve
///   them;
/// - a per-user cap for unprivileged peers;
/// - waiting clients are queued (no thread blocks while waiting) and answered "busy" after
///   `timeout`; beyond `maxQueuedConnections` new clients are dropped.
final class IPCServer: @unchecked Sendable {
    struct Limits: Sendable {
        /// Largest accepted request line (a full config with 50 schedules is ~15 KB).
        var maxRequestBytes = 256 * 1024
        /// Time a client gets to send its request, and separately to receive the response.
        var timeout: TimeInterval = 5
        /// Connections served at the same time by anyone. Further clients wait (up to
        /// `timeout`) for a free slot.
        var maxConcurrentConnections = 8
        /// Accepted connections waiting for a slot; beyond this, new clients are dropped.
        var maxQueuedConnections = 64
        /// Extra slots only privileged peers (root/admin) may use.
        var reservedPrivilegedConnections = 2
        /// Connections (served or waiting) one unprivileged user may have at a time.
        var maxConnectionsPerUser = 4

        init(maxRequestBytes: Int = 256 * 1024, timeout: TimeInterval = 5, maxConcurrentConnections: Int = 8,
             maxQueuedConnections: Int = 64, reservedPrivilegedConnections: Int = 2, maxConnectionsPerUser: Int = 4) {
            self.maxRequestBytes = maxRequestBytes
            self.timeout = timeout
            self.maxConcurrentConnections = maxConcurrentConnections
            self.maxQueuedConnections = maxQueuedConnections
            self.reservedPrivilegedConnections = reservedPrivilegedConnections
            self.maxConnectionsPerUser = maxConnectionsPerUser
        }
    }

    enum ServerError: Error, LocalizedError, Equatable {
        case pathTooLong(String)
        case pathOccupied(String)
        case alreadyRunning(String)
        case posix(PosixError)

        var errorDescription: String? {
            switch self {
            case .pathTooLong(let p): return "socket path is too long (max 103 bytes): \(p)"
            case .pathOccupied(let p): return "\(p) exists and is not a socket"
            case .alreadyRunning(let p): return "another helper is already listening on \(p)"
            case .posix(let e): return e.localizedDescription
            }
        }
    }

    typealias Handler = (Data, PeerCredentials) -> HelperResponse

    static let busyMessage = "The helper is busy; try again"

    let socketPath: String
    private let limits: Limits
    private let logger: HelperLogger
    private let warnings: LogRateLimiter
    private let handler: Handler
    private let isPrivileged: (PeerCredentials) -> Bool
    private let acceptQueue = DispatchQueue(label: "com.chargeguard.helper.ipc.accept")
    private let connectionQueue = DispatchQueue(label: "com.chargeguard.helper.ipc.connection",
                                                attributes: .concurrent)

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    /// Inode of the socket file we created, so `stop()` never removes a socket that a newer
    /// helper instance created at the same path.
    private var socketInode: ino_t?
    private var stopped = false

    // Admission state (guarded by `lock`).
    private enum Slot { case general, reserved }
    private struct Waiting {
        let connection: IPCConnection
        let uid: uid_t?
        let privileged: Bool
        let since: UInt64
    }
    private var waiting: [Waiting] = []
    private var servingGeneral = 0
    private var servingReserved = 0
    /// Connections (served or waiting) per unprivileged uid.
    private var perUser: [uid_t: Int] = [:]

    /// - Parameter isPrivileged: whether a peer may use the reserved slots (production: the
    ///   same rule that authorises mutating requests).
    init(socketPath: String, limits: Limits = Limits(), logger: HelperLogger,
         warnings: LogRateLimiter = LogRateLimiter(),
         isPrivileged: @escaping (PeerCredentials) -> Bool = { $0.uid == 0 },
         handler: @escaping Handler) {
        self.socketPath = socketPath
        self.limits = limits
        self.logger = logger
        self.warnings = warnings
        self.isPrivileged = isPrivileged
        self.handler = handler
    }

    deinit { stop() }

    /// Creates, binds and listens. Fails without touching anything when another live
    /// instance owns the socket; a stale socket file from a crashed instance is replaced.
    func bind() throws {
        var address = sockaddr_un()
        let pathBytes = Array(socketPath.utf8)
        guard !pathBytes.isEmpty, pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ServerError.pathTooLong(socketPath)
        }
        try removeStaleSocket()

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ServerError.posix(PosixError("socket", path: socketPath)) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            let error = PosixError("bind", path: socketPath)
            close(fd)
            throw ServerError.posix(error)
        }
        // Anyone may connect; authorisation happens per request (see type comment).
        guard chmod(socketPath, 0o666) == 0, listen(fd, 16) == 0 else {
            let error = PosixError("chmod/listen", path: socketPath)
            close(fd)
            unlink(socketPath)
            throw ServerError.posix(error)
        }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var info = stat()
        let inode: ino_t? = lstat(socketPath, &info) == 0 ? info.st_ino : nil
        lock.lock()
        listenFD = fd
        socketInode = inode
        lock.unlock()
    }

    /// Starts serving connections on background queues.
    func startAccepting() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, listenFD >= 0, acceptSource == nil else { return }
        let fd = listenFD
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptPendingConnections(listenFD: fd) }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()
    }

    /// Stops accepting, closes the listening socket and removes the socket file. In-flight
    /// connections finish on their own; waiting ones are told the helper is stopping.
    /// Idempotent.
    func stop() {
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        stopped = true
        let source = acceptSource
        let fd = listenFD
        let inode = socketInode
        acceptSource = nil
        listenFD = -1
        let abandoned = waiting
        waiting.removeAll()
        lock.unlock()

        for entry in abandoned {
            connectionQueue.async { entry.connection.reject("The helper is stopping") }
        }
        if let source {
            source.cancel()          // the cancel handler closes the descriptor
        } else if fd >= 0 {
            close(fd)
        }
        var info = stat()
        if let inode, lstat(socketPath, &info) == 0, info.st_ino == inode {
            unlink(socketPath)
            logger.info("removed socket \(socketPath)")
        }
    }

    // MARK: Accepting

    private func acceptPendingConnections(listenFD: Int32) {
        while true {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return   // EAGAIN: drained; anything else: the source fires again if needed
            }
            configureClientSocket(client)
            let peer = PeerCredentials.of(socket: client)
            let privileged = peer.map(isPrivileged) ?? false
            admit(IPCConnection(fd: client, peer: peer, limits: limits, logger: logger, warnings: warnings,
                                handler: handler),
                  privileged: privileged)
        }
    }

    private func admit(_ connection: IPCConnection, privileged: Bool) {
        let uid = connection.peer?.uid
        lock.lock()
        let capacity = limits.maxConcurrentConnections + max(0, limits.reservedPrivilegedConnections) +
            limits.maxQueuedConnections
        if stopped || servingGeneral + servingReserved + waiting.count >= capacity {
            lock.unlock()
            warnings.warn(logger, key: "connection overflow", "IPC: too many pending connections; dropping one")
            close(connection.fd)
            return
        }
        if !privileged, let uid, perUser[uid, default: 0] >= max(1, limits.maxConnectionsPerUser) {
            lock.unlock()
            warnings.warn(logger, key: "uid \(uid)",
                          "IPC: uid \(uid) already has \(limits.maxConnectionsPerUser) connections open; refusing another")
            connectionQueue.async { connection.reject(Self.busyMessage) }
            return
        }
        if !privileged, let uid { perUser[uid, default: 0] += 1 }
        waiting.append(Waiting(connection: connection, uid: uid, privileged: privileged,
                               since: DispatchTime.now().uptimeNanoseconds))
        let (start, expired) = takeStartable()
        let stillWaiting = !waiting.isEmpty
        lock.unlock()
        dispatch(start, expired)
        if stillWaiting {
            // Answer clients that are still waiting when their time is up.
            acceptQueue.asyncAfter(deadline: .now() + max(limits.timeout, 0.001) + 0.01) { [weak self] in
                self?.pump()
            }
        }
    }

    /// Re-checks the waiting list (free slots, expired waits).
    private func pump() {
        lock.lock()
        let (start, expired) = takeStartable()
        lock.unlock()
        dispatch(start, expired)
    }

    /// Picks waiting connections that can start now (oldest first) and those that waited too
    /// long. Must be called with `lock` held.
    private func takeStartable() -> (start: [(Waiting, Slot)], expired: [Waiting]) {
        let now = DispatchTime.now().uptimeNanoseconds
        let maxWait = UInt64(max(limits.timeout, 0.001) * 1e9)
        var start: [(Waiting, Slot)] = []
        var expired: [Waiting] = []
        var remaining: [Waiting] = []
        for entry in waiting {
            if servingGeneral < limits.maxConcurrentConnections {
                servingGeneral += 1
                start.append((entry, .general))
            } else if entry.privileged, servingReserved < limits.reservedPrivilegedConnections {
                servingReserved += 1
                start.append((entry, .reserved))
            } else if now >= entry.since + maxWait {
                expired.append(entry)
                if !entry.privileged, let uid = entry.uid { releaseUser(uid) }
            } else {
                remaining.append(entry)
            }
        }
        waiting = remaining
        return (start, expired)
    }

    private func dispatch(_ start: [(Waiting, Slot)], _ expired: [Waiting]) {
        for (entry, slot) in start {
            connectionQueue.async { [weak self] in
                entry.connection.serve()
                self?.finished(entry, slot: slot)
            }
        }
        for entry in expired {
            connectionQueue.async { entry.connection.reject(Self.busyMessage) }
        }
    }

    private func finished(_ entry: Waiting, slot: Slot) {
        lock.lock()
        switch slot {
        case .general: servingGeneral -= 1
        case .reserved: servingReserved -= 1
        }
        if !entry.privileged, let uid = entry.uid { releaseUser(uid) }
        let (start, expired) = takeStartable()
        lock.unlock()
        dispatch(start, expired)
    }

    /// Must be called with `lock` held.
    private func releaseUser(_ uid: uid_t) {
        let remaining = (perUser[uid] ?? 1) - 1
        perUser[uid] = remaining > 0 ? remaining : nil
    }

    private func configureClientSocket(_ fd: Int32) {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // BSD accept() inherits O_NONBLOCK from the listening socket; connections use
        // blocking I/O with SO_RCVTIMEO/SO_SNDTIMEO instead.
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    // MARK: Stale socket handling

    private func removeStaleSocket() throws {
        var info = stat()
        guard lstat(socketPath, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else { throw ServerError.pathOccupied(socketPath) }
        if Self.someoneIsListening(at: socketPath) { throw ServerError.alreadyRunning(socketPath) }
        guard unlink(socketPath) == 0 else { throw ServerError.posix(PosixError("unlink", path: socketPath)) }
        logger.info("removed stale socket \(socketPath)")
    }

    /// True when a connect() to `path` succeeds (a live server owns it). A socket file left
    /// behind by a crashed process refuses connections.
    static func someoneIsListening(at path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return rc == 0
    }
}

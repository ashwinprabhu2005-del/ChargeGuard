import Foundation
import ChargeGuardShared
#if canImport(Darwin)
import Darwin
#endif

/// AF_UNIX stream server: one JSON request line in, one JSON response line out, close.
///
/// The socket is world-connectable (0666) on purpose so the unprivileged app and CLI can
/// read status; every connection is identified with `getpeereid()` and mutating requests
/// are authorised by the request handler. Connections are served on a concurrent queue with
/// a cap on simultaneous clients, a size limit and a total per-connection deadline.
final class IPCServer: @unchecked Sendable {
    struct Limits: Sendable {
        /// Largest accepted request line (a full config with 50 schedules is ~15 KB).
        var maxRequestBytes = 256 * 1024
        /// Total time a client gets to send its request (and to receive the response).
        var timeout: TimeInterval = 5
        /// Connections served at the same time. Further clients wait (up to `timeout`) for
        /// a free slot, so a few slow or hostile clients cannot starve everyone else.
        var maxConcurrentConnections = 8
        /// Accepted connections waiting for a slot; beyond this, new clients are dropped.
        var maxQueuedConnections = 64

        init(maxRequestBytes: Int = 256 * 1024, timeout: TimeInterval = 5, maxConcurrentConnections: Int = 8,
             maxQueuedConnections: Int = 64) {
            self.maxRequestBytes = maxRequestBytes
            self.timeout = timeout
            self.maxConcurrentConnections = maxConcurrentConnections
            self.maxQueuedConnections = maxQueuedConnections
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

    let socketPath: String
    private let limits: Limits
    private let logger: HelperLogger
    private let handler: Handler
    private let acceptQueue = DispatchQueue(label: "com.chargeguard.helper.ipc.accept")
    private let connectionQueue = DispatchQueue(label: "com.chargeguard.helper.ipc.connection",
                                                attributes: .concurrent)
    private let connectionSlots: DispatchSemaphore

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    /// Inode of the socket file we created, so `stop()` never removes a socket that a newer
    /// helper instance created at the same path.
    private var socketInode: ino_t?
    private var stopped = false
    /// Connections accepted but not finished (waiting for a slot or being served).
    private var activeConnections = 0

    init(socketPath: String, limits: Limits = Limits(), logger: HelperLogger, handler: @escaping Handler) {
        self.socketPath = socketPath
        self.limits = limits
        self.logger = logger
        self.handler = handler
        connectionSlots = DispatchSemaphore(value: max(1, limits.maxConcurrentConnections))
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
    /// connections finish on their own. Idempotent.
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
        lock.unlock()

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
            guard reserveConnection() else {
                logger.warn("too many pending IPC connections; dropping one")
                close(client)
                continue
            }
            let connection = IPCConnection(fd: client, limits: limits, logger: logger, handler: handler)
            let slotWait = limits.timeout
            connectionQueue.async { [weak self, connectionSlots] in
                if connectionSlots.wait(timeout: .now() + slotWait) == .success {
                    connection.serve()
                    connectionSlots.signal()
                } else {
                    connection.reject("The helper is busy; try again")
                }
                self?.releaseConnection()
            }
        }
    }

    private func reserveConnection() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeConnections < limits.maxConcurrentConnections + limits.maxQueuedConnections else { return false }
        activeConnections += 1
        return true
    }

    private func releaseConnection() {
        lock.lock()
        activeConnections -= 1
        lock.unlock()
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

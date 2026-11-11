import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum HelperClientError: Error, LocalizedError, Equatable {
    case notInstalled            // socket file missing
    case connectionFailed(String)
    case timeout
    case protocolError(String)
    case helperError(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: return "The ChargeGuard helper is not installed or not running."
        case .connectionFailed(let s): return "Could not connect to the helper: \(s)"
        case .timeout: return "The helper did not respond in time."
        case .protocolError(let s): return "Unexpected reply from the helper: \(s)"
        case .helperError(let s): return s
        }
    }
}

/// Synchronous client for the helper's Unix-domain socket. Thread-safe (no shared state).
/// Call from a background queue; use `sendAsync` from Swift concurrency.
public struct HelperClient: Sendable {
    public var socketPath: String
    public var timeout: TimeInterval

    public init(socketPath: String = CGConstants.socketPath, timeout: TimeInterval = 5) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    public var socketExists: Bool { FileManager.default.fileExists(atPath: socketPath) }

    /// Sends one request and waits for the response. Throws `HelperClientError`.
    /// A response with `ok == false` is thrown as `.helperError(message)`.
    public func send(_ request: HelperRequest) throws -> HelperResponse {
        guard socketExists else { throw HelperClientError.notInstalled }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HelperClientError.connectionFailed(String(cString: strerror(errno))) }
        defer { close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < capacity else { throw HelperClientError.connectionFailed("socket path too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            let err = errno
            if err == ECONNREFUSED || err == ENOENT { throw HelperClientError.notInstalled }
            throw HelperClientError.connectionFailed(String(cString: strerror(err)))
        }

        let payload: Data
        do { payload = try IPCCodec.line(request) } catch {
            throw HelperClientError.protocolError("encode: \(error)")
        }
        var sent = 0
        try payload.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            while sent < buf.count {
                let n = write(fd, buf.baseAddress!.advanced(by: sent), buf.count - sent)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { throw HelperClientError.timeout }
                    throw HelperClientError.connectionFailed(String(cString: strerror(errno)))
                }
                sent += n
            }
        }

        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { throw HelperClientError.timeout }
                throw HelperClientError.connectionFailed(String(cString: strerror(errno)))
            }
            if n == 0 { break }
            received.append(contentsOf: chunk[0..<n])
            if received.count > IPCCodec.maxMessageBytes { throw HelperClientError.protocolError("response too large") }
            if chunk[n - 1] == 0x0A || received.last == 0x0A { break }
        }
        if let nl = received.firstIndex(of: 0x0A) { received = received.prefix(upTo: nl) }
        guard !received.isEmpty else { throw HelperClientError.protocolError("empty response") }

        let response: HelperResponse
        do { response = try IPCCodec.decoder.decode(HelperResponse.self, from: received) } catch {
            throw HelperClientError.protocolError("decode: \(error)")
        }
        if !response.ok { throw HelperClientError.helperError(response.error ?? "Unknown helper error") }
        return response
    }

    /// Async wrapper running the blocking call on a global queue. Use `.userInitiated` for
    /// requests the user is waiting for and `.utility` for background/timer polling.
    public func sendAsync(_ request: HelperRequest,
                          qos: DispatchQoS.QoSClass = .userInitiated) async throws -> HelperResponse {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: qos).async {
                do { cont.resume(returning: try self.send(request)) } catch { cont.resume(throwing: error) }
            }
        }
    }

    // MARK: Convenience

    public func status() throws -> HelperStatus {
        guard let s = try send(.status).status else { throw HelperClientError.protocolError("missing status") }
        return s
    }

    @discardableResult
    public func setConfig(_ config: ChargeConfig) throws -> HelperStatus {
        guard let s = try send(.set(config)).status else { throw HelperClientError.protocolError("missing status") }
        return s
    }

    @discardableResult
    public func run(_ command: HelperCommand, value: Int? = nil) throws -> HelperStatus {
        guard let s = try send(.run(command, value: value)).status else { throw HelperClientError.protocolError("missing status") }
        return s
    }

    public func history(hours: Int) throws -> [HistorySample] {
        try send(.history(hours: hours)).history ?? []
    }
}

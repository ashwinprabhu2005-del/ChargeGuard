import Foundation
import ChargeGuardShared
#if canImport(Darwin)
import Darwin
#endif

/// Serves one accepted client: read one request line (bounded in size and time), hand it to
/// the handler, write one response line (bounded in time), close.
struct IPCConnection {
    enum ReadResult: Equatable {
        case request(Data)
        case empty
        case tooLarge
        case timedOut
        case failed
    }

    let fd: Int32
    /// Kernel-reported identity of the client (nil when it could not be determined).
    let peer: PeerCredentials?
    let limits: IPCServer.Limits
    let logger: HelperLogger
    let warnings: LogRateLimiter
    let handler: IPCServer.Handler

    /// Rate-limit key for this client's warnings.
    private var warningKey: String { peer.map { "uid \($0.uid)" } ?? "unknown peer" }

    func serve() {
        defer { close(fd) }
        guard let peer else {
            warnings.warn(logger, key: warningKey, "IPC: could not identify the connecting process; closing")
            respond(.failure("Could not identify the connecting process"))
            return
        }
        switch readRequest() {
        case .request(let data):
            respond(handler(data, peer))
        case .empty:
            respond(.failure("Empty request"))
        case .tooLarge:
            warnings.warn(logger, key: warningKey, "IPC: request from \(peer) exceeds \(limits.maxRequestBytes) bytes")
            respond(.failure("Request too large (limit \(limits.maxRequestBytes) bytes)"))
        case .timedOut:
            warnings.warn(logger, key: warningKey, "IPC: request from \(peer) timed out")
            respond(.failure("Timed out waiting for the request"))
        case .failed:
            break
        }
    }

    /// Answers with a failure without reading the request, then closes.
    func reject(_ message: String) {
        respond(.failure(message))
        close(fd)
    }

    /// Reads until the first newline, EOF, the size limit or the overall deadline. The
    /// deadline covers the whole request, so a client trickling bytes cannot hold the
    /// connection open indefinitely.
    func readRequest() -> ReadResult {
        let deadline = Self.deadline(after: limits.timeout)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return .timedOut }
            setTimeout(SO_RCVTIMEO, seconds: Double(deadline - now) / 1e9)
            // Never read more than one byte past the limit.
            let wanted = min(chunk.count, limits.maxRequestBytes + 1 - buffer.count)
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, wanted) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return .timedOut }
                return .failed
            }
            if n == 0 { break }
            if let newline = chunk[0..<n].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<newline])
                return Self.finish(buffer)
            }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.count > limits.maxRequestBytes { return .tooLarge }
        }
        return Self.finish(buffer)
    }

    private static func finish(_ buffer: Data) -> ReadResult {
        var data = buffer
        if data.last == 0x0D { data.removeLast() }   // tolerate CRLF
        return data.isEmpty ? .empty : .request(data)
    }

    /// Writes the response within one overall deadline (`limits.timeout` from the moment the
    /// response is ready). A blocking write() with SO_SNDTIMEO only times out when *no*
    /// progress is made for that long, so a client draining a large response a few bytes at a
    /// time could hold the connection (and a slot) for as long as it liked; the socket is
    /// therefore switched to non-blocking and waits use poll() with the remaining time.
    private func respond(_ response: HelperResponse) {
        var payload = (try? IPCCodec.line(response)) ?? Self.encodingFailure
        if payload.count > IPCCodec.maxMessageBytes {
            payload = (try? IPCCodec.line(HelperResponse.failure("Response too large"))) ?? Self.encodingFailure
        }
        let deadline = Self.deadline(after: limits.timeout)
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        let total = payload.count
        let sent: Int = payload.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            var offset = 0
            while offset < buffer.count {
                let now = DispatchTime.now().uptimeNanoseconds
                guard now < deadline else { return offset }
                let n = write(fd, base.advanced(by: offset), buffer.count - offset)
                if n > 0 {
                    offset += n
                    continue
                }
                if n < 0, errno == EINTR { continue }
                guard n < 0, errno == EAGAIN || errno == EWOULDBLOCK else { return -1 }   // client went away
                var pending = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let milliseconds = Int32(clamping: (deadline - now) / 1_000_000 + 1)
                if poll(&pending, 1, milliseconds) < 0, errno != EINTR { return -1 }
            }
            return offset
        }
        if sent >= 0, sent < total {
            warnings.warn(logger, key: warningKey,
                          "IPC: \(peer.map { "\($0)" } ?? "client") did not read its response within " +
                          "\(limits.timeout) s (\(sent)/\(total) bytes); closing")
        }
    }

    private static func deadline(after seconds: TimeInterval) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds + UInt64(max(seconds, 0.001) * 1e9)
    }

    private static let encodingFailure = Data(#"{"ok":false,"error":"Internal encoding error"}"#.utf8) + Data([0x0A])

    /// Sets SO_RCVTIMEO / SO_SNDTIMEO. A zero timeval means "no timeout", so the value is
    /// clamped to at least 1 ms.
    private func setTimeout(_ option: Int32, seconds: TimeInterval) {
        let s = max(seconds, 0.001)
        var tv = timeval(tv_sec: Int(s), tv_usec: Int32((s - floor(s)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, option, &tv, socklen_t(MemoryLayout<timeval>.size))
    }
}

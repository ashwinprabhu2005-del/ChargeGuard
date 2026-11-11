import Foundation
import ChargeGuardShared
#if canImport(Darwin)
import Darwin
#endif

/// Serves one accepted client: read one request line (bounded in size and time), hand it to
/// the handler, write one response line, close.
struct IPCConnection {
    enum ReadResult: Equatable {
        case request(Data)
        case empty
        case tooLarge
        case timedOut
        case failed
    }

    let fd: Int32
    let limits: IPCServer.Limits
    let logger: HelperLogger
    let handler: IPCServer.Handler

    func serve() {
        defer { close(fd) }
        guard let peer = PeerCredentials.of(socket: fd) else {
            logger.warn("IPC: could not identify the connecting process; closing")
            respond(.failure("Could not identify the connecting process"))
            return
        }
        switch readRequest() {
        case .request(let data):
            respond(handler(data, peer))
        case .empty:
            respond(.failure("Empty request"))
        case .tooLarge:
            logger.warn("IPC: request from \(peer) exceeds \(limits.maxRequestBytes) bytes")
            respond(.failure("Request too large (limit \(limits.maxRequestBytes) bytes)"))
        case .timedOut:
            logger.warn("IPC: request from \(peer) timed out")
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
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(limits.timeout, 0.001) * 1e9)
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

    private func respond(_ response: HelperResponse) {
        var payload = (try? IPCCodec.line(response)) ?? Self.encodingFailure
        if payload.count > IPCCodec.maxMessageBytes {
            payload = (try? IPCCodec.line(HelperResponse.failure("Response too large"))) ?? Self.encodingFailure
        }
        setTimeout(SO_SNDTIMEO, seconds: limits.timeout)
        payload.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = write(fd, base.advanced(by: offset), buffer.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return   // client went away or stalled; nothing more to do
                }
                offset += n
            }
        }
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

import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A failed POSIX call, with the operation and path for the log.
struct PosixError: Error, LocalizedError, Equatable {
    var operation: String
    var path: String
    var code: Int32

    init(_ operation: String, path: String, code: Int32 = errno) {
        self.operation = operation
        self.path = path
        self.code = code
    }

    var errorDescription: String? {
        "\(operation) \(path): \(String(cString: strerror(code)))"
    }
}

/// Crash-safe file helpers.
///
/// The helper runs as root, so files are created with explicit modes (independent of the
/// inherited umask) and never follow symlinks at the final path component.
enum AtomicFile {
    /// Writes `data` to a temporary file next to `path`, fsyncs it and renames it over `path`.
    /// Readers therefore see either the old or the new content, never a torn file.
    static func write(_ data: Data, to path: String, mode: mode_t = 0o644) throws {
        let url = URL(fileURLWithPath: path)
        let directory = url.deletingLastPathComponent().path
        let token = UUID().uuidString.prefix(8)
        let temporary = "\(directory)/.\(url.lastPathComponent).\(token).tmp"

        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw PosixError("open", path: temporary) }
        var committed = false
        defer {
            if !committed { unlink(temporary) }
        }
        do {
            defer { close(fd) }
            // open() applies the umask; fchmod makes the final mode exact.
            guard fchmod(fd, mode) == 0 else { throw PosixError("fchmod", path: temporary) }
            try writeAll(fd: fd, data: data, path: temporary)
            guard fsync(fd) == 0 else { throw PosixError("fsync", path: temporary) }
        }
        guard rename(temporary, path) == 0 else { throw PosixError("rename", path: path) }
        committed = true
    }

    /// Appends `data` with a single O_APPEND write, so concurrent readers never observe a
    /// partially interleaved line. Creates the file (with `mode`) when missing and returns
    /// the file size before the append (0 = the file was empty or new).
    @discardableResult
    static func append(_ data: Data, to path: String, mode: mode_t = 0o644,
                       headerIfEmpty header: Data? = nil) throws -> Int {
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw PosixError("open", path: path) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw PosixError("fstat", path: path) }
        let previousSize = Int(info.st_size)
        var payload = Data()
        if previousSize == 0, let header { payload.append(header) }
        payload.append(data)
        try writeAll(fd: fd, data: payload, path: path)
        return previousSize
    }

    /// Creates `path` (and parents) with `mode` when it does not exist yet. Existing
    /// directories are left untouched.
    static func ensureDirectory(_ path: String, mode: mode_t = 0o755) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw PosixError("mkdir", path: path, code: ENOTDIR) }
            return
        }
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: NSNumber(value: mode)])
        // createDirectory honours the umask for the final component; make it exact.
        chmod(path, mode)
    }

    static func writeAll(fd: Int32, data: Data, path: String) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw PosixError("write", path: path)
                }
                offset += n
            }
        }
    }
}

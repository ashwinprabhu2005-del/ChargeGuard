import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Keeps helper.log bounded. launchd opens the plist's `StandardErrorPath` once and never
/// rotates it, so the helper does it itself: when its stderr *is* that file and has grown
/// past `maxBytes`, helper.log becomes helper.log.1 (older files shift up to `keep`) and
/// stderr (and stdout, when it shares the file) is re-pointed at a fresh helper.log.
/// Does nothing when stderr is a terminal, a pipe or any other file (tests, dry runs).
struct LogRotator {
    let path: String
    var maxBytes: off_t = 10 * 1024 * 1024
    var keep = 3
    /// Descriptor whose file is checked and replaced (stderr in production).
    var primaryFD: Int32 = STDERR_FILENO
    /// Further descriptors re-pointed when they share the primary's file (stdout).
    var secondaryFDs: [Int32] = [STDOUT_FILENO]

    /// Returns the size of the file that was rotated away, or nil when nothing happened.
    @discardableResult
    func rotateIfNeeded(logger: HelperLogger) -> off_t? {
        var current = stat()
        guard fstat(primaryFD, &current) == 0, (current.st_mode & S_IFMT) == S_IFREG,
              current.st_size > maxBytes else { return nil }
        var onDisk = stat()
        guard lstat(path, &onDisk) == 0, (onDisk.st_mode & S_IFMT) == S_IFREG,
              onDisk.st_dev == current.st_dev, onDisk.st_ino == current.st_ino else { return nil }
        let sharing = secondaryFDs.filter { fd in
            var info = stat()
            return fstat(fd, &info) == 0 && info.st_dev == current.st_dev && info.st_ino == current.st_ino
        }
        let rotated: Bool = logger.withOutputPaused {
            // helper.log.(keep-1) → .keep, …, helper.log → .1 (rename replaces atomically).
            if keep > 1 {
                for index in stride(from: keep - 1, through: 1, by: -1) {
                    _ = rename("\(path).\(index)", "\(path).\(index + 1)")
                }
            }
            guard rename(path, "\(path).1") == 0 else { return false }
            let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
            guard fd >= 0 else { return false }   // keep writing to helper.log.1
            _ = fchmod(fd, 0o644)
            _ = dup2(fd, primaryFD)
            for other in sharing { _ = dup2(fd, other) }
            close(fd)
            return true
        }
        guard rotated else { return nil }
        logger.info("rotated \(path) at \(current.st_size) bytes (keeping \(keep) older files)")
        return current.st_size
    }
}

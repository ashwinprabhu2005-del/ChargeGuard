import Foundation

/// Looks up process and bundle metadata for the energy list. Abstracted so the aggregation
/// logic can be tested with fixed paths.
protocol ProcessInspecting {
    /// Absolute path of the process's executable.
    func executablePath(pid: Int32) -> String?
    /// Localized display name of an .app bundle ("Safari").
    func displayName(ofBundle bundlePath: String) -> String?
    /// Path of the bundle's main executable (Contents/MacOS/<CFBundleExecutable>).
    func mainExecutablePath(ofBundle bundlePath: String) -> String?
    /// PID of a running process whose executable is `path`, if any.
    func pid(runningExecutable path: String) -> Int32?
}

/// libproc / Foundation implementation. Deliberately avoids AppKit (`NSRunningApplication`)
/// because BatteryKit is also linked into the root helper daemon.
struct SystemProcessInspector: ProcessInspecting {

    func executablePath(pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE (4 * MAXPATHLEN) is not imported into Swift.
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    func displayName(ofBundle bundlePath: String) -> String? {
        // FileManager asks LaunchServices for the localized name, like Finder / Activity Monitor.
        let name = FileManager.default.displayName(atPath: bundlePath)
        let trimmed = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        return trimmed.isEmpty ? nil : trimmed
    }

    func mainExecutablePath(ofBundle bundlePath: String) -> String? {
        let infoURL = URL(fileURLWithPath: bundlePath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty else { return nil }
        return (bundlePath as NSString).appendingPathComponent("Contents/MacOS/\(executable)")
    }

    func pid(runningExecutable path: String) -> Int32? {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return nil }
        // Leave headroom for processes spawned between the two calls.
        var pids = [Int32](repeating: 0, count: Int(capacity) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return nil }
        for pid in pids.prefix(Int(count)) where pid > 0 {
            if executablePath(pid: pid) == path { return pid }
        }
        return nil
    }
}

import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// AlDente writes the same hardware settings as ChargeGuard, so the two undo each other.
/// ChargeGuard only looks: it never changes or removes another app.
public enum ConflictingTool {
    public static let name = "AlDente"

    /// AlDente's app or its privileged helper is running right now. (Process paths are readable
    /// for every process; nothing is signalled or changed.)
    public static func isRunning() -> Bool {
        #if canImport(Darwin)
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return false }
        var pids = [Int32](repeating: 0, count: Int(capacity) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(Int(count)) where pid > 0 {
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            if isAlDentePath(String(cString: buffer)) { return true }
        }
        #endif
        return false
    }

    static func isAlDentePath(_ path: String) -> Bool { path.lowercased().contains("aldente") }

    /// Where an AlDente app is looked for.
    public static var applicationFolders: [String] {
        ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
    }

    /// AlDente can start working again: its privileged helper is registered and the app is still
    /// on this Mac. The helper files a removed app leaves behind do nothing by themselves.
    public static func isInstalled(
        helperPlists: [String] = [CGConstants.alDenteHelperPlist, CGConstants.alDenteHelperPlistFree],
        applicationFolders: [String] = ConflictingTool.applicationFolders,
        fileManager: FileManager = .default
    ) -> Bool {
        guard helperPlists.contains(where: { fileManager.fileExists(atPath: $0) }) else { return false }
        return applicationFolders.contains { folder in
            let names = (try? fileManager.contentsOfDirectory(atPath: folder)) ?? []
            return names.contains { $0.hasSuffix(".app") && isAlDentePath($0) }
        }
    }
}

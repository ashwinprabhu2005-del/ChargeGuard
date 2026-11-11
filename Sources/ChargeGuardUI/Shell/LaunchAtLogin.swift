import Foundation
import ServiceManagement
import ChargeGuardShared

/// "Launch at Login" via `SMAppService.mainApp` (macOS 13+). Only if the service API throws
/// (e.g. an unsigned / relocated build that launchd refuses to register) do we fall back to a
/// classic per-user LaunchAgent plist in ~/Library/LaunchAgents, which launchd picks up at
/// the next login. The fallback is never loaded with launchctl from here.
enum LaunchAtLogin {
    static let fallbackLabel = CGConstants.appBundleID + ".login"

    static var fallbackPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(fallbackLabel).plist")
    }

    static var isEnabled: Bool {
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval: return true
        default: return FileManager.default.fileExists(atPath: fallbackPlistURL.path)
        }
    }

    /// Registered, but the user still has to allow it in System Settings > Login Items.
    static var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled && SMAppService.mainApp.status == .enabled {
            removeFallbackAgent()
            return
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
                removeFallbackAgent()
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } else {
                if SMAppService.mainApp.status != .notRegistered {
                    try SMAppService.mainApp.unregister()
                }
                removeFallbackAgent()
            }
        } catch {
            if enabled {
                try writeFallbackAgent()
            } else {
                // Unregistering failed; at least make sure the fallback is gone.
                removeFallbackAgent()
                if SMAppService.mainApp.status == .enabled { throw error }
            }
        }
    }

    // MARK: Fallback LaunchAgent

    private static func writeFallbackAgent() throws {
        let bundlePath = Bundle.main.bundlePath
        let arguments: [String]
        if bundlePath.hasSuffix(".app") {
            arguments = ["/usr/bin/open", "-a", bundlePath]
        } else if let exe = Bundle.main.executablePath {
            arguments = [exe]
        } else {
            throw CocoaError(.fileNoSuchFile)
        }
        let plist: [String: Any] = [
            "Label": fallbackLabel,
            "ProgramArguments": arguments,
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let url = fallbackPlistURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private static func removeFallbackAgent() {
        let url = fallbackPlistURL
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

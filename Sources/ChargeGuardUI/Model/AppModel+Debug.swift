import Foundation
import AppKit
import UniformTypeIdentifiers
import ChargeGuardShared
import BatteryKit
import SMCKit

// "Save Debug File" and "Reset Settings".
extension AppModel {

    // MARK: Debug file

    func saveDebugFileImpl() {
        let panel = NSSavePanel()
        let stamp = Self.fileStampFormatter.string(from: Date())
        panel.nameFieldStringValue = "ChargeGuard-Debug-\(stamp).json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.title = "Save Debug File"
        panel.message = "The report contains battery, helper and settings details. No personal files are included."
        NSApp.activate()

        // Snapshot the main-actor state now; heavy reads happen after the user picks a place.
        let base = debugReportBase()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                self?.writeDebugReport(base: base, to: url)
            }
        }
    }

    private func writeDebugReport(base: [String: Any], to url: URL) {
        let baseData = (try? JSONSerialization.data(withJSONObject: base)) ?? Data()
        Task { [weak self] in
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    var report = (try JSONSerialization.jsonObject(with: baseData) as? [String: Any]) ?? [:]
                    report["batteryRawProperties"] = DebugReport.stringify(BatteryReader.rawProperties())
                    report["smcChargingKeys"] = DebugReport.smcKeys()
                    report["helperLogTail"] = DebugReport.tail(ofFile: CGConstants.helperLogPath, lines: 200)
                        ?? "(not readable: \(CGConstants.helperLogPath))"
                    let data = try JSONSerialization.data(withJSONObject: report,
                                                          options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                    try data.write(to: url, options: .atomic)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            switch result {
            case .success:
                NSWorkspace.shared.activateFileViewerSelecting([url])
            case .failure(let error):
                self.reportError("Couldn't save the debug file: \(error.localizedDescription)")
            }
        }
    }

    /// Everything that lives on the main actor, already converted to JSON-compatible values.
    private func debugReportBase() -> [String: Any] {
        var report: [String: Any] = [
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "appVersion": CGConstants.appVersion,
            "bundledHelperVersion": CGConstants.helperVersion,
            "protocolVersion": CGConstants.protocolVersion,
            "bundlePath": Bundle.main.bundlePath,
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
            "model": ChargingHardware.modelIdentifier(),
            "socketPath": CGConstants.socketPath,
            "helperConnection": Self.describe(helperConnection),
            "conflictingToolDetected": conflictingToolDetected,
            "lastError": lastError ?? NSNull(),
        ]
        report["preferences"] = DebugReport.json(prefs)
        report["config"] = DebugReport.json(config)
        report["capabilities"] = DebugReport.json(capabilities)
        report["battery"] = DebugReport.json(battery)
        report["helperStatus"] = helperStatus.map { DebugReport.json($0) } ?? NSNull()
        return report
    }

    static func describe(_ connection: HelperConnection) -> String {
        switch connection {
        case .unknown: return "unknown"
        case .notInstalled: return "notInstalled"
        case .connected: return "connected"
        case .outdated(let v): return "outdated (installed \(v))"
        case .error(let e): return "error: \(e)"
        }
    }

    private static let fileStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    // MARK: Reset

    func resetSettingsImpl() {
        let rt = runtime
        var fresh = AppPreferences()
        fresh.onboardingCompleted = prefs.onboardingCompleted
        prefs = fresh

        rt.configPushTask?.cancel()
        rt.configPushTask = nil
        rt.configGeneration &+= 1
        clearUnsyncedConfig()
        config = ChargeConfig()

        Task { [weak self] in
            guard let self else { return }
            let generation = self.runtime.configGeneration
            do {
                let response = try await self.helperClient.sendAsync(HelperRequest(kind: .resetDefaults))
                if let status = response.status { self.applyHelperStatus(status, requestGeneration: generation) }
            } catch HelperClientError.notInstalled {
                // Nothing to reset on the helper side.
            } catch {
                self.reportError("Couldn't reset the helper: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            }
        }
    }
}

/// Helpers for assembling the debug report off the main thread.
enum DebugReport {
    /// SMC keys relevant to charging, read-only.
    static let chargingKeys = ["CHTE", "CHIE", "CH0B", "CH0C", "CH0I", "BCLM", "ACLC", "BRSC", "AC-W",
                               "B0AC", "B0AV", "B0AP", "B0CT", "PSTR", "PDTR", "TB0T", "TB1T", "TB2T"]

    static func json<T: Encodable>(_ value: T) -> Any {
        guard let data = try? IPCCodec.encoder.encode(value),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return String(describing: value)
        }
        return object
    }

    /// Registry values (Data, NSNumber, nested dictionaries…) as strings JSON can hold.
    static func stringify(_ dict: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for (key, value) in dict { out[key] = stringify(value: value) }
        return out
    }

    private static func stringify(value: Any) -> Any {
        switch value {
        case let d as [String: Any]: return stringify(d)
        case let a as [Any]: return a.map { stringify(value: $0) }
        case let n as NSNumber: return n
        case let s as String: return s
        case let data as Data:
            return data.prefix(256).map { String(format: "%02x", $0) }.joined()
        default: return String(describing: value)
        }
    }

    static func smcKeys() -> [String: Any] {
        guard let smc = SMC.shared else { return ["error": "AppleSMC unavailable"] }
        var out: [String: Any] = [:]
        for key in chargingKeys {
            guard let value = try? smc.read(key) else {
                out[key] = "absent"
                continue
            }
            var entry: [String: Any] = ["type": value.info.dataType, "size": value.info.dataSize, "hex": value.hexString]
            if let d = value.doubleValue, d.isFinite { entry["value"] = d }
            out[key] = entry
        }
        return out
    }

    /// Last `lines` lines of a (possibly large) text file, reading at most the final 512 KB.
    static func tail(ofFile path: String, lines: Int) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let maxBytes: UInt64 = 512 * 1024
        guard let size = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: size > maxBytes ? size - maxBytes : 0)
        guard let data = try? handle.readToEnd() else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
    }
}

import Foundation
import ChargeGuardShared
import BatteryKit

// History samples and the "Apps Using Significant Energy" list.
extension AppModel {
    /// The helper keeps 14 days of history.
    static let maxHistoryHours = 24 * 14

    func loadHistoryImpl(hours: Int) async {
        let hours = min(max(hours, 1), Self.maxHistoryHours)
        if helperConnection.isConnected {
            do {
                let samples = try await helperClient.sendAsync(.history(hours: hours)).history ?? []
                if samples != history { history = samples }
                return
            } catch {
                // Fall through to reading the file directly (it is world-readable).
            }
        }
        let path = CGConstants.historyPath
        let since = Date().addingTimeInterval(-Double(hours) * 3600)
        let samples = await Task.detached(priority: .utility) {
            HistoryFileReader.read(path: path, since: since)
        }.value
        let result = samples ?? []
        if result != history { history = result }
    }

    func refreshEnergyAppsImpl() async {
        guard !energyAppsLoading else { return }
        energyAppsLoading = true
        defer { energyAppsLoading = false }
        let apps = await EnergyMonitor.topEnergyApps(threshold: prefs.energyThreshold.value, limit: 12)
        if apps != energyApps { energyApps = apps }
    }
}

/// Reads the helper's history.csv without the helper (e.g. while it is not running).
enum HistoryFileReader {
    /// Returns samples newer than `since`, oldest first, or nil when the file is unreadable.
    static func read(path: String, since: Date) -> [HistorySample]? {
        guard FileManager.default.isReadableFile(atPath: path),
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var samples: [HistorySample] = []
        text.enumerateLines { line, _ in
            // Header and malformed lines simply fail to parse.
            guard let sample = HistorySample(csvLine: line), sample.time >= since else { return }
            samples.append(sample)
        }
        samples.sort { $0.time < $1.time }
        return samples
    }
}

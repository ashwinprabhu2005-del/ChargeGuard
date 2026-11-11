import Foundation

/// Samples per-process energy impact with `top` (the same metric Activity Monitor's Energy tab
/// shows) and groups it per app.
enum EnergyMonitorImpl {
    static let topPath = "/usr/bin/top"
    /// Two samples one second apart, sorted by power, 40 rows per sample. The first sample's
    /// POWER column is always 0.0 (no previous measurement), so the second one is used.
    static let topArguments = ["-l", "2", "-s", "1", "-o", "power", "-stats", "pid,command,power", "-n", "40"]
    static let timeout: TimeInterval = 5

    static func topEnergyApps(threshold: Double, limit: Int) async -> [EnergyApp] {
        guard limit > 0 else { return [] }
        // `top` blocks for ~1 s; keep it off the caller's executor (often the main actor).
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: sample(threshold: threshold, limit: limit))
            }
        }
    }

    static func sample(threshold: Double, limit: Int,
                       inspector: ProcessInspecting = SystemProcessInspector()) -> [EnergyApp] {
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"  // force "12.3" rather than a localized decimal separator
        guard let result = ProcessRunner.run(executable: topPath, arguments: topArguments,
                                             environment: environment, timeout: timeout) else { return [] }
        let rows = TopOutputParser.lastSample(in: String(decoding: result.output, as: UTF8.self))
        return EnergyAppAggregator.aggregate(rows, threshold: threshold, limit: limit,
                                             excludingPIDs: [result.pid], inspector: inspector)
    }
}

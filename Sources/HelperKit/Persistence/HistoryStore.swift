import Foundation
import ChargeGuardShared

/// Battery history in `history.csv`: a header line followed by one `HistorySample.csvLine`
/// per sample, oldest first. Samples are appended every couple of minutes and the file is
/// trimmed to `retention` on startup and once a day.
final class HistoryStore {
    /// Keep two weeks of samples.
    static let retention: TimeInterval = 14 * 24 * 3600
    /// Hard cap on samples returned over IPC (keeps responses far below the IPC size limit).
    static let maxReturnedSamples = 20_000

    let path: String

    init(path: String) {
        self.path = path
    }

    private var headerData: Data { Data((HistorySample.csvHeader + "\n").utf8) }

    /// Creates the file with its header when it does not exist yet.
    func prepare() throws {
        guard !FileManager.default.fileExists(atPath: path) else { return }
        try AtomicFile.write(headerData, to: path)
    }

    func append(_ sample: HistorySample) throws {
        try AtomicFile.append(Data((sample.csvLine + "\n").utf8), to: path, headerIfEmpty: headerData)
    }

    /// Samples with `time >= since`, oldest first. Evenly thinned (keeping the newest sample)
    /// when there are more than `limit`.
    func samples(since: Date, limit: Int = HistoryStore.maxReturnedSamples) -> [HistorySample] {
        let all = readSamples().filter { $0.time >= since }
        return Self.thin(all, to: limit)
    }

    /// Time of the newest sample in the file, if any.
    func lastSampleTime() -> Date? {
        readSamples().last?.time
    }

    /// Drops samples older than `now - retention` and unparseable lines. Rewrites the file
    /// atomically only when something was removed. Returns the number of removed lines.
    @discardableResult
    func trim(now: Date, retention: TimeInterval = HistoryStore.retention) throws -> Int {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return 0 }
        let cutoff = now.addingTimeInterval(-retention)
        var kept: [String] = []
        var removed = 0
        for line in Self.dataLines(text) {
            if let sample = HistorySample(csvLine: line), sample.time >= cutoff {
                kept.append(line)
            } else {
                removed += 1
            }
        }
        guard removed > 0 else { return 0 }
        var output = HistorySample.csvHeader + "\n"
        output += kept.map { $0 + "\n" }.joined()
        try AtomicFile.write(Data(output.utf8), to: path)
        return removed
    }

    // MARK: Parsing

    private func readSamples() -> [HistorySample] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return Self.dataLines(text).compactMap(HistorySample.init(csvLine:))
    }

    /// Non-empty lines except the header.
    private static func dataLines(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "\n" || $0 == "\r\n" })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("time,") }
    }

    static func thin(_ samples: [HistorySample], to limit: Int) -> [HistorySample] {
        guard limit > 0 else { return [] }
        guard samples.count > limit else { return samples }
        let step = Double(samples.count - 1) / Double(max(limit - 1, 1))
        var result: [HistorySample] = []
        result.reserveCapacity(limit)
        for i in 0..<limit {
            result.append(samples[min(samples.count - 1, Int((Double(i) * step).rounded()))])
        }
        return result
    }
}

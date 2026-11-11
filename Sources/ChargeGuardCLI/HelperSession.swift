import Foundation
import ChargeGuardShared

/// Talks to the root helper and converts client errors into friendly `CLIError`s.
struct HelperSession {
    let client: HelperClient

    init(client: HelperClient = HelperClient()) {
        self.client = client
    }

    func status() throws -> HelperStatus {
        try call { try client.status() }
    }

    /// Status if the helper answers, otherwise the error that explains why it does not.
    func statusIfAvailable() -> Result<HelperStatus, CLIError> {
        do { return .success(try status()) } catch let error as CLIError { return .failure(error) } catch {
            return .failure(.failure(error.localizedDescription))
        }
    }

    @discardableResult
    func run(_ command: HelperCommand, value: Int? = nil) throws -> HelperStatus {
        try call { try client.run(command, value: value) }
    }

    /// Read-modify-write of the helper configuration: getStatus → mutate → setConfig.
    /// The mutated config is clamped with `validated()` before it is sent.
    @discardableResult
    func updateConfig(_ mutate: (inout ChargeConfig) throws -> Void) throws -> HelperStatus {
        let current = try status()
        var config = current.config
        try mutate(&config)
        config = config.validated()
        if config == current.config { return current }
        return try call { try client.setConfig(config) }
    }

    func history(hours: Int) throws -> [HistorySample] {
        try call { try client.history(hours: hours) }
    }

    private func call<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as HelperClientError {
            throw CLIError(error)
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.failure(error.localizedDescription)
        }
    }
}

/// Read-only access to the files the helper persists in its support directory
/// (world-readable, 0644). Used as a fallback when the helper is not running.
enum SavedData {
    static func config() -> ChargeConfig? {
        guard let data = FileManager.default.contents(atPath: CGConstants.configPath) else { return nil }
        return try? IPCCodec.decoder.decode(ChargeConfig.self, from: data)
    }

    /// Samples from history.csv newer than `hours` ago, oldest first. nil if the file is missing.
    static func history(hours: Int, now: Date = Date()) -> [HistorySample]? {
        guard let data = FileManager.default.contents(atPath: CGConstants.historyPath) else { return nil }
        let cutoff = now.addingTimeInterval(-Double(hours) * 3600)
        let text = String(decoding: data, as: UTF8.self)
        return text.split(whereSeparator: \.isNewline)
            .compactMap { HistorySample(csvLine: String($0)) }   // header line fails to parse → skipped
            .filter { $0.time >= cutoff }
            .sorted { $0.time < $1.time }
    }
}

import Foundation
import ChargeGuardShared

/// Everything the helper keeps on disk inside the support directory:
/// config.json, state.json (atomic JSON), history.csv and health.csv (append-only CSV).
final class HelperPersistence {
    let paths: HelperPaths
    let configStore: JSONFileStore<ChargeConfig>
    let stateStore: JSONFileStore<ControllerState>
    let history: HistoryStore
    let health: HealthLog
    private let logger: HelperLogger

    init(paths: HelperPaths, logger: HelperLogger) {
        self.paths = paths
        self.logger = logger
        configStore = JSONFileStore(path: paths.configPath)
        stateStore = JSONFileStore(path: paths.statePath)
        history = HistoryStore(path: paths.historyPath)
        health = HealthLog(path: paths.healthLogPath)
    }

    /// Creates the support and log directories (0755) when missing.
    func prepareDirectories() throws {
        try AtomicFile.ensureDirectory(paths.supportDirectory)
        try AtomicFile.ensureDirectory(paths.logDirectory)
    }

    /// Loads config.json, clamped with `validated()`. A missing file is created with the
    /// defaults; a corrupt one is kept as .bak and replaced by the defaults right away.
    func loadConfig() -> ChargeConfig {
        let (value, outcome) = configStore.load(default: ChargeConfig())
        report(outcome, file: "config.json")
        if outcome == .loaded, let data = FileManager.default.contents(atPath: paths.configPath) {
            // Schedules decode one by one; entries this version cannot read are dropped.
            let skipped = ChargeConfig.undecodableScheduleCount(in: data, decoder: JSONFileStore<ChargeConfig>.decoder)
            if skipped > 0 {
                logger.warn("config.json: ignored \(skipped) schedule \(skipped == 1 ? "entry" : "entries") " +
                            "this version cannot read; they are removed the next time the config is saved")
            }
        }
        let config = value.validated()
        if outcome != .loaded { trySave { try self.configStore.save(config) } }
        return config
    }

    /// Loads state.json. A corrupt file is kept as .bak; a fresh state is used.
    func loadState() -> ControllerState {
        let (value, outcome) = stateStore.load(default: ControllerState())
        report(outcome, file: "state.json")
        if case .recovered = outcome { trySave { try self.stateStore.save(value) } }
        return value
    }

    func saveConfig(_ config: ChargeConfig) throws { try configStore.save(config) }
    func saveState(_ state: ControllerState) throws { try stateStore.save(state) }

    private func report(_ outcome: StoreLoadOutcome, file: String) {
        switch outcome {
        case .loaded: logger.debug("loaded \(file)")
        case .missing: logger.info("\(file) not found, using defaults")
        case .recovered(let reason):
            logger.warn("\(file) is corrupt (\(reason)); saved it as \(file).bak and using defaults")
        }
    }

    private func trySave(_ body: () throws -> Void) {
        do { try body() } catch { logger.error("could not write defaults: \(error.localizedDescription)") }
    }
}

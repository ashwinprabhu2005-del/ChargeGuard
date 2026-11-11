import Foundation
import ChargeGuardShared
#if canImport(Darwin)
import Darwin
#endif

/// Wires the components together and owns the process lifecycle:
/// load files → bind the socket → first forced evaluation → serve → shut down cleanly.
final class DaemonRuntime {
    /// Exit status when started without root outside dry-run (sysexits EX_NOPERM).
    static let exitNoPermission: Int32 = 77
    static let exitFailure: Int32 = 1

    private let options: HelperOptions
    private let env: HelperEnvironment
    private let mainLoop = MainRunLoop()
    private let signals = SignalMonitor()
    private var engine: HelperEngine?
    private var server: IPCServer?
    /// Set before the server starts accepting, never changed afterwards.
    private var router: RequestRouter?
    /// `driver` and `stopping` are confined to the engine queue.
    private var driver: ControlLoopDriver?
    private var stopping = false

    init(options: HelperOptions, environment: HelperEnvironment) {
        self.options = options
        env = environment
    }

    private var logger: HelperLogger { env.logger }

    /// Blocks until a termination signal or `--run-seconds`; returns the exit status.
    func run() -> Int32 {
        // Writes to a client that already hung up must not kill the daemon.
        signal(SIGPIPE, SIG_IGN)
        logger.info("chargeguard-helper \(CGConstants.helperVersion) starting (pid \(getpid()), uid \(geteuid())" +
                    (env.dryRun ? ", dry-run" : "") + (options.runSeconds > 0 ? ", exits after \(options.runSeconds) s" : "") + ")")
        logger.info("socket \(env.paths.socketPath), support dir \(env.paths.supportDirectory)")
        if env.requiresRoot && geteuid() != 0 {
            logger.error("must run as root to control charging; use --dry-run to test as a normal user")
            return Self.exitNoPermission
        }

        // Bind first: a second instance must exit before it touches any file or hardware.
        // Connections are only accepted after the router exists (startAccepting below).
        let server = IPCServer(socketPath: env.paths.socketPath, limits: env.ipcLimits, logger: logger) {
            [weak self] data, peer in
            self?.router?.response(for: data, from: peer) ?? .failure("The helper is starting")
        }
        do {
            try server.bind()
        } catch {
            logger.error("cannot listen on \(env.paths.socketPath): \(error.localizedDescription)")
            return Self.exitFailure
        }
        self.server = server

        let persistence = HelperPersistence(paths: env.paths, logger: logger)
        do {
            try persistence.prepareDirectories()
        } catch {
            logger.error("could not create \(env.paths.supportDirectory): \(error.localizedDescription)")
        }
        let engine = HelperEngine(environment: env, persistence: persistence,
                                  config: persistence.loadConfig(), state: persistence.loadState())
        router = RequestRouter(handler: engine, authorizer: env.authorizer, logger: logger)
        self.engine = engine

        if env.observesSystemEvents {
            signals.start(queue: engine.queue) { [weak self] number in
                self?.stop(reason: "received \(SignalMonitor.name(of: number))")
            }
        }
        engine.start()
        server.startAccepting()
        let driver = ControlLoopDriver(engine: engine, interval: env.evaluationInterval, logger: logger,
                                       observesSystemEvents: env.observesSystemEvents)
        engine.queue.async { [weak self] in
            // `driver` and `stopping` live on the engine queue, so a signal-triggered stop
            // can never race with starting the timers and monitors.
            guard let self, !self.stopping else { return }
            self.driver = driver
            driver.start()
        }
        if options.runSeconds > 0 {
            engine.queue.asyncAfter(deadline: .now() + options.runSeconds) { [weak self] in
                self?.stop(reason: "--run-seconds elapsed")
            }
        }
        logger.info("ready")

        mainLoop.run()
        logger.info("chargeguard-helper stopped")
        return 0
    }

    /// Runs on the engine queue (signal sources and the run-seconds timer are there).
    private func stop(reason: String) {
        guard !stopping else { return }
        stopping = true
        driver?.stop()
        signals.stop()
        engine?.shutdown(reason: reason)
        server?.stop()
        mainLoop.stop()
    }
}

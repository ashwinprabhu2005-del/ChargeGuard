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
    /// How often helper.log's size is checked.
    static let logRotationInterval: TimeInterval = 60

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
    private var logRotationTimer: DispatchSourceTimer?

    private let exitLock = NSLock()
    private var exitStatus: Int32 = 0

    init(options: HelperOptions, environment: HelperEnvironment) {
        self.options = options
        env = environment
    }

    private var logger: HelperLogger { env.logger }

    /// Blocks until a termination signal or `--run-seconds`; returns the exit status
    /// (non-zero when macOS defaults could not be confirmed restored while stopping).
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
        let warnings = LogRateLimiter()
        let slotAuthorizer = CachingAuthorizer(env.authorizer)
        let server = IPCServer(socketPath: env.paths.socketPath, limits: env.ipcLimits, logger: logger,
                               warnings: warnings, isPrivileged: { slotAuthorizer.mayMutate($0) }) {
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
        startLogRotation()
        let engine = HelperEngine(environment: env, persistence: persistence,
                                  config: persistence.loadConfig(), state: persistence.loadState())
        router = RequestRouter(handler: engine, authorizer: env.authorizer, logger: logger, warnings: warnings)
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
        logRotationTimer?.cancel()
        let status = currentExitStatus
        logger.info("chargeguard-helper stopped" + (status == 0 ? "" : " (exit status \(status))"))
        return status
    }

    private var currentExitStatus: Int32 {
        exitLock.lock()
        defer { exitLock.unlock() }
        return exitStatus
    }

    /// Runs on the engine queue (signal sources and the run-seconds timer are there).
    private func stop(reason: String) {
        guard !stopping else { return }
        stopping = true
        driver?.stop()
        signals.stop()
        let restored = engine?.shutdown(reason: reason) ?? true
        if !restored {
            // KeepAlive restarts the helper unless launchd is removing it; the new instance
            // re-applies the adapter/charging state on startup.
            exitLock.lock()
            exitStatus = Self.exitFailure
            exitLock.unlock()
        }
        server?.stop()
        mainLoop.stop()
    }

    /// helper.log is opened by launchd and never rotated by it; check its size periodically.
    private func startLogRotation() {
        let rotator = LogRotator(path: env.paths.helperLogPath)
        let logger = self.logger
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: Self.logRotationInterval, leeway: .seconds(5))
        timer.setEventHandler { rotator.rotateIfNeeded(logger: logger) }
        timer.resume()
        logRotationTimer = timer
    }
}

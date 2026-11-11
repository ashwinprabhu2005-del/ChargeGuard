import Foundation
import ChargeGuardShared

// CONTRACT FILE — HelperKit is owned by the helper agent.
public struct HelperOptions: Sendable {
    /// Compute and log decisions but never write SMC keys / pmset.
    public var dryRun: Bool
    /// Log every evaluation to stderr.
    public var verbose: Bool
    /// Exit after this many seconds (0 = run forever). Used for testing.
    public var runSeconds: Double

    public init(dryRun: Bool = false, verbose: Bool = false, runSeconds: Double = 0) {
        self.dryRun = dryRun
        self.verbose = verbose
        self.runSeconds = runSeconds
    }
}

/// The root helper daemon: control loop, actuator, sleep handling and IPC server.
/// See docs/ARCHITECTURE.md, "Helper daemon (HelperKit)".
public final class HelperDaemon {
    private let options: HelperOptions
    private let makeEnvironment: (HelperOptions) -> HelperEnvironment

    public init(options: HelperOptions) {
        self.options = options
        makeEnvironment = { options in
            HelperEnvironment.live(options: options, logger: HelperLogger(verbose: options.verbose))
        }
    }

    /// Test seam: run the daemon against injected dependencies.
    init(options: HelperOptions, environment: @escaping (HelperOptions) -> HelperEnvironment) {
        self.options = options
        makeEnvironment = environment
    }

    /// Runs the daemon (blocks; never returns unless runSeconds > 0).
    ///
    /// Also returns after a termination signal (exit status 0, after macOS defaults were
    /// restored) and on startup failure (non-zero).
    public func run() -> Int32 {
        DaemonRuntime(options: options, environment: makeEnvironment(options)).run()
    }
}

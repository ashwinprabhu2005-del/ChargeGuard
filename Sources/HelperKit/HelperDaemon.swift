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

public final class HelperDaemon {
    public init(options: HelperOptions) {}
    /// Runs the daemon (blocks; never returns unless runSeconds > 0).
    public func run() -> Int32 { 0 }
}

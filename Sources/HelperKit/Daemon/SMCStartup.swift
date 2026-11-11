import Foundation
import SMCKit

/// Opening the SMC for the daemon. Capabilities are detected once, when `ChargingHardware`
/// is created, and kept for the life of the process; a transient failure at that moment
/// (AppleSMC not ready early in boot, a busy key-info lookup) would otherwise leave the
/// helper reporting "unsupported" until it is restarted. Absent keys and firmware
/// placeholders are definite answers and are not retried.
enum SMCStartup {
    /// Control keys whose lookup must not fail transiently before detection runs.
    static let controlKeys = ["CHTE", "CH0B", "CHIE", "CH0I"]

    /// Opens the SMC, retrying up to `attempts` times `delay` seconds apart while it cannot be
    /// opened or a control-key lookup fails. Returns the last instance (nil when AppleSMC never
    /// opened); detection then explains what is missing.
    static func open(attempts: Int = 5, delay: TimeInterval = 1, logger: HelperLogger) -> SMC? {
        var smc = SMC.shared
        return retrying(attempts: attempts, delay: delay, logger: logger) { _ in
            if smc == nil { smc = try? SMC() }
            guard let smc else { return (nil, "AppleSMC could not be opened") }
            return (smc, transientProblem(smc.probe))
        }
    }

    /// The first control key whose lookup failed for a reason other than "absent",
    /// "placeholder" or "access denied" (nil when every lookup gave a definite answer).
    static func transientProblem(_ probe: (String) -> SMCKeyProbe) -> String? {
        for key in controlKeys {
            if case .failed(let why) = probe(key) {
                return "SMC key \(key) could not be checked (\(why))"
            }
        }
        return nil
    }

    /// Runs `body` until it reports no problem or `attempts` runs were made; returns the last
    /// value. Separate from the SMC so the retry policy is unit-tested.
    static func retrying<T>(attempts: Int, delay: TimeInterval, logger: HelperLogger,
                            sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                            _ body: (_ attempt: Int) -> (value: T, problem: String?)) -> T {
        let total = max(1, attempts)
        var attempt = 1
        while true {
            let result = body(attempt)
            guard let problem = result.problem else {
                if attempt > 1 { logger.info("SMC ready after \(attempt) attempts") }
                return result.value
            }
            if attempt >= total {
                logger.error("\(problem); giving up after \(total) attempts (charge control may be unavailable " +
                             "until the helper restarts)")
                return result.value
            }
            logger.warn("\(problem); retrying in \(Int(delay.rounded())) s (\(attempt)/\(total - 1))")
            sleep(delay)
            attempt += 1
        }
    }
}

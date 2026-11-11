import Foundation
import IOKit
import IOKit.pwr_mgt

/// Holds or releases the "prevent idle sleep" power assertion.
protocol PowerAssertionControlling: AnyObject {
    var isHeld: Bool { get }
    func acquire(reason: String) throws
    func release()
}

struct PowerAssertionError: Error, LocalizedError {
    var code: IOReturn
    var errorDescription: String? {
        "IOPMAssertionCreateWithName failed (0x\(String(UInt32(bitPattern: code), radix: 16)))"
    }
}

/// `kIOPMAssertionTypePreventUserIdleSystemSleep`: keeps the Mac from idle-sleeping (screen
/// may still sleep). It does not stop sleep from closing the lid or choosing Sleep, which is
/// why the helper also handles sleep notifications. The assertion shows up in
/// `pmset -g assertions` under the given reason.
final class IdleSleepAssertion: PowerAssertionControlling {
    private var assertionID = IOPMAssertionID(0)
    private(set) var isHeld = false

    init() {}

    deinit { release() }

    func acquire(reason: String) throws {
        guard !isHeld else { return }
        var id = IOPMAssertionID(0)
        let rc = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                             IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                             reason as CFString, &id)
        guard rc == kIOReturnSuccess else { throw PowerAssertionError(code: rc) }
        assertionID = id
        isHeld = true
    }

    func release() {
        guard isHeld else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = IOPMAssertionID(0)
        isHeld = false
    }
}

/// `--dry-run` stand-in: tracks and logs the assertion without creating it, so a test run
/// never changes how the Mac sleeps.
final class SimulatedPowerAssertion: PowerAssertionControlling {
    private let logger: HelperLogger
    private(set) var isHeld = false

    init(logger: HelperLogger) {
        self.logger = logger
    }

    func acquire(reason: String) throws {
        guard !isHeld else { return }
        isHeld = true
        logger.info("[dry-run] would hold power assertion PreventUserIdleSystemSleep (\(reason))")
    }

    func release() {
        guard isHeld else { return }
        isHeld = false
        logger.info("[dry-run] would release power assertion")
    }
}

import Foundation
import IOKit
import IOKit.pwr_mgt

/// System sleep/wake notifications via `IORegisterForSystemPower`.
///
/// Notifications are delivered on `queue` (the control loop's serial queue) through
/// `IONotificationPortSetDispatchQueue`, so `willSleep` runs synchronously with every other
/// helper operation. The kernel waits for `IOAllowPowerChange` (up to ~30 s) before it
/// sleeps, which is what makes it safe to write SMC keys in `willSleep`: the writes are done
/// before the acknowledgement is sent.
final class SleepWakeMonitor {
    /// Raw message values: `iokit_common_msg(x)` = `sys_iokit (0xE0000000) | x`. The C macros
    /// in IOMessage.h are not imported into Swift.
    enum Message {
        static let canSystemSleep: UInt32 = 0xE000_0270
        static let systemWillSleep: UInt32 = 0xE000_0280
        static let systemWillNotSleep: UInt32 = 0xE000_0290
        static let systemHasPoweredOn: UInt32 = 0xE000_0300
        static let systemWillPowerOn: UInt32 = 0xE000_0320
    }

    private let queue: DispatchQueue
    private let logger: HelperLogger
    private let willSleep: () -> Void
    private let didWake: () -> Void

    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0

    init(queue: DispatchQueue, logger: HelperLogger, willSleep: @escaping () -> Void, didWake: @escaping () -> Void) {
        self.queue = queue
        self.logger = logger
        self.willSleep = willSleep
        self.didWake = didWake
    }

    deinit { stop() }

    /// Registers for notifications. Returns false (and logs) when registration fails.
    @discardableResult
    func start() -> Bool {
        guard rootPort == 0 else { return true }
        var port: IONotificationPortRef?
        var notifierObject: io_object_t = 0
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let connection = IORegisterForSystemPower(refcon, &port, systemPowerCallback, &notifierObject)
        guard connection != 0, let port else {
            logger.error("IORegisterForSystemPower failed; sleep/wake handling is unavailable")
            return false
        }
        rootPort = connection
        notifyPort = port
        notifier = notifierObject
        IONotificationPortSetDispatchQueue(port, queue)
        return true
    }

    func stop() {
        guard rootPort != 0 else { return }
        if notifier != 0 {
            IODeregisterForSystemPower(&notifier)
            notifier = 0
        }
        if let notifyPort {
            IONotificationPortDestroy(notifyPort)
            self.notifyPort = nil
        }
        IOServiceClose(rootPort)
        rootPort = 0
    }

    /// Runs on `queue`.
    fileprivate func handle(messageType: UInt32, argument: UnsafeMutableRawPointer?) {
        let notificationID = Int(bitPattern: argument)
        switch messageType {
        case Message.canSystemSleep:
            // Idle-sleep query. The helper never vetoes sleep (idle sleep is prevented with
            // a power assertion instead), so always allow it.
            IOAllowPowerChange(rootPort, notificationID)
        case Message.systemWillSleep:
            willSleep()
            IOAllowPowerChange(rootPort, notificationID)
        case Message.systemHasPoweredOn:
            didWake()
        case Message.systemWillPowerOn, Message.systemWillNotSleep:
            logger.debug("power message 0x\(String(messageType, radix: 16))")
        default:
            break
        }
    }
}

private let systemPowerCallback: IOServiceInterestCallback = { refcon, _, messageType, messageArgument in
    guard let refcon else { return }
    let monitor = Unmanaged<SleepWakeMonitor>.fromOpaque(refcon).takeUnretainedValue()
    monitor.handle(messageType: messageType, argument: messageArgument)
}

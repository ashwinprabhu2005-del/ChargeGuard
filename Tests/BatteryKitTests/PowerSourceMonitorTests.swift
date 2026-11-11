import XCTest
import notify
@testable import BatteryKit

final class PowerSourceMonitorTests: XCTestCase {

    /// Thread-safe call counter.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    private let queue = DispatchQueue(label: "com.chargeguard.tests.powersource")

    private func uniqueName() -> String { "com.chargeguard.tests.powersource.\(UUID().uuidString)" }

    /// Waits until everything already scheduled on `queue` (including a coalesced fire
    /// `delay` from now) has run.
    private func drain(after delay: TimeInterval) {
        let done = expectation(description: "drained")
        queue.asyncAfter(deadline: .now() + delay) { done.fulfill() }
        wait(for: [done], timeout: delay + 5)
    }

    func testPublicMonitorStartStopIsIdempotent() {
        let monitor = PowerSourceMonitor(queue: queue) {}
        monitor.start()
        monitor.start()
        monitor.stop()
        monitor.stop()
        monitor.start()
        monitor.stop()
    }

    func testRegistersForSystemPowerSourceNotifications() {
        let impl = PowerSourceMonitorImpl(queue: queue) {}
        XCTAssertFalse(impl.isRunning)
        impl.start()
        XCTAssertTrue(impl.isRunning, "notify_register_dispatch should accept the powerd names")
        impl.start()
        XCTAssertTrue(impl.isRunning)
        impl.stop()
        XCTAssertFalse(impl.isRunning)
        impl.stop()
        XCTAssertFalse(impl.isRunning)
        XCTAssertTrue(PowerSourceMonitorImpl.powerSourceNotifications.contains("com.apple.system.powersources"))
    }

    func testBurstIsCoalescedIntoOneCallback() {
        let name = uniqueName()
        let counter = Counter()
        let fired = expectation(description: "handler")
        let impl = PowerSourceMonitorImpl(queue: queue, notificationNames: [name], coalesceInterval: .milliseconds(200)) {
            counter.increment()
            fired.fulfill()
        }
        impl.start()
        for _ in 0..<5 { notify_post(name) }
        wait(for: [fired], timeout: 5)
        drain(after: 0.4)
        XCTAssertEqual(counter.count, 1)
        impl.stop()
    }

    func testSeparateBurstsFireSeparately() {
        let name = uniqueName()
        let counter = Counter()
        let impl = PowerSourceMonitorImpl(queue: queue, notificationNames: [name], coalesceInterval: .milliseconds(50)) {
            counter.increment()
        }
        impl.start()
        notify_post(name)
        drain(after: 0.4)
        notify_post(name)
        drain(after: 0.4)
        XCTAssertEqual(counter.count, 2)
        impl.stop()
    }

    func testNoCallbacksAfterStop() {
        let name = uniqueName()
        let counter = Counter()
        let impl = PowerSourceMonitorImpl(queue: queue, notificationNames: [name], coalesceInterval: .milliseconds(50)) {
            counter.increment()
        }
        impl.start()
        impl.stop()
        notify_post(name)
        drain(after: 0.3)
        XCTAssertEqual(counter.count, 0)
    }

    func testStopCancelsPendingCoalescedCallback() {
        let name = uniqueName()
        let counter = Counter()
        let impl = PowerSourceMonitorImpl(queue: queue, notificationNames: [name], coalesceInterval: .milliseconds(300)) {
            counter.increment()
        }
        impl.start()
        notify_post(name)
        // Let the notification arrive and schedule the coalesced fire, then stop before it runs.
        drain(after: 0.1)
        impl.stop()
        drain(after: 0.5)
        XCTAssertEqual(counter.count, 0)
    }

    func testRestartAfterStopDeliversAgain() {
        let name = uniqueName()
        let counter = Counter()
        let impl = PowerSourceMonitorImpl(queue: queue, notificationNames: [name], coalesceInterval: .milliseconds(50)) {
            counter.increment()
        }
        impl.start()
        impl.stop()
        impl.start()
        notify_post(name)
        drain(after: 0.4)
        XCTAssertEqual(counter.count, 1)
        impl.stop()
    }

    func testDeinitCancelsRegistrations() {
        let name = uniqueName()
        let counter = Counter()
        var impl: PowerSourceMonitorImpl? = PowerSourceMonitorImpl(
            queue: queue, notificationNames: [name], coalesceInterval: .milliseconds(50)) { counter.increment() }
        impl?.start()
        impl = nil
        notify_post(name)
        drain(after: 0.3)
        XCTAssertEqual(counter.count, 0)
    }
}

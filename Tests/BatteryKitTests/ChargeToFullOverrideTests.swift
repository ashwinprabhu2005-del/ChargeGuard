import XCTest
import notify
@testable import BatteryKit

/// The override is a Darwin notification with a state; a private name stands in for powerd's
/// (posting "com.apple.system." names needs root).
final class ChargeToFullOverrideTests: XCTestCase {
    private let notificationName = "com.chargeguard.tests.chargingtofull.\(UUID().uuidString)"
    private var token: Int32 = 0

    override func setUp() {
        XCTAssertEqual(notify_register_check(notificationName, &token), UInt32(NOTIFY_STATUS_OK))
    }

    override func tearDown() {
        notify_cancel(token)
    }

    func testNoStateMeansNoOverride() {
        XCTAssertEqual(ChargeToFullOverride.isActive(name: notificationName), false)
    }

    func testANonZeroStateMeansMacOSIsChargingToFull() {
        XCTAssertEqual(notify_set_state(token, 1), UInt32(NOTIFY_STATUS_OK))
        XCTAssertEqual(ChargeToFullOverride.isActive(name: notificationName), true)
        XCTAssertEqual(notify_set_state(token, 0), UInt32(NOTIFY_STATUS_OK))
        XCTAssertEqual(ChargeToFullOverride.isActive(name: notificationName), false)
    }

    func testTheHelperListensForTheNotification() {
        XCTAssertTrue(PowerSourceMonitorImpl.powerSourceNotifications.contains(ChargeToFullOverride.notification))
    }
}

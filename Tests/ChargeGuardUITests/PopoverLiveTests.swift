import XCTest
import BatteryKit
@testable import ChargeGuardUI

@MainActor
final class PopoverLiveTests: XCTestCase {
    func testAdapterFormats() {
        XCTAssertEqual(ShellFormat.adapterPower(0.436, rated: 65), "0.44 W / 65 W")
        XCTAssertEqual(ShellFormat.adapterPower(nil, rated: 65), "— / 65 W")
        XCTAssertEqual(ShellFormat.adapterPower(12, rated: nil), "12.00 W")
        XCTAssertEqual(ShellFormat.current(0.0214), "21 mA")
        XCTAssertEqual(ShellFormat.current(0.9999), "1.00 A")
        XCTAssertEqual(ShellFormat.current(2.05), "2.05 A")
        XCTAssertEqual(ShellFormat.current(nil), "—")
        XCTAssertEqual(ShellFormat.voltage(19.98), "19.98 V")
    }

    func testLiveValuesWinAndFallBackToTheSnapshot() {
        let model = AppModel.preview(mode: .charging, percent: 60, limit: 80)
        XCTAssertEqual(model.liveBatteryPowerW, model.battery.batteryPowerW)
        XCTAssertEqual(model.liveTemperatureC, model.battery.temperatureC)
        model.publish(LivePower(batteryCurrentA: -0.5, batteryVoltageV: 12, temperatureC: 33.04))
        XCTAssertEqual(model.batteryFlow, .draining)
        XCTAssertEqual(model.liveBatteryPowerW, -6)
        XCTAssertEqual(model.liveTemperatureC, 33)
        XCTAssertEqual(model.liveAdapterPowerW, model.battery.adapterPowerInW)
    }

    func testTemperatureBar() {
        XCTAssertEqual(PopoverTemperatureRow.fraction(celsius: 10, limit: 40), 0)
        XCTAssertEqual(PopoverTemperatureRow.fraction(celsius: 25, limit: 40), 0.5)
        XCTAssertEqual(PopoverTemperatureRow.fraction(celsius: 50, limit: 40), 1)
        XCTAssertEqual(PopoverTemperatureRow.fraction(celsius: .nan, limit: 40), 0)
    }

    func testAppUsageSchedule() {
        XCTAssertEqual((0...6).filter { AppModel.samplesAppUsage(onTick: $0) }, [0, 1, 3, 5])
    }

    func testPreferencesFromOlderVersionsShowTheAppList() throws {
        let prefs = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"popoverShowHealth":true}"#.utf8))
        XCTAssertTrue(prefs.popoverShowApps)
        XCTAssertTrue(prefs.popoverShowHealth)
        XCTAssertEqual(prefs.popoverAppColumns, .both)
    }

    func testJitterBelowTheShownPrecisionIsNotAChange() {
        let a = LivePower(batteryCurrentA: -0.5, batteryVoltageV: 12, temperatureC: 30.21, adapterPowerW: 0.436,
                          adapterVoltageV: 19.981, adapterCurrentA: 0.0212)
        var b = a
        b.batteryCurrentA = -0.501; b.temperatureC = 30.22; b.adapterPowerW = 0.437; b.adapterCurrentA = 0.0214
        XCTAssertTrue(b.looksSame(as: a))
        b.adapterCurrentA = 0.0228
        XCTAssertFalse(b.looksSame(as: a))
        XCTAssertFalse(a.looksSame(as: nil))
    }

    /// Switching CPU / GPU / Both while the popover is open starts a new measurement.
    func testSwitchingColumnsRestartsTheMeasurement() async throws {
        let model = AppModel.preview()
        model.runtime.popoverVisible = true
        model.updateLiveSampling()
        let first = model.runtime.liveTask
        model.prefs.popoverAppColumns = .cpu
        XCTAssertTrue(first?.isCancelled ?? false)
        XCTAssertNotNil(model.runtime.liveTask)
        XCTAssertTrue(model.appUsage.isEmpty)
        try await Task.sleep(for: .seconds(1.8))
        XCTAssertFalse(model.appUsage.isEmpty)
        XCTAssertTrue(model.appUsage.allSatisfy { $0.gpuPercent == 0 }, "GPU is not measured when not shown")
        model.runtime.popoverVisible = false
        model.updateLiveSampling()
    }

    /// The real loop against the real sensors: fills while shown, stops and clears when closed.
    func testSamplingRunsOnlyWhileThePopoverIsOpen() async throws {
        try XCTSkipIf(BatteryReader.livePower()?.batteryVoltageV == nil, "no battery sensors on this Mac")
        let model = AppModel.preview()
        model.appUsage = []
        model.runtime.popoverVisible = true
        model.updateLiveSampling()
        try await Task.sleep(for: .seconds(2))
        XCTAssertNotNil(model.live?.batteryPowerW)
        XCTAssertFalse(model.appUsage.isEmpty)
        XCTAssertLessThanOrEqual(model.appUsage.count, AppModel.appUsageRows)

        model.runtime.popoverVisible = false
        model.updateLiveSampling()
        XCTAssertNil(model.runtime.liveTask)
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertNil(model.liveTemperature)
        XCTAssertNil(model.live, "a cancelled loop must not write again")
        XCTAssertTrue(model.appUsage.isEmpty)
    }

    func testBatteryFlow() {
        XCTAssertEqual([1, 0.04, -0.04, -3].map { BatteryFlow(watts: $0) }, [.charging, .idle, .idle, .draining])
    }

    /// The painted numbers must follow the model by themselves: SwiftUI is not involved.
    func testLiveTextFollowsTheModelUntilStopped() async throws {
        let model = AppModel.preview()
        let view = LiveTextView(size: 12, alignment: .right)
        view.text = { ShellFormat.voltage(model.live?.adapterVoltageV) }
        view.startFollowing()
        func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }
        try await settle()
        XCTAssertEqual(view.shown, "—")
        for volts in [19.98, 20.01, 5.1] {
            model.publish(LivePower(adapterVoltageV: volts))
            try await settle()
            XCTAssertEqual(view.accessibilityValue() as? String, ShellFormat.voltage(volts))
        }
        view.stopFollowing()
        model.publish(nil)
        try await settle()
        XCTAssertEqual(view.shown, "5.10 V")
    }

    func testOnlyChangedRowsAreRepainted() {
        func app(_ name: String, _ cpu: Double) -> AppUsage { AppUsage(id: name, name: name, cpuPercent: cpu, bundlePath: nil) }
        let view = PopoverAppUsageView(frame: NSRect(x: 0, y: 0, width: 300, height: PopoverAppUsageRows.height))
        XCTAssertEqual(view.show([app("a", 3), app("b", 2), app("c", 1)], columns: .both), [0, 1, 2])
        XCTAssertEqual(view.show([app("a", 3), app("b", 2.5), app("c", 1)], columns: .both), [1])
        XCTAssertEqual(view.show([app("a", 3), app("b", 2.5)], columns: .both), [2], "a vanished row is cleared")
        XCTAssertEqual(view.show([app("a", 3), app("b", 2.5)], columns: .cpu), [0, 1])
        XCTAssertEqual(view.accessibilityChildren()?.count, 2)
        XCTAssertEqual(PopoverAppUsageView.description(of: app("a", 3), columns: .cpu), "a, CPU 3.0 percent")
    }
}

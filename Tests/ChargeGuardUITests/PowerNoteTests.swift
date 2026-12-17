import XCTest
import AppKit
import ChargeGuardShared
@testable import ChargeGuardUI

/// The note under the status line: macOS's own bolt while its Charge Limit holds the battery, and an
/// adapter that is weaker than what the Mac uses.
final class PowerNoteTests: XCTestCase {
    /// A plugged-in Mac at rest: nothing flows in or out of the battery, a 45 W adapter, 6 W used.
    private func resting(adapterWatts: Int = 45, systemW: Double = 6, batteryW: Double = 0) -> BatterySnapshot {
        var b = BatterySnapshot.preview(percent: 55, charging: false, plugged: true)
        b.batteryPowerW = batteryW
        b.amperageA = batteryW / 12
        b.systemPowerW = systemW
        b.adapter = AdapterInfo(watts: adapterWatts, name: "\(adapterWatts)W USB-C Power Adapter")
        return b
    }

    func testMacOSsBoltIsExplainedWhileBypassHoldsTheBattery() {
        let note = PowerNote.make(battery: resting(), mode: .limitReached, macOSHoldsLimit: true)
        XCTAssertEqual(note?.kind, .macOSBolt)
        XCTAssertTrue(note?.text.contains("bolt") ?? false, note?.text ?? "nil")
        XCTAssertTrue(note?.text.contains("at rest") ?? false)
        XCTAssertNotNil(PowerNote.make(battery: resting(), mode: .resting, macOSHoldsLimit: true))
    }

    func testNoBoltNoteWhenNothingIsHeldOrTheBatteryReallyCharges() {
        XCTAssertNil(PowerNote.make(battery: resting(), mode: .limitReached, macOSHoldsLimit: false),
                     "no Bypass hold, nothing to explain")
        XCTAssertNil(PowerNote.make(battery: resting(), mode: .charging, macOSHoldsLimit: true))
        var charging = resting()
        charging.isCharging = true
        charging.batteryPowerW = 30
        XCTAssertNil(PowerNote.make(battery: charging, mode: .limitReached, macOSHoldsLimit: true),
                     "a bolt while charging needs no explanation")
        var unplugged = resting()
        unplugged.externalConnected = false
        XCTAssertNil(PowerNote.make(battery: unplugged, mode: .onBattery, macOSHoldsLimit: true))
    }

    /// With a 20 W adapter any load above 20 W is taken from the battery, "resting" or not.
    func testAnAdapterThatCantKeepUpIsNamed() {
        let b = resting(adapterWatts: 20, systemW: 38, batteryW: -18)
        let note = PowerNote.make(battery: b, mode: .limitReached, macOSHoldsLimit: true)
        XCTAssertEqual(note?.kind, .weakAdapter)
        XCTAssertTrue(note?.text.contains("20 W adapter") ?? false, note?.text ?? "nil")
        XCTAssertTrue(note?.text.contains("38 W") ?? false)
        XCTAssertTrue(note?.text.contains("battery is helping") ?? false)
    }

    func testTheBatteryUsedWithoutAnAdapterMismatchGetsNoWeakAdapterNote() {
        // Discharging on a strong adapter (e.g. macOS lowering the level) is not the adapter's fault.
        let strong = resting(adapterWatts: 96, systemW: 38, batteryW: -18)
        XCTAssertNil(PowerNote.make(battery: strong, mode: .charging, macOSHoldsLimit: false))
        // Adapter rating or system power unknown: don't guess.
        var unknown = resting(adapterWatts: 20, systemW: 38, batteryW: -18)
        unknown.systemPowerW = nil
        XCTAssertNil(PowerNote.make(battery: unknown, mode: .limitReached, macOSHoldsLimit: false))
        unknown.systemPowerW = 38
        unknown.adapter = nil
        XCTAssertNil(PowerNote.make(battery: unknown, mode: .limitReached, macOSHoldsLimit: false))
    }

    /// Once the helper calls it a weak adapter, the note adds what the Mac uses, whatever the rating says.
    func testTheWeakAdapterStatusGetsItsAdvice() {
        var b = resting(adapterWatts: 65, systemW: 14, batteryW: -6)
        let note = PowerNote.make(battery: b, mode: .weakAdapter, macOSHoldsLimit: true)
        XCTAssertEqual(note?.kind, .weakAdapter)
        XCTAssertTrue(note?.text.contains("14 W") ?? false, note?.text ?? "nil")
        XCTAssertTrue(note?.text.contains("charger") ?? false)
        b.externalConnected = false              // a charger that delivers nothing
        b.systemPowerW = nil
        XCTAssertEqual(PowerNote.make(battery: b, mode: .weakAdapter, macOSHoldsLimit: true)?.kind, .weakAdapter)
    }

    /// macOS's full charge sits at 100% until macOS looks again: the note says how to make it look.
    func testAFullChargeThatIsOnlyWaitingSaysWhatEndsIt() {
        var b = resting(adapterWatts: 65)
        b.percent = 100
        let note = PowerNote.make(battery: b, mode: .full, macOSHoldsLimit: true, macOSChargingToFull: true)
        XCTAssertEqual(note?.kind, .fullChargeWaiting)
        XCTAssertTrue(note?.text.contains("Unplug the charger") ?? false, note?.text ?? "nil")
        XCTAssertNil(PowerNote.make(battery: b, mode: .full, macOSHoldsLimit: true), "an ordinary full battery")
        b.isCharging = true
        XCTAssertNil(PowerNote.make(battery: b, mode: .charging, macOSHoldsLimit: true, macOSChargingToFull: true),
                     "still charging: nothing to hurry")
    }

    func testRunningOnTheBatteryOnPurposeIsNotTheAdaptersFault() {
        let b = resting(adapterWatts: 20, systemW: 38, batteryW: -38)
        XCTAssertNil(PowerNote.make(battery: b, mode: .lowering, macOSHoldsLimit: true))
        XCTAssertNil(PowerNote.make(battery: b, mode: .discharging, macOSHoldsLimit: true))
    }

    func testTheNewStatusesHaveTheirOwnMenuBarSigns() {
        let b = resting()
        XCTAssertEqual(StatusIconRenderer.glyph(for: .lowering, battery: b), .minus)
        XCTAssertEqual(StatusIconRenderer.glyph(for: .weakAdapter, battery: b), .warning)
        XCTAssertEqual(StatusIconRenderer.tint(for: .lowering), .orange)
        XCTAssertEqual(StatusIconRenderer.tint(for: .weakAdapter), .orange)
        for mode in ControlMode.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: CGTheme.symbol(for: mode), accessibilityDescription: nil),
                            "\(mode)")
            XCTAssertFalse(mode.title.isEmpty)
        }
    }

    func testAJustAboutKeepingUpAdapterIsNotBlamed() {
        let b = resting(adapterWatts: 20, systemW: 20.5, batteryW: -2)
        XCTAssertNil(PowerNote.make(battery: b, mode: .limitReached, macOSHoldsLimit: false),
                     "within a watt of the rating is rounding, not a weak adapter")
    }
}

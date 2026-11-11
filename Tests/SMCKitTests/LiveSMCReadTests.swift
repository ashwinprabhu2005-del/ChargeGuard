import XCTest
import ChargeGuardShared
@testable import SMCKit

/// READ-ONLY tests against the real AppleSMC of the machine running the tests.
///
/// These never call `SMC.write` or any `ChargingHardware.set…` method. Every test skips when the
/// AppleSMC user client cannot be opened (CI VMs, sandboxed runners) or a key is absent.
final class LiveSMCReadTests: XCTestCase {

    private func liveSMC() throws -> SMC {
        do { return try SMC() } catch { throw XCTSkip("AppleSMC unavailable: \(error.localizedDescription)") }
    }

    private func readIfPresent(_ smc: SMC, _ key: String) throws -> SMCValue {
        guard smc.hasKey(key) else { throw XCTSkip("SMC key \(key) not present on this Mac") }
        return try smc.read(key)
    }

    func testKeyCountIsPlausible() throws {
        let smc = try liveSMC()
        let count = try smc.keyCount()
        XCTAssertGreaterThan(count, 0)
        // Real machines expose a few hundred to a few thousand keys. A count in the billions
        // means `#KEY` was decoded with the wrong byte order.
        XCTAssertLessThan(count, 20_000)
    }

    func testEnumerationReturnsValidKeys() throws {
        let smc = try liveSMC()
        let count = try smc.keyCount()
        try XCTSkipIf(count == 0)
        let first = try smc.key(at: 0)
        XCTAssertEqual(first.utf8.count, 4)
        let last = try smc.key(at: count - 1)
        XCTAssertEqual(last.utf8.count, 4)
        XCTAssertNoThrow(try smc.keyInfo(last))
    }

    func testMissingKeyReportsNotFound() throws {
        let smc = try liveSMC()
        XCTAssertFalse(smc.hasKey("Zq9!"))
        XCTAssertThrowsError(try smc.read("Zq9!")) { error in
            XCTAssertEqual(error as? SMCError, .keyNotFound("Zq9!"))
        }
        XCTAssertEqual(smc.probe("Zq9!"), .absent)
    }

    /// CH0J is read-protected on the M5 (for a normal user even its key info is refused):
    /// that is "not permitted", not a write error.
    func testReadProtectedKeyReportsAccessDenied() throws {
        let smc = try liveSMC()
        switch smc.probe("CH0J") {
        case .absent, .placeholder, .failed:
            throw XCTSkip("CH0J is not a read-protected key on this Mac")
        case .accessDenied, .present:
            break
        }
        do {
            _ = try smc.read("CH0J")
            throw XCTSkip("CH0J is readable here (running as root?)")
        } catch let error as SMCError {
            XCTAssertEqual(error, .accessDenied("CH0J"))
        }
    }

    func testProbeReportsTheControlKeyFormatsOnTheTargetMac() throws {
        let smc = try liveSMC()
        guard case .present(let chte) = smc.probe("CHTE") else { throw XCTSkip("CHTE not present") }
        XCTAssertEqual(chte.dataSize, 4)
        XCTAssertEqual(chte.dataType, "ui32")
        XCTAssertTrue(chte.isWritable)
        XCTAssertNil(ChargingHardware.detectCapabilities(smc: smc).unsupportedReason)
    }

    func testReadChargeInhibitKey() throws {
        let smc = try liveSMC()
        let v = try readIfPresent(smc, "CHTE")
        XCTAssertEqual(v.info.dataType, "ui32")
        XCTAssertEqual(v.bytes.count, 4)
        // 0 = charging allowed, 1 = inhibited (another tool may have set it).
        XCTAssertTrue([0, 1].contains(try XCTUnwrap(v.intValue)), "Unexpected CHTE \(v.hexString)")
    }

    func testReadAdapterInhibitKey() throws {
        let smc = try liveSMC()
        let v = try readIfPresent(smc, "CHIE")
        XCTAssertEqual(v.info.dataType, "hex_")
        XCTAssertEqual(v.bytes.count, 1)
        XCTAssertNotNil(v.intValue)
    }

    func testReadMagSafeLEDKey() throws {
        let smc = try liveSMC()
        let v = try readIfPresent(smc, "ACLC")
        XCTAssertEqual(v.info.dataType, "ui8 ")
        XCTAssertEqual(v.bytes.count, 1)
    }

    func testReadBatteryTemperature() throws {
        let smc = try liveSMC()
        let v = try readIfPresent(smc, "TB0T")
        let celsius = try XCTUnwrap(v.doubleValue)
        XCTAssertTrue((5.0...70.0).contains(celsius), "TB0T = \(celsius) °C")
    }

    func testReadHardwareStateOfCharge() throws {
        let smc = try liveSMC()
        let v = try readIfPresent(smc, "BRSC")
        let percent = try XCTUnwrap(v.intValue)
        XCTAssertTrue((0...100).contains(percent), "BRSC = \(percent)")
    }

    func testNumberConvenience() throws {
        let smc = try liveSMC()
        try XCTSkipUnless(smc.hasKey("TB0T"))
        XCTAssertNotNil(smc.number("TB0T"))
        XCTAssertNil(smc.number("Zq9!"))
    }

    func testDetectCapabilitiesMatchesPresentKeys() throws {
        let smc = try liveSMC()
        let caps = ChargingHardware.detectCapabilities(smc: smc)
        XCTAssertEqual(caps.canWrite, geteuid() == 0)
        XCTAssertFalse(caps.modelIdentifier.isEmpty)
        if smc.hasKey("CHTE") { XCTAssertEqual(caps.chargingScheme, .chte) }
        if smc.hasKey("CHIE") { XCTAssertEqual(caps.adapterScheme, .chie) }
        XCTAssertEqual(caps.hasMagSafeLED, smc.hasKey("ACLC"))
    }

    func testDetectCapabilitiesOnTargetMac() throws {
        let smc = try liveSMC()
        try XCTSkipUnless(smc.hasKey("CHTE") && smc.hasKey("CHIE") && smc.hasKey("ACLC"),
                          "Not a CHTE/CHIE/ACLC machine")
        let caps = ChargingHardware.detectCapabilities(smc: smc)
        XCTAssertEqual(caps.chargingScheme, .chte)
        XCTAssertEqual(caps.adapterScheme, .chie)
        XCTAssertTrue(caps.hasMagSafeLED)
        XCTAssertTrue(caps.supportsChargeLimit)
        XCTAssertTrue(caps.supportsDischarge)
    }

    func testDetectCapabilitiesWithoutSMC() {
        let caps = ChargingHardware.detectCapabilities(smc: nil)
        XCTAssertEqual(caps.chargingScheme, .none)
        XCTAssertEqual(caps.adapterScheme, .none)
        XCTAssertFalse(caps.hasMagSafeLED)
    }

    func testHardwareReadBackDoesNotWrite() throws {
        // Reads the charging state through ChargingHardware without touching any setter.
        let smc = try liveSMC()
        let hw = ChargingHardware(smc: smc, dryRun: false)
        try XCTSkipIf(hw.capabilities.chargingScheme == .none)
        XCTAssertNotNil(hw.readChargingEnabled())
        if hw.capabilities.adapterScheme != .none { XCTAssertNotNil(hw.readAdapterEnabled()) }
    }
}

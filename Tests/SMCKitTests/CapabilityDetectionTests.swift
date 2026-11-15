import XCTest
@testable import SMCKit
import ChargeGuardShared

/// Capability detection against fake key tables (no SMC access).
final class CapabilityDetectionTests: XCTestCase {
    private static func info(_ key: String, _ size: Int, _ type: String, _ attributes: UInt8) -> SMCKeyInfo {
        SMCKeyInfo(key: key, dataSize: size, dataType: type, attributes: attributes)
    }

    /// The key formats of the target Mac17,2 / macOS 26.6.2 (docs/smc-keys-M5-macOS26.txt).
    private static let m5: [String: SMCKeyProbe] = [
        "CHTE": .present(info("CHTE", 4, "ui32", 0xD4)),
        "CHIE": .present(info("CHIE", 1, "hex_", 0xD4)),
        "ACLC": .present(info("ACLC", 1, "ui8 ", 0xD4)),
        "CH0J": .present(info("CH0J", 8, "ui64", 0x84)),
    ]

    private func detect(_ table: [String: SMCKeyProbe]) -> ChargingHardware.Detection {
        ChargingHardware.detect(probe: { table[$0] ?? .absent }, isAppleSilicon: true, canWrite: true,
                                modelIdentifier: "Mac17,2")
    }

    func testTargetMacUsesCHTEAndCHIEAndTheLED() {
        let d = detect(Self.m5)
        XCTAssertEqual(d.capabilities.chargingScheme, .chte)
        XCTAssertEqual(d.capabilities.adapterScheme, .chie)
        XCTAssertTrue(d.capabilities.hasMagSafeLED)
        XCTAssertNil(d.capabilities.unsupportedReason)
        XCTAssertEqual(d.diagnostics, [])
        XCTAssertEqual(d.usedKeys, ["CHTE ui32, 4 bytes, attributes 0xd4", "CHIE hex_, 1 byte, attributes 0xd4",
                                    "ACLC ui8, 1 byte, attributes 0xd4"])
    }

    /// macOS 26.7 / 27 firmware: CHTE, CH0B and CH0C become zero-size placeholders; CHIE stays,
    /// so the limit is held through the adapter input ("adapter mode").
    func testFirmwarePlaceholdersSwitchToAdapterMode() {
        var table = Self.m5
        table["CHTE"] = .placeholder(Self.info("CHTE", 0, "ui32", 0xD4))
        table["CH0B"] = .placeholder(Self.info("CH0B", 0, "hex_", 0xD4))
        table["CH0C"] = .placeholder(Self.info("CH0C", 0, "hex_", 0xD4))
        let d = detect(table)
        XCTAssertEqual(d.capabilities.chargingScheme, .adapterOnly)
        XCTAssertEqual(d.capabilities.adapterScheme, .chie, "the adapter key keeps working")
        XCTAssertTrue(d.capabilities.supportsChargeLimit)
        XCTAssertTrue(d.capabilities.limitsViaAdapter)
        XCTAssertFalse(d.capabilities.hasChargingKey, "no charging key may be written in adapter mode")
        XCTAssertNil(d.capabilities.unsupportedReason)
        XCTAssertTrue(d.diagnostics.contains("CHTE is an empty placeholder (size 0) on this firmware — not used"))
        XCTAssertTrue(d.diagnostics.contains { $0.contains("adapter mode") })
    }

    /// The macOS 27.2 key table of the target Mac: CHTE is simply gone, CHIE and ACLC remain.
    func testMissingChargingKeyOnMacOS27UsesAdapterMode() {
        var table = Self.m5
        table["CHTE"] = nil
        let d = detect(table)
        XCTAssertEqual(d.capabilities.chargingScheme, .adapterOnly)
        XCTAssertEqual(d.capabilities.adapterScheme, .chie)
        XCTAssertTrue(d.capabilities.hasMagSafeLED)
        XCTAssertNil(d.capabilities.unsupportedReason)
    }

    func testAccessDeniedChargingKeyUsesAdapterMode() {
        var table = Self.m5
        table["CHTE"] = .accessDenied
        let d = detect(table)
        XCTAssertEqual(d.capabilities.chargingScheme, .adapterOnly)
        XCTAssertNil(d.capabilities.unsupportedReason)
    }

    /// Neither a charging key nor the adapter key: nothing can be controlled, and the reason says why.
    func testNoUsableKeyAtAllIsExplained() {
        var table = Self.m5
        table["CHTE"] = .accessDenied
        table["CHIE"] = .absent
        let d = detect(table)
        XCTAssertEqual(d.capabilities.chargingScheme, .none)
        XCTAssertEqual(d.capabilities.adapterScheme, .none)
        XCTAssertFalse(d.capabilities.supportsChargeLimit)
        XCTAssertEqual(d.capabilities.unsupportedReason,
                       "Charge limiting is blocked by this macOS/firmware version (access to CHTE is denied)")
    }

    /// A key that kept its name but changed its meaning must not be written.
    func testKeysWithAnUnexpectedFormatAreNotUsed() {
        var table = Self.m5
        table["CHTE"] = .present(Self.info("CHTE", 8, "ui64", 0xD4))
        table["CHIE"] = .present(Self.info("CHIE", 1, "hex_", 0x84))   // not writable
        table["ACLC"] = .present(Self.info("ACLC", 1, "flag", 0xD4))   // other type
        let d = detect(table)
        XCTAssertEqual(d.capabilities.chargingScheme, .none)
        XCTAssertEqual(d.capabilities.adapterScheme, .none)
        XCTAssertFalse(d.capabilities.hasMagSafeLED)
        XCTAssertEqual(d.capabilities.unsupportedReason,
                       "Charge limiting is turned off for safety: the charging key CHTE has an unexpected format (ui64, 8 bytes, attributes 0xd4)")
        XCTAssertTrue(d.diagnostics.contains(
            "CHTE has an unexpected format: ui64, 8 bytes, attributes 0xd4 (expected ui32, 4 bytes, writable) — not used"))
        XCTAssertTrue(d.diagnostics.contains(
            "CHIE has an unexpected format: hex_, 1 byte, attributes 0x84 (expected hex_, 1 byte, writable) — not used"))
    }

    func testOlderFirmwareFallsBackToCH0BAndCH0I() {
        let table: [String: SMCKeyProbe] = [
            "CH0B": .present(Self.info("CH0B", 1, "hex_", 0xD4)),
            "CH0C": .present(Self.info("CH0C", 1, "hex_", 0xD4)),
            "CH0I": .present(Self.info("CH0I", 1, "hex_", 0xD4)),
        ]
        let d = detect(table)
        XCTAssertEqual(d.capabilities.chargingScheme, .ch0bch0c)
        XCTAssertTrue(d.writesCH0C)
        XCTAssertEqual(d.capabilities.adapterScheme, .ch0i)
        XCTAssertFalse(d.capabilities.hasMagSafeLED)
    }

    func testCH0BWithoutAUsableCH0CWritesOnlyCH0B() {
        let table: [String: SMCKeyProbe] = [
            "CH0B": .present(Self.info("CH0B", 1, "ui8 ", 0xD4)),
            "CH0C": .present(Self.info("CH0C", 2, "ui16", 0xD4)),
        ]
        let d = detect(table)
        XCTAssertEqual(d.capabilities.chargingScheme, .ch0bch0c)
        XCTAssertFalse(d.writesCH0C)
    }

    func testNoKeysAtAllIsPlainUnsupported() {
        let d = detect([:])
        XCTAssertEqual(d.capabilities.chargingScheme, .none)
        XCTAssertEqual(d.capabilities.adapterScheme, .none)
        XCTAssertNil(d.capabilities.unsupportedReason)
        XCTAssertEqual(d.diagnostics, [])
    }

    func testDryRunWritesFollowTheDetectedScheme() throws {
        // Without an SMC nothing is supported, so every setter refuses rather than guessing.
        let hw = ChargingHardware(smc: nil, dryRun: true)
        XCTAssertThrowsError(try hw.setChargingEnabled(false))
        XCTAssertThrowsError(try hw.setAdapterEnabled(false))
        XCTAssertEqual(hw.keyDiagnostics, ["AppleSMC is not available"])
    }

    func testKeyInfoHelpers() {
        let chte = Self.info("CHTE", 4, "ui32", 0xD4)
        XCTAssertTrue(chte.isWritable)
        XCTAssertEqual(chte.summary, "ui32, 4 bytes, attributes 0xd4")
        XCTAssertFalse(Self.info("CHLS", 4, "ui32", 0x94).isWritable)
        XCTAssertEqual(Self.info("ACLC", 1, "ui8 ", 0xD4).summary, "ui8, 1 byte, attributes 0xd4")
    }

    func testReadSideAccessDeniedIsNotDescribedAsAWrite() {
        XCTAssertEqual(SMCError.accessDenied("CH0J").errorDescription,
                       "Reading SMC key 'CH0J' is not permitted (read-protected or blocked by macOS)")
        XCTAssertEqual(SMCError.notPrivileged("CHTE").errorDescription,
                       "Writing SMC key 'CHTE' requires root privileges")
    }
}

import XCTest
@testable import SMCKit

/// Decoding tests for every SMC data type with synthetic bytes. Byte orders mirror what the
/// AppleSMC returns on the current architecture (little-endian numbers on Apple Silicon).
final class SMCValueDecodingTests: XCTestCase {

    private func value(_ key: String = "TEST", type: String, _ bytes: [UInt8]) -> SMCValue {
        SMCValue(info: SMCKeyInfo(key: key, dataSize: bytes.count, dataType: type, attributes: 0), bytes: bytes)
    }

    /// Lays out `bytes` (most significant first) in the SMC's native byte order.
    private func native(_ bigEndianBytes: [UInt8]) -> [UInt8] {
        SMCValue.littleEndian ? bigEndianBytes.reversed() : bigEndianBytes
    }

    // MARK: Unsigned integers

    func testUI8() {
        XCTAssertEqual(value(type: "ui8 ", [0x46]).intValue, 70)
        XCTAssertEqual(value(type: "ui8 ", [0xff]).intValue, 255)
        XCTAssertEqual(value(type: "ui8 ", [0x46]).doubleValue, 70)
    }

    func testUI16() {
        XCTAssertEqual(value(type: "ui16", native([0x2f, 0x5f])).intValue, 12127)
        XCTAssertEqual(value(type: "ui16", native([0xff, 0xff])).intValue, 65535)
    }

    func testUI16MatchesRealKeyDump() throws {
        try XCTSkipUnless(SMCValue.littleEndian, "Key dump was taken on Apple Silicon")
        // B0AV (battery voltage, mV) from docs/smc-keys-M5-macOS26.txt: 5f 2f = 12127 mV.
        XCTAssertEqual(value("B0AV", type: "ui16", [0x5f, 0x2f]).intValue, 12127)
        // B0CT (cycle count): 7d 00 = 125 cycles.
        XCTAssertEqual(value("B0CT", type: "ui16", [0x7d, 0x00]).intValue, 125)
    }

    func testUI32() {
        XCTAssertEqual(value(type: "ui32", native([0x00, 0x00, 0x00, 0x01])).intValue, 1)
        XCTAssertEqual(value(type: "ui32", native([0xde, 0xad, 0xbe, 0xef])).intValue, 0xdeadbeef)
    }

    func testUI64() {
        XCTAssertEqual(value(type: "ui64", native([0, 0, 0x20, 0x9b, 0xb2, 0xc6, 0xc8, 0x53])).intValue,
                       0x209bb2c6c853)
        // Values above Int.max wrap to the two's-complement bit pattern rather than trapping.
        XCTAssertEqual(value(type: "ui64", native([0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])).intValue, -1)
    }

    // MARK: Signed integers

    func testSI8() {
        XCTAssertEqual(value(type: "si8 ", [0xff]).intValue, -1)
        XCTAssertEqual(value(type: "si8 ", [0x7f]).intValue, 127)
        XCTAssertEqual(value(type: "si8 ", [0x80]).intValue, -128)
        XCTAssertEqual(value(type: "si8 ", [0x02]).doubleValue, 2)
    }

    func testSI16() {
        XCTAssertEqual(value(type: "si16", native([0xfe, 0x99])).intValue, -359)
        XCTAssertEqual(value(type: "si16", native([0x7f, 0xff])).intValue, 32767)
        XCTAssertEqual(value(type: "si16", native([0x80, 0x00])).intValue, -32768)
    }

    func testSI32() {
        XCTAssertEqual(value(type: "si32", native([0xff, 0xff, 0xee, 0xff])).intValue, -4353)
        XCTAssertEqual(value(type: "si32", native([0x00, 0x00, 0x04, 0xdd])).intValue, 1245)
    }

    func testSI64() {
        XCTAssertEqual(value(type: "si64", native([0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe])).intValue, -2)
        XCTAssertEqual(value(type: "si64", native([0, 0, 0, 0, 0, 0xcf, 0x15, 0x72])).intValue, 0xcf1572)
    }

    // MARK: Floating / fixed point

    func testFLT() throws {
        let bits = Float(31.6).bitPattern
        let be: [UInt8] = [UInt8(bits >> 24), UInt8((bits >> 16) & 0xff), UInt8((bits >> 8) & 0xff), UInt8(bits & 0xff)]
        let decoded = try XCTUnwrap(value(type: "flt ", native(be)).doubleValue)
        XCTAssertEqual(decoded, 31.6, accuracy: 0.0001)
        XCTAssertNil(value(type: "flt ", [0x00, 0x00]).doubleValue, "Too few bytes")
    }

    func testFLTMatchesRealKeyDump() throws {
        try XCTSkipUnless(SMCValue.littleEndian, "Key dump was taken on Apple Silicon")
        // TB0T (battery temperature, °C): c8 cc fc 41 ≈ 31.6 °C.
        XCTAssertEqual(try XCTUnwrap(value("TB0T", type: "flt ", [0xc8, 0xcc, 0xfc, 0x41]).doubleValue), 31.6, accuracy: 0.01)
        // PSTR (system power, W): 48 54 8b 40 ≈ 4.35 W.
        XCTAssertEqual(try XCTUnwrap(value("PSTR", type: "flt ", [0x48, 0x54, 0x8b, 0x40]).doubleValue), 4.354, accuracy: 0.01)
    }

    func testSP78() {
        // Signed 8.8 fixed point, big-endian (legacy Intel type).
        XCTAssertEqual(value(type: "sp78", [0x1e, 0x80]).doubleValue, 30.5)
        XCTAssertEqual(value(type: "sp78", [0xff, 0x00]).doubleValue, -1.0)
        XCTAssertEqual(value(type: "sp78", [0x00, 0x40]).doubleValue, 0.25)
        XCTAssertNil(value(type: "sp78", [0x1e]).doubleValue)
    }

    func testFPE2() {
        // Unsigned 14.2 fixed point, big-endian (legacy fan-speed type).
        XCTAssertEqual(value(type: "fpe2", [0x1f, 0x40]).doubleValue, 2000)
        XCTAssertEqual(value(type: "fpe2", [0x00, 0x05]).doubleValue, 1.25)
        XCTAssertNil(value(type: "fpe2", [0x1f]).doubleValue)
    }

    // MARK: Flags / hex / misc

    func testFlag() {
        XCTAssertEqual(value(type: "flag", [0x01]).intValue, 1)
        XCTAssertEqual(value(type: "flag", [0x00]).intValue, 0)
    }

    func testHex() {
        XCTAssertEqual(value("CHIE", type: "hex_", [0x08]).intValue, 8)
        XCTAssertEqual(value(type: "hex_", native([0x00, 0x00, 0x03, 0x07])).intValue, 0x307)
        XCTAssertNil(value(type: "hex_", [UInt8](repeating: 0, count: 9)).intValue, "hex_ wider than 8 bytes has no integer value")
        XCTAssertEqual(value(type: "hex_", [0x08]).hexString, "08")
        XCTAssertEqual(value(type: "hex_", [0x07, 0x03, 0x00, 0x00]).hexString, "07 03 00 00")
    }

    func testKeyCountIsBigEndianOnEveryArchitecture() {
        // `#KEY` keeps the big-endian layout even on Apple Silicon (M5 dump: 00 00 0a db = 2779).
        XCTAssertEqual(value("#KEY", type: "ui32", [0x00, 0x00, 0x0a, 0xdb]).intValue, 2779)
    }

    func testUnsupportedTypesAndShortPayloads() {
        XCTAssertNil(value(type: "ch8*", [0x62, 0x71]).intValue)
        XCTAssertNil(value(type: "ch8*", [0x62, 0x71]).doubleValue)
        XCTAssertNil(value(type: "{jst", [0x00]).doubleValue)
        XCTAssertNil(value(type: "ui32", [0x01, 0x00]).intValue, "Too few bytes for ui32")
        XCTAssertNil(value(type: "si16", []).intValue)
    }

    func testValueExposesKey() {
        XCTAssertEqual(value("BRSC", type: "ui8 ", [0x46]).key, "BRSC")
    }
}

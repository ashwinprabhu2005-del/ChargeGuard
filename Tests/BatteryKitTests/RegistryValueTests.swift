import XCTest
@testable import BatteryKit

final class RegistryValueTests: XCTestCase {

    func testIntegersFromAllRepresentations() {
        XCTAssertEqual(RegistryValue.int(42), 42)
        XCTAssertEqual(RegistryValue.int(Int64(-7)), -7)
        XCTAssertEqual(RegistryValue.int(UInt32(4_000_000_000)), 4_000_000_000)
        XCTAssertEqual(RegistryValue.int(NSNumber(value: 6283)), 6283)
        XCTAssertEqual(RegistryValue.int(" 125 "), 125)
        XCTAssertEqual(RegistryValue.int(true), 1)
        XCTAssertEqual(RegistryValue.int(4.6), 5)
        XCTAssertNil(RegistryValue.int(nil))
        XCTAssertNil(RegistryValue.int("abc"))
        XCTAssertNil(RegistryValue.int(Double.nan))
        XCTAssertNil(RegistryValue.int([1, 2]))
    }

    func testUnsigned64BitKeepsBitPattern() {
        let minus412 = UInt64(18_446_744_073_709_551_204)
        XCTAssertEqual(RegistryValue.int64(minus412), -412)
        XCTAssertEqual(RegistryValue.int64(NSNumber(value: minus412)), -412)
        XCTAssertEqual(RegistryValue.int64("18446744073709551204"), -412)
        XCTAssertEqual(RegistryValue.int64(UInt64.max), -1)
    }

    func testSignedQuantity() {
        XCTAssertEqual(RegistryValue.signedQuantity(UInt64(bitPattern: -524)), -524)
        XCTAssertEqual(RegistryValue.signedQuantity(-412), -412)
        XCTAssertEqual(RegistryValue.signedQuantity(2100), 2100)
        // 32-bit two's complement inside a 64-bit number.
        XCTAssertEqual(RegistryValue.signedQuantity(UInt64(0xFFFF_FE64)), -412)
        XCTAssertEqual(RegistryValue.signedQuantity(UInt32(0xFFFF_E8C1)), -5951)
        XCTAssertEqual(RegistryValue.signedQuantity(Int64(Int32.max)), Int(Int32.max))
        XCTAssertNil(RegistryValue.signedQuantity(nil))
    }

    func testMinutes() {
        XCTAssertEqual(RegistryValue.minutes(541), 541)
        XCTAssertNil(RegistryValue.minutes(65535), "Gauge 'unknown'")
        XCTAssertNil(RegistryValue.minutes(70000))
        XCTAssertNil(RegistryValue.minutes(-1), "IOPowerSources 'still calculating'")
        XCTAssertNil(RegistryValue.minutes(0))
        XCTAssertNil(RegistryValue.minutes(nil))
        XCTAssertEqual(RegistryValue.minutes(NSNumber(value: 65534)), 65534)
    }

    func testBool() {
        XCTAssertEqual(RegistryValue.bool(true), true)
        XCTAssertEqual(RegistryValue.bool(NSNumber(value: false)), false)
        XCTAssertEqual(RegistryValue.bool(kCFBooleanTrue), true)
        XCTAssertEqual(RegistryValue.bool(1), true)
        XCTAssertEqual(RegistryValue.bool(0), false)
        XCTAssertEqual(RegistryValue.bool("Yes"), true)
        XCTAssertEqual(RegistryValue.bool("No"), false)
        XCTAssertNil(RegistryValue.bool("maybe"))
        XCTAssertNil(RegistryValue.bool(nil))
    }

    func testDoubleAndString() {
        XCTAssertEqual(RegistryValue.double(4.999660968780518), 4.999660968780518)
        XCTAssertEqual(RegistryValue.double(NSNumber(value: Float(0.25))), 0.25)
        XCTAssertEqual(RegistryValue.double(3046), 3046)
        XCTAssertNil(RegistryValue.double(Double.infinity))
        XCTAssertEqual(RegistryValue.string("  bq40z651 "), "bq40z651")
        XCTAssertNil(RegistryValue.string(""))
        XCTAssertNil(RegistryValue.string(12))
    }

    func testCollections() {
        XCTAssertEqual(RegistryValue.intArray([4043, 4046, 4044]), [4043, 4046, 4044])
        XCTAssertEqual(RegistryValue.intArray(NSArray(array: [NSNumber(value: 1), "x", NSNumber(value: 3)])), [1, 3])
        XCTAssertNil(RegistryValue.intArray("nope"))
        XCTAssertNotNil(RegistryValue.dictionary(NSDictionary(dictionary: ["FamilyCode": 0])))
        XCTAssertNil(RegistryValue.dictionary([1]))
    }
}

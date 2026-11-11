import XCTest
import CSMC
@testable import SMCKit

final class FourCCTests: XCTestCase {

    func testEncodesBigEndianCharacterCode() throws {
        XCTAssertEqual(try SMC.fourCC("TB0T"), 0x5442_3054)
        XCTAssertEqual(try SMC.fourCC("#KEY"), 0x234B_4559)
        XCTAssertEqual(try SMC.fourCC("ui8 "), 0x7569_3820)
    }

    func testRoundTrip() throws {
        for key in ["CHTE", "CHIE", "ACLC", "TB0T", "BRSC", "PSTR", "PDTR", "AC-W", "#KEY", "flt ", "hex_", "B0AC"] {
            XCTAssertEqual(SMC.string(fromFourCC: try SMC.fourCC(key)), key)
        }
    }

    func testRejectsKeysThatAreNotFourBytes() {
        for bad in ["", "ABC", "ABCDE", "é123"] {
            XCTAssertThrowsError(try SMC.fourCC(bad)) { error in
                XCTAssertEqual(error as? SMCError, .invalidKey(bad))
            }
        }
    }

    func testParamStructMatchesKernelLayout() {
        // The AppleSMC user client rejects any SMCParamStruct that is not exactly 80 bytes.
        XCTAssertEqual(csmc_param_size(), 80)
        XCTAssertEqual(MemoryLayout<CSMCParam>.size, 80)
        XCTAssertEqual(MemoryLayout<CSMCParam>.offset(of: \CSMCParam.keyInfo), 28)
        XCTAssertEqual(MemoryLayout<CSMCParam>.offset(of: \CSMCParam.result), 40)
        XCTAssertEqual(MemoryLayout<CSMCParam>.offset(of: \CSMCParam.data8), 42)
        XCTAssertEqual(MemoryLayout<CSMCParam>.offset(of: \CSMCParam.data32), 44)
        XCTAssertEqual(MemoryLayout<CSMCParam>.offset(of: \CSMCParam.bytes), 48)
    }

    func testErrorDescriptionsAreHumanReadable() {
        XCTAssertEqual(SMCError.keyNotFound("CH0B").errorDescription, "SMC key 'CH0B' not found on this Mac")
        XCTAssertEqual(SMCError.sizeMismatch(key: "CHTE", expected: 4, got: 1).errorDescription,
                       "SMC key 'CHTE' expects 4 bytes, got 1")
        XCTAssertNotNil(SMCError.callFailed(key: "X", code: -536870206).errorDescription)
    }
}

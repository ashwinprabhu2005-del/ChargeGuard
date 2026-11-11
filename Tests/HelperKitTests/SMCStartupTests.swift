import XCTest
import SMCKit
@testable import HelperKit

final class SMCStartupTests: XCTestCase {
    private let logs = LogCapture()
    private lazy var logger = HelperLogger(verbose: true, sink: logs.sink)

    func testTransientLookupFailuresAreReported() {
        let problem = SMCStartup.transientProblem { key in key == "CHIE" ? .failed("kIOReturnBusy") : .absent }
        XCTAssertEqual(problem, "SMC key CHIE could not be checked (kIOReturnBusy)")
    }

    func testDefiniteAnswersAreNotRetried() {
        let info = SMCKeyInfo(key: "CHTE", dataSize: 0, dataType: "ui32", attributes: 0xd4)
        let answers: [String: SMCKeyProbe] = ["CHTE": .placeholder(info), "CH0B": .absent, "CHIE": .accessDenied]
        XCTAssertNil(SMCStartup.transientProblem { answers[$0] ?? .absent })
    }

    func testRetriesUntilTheProblemClears() {
        var sleeps: [TimeInterval] = []
        let value = SMCStartup.retrying(attempts: 5, delay: 1, logger: logger, sleep: { sleeps.append($0) }) { attempt in
            (attempt, attempt < 3 ? "AppleSMC could not be opened" : nil)
        }
        XCTAssertEqual(value, 3)
        XCTAssertEqual(sleeps, [1, 1])
        XCTAssertTrue(logs.contains("SMC ready after 3 attempts"))
    }

    func testGivesUpAfterTheLastAttempt() {
        var calls = 0
        let value: Int? = SMCStartup.retrying(attempts: 3, delay: 1, logger: logger, sleep: { _ in }) { _ in
            calls += 1
            return (nil, "AppleSMC could not be opened")
        }
        XCTAssertNil(value)
        XCTAssertEqual(calls, 3)
        XCTAssertTrue(logs.contains("giving up after 3 attempts"))
    }

    func testNoDelayWhenTheFirstAttemptSucceeds() {
        var slept = false
        _ = SMCStartup.retrying(attempts: 5, delay: 1, logger: logger, sleep: { _ in slept = true }) { _ in (1, nil) }
        XCTAssertFalse(slept)
        XCTAssertTrue(logs.lines.isEmpty)
    }
}

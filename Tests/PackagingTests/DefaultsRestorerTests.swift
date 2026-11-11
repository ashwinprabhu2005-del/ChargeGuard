import XCTest
import SMCKit
@testable import ChargeGuardCLI

/// In-memory SMC: keys with values, scripted failures, and a log of every write.
private final class FakeSMC: SMCKeyAccess {
    var values: [String: [UInt8]] = [:]
    var writes: [(key: String, bytes: [UInt8])] = []
    /// dataSize throws this many transient errors per key before answering.
    var keyInfoFailures: [String: Int] = [:]
    /// After a write, this value is put back immediately (another tool rewriting the key).
    var rewrittenTo: [String: [UInt8]] = [:]
    /// Writes to these keys fail with this error.
    var writeError: [String: Error] = [:]

    func dataSize(_ key: String) throws -> Int {
        if let n = keyInfoFailures[key], n > 0 {
            keyInfoFailures[key] = n - 1
            throw SMCError.callFailed(key: key, code: -536_870_212)
        }
        guard let v = values[key] else { throw SMCError.keyNotFound(key) }
        return v.count
    }

    func readBytes(_ key: String) throws -> [UInt8] {
        guard let v = values[key] else { throw SMCError.keyNotFound(key) }
        return v
    }

    func write(_ key: String, bytes: [UInt8]) throws {
        if let error = writeError[key] { throw error }
        writes.append((key, bytes))
        values[key] = rewrittenTo[key] ?? bytes
    }
}

final class DefaultsRestorerTests: XCTestCase {
    private var smc: FakeSMC!
    private var sleeps: [TimeInterval] = []

    override func setUp() {
        smc = FakeSMC()
        sleeps = []
    }

    private func restorer(mayWrite: Bool = true, attempts: Int = 5) -> DefaultsRestorer {
        var r = DefaultsRestorer(smc: smc, mayWrite: mayWrite, attempts: attempts, retryDelay: 1)
        r.sleep = { [unowned self] in self.sleeps.append($0) }
        return r
    }

    private func outcome(_ results: [DefaultsRestorer.KeyResult], _ key: String) -> DefaultsRestorer.Outcome? {
        results.first { $0.key == key }?.outcome
    }

    /// M5 / macOS 26 layout: CHTE (4 bytes), CHIE (1 byte), ACLC (1 byte); no CH0x keys.
    private func m5(chte: [UInt8] = [0, 0, 0, 0], chie: [UInt8] = [0], aclc: [UInt8] = [0]) {
        smc.values = ["CHTE": chte, "CHIE": chie, "ACLC": aclc]
    }

    func testDefaultsAreLeftAloneWithoutWriting() {
        m5()
        let results = restorer().run()
        XCTAssertTrue(smc.writes.isEmpty)
        XCTAssertEqual(outcome(results, "CHTE"), .alreadyDefault)
        XCTAssertEqual(outcome(results, "CHIE"), .alreadyDefault)
        XCTAssertEqual(outcome(results, "ACLC"), .alreadyDefault)
        XCTAssertEqual(outcome(results, "CH0B"), .notPresent)
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .success)
    }

    func testDischargeLeftoverIsClearedAdapterFirstWithFullWidthZeros() {
        // A helper killed mid-discharge: adapter input off, charging inhibited, LED blinking.
        m5(chte: [0x01, 0, 0, 0], chie: [0x08], aclc: [0x06])
        let results = restorer().run()
        XCTAssertEqual(smc.writes.map(\.key), ["CHIE", "CHTE", "ACLC"])
        XCTAssertEqual(smc.writes.map(\.bytes), [[0], [0, 0, 0, 0], [0]])
        XCTAssertEqual(results.filter { $0.outcome == .restored }.map(\.key), ["CHIE", "CHTE", "ACLC"])
        XCTAssertEqual(results.first { $0.key == "CHIE" }?.before, "08")
        XCTAssertEqual(results.first { $0.key == "CHIE" }?.after, "00")
        XCTAssertTrue(sleeps.isEmpty)
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .success)
    }

    func testEveryPresentKeyIsHandledNotJustOneScheme() {
        // Older firmware with both inhibit keys and the old adapter key.
        smc.values = ["CH0B": [0x02], "CH0C": [0x02], "CH0I": [0x01]]
        let results = restorer().run()
        XCTAssertEqual(smc.writes.map(\.key), ["CH0I", "CH0B", "CH0C"])
        XCTAssertEqual(outcome(results, "CHTE"), .notPresent)
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .success)
    }

    func testTransientKeyLookupErrorIsRetried() {
        // The helper's one-time capability probe treats this as "no CHIE"; the restorer retries.
        m5(chie: [0x08])
        smc.keyInfoFailures["CHIE"] = 2
        let results = restorer().run()
        XCTAssertEqual(outcome(results, "CHIE"), .restored)
        XCTAssertEqual(sleeps, [1, 1])
        XCTAssertEqual(smc.values["CHIE"], [0])
    }

    func testPersistentKeyLookupErrorFails() {
        m5(chie: [0x08])
        smc.keyInfoFailures["CHIE"] = 100
        let results = restorer(attempts: 3).run()
        XCTAssertEqual(outcome(results, "CHIE"), .failed)
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .failure)
    }

    func testValueThatDoesNotStickFailsAfterRetries() {
        m5(chte: [0x01, 0, 0, 0])
        smc.rewrittenTo["CHTE"] = [0x01, 0, 0, 0]
        let results = restorer(attempts: 3).run()
        XCTAssertEqual(outcome(results, "CHTE"), .failed)
        XCTAssertEqual(smc.writes.filter { $0.key == "CHTE" }.count, 3)
        XCTAssertEqual(sleeps.count, 2)
        XCTAssertEqual(results.first { $0.key == "CHTE" }?.after, "01 00 00 00")
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .failure)
    }

    func testWithoutWritePermissionNothingIsWritten() {
        m5(chie: [0x08])
        let results = restorer(mayWrite: false).run()
        XCTAssertTrue(smc.writes.isEmpty)
        XCTAssertEqual(outcome(results, "CHIE"), .notDefault)
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .rejected)
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: true), .failure)
    }

    func testNotPrivilegedIsNotRetried() {
        m5(chie: [0x08])
        smc.writeError["CHIE"] = SMCError.notPrivileged("CHIE")
        let results = restorer().run()
        XCTAssertEqual(outcome(results, "CHIE"), .failed)
        XCTAssertTrue(sleeps.isEmpty)
    }

    func testLEDThatMacOSKeepsReportingIsOnlyAWarning() {
        // ACLC can read back as macOS's own colour; that must not block an uninstall.
        m5(aclc: [0x04])
        smc.rewrittenTo["ACLC"] = [0x04]
        let results = restorer(attempts: 2).run()
        XCTAssertEqual(outcome(results, "ACLC"), .failed)
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .success)
    }

    func testNoChargingKeysAtAllIsSuccess() {
        smc.values = [:]
        let results = restorer().run()
        XCTAssertTrue(results.allSatisfy { $0.outcome == .notPresent })
        XCTAssertEqual(DefaultsRestorer.exitCode(for: results, checkOnly: false), .success)
    }

    func testCommandIsRegisteredAndAcceptsCheck() throws {
        let command = try XCTUnwrap(CLI.find("restore-defaults"))
        XCTAssertTrue(command.flags.contains("check"))
        XCTAssertFalse(command.mutates)
        XCTAssertEqual(command.arguments, 0...0)
    }
}

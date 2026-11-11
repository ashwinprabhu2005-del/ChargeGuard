import XCTest
import ChargeGuardShared

final class IPCCodingTests: XCTestCase {
    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        let line = try IPCCodec.line(value)
        XCTAssertEqual(line.last, 0x0A, "one JSON object per line")
        XCTAssertEqual(line.filter { $0 == 0x0A }.count, 1, "no embedded newlines")
        return try IPCCodec.decoder.decode(T.self, from: line.dropLast())
    }

    func testCommandRequestRoundTrip() throws {
        let request = try roundTrip(HelperRequest.run(.setLimit, value: 75))
        XCTAssertEqual(request.kind, .command)
        XCTAssertEqual(request.command, .setLimit)
        XCTAssertEqual(request.value, 75)
        XCTAssertEqual(request.protocolVersion, CGConstants.protocolVersion)
    }

    func testEveryRequestKindRoundTrips() throws {
        var config = ChargeConfig()
        config.chargeLimit = 66
        let requests: [HelperRequest] = [.ping, .status, .set(config), .run(.startTopUp), .history(hours: 24),
                                         HelperRequest(kind: .resetDefaults)]
        for original in requests {
            let decoded = try roundTrip(original)
            XCTAssertEqual(decoded.kind, original.kind)
            XCTAssertEqual(decoded.config, original.config)
            XCTAssertEqual(decoded.command, original.command)
            XCTAssertEqual(decoded.value, original.value)
            XCTAssertEqual(decoded.historyHours, original.historyHours)
        }
    }

    func testEveryCommandRoundTrips() throws {
        for command in HelperCommand.allCases {
            XCTAssertEqual(try roundTrip(HelperRequest.run(command)).command, command)
        }
    }

    func testStatusResponseRoundTrip() throws {
        var status = HelperStatus.preview(mode: .discharging, limit: 70)
        status.startedAt = Date(timeIntervalSince1970: 1_800_000_000)
        status.updatedAt = Date(timeIntervalSince1970: 1_800_000_100)
        status.reading?.timestamp = Date(timeIntervalSince1970: 1_800_000_050)
        status.state.lastMode = .discharging
        status.lastError = "write failed"
        status.lowPowerModeEnabled = false
        let response = try roundTrip(HelperResponse(ok: true, status: status))
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.status, status)
    }

    func testHistoryResponseRoundTrip() throws {
        let samples = (0..<3).map { i in
            HistorySample(time: Date(timeIntervalSince1970: 1_800_000_000 + Double(i) * 120), percent: 70 + i,
                          hardwarePercent: 68.5, temperatureC: 30, batteryPowerW: 5, systemPowerW: nil, pluggedIn: true,
                          mode: .charging)
        }
        let response = try roundTrip(HelperResponse(ok: true, history: samples))
        XCTAssertEqual(response.history, samples)
    }

    func testFailureResponseRoundTrip() throws {
        let response = try roundTrip(HelperResponse.failure("Not allowed"))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, "Not allowed")
        XCTAssertNil(response.status)
    }

    func testDatesAreEncodedAsSecondsSince1970() throws {
        var state = ControllerState()
        state.pauseChargingUntil = Date(timeIntervalSince1970: 1_800_000_000)
        let json = String(decoding: try IPCCodec.encoder.encode(state), as: UTF8.self)
        XCTAssertTrue(json.contains(#""pauseChargingUntil":1800000000"#), json)
    }
}

import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// End-to-end tests over a real AF_UNIX socket with `HelperClient`.
final class IPCServerTests: XCTestCase {
    private var h: EngineHarness!

    override func setUpWithError() throws {
        h = try EngineHarness()
        h.ipcLimits = IPCServer.Limits(maxRequestBytes: 64 * 1024, timeout: 0.75, maxConcurrentConnections: 4)
    }

    override func tearDown() {
        h.tearDown()
    }

    private func startedClient(authorizer: PeerAuthorizing = AllowAll()) throws -> HelperClient {
        h.authorizer = authorizer
        h.start()
        return try h.startServer()
    }

    private func decode(_ data: Data) throws -> HelperResponse {
        let line = data.split(separator: 0x0A).first.map(Data.init) ?? Data()
        return try IPCCodec.decoder.decode(HelperResponse.self, from: line)
    }

    // MARK: Requests

    func testPingReturnsStatus() throws {
        let client = try startedClient()
        let response = try client.send(.ping)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.status?.helperVersion, CGConstants.helperVersion)
        XCTAssertEqual(response.status?.protocolVersion, CGConstants.protocolVersion)
    }

    func testGetStatus() throws {
        h.policy.decision = ControlDecision(chargingEnabled: false, mode: .limitReached, message: "Charge limit reached (80%)")
        let client = try startedClient()
        let status = try client.status()
        XCTAssertEqual(status.mode, .limitReached)
        XCTAssertEqual(status.statusMessage, "Charge limit reached (80%)")
        XCTAssertFalse(status.chargingEnabled)
        XCTAssertEqual(status.reading?.percent, 70)
        XCTAssertEqual(status.config, ChargeConfig())
    }

    func testSetConfigIsValidatedAndPersisted() throws {
        let client = try startedClient()
        var config = ChargeConfig()
        config.chargeLimit = 150
        config.lowPowerThreshold = 1
        config.schedules = (0..<60).map { ScheduleEntry(hour: 30, minute: -5, action: .setLimit, value: 5, name: "s\($0)") }
        let status = try client.setConfig(config)
        XCTAssertEqual(status.config.chargeLimit, 100)
        XCTAssertEqual(status.config.lowPowerThreshold, 5)
        XCTAssertEqual(status.config.schedules.count, 50)
        XCTAssertEqual(status.config.schedules.first?.hour, 23)
        XCTAssertEqual(status.config.schedules.first?.minute, 0)
        XCTAssertEqual(status.config.schedules.first?.value, CGConstants.minimumChargeLimit)
        XCTAssertEqual(h.persistence.loadConfig(), status.config)
    }

    func testSetConfigWithoutConfigFails() throws {
        let client = try startedClient()
        XCTAssertThrowsError(try client.send(HelperRequest(kind: .setConfig))) { error in
            XCTAssertEqual(error as? HelperClientError, .helperError("setConfig needs a config"))
        }
    }

    func testCommandsRoundtrip() throws {
        let client = try startedClient()
        h.hardware.clearWrites()
        let reapplied = try client.run(.reapply)
        XCTAssertEqual(reapplied.mode, .charging)
        XCTAssertEqual(h.hardware.writes, [.adapter(true), .charging(true)])

        let topUp = try client.run(.startTopUp)
        XCTAssertTrue(topUp.state.topUpActive)

        let limited = try client.run(.setLimit, value: 85)
        XCTAssertEqual(limited.config.chargeLimit, 85)

        XCTAssertThrowsError(try client.run(.setLimit)) { error in
            guard case .helperError(let message)? = error as? HelperClientError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("needs a value"))
        }

        h.policy.commandResult = { _ in CommandResult(ok: false, message: "Calibration needs charge limit support") }
        XCTAssertThrowsError(try client.run(.startCalibration)) { error in
            XCTAssertEqual(error as? HelperClientError, .helperError("Calibration needs charge limit support"))
        }
    }

    func testHistory() throws {
        let client = try startedClient()
        let samples = try client.history(hours: 24)
        XCTAssertEqual(samples.count, 1, "the startup evaluation recorded one sample")
        XCTAssertEqual(samples.first?.percent, 70)
    }

    func testResetDefaults() throws {
        let client = try startedClient()
        _ = try client.run(.setLimit, value: 60)
        let response = try client.send(HelperRequest(kind: .resetDefaults))
        XCTAssertEqual(response.status?.config, ChargeConfig())
        XCTAssertEqual(h.hardware.restoreDefaultsCount, 1)
    }

    // MARK: Hostile or broken clients

    func testGarbageRequestGetsAFailureResponse() throws {
        _ = try startedClient()
        let reply = try RawSocket.exchange(path: h.dir.paths.socketPath, payload: Data("hello there\n".utf8))
        let response = try decode(reply)
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, "Malformed request: invalid JSON")

        let missingKind = try RawSocket.exchange(path: h.dir.paths.socketPath, payload: Data(#"{"protocolVersion":1}"#.utf8 + [0x0A]))
        XCTAssertEqual(try decode(missingKind).error, "Malformed request: missing field 'kind'")

        let unknownKind = try RawSocket.exchange(path: h.dir.paths.socketPath,
                                                 payload: Data(#"{"kind":"rmrf","protocolVersion":1}"#.utf8 + [0x0A]))
        XCTAssertFalse(try decode(unknownKind).ok)
    }

    func testOversizedRequestIsRejected() throws {
        _ = try startedClient()
        let socket = try RawSocket(path: h.dir.paths.socketPath)
        let payload = Data(repeating: UInt8(ascii: "a"), count: 200 * 1024)
        let writer = Thread { socket.write(payload) }
        writer.start()
        let response = try decode(socket.readAll())
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, "Request too large (limit \(64 * 1024) bytes)")
        XCTAssertTrue(h.logs.contains("exceeds"))
    }

    func testSilentClientTimesOut() throws {
        _ = try startedClient()
        let socket = try RawSocket(path: h.dir.paths.socketPath)
        socket.write(Data(#"{"kind":"ping""#.utf8))   // no newline, connection kept open
        let started = Date()
        let response = try decode(socket.readAll())
        XCTAssertEqual(response.error, "Timed out waiting for the request")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
    }

    func testRequestTerminatedByEOFInsteadOfNewlineIsServed() throws {
        _ = try startedClient()
        let payload = try IPCCodec.encoder.encode(HelperRequest.ping)
        let reply = try RawSocket.exchange(path: h.dir.paths.socketPath, payload: payload, halfClose: true)
        XCTAssertTrue(try decode(reply).ok)
    }

    func testEmptyRequestIsRejected() throws {
        _ = try startedClient()
        let reply = try RawSocket.exchange(path: h.dir.paths.socketPath, payload: Data([0x0A]))
        XCTAssertEqual(try decode(reply).error, "Empty request")
    }

    func testNewerProtocolVersionIsRejected() throws {
        let client = try startedClient()
        var request = HelperRequest.status
        request.protocolVersion = CGConstants.protocolVersion + 1
        XCTAssertThrowsError(try client.send(request)) { error in
            guard case .helperError(let message)? = error as? HelperClientError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.hasPrefix("Unsupported protocol version"))
        }
    }

    func testUnauthorizedPeerCanReadButNotChangeAnything() throws {
        let client = try startedClient(authorizer: DenyAll())
        XCTAssertNoThrow(try client.status())
        XCTAssertNoThrow(try client.history(hours: 1))
        let denied = HelperClientError.helperError(RequestRouter.notAuthorizedMessage)
        XCTAssertThrowsError(try client.setConfig(ChargeConfig())) { XCTAssertEqual($0 as? HelperClientError, denied) }
        XCTAssertThrowsError(try client.run(.startDischarge)) { XCTAssertEqual($0 as? HelperClientError, denied) }
        XCTAssertThrowsError(try client.send(HelperRequest(kind: .resetDefaults))) { XCTAssertEqual($0 as? HelperClientError, denied) }
        XCTAssertTrue(h.policy.appliedCommands.isEmpty)
        XCTAssertEqual(h.hardware.restoreDefaultsCount, 0)
    }

    func testConcurrentClients() throws {
        let client = try startedClient()
        let failures = AtomicCounter()
        DispatchQueue.concurrentPerform(iterations: 24) { _ in
            do { _ = try client.status() } catch { failures.increment() }
        }
        // More clients than slots: the extra ones wait for a free slot instead of failing.
        XCTAssertEqual(failures.value, 0)
    }

    // MARK: Socket file handling

    func testSocketIsWorldConnectable() throws {
        _ = try startedClient()
        let attributes = try FileManager.default.attributesOfItem(atPath: h.dir.paths.socketPath)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o666)
    }

    func testStopRemovesTheSocket() throws {
        _ = try startedClient()
        h.server?.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.dir.paths.socketPath))
        XCTAssertThrowsError(try HelperClient(socketPath: h.dir.paths.socketPath).status()) { error in
            XCTAssertEqual(error as? HelperClientError, .notInstalled)
        }
    }

    func testStaleSocketIsReplaced() throws {
        // A socket file whose owner died (bound, never listening, closed).
        let path = h.dir.paths.socketPath
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in raw.copyBytes(from: bytes); raw[bytes.count] = 0 }
        let rc = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(rc, 0)
        close(fd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        let client = try startedClient()
        XCTAssertNoThrow(try client.status())
        XCTAssertTrue(h.logs.contains("removed stale socket"))
    }

    func testSecondServerOnALiveSocketIsRefused() throws {
        _ = try startedClient()
        let second = IPCServer(socketPath: h.dir.paths.socketPath, logger: h.logger) { _, _ in .failure("unused") }
        XCTAssertThrowsError(try second.bind()) { error in
            XCTAssertEqual(error as? IPCServer.ServerError, .alreadyRunning(h.dir.paths.socketPath))
        }
        second.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: h.dir.paths.socketPath), "the live socket is kept")
    }

    func testRegularFileAtSocketPathIsNotDeleted() throws {
        let path = h.dir.paths.socketPath
        try Data("not a socket".utf8).write(to: URL(fileURLWithPath: path))
        let server = IPCServer(socketPath: path, logger: h.logger) { _, _ in .failure("unused") }
        XCTAssertThrowsError(try server.bind()) { error in
            XCTAssertEqual(error as? IPCServer.ServerError, .pathOccupied(path))
        }
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "not a socket")
    }

    func testOverlongSocketPathIsRejected() {
        let path = "/tmp/" + String(repeating: "x", count: 120) + ".sock"
        let server = IPCServer(socketPath: path, logger: h.logger) { _, _ in .failure("unused") }
        XCTAssertThrowsError(try server.bind()) { error in
            XCTAssertEqual(error as? IPCServer.ServerError, .pathTooLong(path))
        }
    }
}

final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

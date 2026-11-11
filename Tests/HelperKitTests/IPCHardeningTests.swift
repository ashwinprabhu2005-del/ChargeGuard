import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// Hostile local clients: slow readers, slot starvation, log flooding.
final class IPCHardeningTests: XCTestCase {
    private var h: EngineHarness!

    override func setUpWithError() throws {
        h = try EngineHarness(verbose: false)
    }

    override func tearDown() {
        h.tearDown()
    }

    /// Peers are "privileged" (may use reserved slots) while `privileged` is true.
    private final class ToggleAuthorizer: PeerAuthorizing, @unchecked Sendable {
        private let lock = NSLock()
        private var _privileged = false
        var privileged: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _privileged }
            set { lock.lock(); _privileged = newValue; lock.unlock() }
        }
        func mayMutate(_ peer: PeerCredentials) -> Bool { privileged }
    }

    private func requestLine(_ request: HelperRequest) throws -> Data {
        try IPCCodec.encoder.encode(request) + Data([0x0A])
    }

    private func fillHistory(samples count: Int) throws {
        try h.persistence.history.prepare()
        for i in 0..<count {
            let time = h.clock.now.addingTimeInterval(-Double(count - i) * 20)
            try h.persistence.history.append(HistorySample(time: time, percent: 50 + i % 40, hardwarePercent: 49.5,
                                                           temperatureC: 30.2, batteryPowerW: -4.25, systemPowerW: 9.5,
                                                           pluggedIn: true, mode: .charging))
        }
    }

    /// Reading a big response a little at a time used to keep every write() making progress,
    /// so a per-write timeout never fired and the slot stayed taken indefinitely.
    func testSlowReaderIsCutOffAtTheResponseDeadline() throws {
        h.ipcLimits = IPCServer.Limits(timeout: 0.5, maxConcurrentConnections: 1, reservedPrivilegedConnections: 0)
        try fillHistory(samples: 3000)
        h.start()
        let client = try h.startServer()
        let fullSize = try IPCCodec.line(HelperResponse(ok: true, history: h.persistence.history.samples(
            since: h.clock.now.addingTimeInterval(-24 * 3600)))).count

        let socket = try RawSocket(path: h.dir.paths.socketPath)
        socket.write(try requestLine(.history(hours: 24)))
        var received = 0
        var chunk = [UInt8](repeating: 0, count: 2048)
        let started = Date()
        while Date().timeIntervalSince(started) < 20 {
            let n = read(socket.fd, &chunk, chunk.count)
            if n <= 0 { break }
            received += n
            Thread.sleep(forTimeInterval: 0.05)   // ~40 KB/s
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(received, fullSize / 2, "the response was cut off (\(received)/\(fullSize) bytes)")
        XCTAssertLessThan(elapsed, 5, "the connection was closed at the deadline")
        XCTAssertNoThrow(try client.status(), "the slot is free again")
        XCTAssertTrue(h.logs.contains("did not read its response"))
    }

    func testPrivilegedPeersHaveReservedSlots() throws {
        let slots = ToggleAuthorizer()
        h.slotAuthorizer = slots
        h.ipcLimits = IPCServer.Limits(timeout: 2, maxConcurrentConnections: 1, reservedPrivilegedConnections: 1)
        h.start()
        let client = try h.startServer()

        // An unprivileged client takes the only general slot and sends nothing.
        let squatter = try RawSocket(path: h.dir.paths.socketPath)
        Thread.sleep(forTimeInterval: 0.2)

        slots.privileged = true
        let started = Date()
        XCTAssertNoThrow(try client.status())
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "served from the reserved slot without waiting")
        _ = squatter
    }

    func testUnprivilegedUsersAreCappedPerUser() throws {
        let slots = ToggleAuthorizer()
        h.slotAuthorizer = slots
        h.ipcLimits = IPCServer.Limits(timeout: 2, maxConcurrentConnections: 8, reservedPrivilegedConnections: 1,
                                       maxConnectionsPerUser: 2)
        h.start()
        let client = try h.startServer()
        let squatters = try (0..<2).map { _ in try RawSocket(path: h.dir.paths.socketPath) }
        Thread.sleep(forTimeInterval: 0.2)

        let started = Date()
        XCTAssertThrowsError(try client.status()) { error in
            XCTAssertEqual(error as? HelperClientError, .helperError(IPCServer.busyMessage))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "refused right away instead of queueing")

        slots.privileged = true
        XCTAssertNoThrow(try client.status(), "administrators are not affected")
        _ = squatters
    }

    func testStatusIsServedWhileTheControlQueueIsBusy() throws {
        let engine = h.start()
        let client = try h.startServer()
        let release = DispatchSemaphore(value: 0)
        let blocked = DispatchSemaphore(value: 0)
        engine.queue.async {
            blocked.signal()
            _ = release.wait(timeout: .now() + 5)
        }
        blocked.wait()
        defer { release.signal() }
        XCTAssertNoThrow(try client.status())
        XCTAssertNoThrow(try client.history(hours: 1))
    }
}

final class LogLimitTests: XCTestCase {
    private final class OKHandler: HelperRequestHandling {
        func handle(_ request: HelperRequest) -> HelperResponse { HelperResponse(ok: true) }
    }

    func testRouterWarningsAreRateLimitedPerUser() {
        let clock = ManualClock()
        let logs = LogCapture()
        let router = RequestRouter(handler: OKHandler(), authorizer: DenyAll(),
                                   logger: HelperLogger(verbose: false, sink: logs.sink),
                                   warnings: LogRateLimiter(burst: 5, window: 60, now: { clock.now }))
        let user = PeerCredentials(uid: 501, gid: 20)
        let other = PeerCredentials(uid: 502, gid: 20)
        for _ in 0..<20 { _ = router.response(for: Data("x".utf8), from: user) }
        XCTAssertEqual(logs.count("malformed request"), 5)
        _ = router.response(for: Data("x".utf8), from: other)
        XCTAssertEqual(logs.count("malformed request from uid 502"), 1, "other users have their own budget")

        clock.advance(by: 61)
        let denied = router.response(for: try! IPCCodec.encoder.encode(HelperRequest.run(.startDischarge)), from: user)
        XCTAssertFalse(denied.ok)
        XCTAssertTrue(logs.contains("suppressed 15 similar warnings (uid 501) in the last 60 s"))
        XCTAssertTrue(logs.contains("IPC: denied command startDischarge from uid 501"))
    }

    func testRateLimiterBoundsKeys() {
        let limiter = LogRateLimiter(burst: 1, window: 60)
        for uid in 0..<1000 { XCTAssertTrue(limiter.check("uid \(uid)").allowed) }
        XCTAssertFalse(limiter.check("uid 999").allowed)
    }

    func testLogRotation() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let path = dir.file("helper.log")
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        func emit(_ count: Int) { _ = Data(repeating: 0x61, count: count).withUnsafeBytes { write(fd, $0.baseAddress, count) } }
        func size(_ file: String) -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.intValue ?? -1
        }

        let logs = LogCapture()
        let logger = HelperLogger(verbose: false, sink: logs.sink)
        let rotator = LogRotator(path: path, maxBytes: 1000, keep: 2, primaryFD: fd, secondaryFDs: [])
        emit(500)
        XCTAssertNil(rotator.rotateIfNeeded(logger: logger), "below the limit")

        emit(1500)
        XCTAssertEqual(rotator.rotateIfNeeded(logger: logger), 2000)
        XCTAssertEqual(size(path + ".1"), 2000)
        emit(10)
        XCTAssertEqual(size(path), 10, "the descriptor now writes to a fresh helper.log")

        emit(1200)
        XCTAssertEqual(rotator.rotateIfNeeded(logger: logger), 1210)
        XCTAssertEqual(size(path + ".2"), 2000)
        XCTAssertEqual(size(path + ".1"), 1210)
        emit(1100)
        rotator.rotateIfNeeded(logger: logger)
        XCTAssertEqual(size(path + ".2"), 1210, "only `keep` old files are kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path + ".3"))
        XCTAssertTrue(logs.contains("rotated"))
    }

    func testLogRotationIgnoresOtherFiles() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let other = dir.file("other.log")
        let fd = open(other, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        defer { close(fd) }
        _ = Data(repeating: 0x61, count: 5000).withUnsafeBytes { write(fd, $0.baseAddress, 5000) }
        FileManager.default.createFile(atPath: dir.file("helper.log"), contents: Data())
        let rotator = LogRotator(path: dir.file("helper.log"), maxBytes: 1000, primaryFD: fd, secondaryFDs: [])
        XCTAssertNil(rotator.rotateIfNeeded(logger: HelperLogger(verbose: false, sink: { _ in })))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.file("helper.log.1")))
    }
}

final class PlatformLookupTests: XCTestCase {
    func testLookupBufferGrowsOnERANGE() {
        var sizes: [Int] = []
        let value: Int? = GroupMembership.withGrowingBuffer(initial: 1024, limit: 64 * 1024) { _, size in
            sizes.append(size)
            return size < 8192 ? (ERANGE, nil) : (0, 42)
        }
        XCTAssertEqual(value, 42)
        XCTAssertEqual(sizes, [1024, 2048, 4096, 8192])

        let tooBig: Int? = GroupMembership.withGrowingBuffer(initial: 1024, limit: 4096) { _, _ in (ERANGE, nil) }
        XCTAssertNil(tooBig)
        let missing: Int? = GroupMembership.withGrowingBuffer { _, _ in (0, nil) }
        XCTAssertNil(missing)
    }

    func testCachingAuthorizerAsksOncePerUser() {
        final class Counting: PeerAuthorizing, @unchecked Sendable {
            var calls = 0
            func mayMutate(_ peer: PeerCredentials) -> Bool { calls += 1; return peer.uid == 501 }
        }
        let base = Counting()
        let cached = CachingAuthorizer(base, ttl: 60)
        XCTAssertTrue(cached.mayMutate(PeerCredentials(uid: 501, gid: 20)))
        XCTAssertTrue(cached.mayMutate(PeerCredentials(uid: 501, gid: 20)))
        XCTAssertFalse(cached.mayMutate(PeerCredentials(uid: 502, gid: 20)))
        XCTAssertEqual(base.calls, 2)
    }

    func testDarkWakeIsRecognisedFromTheCapabilityBits() {
        XCTAssertTrue(RootDomainPowerState.isFullWake(capabilities: 0x0F))
        XCTAssertFalse(RootDomainPowerState.isFullWake(capabilities: 0x09), "CPU + network only: dark wake")
        XCTAssertNotEqual(RootDomainPowerState().isFullWake(), false, "tests run on an awake Mac")
    }

    func testHistoryCacheFollowsAppendsAndTrims() throws {
        let dir = try TempDir()
        defer { dir.remove() }
        let store = HistoryStore(path: dir.file("history.csv"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func sample(_ secondsAgo: TimeInterval) -> HistorySample {
            HistorySample(time: now.addingTimeInterval(-secondsAgo), percent: 50, hardwarePercent: 49.5, temperatureC: 30,
                          batteryPowerW: -4, systemPowerW: 9, pluggedIn: false, mode: .onBattery)
        }
        try store.append(sample(120))
        XCTAssertEqual(store.samples(since: .distantPast).count, 1)
        XCTAssertEqual(store.samples(since: .distantPast).count, 1)
        try store.append(sample(0))
        XCTAssertEqual(store.samples(since: .distantPast).count, 2, "an append invalidates the cache")
        try store.trim(now: now.addingTimeInterval(HistoryStore.retention - 60))
        XCTAssertEqual(store.samples(since: .distantPast).count, 1, "a trim (new file) invalidates the cache")
    }
}

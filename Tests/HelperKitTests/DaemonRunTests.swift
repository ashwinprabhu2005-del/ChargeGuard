import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// Runs the whole daemon (`HelperDaemon.run()`) on injected fakes.
final class DaemonRunTests: XCTestCase {
    private var h: EngineHarness!

    override func setUpWithError() throws {
        h = try EngineHarness(verbose: false)
    }

    override func tearDown() {
        h.dir.remove()
    }

    func testRunServesRequestsThenShutsDownCleanly() throws {
        h.policy.decision = ControlDecision(chargingEnabled: false, adapterEnabled: false, led: .orange,
                                            preventIdleSleep: true, mode: .discharging, message: "Discharging to 80%")
        var env = h.environment()
        env.evaluationInterval = 0.2
        let daemon = HelperDaemon(options: HelperOptions(runSeconds: 1.5), environment: { _ in env })

        let client = HelperClient(socketPath: h.dir.paths.socketPath, timeout: 2)
        let result = ResultBox()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {
            result.status = try? client.status()
        }

        let exitCode = daemon.run()
        XCTAssertEqual(exitCode, 0)
        XCTAssertEqual(result.status?.mode, .discharging, "served IPC while running")
        XCTAssertGreaterThan(h.policy.evaluateCount, 2, "the timer drove evaluations")

        // Shutdown path: defaults restored, assertion released, socket removed.
        XCTAssertEqual(h.hardware.restoreDefaultsCount, 1)
        XCTAssertTrue(h.hardware.adapter)
        XCTAssertTrue(h.hardware.charging)
        XCTAssertEqual(h.hardware.led, .system)
        XCTAssertFalse(h.assertion.isHeld)
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.dir.paths.socketPath))
        for file in ["config.json", "state.json", "history.csv", "health.csv"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: h.dir.file(file)), file)
        }
        XCTAssertTrue(h.logs.contains("--run-seconds elapsed"))
        XCTAssertTrue(h.logs.contains("chargeguard-helper stopped"))
    }

    func testExitsNonZeroWhenDefaultsCannotBeRestored() throws {
        h.policy.decision = ControlDecision(chargingEnabled: false, adapterEnabled: false, mode: .discharging,
                                            message: "Discharging to 80%")
        var env = h.environment()
        env.evaluationInterval = 0.2
        let hardware = h.hardware
        // Every attempt to turn the adapter back on fails (called on the engine queue).
        hardware.onAdapterWrite = { [unowned hardware] enabled in
            if enabled { hardware.adapterError = FakeError(message: "kIOReturnBusy") }
        }
        let exitCode = HelperDaemon(options: HelperOptions(runSeconds: 1), environment: { _ in env }).run()
        XCTAssertEqual(exitCode, DaemonRuntime.exitFailure)
        XCTAssertTrue(h.logs.contains("SHUTDOWN WITHOUT macOS DEFAULTS"))
        XCTAssertTrue(h.logs.contains("exit status 1"))
    }

    func testRefusesToRunWithoutRootWhenRequired() throws {
        try XCTSkipIf(geteuid() == 0, "only meaningful as a normal user")
        var env = h.environment()
        env.requiresRoot = true
        let exitCode = HelperDaemon(options: HelperOptions(runSeconds: 1), environment: { _ in env }).run()
        XCTAssertEqual(exitCode, DaemonRuntime.exitNoPermission)
        XCTAssertEqual(h.hardware.writes, [])
    }

    func testSecondInstanceExitsWithoutTouchingHardware() throws {
        let other = IPCServer(socketPath: h.dir.paths.socketPath, logger: h.logger) { _, _ in .failure("busy") }
        try other.bind()
        other.startAccepting()
        defer { other.stop() }

        let env = h.environment()
        let exitCode = HelperDaemon(options: HelperOptions(runSeconds: 1), environment: { _ in env }).run()
        XCTAssertEqual(exitCode, DaemonRuntime.exitFailure)
        XCTAssertEqual(h.hardware.writes, [])
        XCTAssertEqual(h.hardware.restoreDefaultsCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.dir.paths.configPath), "no files touched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.dir.paths.statePath))
        XCTAssertTrue(h.logs.contains("another helper is already listening"))
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _status: HelperStatus?
    var status: HelperStatus? {
        get { lock.lock(); defer { lock.unlock() }; return _status }
        set { lock.lock(); _status = newValue; lock.unlock() }
    }
}

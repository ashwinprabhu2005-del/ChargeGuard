import Foundation
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// Builds a `HelperEngine` (and optionally an IPC server) on fakes inside a temp directory.
final class EngineHarness {
    let dir: TempDir
    let hardware: FakeHardware
    let battery = FakeBattery()
    let clock = ManualClock()
    let policy = ScriptedPolicy()
    let assertion = FakeAssertion()
    let lowPower = FakeLowPowerMode()
    let macOSLimit = FakeMacOSLimit()
    let gaugeCheck = FakeGaugeCheck()
    let logs = LogCapture()
    let logger: HelperLogger
    let powerState = FakePowerState()
    var authorizer: PeerAuthorizing = AllowAll()
    /// Decides who may use the IPC server's reserved slots (defaults to `authorizer`).
    var slotAuthorizer: PeerAuthorizing?
    var ipcLimits = IPCServer.Limits(timeout: 2)
    var conflictingTool: String?
    /// Short retry budget so failure paths finish quickly.
    var actuatorTiming = HardwareActuator.Timing(retryTimeout: 0.2, retryDelay: 0.01)

    private(set) var engine: HelperEngine!
    private(set) var server: IPCServer?

    init(capabilities: HardwareCapabilities = FakeHardware.fullCapabilities, verbose: Bool = true) throws {
        dir = try TempDir()
        hardware = FakeHardware(capabilities: capabilities)
        logger = HelperLogger(verbose: verbose, sink: logs.sink)
    }

    /// Time zone of the calendar handed to schedules (read on every evaluation).
    var timeZone = TimeZone(identifier: "UTC")!

    func environment(dryRun: Bool = false, policy: ChargePolicy? = nil) -> HelperEnvironment {
        let tool = conflictingTool
        let makeCalendar: () -> Calendar = { [unowned self] in
            var calendar = Calendar.utcGregorian
            calendar.timeZone = self.timeZone
            return calendar
        }
        return HelperEnvironment(hardware: hardware, battery: battery, clock: clock, makeCalendar: makeCalendar,
                                 policy: policy ?? self.policy, assertion: assertion, lowPowerMode: lowPower,
                                 macOSLimit: macOSLimit, gaugeCheck: gaugeCheck, authorizer: authorizer, paths: dir.paths, logger: logger, dryRun: dryRun,
                                 ipcLimits: ipcLimits, observesSystemEvents: false, requiresRoot: false,
                                 powerState: powerState, conflictingTool: { tool }, actuatorTiming: actuatorTiming)
    }

    lazy var persistence = HelperPersistence(paths: dir.paths, logger: logger)

    /// Creates and starts the engine (first forced evaluation happens here).
    @discardableResult
    func start(config: ChargeConfig = ChargeConfig(), state: ControllerState = ControllerState(),
               dryRun: Bool = false, policy: ChargePolicy? = nil) -> HelperEngine {
        let engine = HelperEngine(environment: environment(dryRun: dryRun, policy: policy), persistence: persistence,
                                  config: config, state: state)
        engine.start()
        self.engine = engine
        return engine
    }

    /// Binds a real socket server in front of the engine.
    func startServer() throws -> HelperClient {
        let router = RequestRouter(handler: engine, authorizer: authorizer, logger: logger)
        let slots = slotAuthorizer ?? authorizer
        let server = IPCServer(socketPath: dir.paths.socketPath, limits: ipcLimits, logger: logger,
                               isPrivileged: { slots.mayMutate($0) }) { data, peer in
            router.response(for: data, from: peer)
        }
        try server.bind()
        server.startAccepting()
        self.server = server
        return HelperClient(socketPath: dir.paths.socketPath, timeout: 3)
    }

    func tearDown() {
        server?.stop()
        engine?.shutdown(reason: "test finished")
        dir.remove()
    }
}

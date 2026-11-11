import XCTest
import ChargeGuardShared
@testable import HelperKit

final class AuthorizationTests: XCTestCase {
    func testRootIsAlwaysAllowed() {
        XCTAssertTrue(AdminGroupAuthorizer().mayMutate(PeerCredentials(uid: 0, gid: 0)))
    }

    func testUnknownAndServiceAccountsAreDenied() {
        let authorizer = AdminGroupAuthorizer()
        XCTAssertFalse(authorizer.mayMutate(PeerCredentials(uid: 4_000_000, gid: 4_000_000)))
        XCTAssertFalse(authorizer.mayMutate(PeerCredentials(uid: 1, gid: 1)), "daemon (uid 1) is not an admin")
        XCTAssertFalse(authorizer.mayMutate(PeerCredentials(uid: 4294967294, gid: 4294967294)), "nobody")
    }

    func testCurrentUserMatchesTheSystemsAdminMembership() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/id")
        process.arguments = ["-Gn"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let groups = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        let expected = groups.contains("admin") || getuid() == 0
        XCTAssertEqual(AdminGroupAuthorizer().mayMutate(PeerCredentials(uid: getuid(), gid: getgid())), expected)
    }

    func testAdminGroupLookup() {
        XCTAssertEqual(GroupMembership.groupID(named: "admin"), 80)
        XCTAssertNil(GroupMembership.groupID(named: "no-such-group-chargeguard"))
        XCTAssertFalse(GroupMembership.isMember(uid: getuid(), ofGroupNamed: "no-such-group-chargeguard"))
    }

    func testCustomGroupName() {
        // Everyone is in "everyone" (gid 12) on macOS.
        XCTAssertTrue(AdminGroupAuthorizer(groupName: "everyone").mayMutate(PeerCredentials(uid: getuid(), gid: getgid())))
    }

    func testPeerCredentialsDescription() {
        XCTAssertEqual(PeerCredentials(uid: 501, gid: 20, pid: 42).description, "uid 501 pid 42")
        XCTAssertEqual(PeerCredentials(uid: 0, gid: 0).description, "uid 0")
    }
}

final class RequestRouterTests: XCTestCase {
    private final class RecordingHandler: HelperRequestHandling {
        private(set) var kinds: [HelperRequest.Kind] = []
        func handle(_ request: HelperRequest) -> HelperResponse {
            kinds.append(request.kind)
            return HelperResponse(ok: true)
        }
    }

    private struct OnlyRoot: PeerAuthorizing {
        func mayMutate(_ peer: PeerCredentials) -> Bool { peer.uid == 0 }
    }

    private let user = PeerCredentials(uid: 501, gid: 20, pid: 1)
    private let root = PeerCredentials(uid: 0, gid: 0, pid: 2)

    private func encode(_ request: HelperRequest) throws -> Data { try IPCCodec.encoder.encode(request) }

    func testKindClassification() {
        XCTAssertFalse(HelperRequest.Kind.ping.isMutating)
        XCTAssertFalse(HelperRequest.Kind.getStatus.isMutating)
        XCTAssertFalse(HelperRequest.Kind.getHistory.isMutating)
        XCTAssertTrue(HelperRequest.Kind.setConfig.isMutating)
        XCTAssertTrue(HelperRequest.Kind.command.isMutating)
        XCTAssertTrue(HelperRequest.Kind.resetDefaults.isMutating)
    }

    func testReadsAreOpenAndMutationsNeedAuthorization() throws {
        let handler = RecordingHandler()
        let logs = LogCapture()
        let router = RequestRouter(handler: handler, authorizer: OnlyRoot(), logger: HelperLogger(verbose: true, sink: logs.sink))
        let reads: [HelperRequest] = [.ping, .status, .history(hours: 2)]
        let writes: [HelperRequest] = [.set(ChargeConfig()), .run(.startTopUp), HelperRequest(kind: .resetDefaults)]

        for request in reads { XCTAssertTrue(router.response(for: try encode(request), from: user).ok) }
        for request in writes {
            let response = router.response(for: try encode(request), from: user)
            XCTAssertFalse(response.ok)
            XCTAssertEqual(response.error, RequestRouter.notAuthorizedMessage)
        }
        XCTAssertEqual(handler.kinds, [.ping, .getStatus, .getHistory])

        for request in writes { XCTAssertTrue(router.response(for: try encode(request), from: root).ok) }
        XCTAssertEqual(handler.kinds.count, 6)
        XCTAssertTrue(logs.contains("IPC: denied command startTopUp from uid 501 pid 1"))
        XCTAssertTrue(logs.contains("IPC: command startTopUp from uid 0 pid 2"))
    }

    func testOlderProtocolVersionsAreAccepted() throws {
        let handler = RecordingHandler()
        let router = RequestRouter(handler: handler, authorizer: OnlyRoot(), logger: HelperLogger(verbose: false, sink: { _ in }))
        var request = HelperRequest.ping
        request.protocolVersion = 0
        XCTAssertTrue(router.response(for: try encode(request), from: user).ok)
    }
}

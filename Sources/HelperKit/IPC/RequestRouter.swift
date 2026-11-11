import Foundation
import ChargeGuardShared

/// Executes decoded, authorised requests (implemented by `HelperEngine`).
protocol HelperRequestHandling: AnyObject {
    func handle(_ request: HelperRequest) -> HelperResponse
}

extension HelperRequest.Kind {
    /// Requests that change behaviour need an authorised peer; the rest are read-only.
    var isMutating: Bool {
        switch self {
        case .ping, .getStatus, .getHistory: return false
        case .setConfig, .command, .resetDefaults: return true
        }
    }
}

/// Turns raw request bytes from a peer into a response: decode, protocol check,
/// authorisation, then dispatch. Transport-independent, so it is unit-tested directly.
struct RequestRouter {
    let handler: HelperRequestHandling
    let authorizer: PeerAuthorizing
    let logger: HelperLogger
    /// Warnings caused by a peer (malformed, denied, …) are rate-limited per uid, so any
    /// local user cannot flood the root-owned log.
    var warnings = LogRateLimiter()

    static let notAuthorizedMessage =
        "Not authorized: changing ChargeGuard settings requires an administrator account."

    func response(for data: Data, from peer: PeerCredentials) -> HelperResponse {
        let request: HelperRequest
        let warningKey = "uid \(peer.uid)"
        do {
            request = try IPCCodec.decoder.decode(HelperRequest.self, from: data)
        } catch {
            let reason = (error as? DecodingError)?.compactDescription ?? "unreadable request"
            warnings.warn(logger, key: warningKey, "IPC: malformed request from \(peer): \(reason)")
            return .failure("Malformed request: \(reason)")
        }
        guard request.protocolVersion <= CGConstants.protocolVersion else {
            warnings.warn(logger, key: warningKey,
                          "IPC: \(peer) speaks protocol \(request.protocolVersion), newer than ours")
            return .failure("Unsupported protocol version \(request.protocolVersion); this helper supports " +
                            "version \(CGConstants.protocolVersion). Please update the helper.")
        }
        let summary = Self.summary(of: request)
        if request.kind.isMutating {
            guard authorizer.mayMutate(peer) else {
                warnings.warn(logger, key: warningKey, "IPC: denied \(summary) from \(peer)")
                return .failure(Self.notAuthorizedMessage)
            }
            logger.info("IPC: \(summary) from \(peer)")
        } else {
            logger.debug("IPC: \(summary) from \(peer)")
        }
        return handler.handle(request)
    }

    static func summary(of request: HelperRequest) -> String {
        switch request.kind {
        case .command:
            let command = request.command?.rawValue ?? "?"
            return "command \(command)" + (request.value.map { "(\($0))" } ?? "")
        case .getHistory:
            return "getHistory" + (request.historyHours.map { "(\($0)h)" } ?? "")
        default:
            return request.kind.rawValue
        }
    }
}

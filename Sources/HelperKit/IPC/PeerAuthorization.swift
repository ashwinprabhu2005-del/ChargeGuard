import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Identity of the process on the other end of a Unix-domain socket, as reported by the
/// kernel (cannot be spoofed by the client).
struct PeerCredentials: Equatable, Sendable, CustomStringConvertible {
    var uid: uid_t
    var gid: gid_t
    var pid: pid_t?

    init(uid: uid_t, gid: gid_t, pid: pid_t? = nil) {
        self.uid = uid
        self.gid = gid
        self.pid = pid
    }

    var description: String {
        "uid \(uid)" + (pid.map { " pid \($0)" } ?? "")
    }

    /// `getpeereid()` for uid/gid plus `LOCAL_PEERPID` for the pid (logging only).
    static func of(socket fd: Int32) -> PeerCredentials? {
        var uid = uid_t()
        var gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0 else { return nil }
        var pid = pid_t()
        var length = socklen_t(MemoryLayout<pid_t>.size)
        let rc = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length)
        return PeerCredentials(uid: uid, gid: gid, pid: rc == 0 ? pid : nil)
    }
}

/// Decides who may change the helper's behaviour. Read-only requests are open to everyone.
protocol PeerAuthorizing {
    func mayMutate(_ peer: PeerCredentials) -> Bool
}

/// Production rule: root, or a member of the `admin` group (the same people who could
/// install or remove the helper anyway).
struct AdminGroupAuthorizer: PeerAuthorizing {
    var groupName = "admin"

    init(groupName: String = "admin") {
        self.groupName = groupName
    }

    func mayMutate(_ peer: PeerCredentials) -> Bool {
        peer.uid == 0 || GroupMembership.isMember(uid: peer.uid, ofGroupNamed: groupName)
    }
}

/// Caches another authorizer's answers per uid for a short time. Used for the IPC server's
/// reserved-slot check, which runs for every accepted connection (membership lookups go to
/// opendirectoryd); request authorisation itself always asks the base authorizer.
final class CachingAuthorizer: PeerAuthorizing, @unchecked Sendable {
    private let base: PeerAuthorizing
    private let ttl: TimeInterval
    private let lock = NSLock()
    private var cache: [uid_t: (answer: Bool, at: UInt64)] = [:]

    init(_ base: PeerAuthorizing, ttl: TimeInterval = 60) {
        self.base = base
        self.ttl = ttl
    }

    func mayMutate(_ peer: PeerCredentials) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        let maxAge = UInt64(max(ttl, 0) * 1e9)
        lock.lock()
        if let entry = cache[peer.uid], now - entry.at < maxAge {
            lock.unlock()
            return entry.answer
        }
        lock.unlock()
        let answer = base.mayMutate(peer)
        lock.lock()
        if cache.count >= 256 { cache.removeAll() }
        cache[peer.uid] = (answer, now)
        lock.unlock()
        return answer
    }
}

/// Group membership lookups that also cover nested groups and directory-service accounts.
enum GroupMembership {
    /// gid of `admin` on every macOS installation.
    static let adminGroupID: gid_t = 80
    /// Largest buffer offered to the `get*_r` lookups (doubling from 16 KB on ERANGE).
    static let maxLookupBuffer = 1024 * 1024

    static func isMember(uid: uid_t, ofGroupNamed name: String) -> Bool {
        guard let gid = groupID(named: name) else { return false }
        if let answer = MembershipAPI.isMember(uid: uid, gid: gid) { return answer }
        return fallbackIsMember(uid: uid, gid: gid)
    }

    static func groupID(named name: String) -> gid_t? {
        let gid: gid_t? = withGrowingBuffer { buffer, size in
            var entry = group()
            var result: UnsafeMutablePointer<group>?
            let rc = getgrnam_r(name, &entry, buffer, size, &result)
            return (rc, result == nil ? nil : entry.gr_gid)
        }
        if let gid { return gid }
        // A lookup failure (e.g. a huge directory-bound member list) must not lock every
        // administrator out; `admin` is gid 80 on macOS.
        return name == "admin" ? adminGroupID : nil
    }

    /// Calls a `getgrnam_r`-style function with a buffer that doubles on ERANGE, from
    /// `initial` up to `limit` bytes. `body` returns the call's result code and the value
    /// (extracted while the buffer is alive); nil on any other failure.
    static func withGrowingBuffer<T>(initial: Int = 16 * 1024, limit: Int = GroupMembership.maxLookupBuffer,
                                     _ body: (UnsafeMutablePointer<CChar>, Int) -> (rc: Int32, value: T?)) -> T? {
        var size = max(initial, 64)
        while size <= limit {
            var buffer = [CChar](repeating: 0, count: size)
            let (rc, value) = buffer.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
            if rc == ERANGE {
                size *= 2
                continue
            }
            return rc == 0 ? value : nil
        }
        return nil
    }

    /// Primary group or supplementary groups from the user database (used only when the
    /// membership API cannot be resolved).
    private static func fallbackIsMember(uid: uid_t, gid: gid_t) -> Bool {
        let account: (name: String, gid: gid_t)? = withGrowingBuffer { buffer, size in
            var entry = passwd()
            var result: UnsafeMutablePointer<passwd>?
            let rc = getpwuid_r(uid, &entry, buffer, size, &result)
            guard result != nil, let name = entry.pw_name else { return (rc, nil) }
            return (rc, (String(cString: name), entry.pw_gid))
        }
        guard let account else { return false }
        if account.gid == gid { return true }
        var count: Int32 = 64
        while count <= 4096 {
            var groups = [Int32](repeating: 0, count: Int(count))
            var n = count
            if getgrouplist(account.name, Int32(bitPattern: account.gid), &groups, &n) != -1 {
                return groups.prefix(Int(n)).contains(Int32(bitPattern: gid))
            }
            count *= 4
        }
        return false
    }
}

/// `mbr_check_membership` from libSystem (membership.h). The header is not part of the
/// Swift Darwin overlay, so the functions are resolved at runtime; they are stable public
/// API and handle nested groups and Open Directory accounts.
private enum MembershipAPI {
    private typealias UIDToUUID = @convention(c) (uid_t, UnsafeMutablePointer<UInt8>) -> Int32
    private typealias GIDToUUID = @convention(c) (gid_t, UnsafeMutablePointer<UInt8>) -> Int32
    private typealias CheckMembership = @convention(c) (UnsafePointer<UInt8>, UnsafePointer<UInt8>,
                                                        UnsafeMutablePointer<Int32>) -> Int32

    private static let functions: (UIDToUUID, GIDToUUID, CheckMembership)? = {
        // RTLD_DEFAULT is `((void *) -2)` in dlfcn.h, a macro Swift cannot import.
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let uidToUUID = dlsym(handle, "mbr_uid_to_uuid"),
              let gidToUUID = dlsym(handle, "mbr_gid_to_uuid"),
              let check = dlsym(handle, "mbr_check_membership") else { return nil }
        return (unsafeBitCast(uidToUUID, to: UIDToUUID.self),
                unsafeBitCast(gidToUUID, to: GIDToUUID.self),
                unsafeBitCast(check, to: CheckMembership.self))
    }()

    static func isMember(uid: uid_t, gid: gid_t) -> Bool? {
        guard let (uidToUUID, gidToUUID, check) = functions else { return nil }
        var user = [UInt8](repeating: 0, count: 16)
        var group = [UInt8](repeating: 0, count: 16)
        guard uidToUUID(uid, &user) == 0, gidToUUID(gid, &group) == 0 else { return nil }
        var member: Int32 = 0
        guard check(user, group, &member) == 0 else { return nil }
        return member != 0
    }
}

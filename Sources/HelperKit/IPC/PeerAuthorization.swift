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

/// Group membership lookups that also cover nested groups and directory-service accounts.
enum GroupMembership {
    static func isMember(uid: uid_t, ofGroupNamed name: String) -> Bool {
        guard let gid = groupID(named: name) else { return false }
        if let answer = MembershipAPI.isMember(uid: uid, gid: gid) { return answer }
        return fallbackIsMember(uid: uid, gid: gid)
    }

    static func groupID(named name: String) -> gid_t? {
        var entry = group()
        var result: UnsafeMutablePointer<group>?
        var buffer = [CChar](repeating: 0, count: 16 * 1024)
        let rc = buffer.withUnsafeMutableBufferPointer { buf in
            getgrnam_r(name, &entry, buf.baseAddress, buf.count, &result)
        }
        guard rc == 0, result != nil else { return nil }
        return entry.gr_gid
    }

    /// Primary group or supplementary groups from the user database (used only when the
    /// membership API cannot be resolved).
    private static func fallbackIsMember(uid: uid_t, gid: gid_t) -> Bool {
        var account = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16 * 1024)
        return buffer.withUnsafeMutableBufferPointer { buf -> Bool in
            guard getpwuid_r(uid, &account, buf.baseAddress, buf.count, &result) == 0, result != nil,
                  let name = account.pw_name else { return false }
            if account.pw_gid == gid { return true }
            var count: Int32 = 64
            while count <= 4096 {
                var groups = [Int32](repeating: 0, count: Int(count))
                var n = count
                if getgrouplist(name, Int32(bitPattern: account.pw_gid), &groups, &n) != -1 {
                    return groups.prefix(Int(n)).contains(Int32(bitPattern: gid))
                }
                count *= 4
            }
            return false
        }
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

import AppKit
import ChargeGuardShared
import ChargeGuardUI

// End-to-end check of the app's config sync against a real helper in dry-run mode, run as
// the normal user with every path in a temporary folder:
//
//   D=$(mktemp -d /tmp/cgx.XXXX)
//   CHARGEGUARD_SOCKET=$D/s.sock CHARGEGUARD_SUPPORT_DIR=$D CHARGEGUARD_LOG_DIR=$D \
//     .build/debug/ui-snapshots --sync-e2e .build/debug/chargeguard-helper
//
// Scenario (the "edit while the helper is down" bug): the helper holds a customised config;
// it stops; the app starts and receives chargeguard://limit/70; the helper comes back. Only
// the charge limit may change — every other field must survive.

@MainActor
enum SyncE2E {
    static func run(helperPath: String) -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let socket = env["CHARGEGUARD_SOCKET"], env["CHARGEGUARD_SUPPORT_DIR"] != nil,
              env["CHARGEGUARD_LOG_DIR"] != nil else {
            print("sync-e2e: set CHARGEGUARD_SOCKET, CHARGEGUARD_SUPPORT_DIR and CHARGEGUARD_LOG_DIR to a temp dir")
            return false
        }
        // Never talk to a real installed helper.
        guard socket != CGConstants.defaultSocketPath else { return false }
        let client = HelperClient(socketPath: socket, timeout: 4)
        var helper: Process?
        defer { helper?.terminate() }

        func startHelper() -> Process? {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: helperPath)
            p.arguments = ["--dry-run", "--run-seconds", "60"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { print("sync-e2e: cannot start helper: \(error)"); return nil }
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                if (try? client.send(.ping)) != nil { return p }
                spin(0.1)
            }
            print("sync-e2e: helper did not answer")
            p.terminate()
            return nil
        }

        func stopHelper(_ p: Process?) {
            p?.terminate()
            p?.waitUntilExit()
            spin(0.3)
        }

        // 1. The helper holds a customised config.
        helper = startHelper()
        guard helper != nil else { return false }
        var custom = ChargeConfig()
        custom.chargeLimit = 60
        custom.sailingMode = true
        custom.sailingRange = 8
        custom.heatProtection = true
        custom.maxTemperatureC = 38
        custom.ledMode = .alwaysOff
        custom.schedules = [ScheduleEntry(weekdays: [2], hour: 7, minute: 0, action: .topUp, value: 0, name: "e2e")]
        do { try client.setConfig(custom) } catch {
            print("sync-e2e: setConfig failed (needs an admin account): \(error)")
            return false
        }

        // 2. The helper stops; the app starts and gets a limit link.
        stopHelper(helper)
        helper = nil
        let domain = ProcessInfo.processInfo.processName
        UserDefaults.standard.removePersistentDomain(forName: domain)
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let model = AppModel(preview: false)
        model.prefs.showDockIcon = false      // no Dock icon for the check
        model.start()
        spin(1)
        _ = model.handleURLForTesting(URL(string: "chargeguard://limit/70")!)
        spin(1)

        // 3. The helper comes back; the app reconnects and sends its pending edit.
        helper = startHelper()
        guard helper != nil else { return false }
        let deadline = Date().addingTimeInterval(15)
        var final: ChargeConfig?
        while Date() < deadline {
            Task { await model.refresh() }
            spin(1)
            if let s = try? client.status(), s.config.chargeLimit == 70 {
                spin(1)   // let any follow-up push land
                final = try? client.status().config
                break
            }
        }
        model.stopForTesting()
        guard let final else {
            print("sync-e2e: FAIL — the limit edit never reached the helper")
            return false
        }
        var expected = custom
        expected.chargeLimit = 70
        if final == expected.validated() {
            print("sync-e2e: PASS — limit 70 applied, every other field kept")
            return true
        }
        print("sync-e2e: FAIL — expected \(expected) got \(final)")
        return false
    }

    static func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

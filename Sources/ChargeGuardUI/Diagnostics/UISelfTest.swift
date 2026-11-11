import Foundation
import ChargeGuardShared

/// Logic checks for the app-side code that has no XCTest target yet (config sync, time
/// estimates, privileged-command building, …). Pure: no helper, no SMC, no files outside
/// a temporary folder. Run with `ui-snapshots --selftest`; returns the failures (empty = pass).
public enum UISelfTest {
    @MainActor
    public static func run() -> [String] {
        var failures: [String] = []
        func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
            if !condition() { failures.append("line \(line): \(message)") }
        }

        // MARK: ConfigFields covers every ChargeConfig field
        check(ConfigFields.untypedKeys.isEmpty, "ConfigFields.typed misses: \(ConfigFields.untypedKeys.sorted())")
        check(ConfigFields.allKeys.count == ConfigFields.typed.count, "ConfigFields count mismatch")

        // MARK: An edit made while the helper is unreachable only changes that field
        var helper = ChargeConfig()
        helper.chargeLimit = 60
        helper.sailingMode = true
        helper.sailingRange = 8
        helper.heatProtection = true
        helper.maxTemperatureC = 38
        helper.ledMode = .alwaysOff
        helper.schedules = [ScheduleEntry(weekdays: [2, 4], hour: 7, minute: 0, action: .topUp, value: 0, name: "x")]

        var local = ChargeConfig()              // app started without a status: defaults
        var pending = PendingConfigEdits()
        let old = local
        local.chargeLimit = 70                  // e.g. chargeguard://limit/70
        let keys = ConfigFields.changedKeys(from: old, to: local)
        check(keys == ["chargeLimit"], "changedKeys: \(keys)")
        pending.record(keys, values: local, baseline: nil)
        let merged = pending.reconcile(remote: helper, local: local, remoteSavedAt: { nil })
        var expected = helper
        expected.chargeLimit = 70
        check(merged.config == expected, "reconnect merge kept untouched helper fields")
        check(merged.dropped.isEmpty, "nothing dropped without a known base")
        check(pending.keys == ["chargeLimit"], "field stays pending until the helper confirms it")
        check(pending.applied(onto: helper, from: local) == expected, "outgoing config = helper + edited fields")

        // Persisted record round-trips.
        if let data = try? JSONEncoder().encode(pending),
           let decoded = try? JSONDecoder().decode(PendingConfigEdits.self, from: data) {
            check(decoded == pending, "pending edits survive encoding")
        } else {
            check(false, "pending edits encode/decode")
        }

        // Helper confirms (its config now has the value) → settled.
        var confirmed = helper
        confirmed.chargeLimit = 70
        var settled = pending
        _ = settled.reconcile(remote: confirmed, local: local, remoteSavedAt: { nil })
        check(settled.isEmpty, "a field the helper already has is settled")

        // settle(sent) only clears the revision that was sent.
        var p2 = PendingConfigEdits()
        p2.record(["chargeLimit"], values: local, baseline: helper)
        let sent = p2
        p2.record(["chargeLimit"], values: local, baseline: helper)   // edited again in flight
        p2.record(["sailingRange"], values: local, baseline: helper)
        p2.settle(sent)
        check(p2.keys == ["chargeLimit", "sailingRange"], "newer edits survive settle: \(p2.keys)")
        var p3 = p2
        p3.settle(p2)
        check(p3.isEmpty, "settling the latest revision clears everything")

        // Conflict: someone else changed the same field after the user's edit → newer wins.
        let editTime = Date(timeIntervalSince1970: 1_000_000)
        var p4 = PendingConfigEdits()
        var userLocal = helper
        userLocal.sailingRange = 12
        p4.record(["sailingRange"], values: userLocal, baseline: helper, now: editTime)
        var remote = helper
        remote.sailingRange = 15                // changed by the CLI
        var p5 = p4
        let newerRemote = p5.reconcile(remote: remote, local: userLocal, remoteSavedAt: { editTime.addingTimeInterval(60) })
        check(newerRemote.config.sailingRange == 15 && newerRemote.dropped == ["sailingRange"] && p5.isEmpty,
              "a newer external change wins")
        var p6 = p4
        let olderRemote = p6.reconcile(remote: remote, local: userLocal, remoteSavedAt: { editTime.addingTimeInterval(-60) })
        check(olderRemote.config.sailingRange == 12 && olderRemote.dropped.isEmpty && !p6.isEmpty,
              "the user's newer edit wins")

        // MARK: Time estimates respect the limit
        var b = BatterySnapshot.preview(percent: 62, charging: true, plugged: true)
        b.maxCapacitymAh = 6_000
        b.amperageA = 3.0
        b.timeToFullMinutes = 120
        let toLimit = AppModel.timeEstimate(battery: b, mode: .charging, percent: 62, limit: 80, dischargeTarget: 80)
        // 18% of 6000 mAh = 1080 mAh at 3000 mA = 21.6 min
        check(toLimit == TimeEstimate(minutes: 22, target: .limit(80)), "charging to limit: \(String(describing: toLimit))")
        check(toLimit?.caption == "To 80%", "caption names the limit")
        let topUp = AppModel.timeEstimate(battery: b, mode: .topUp, percent: 62, limit: 80, dischargeTarget: 80)
        check(topUp == TimeEstimate(minutes: 120, target: .full), "top up counts to full")
        var d = BatterySnapshot.preview(percent: 91, charging: false, plugged: true)
        d.maxCapacitymAh = 6_000
        d.voltageV = 12
        d.batteryPowerW = -12
        let discharge = AppModel.timeEstimate(battery: d, mode: .discharging, percent: 91, limit: 80, dischargeTarget: 80)
        // 11% of 6000 mAh × 12 V = 7.92 Wh at 12 W = 39.6 min
        check(discharge == TimeEstimate(minutes: 40, target: .discharge(80)), "discharge estimate: \(String(describing: discharge))")

        // MARK: Battery snapshots: timestamp and jitter don't count as a change
        var s1 = BatterySnapshot.preview(percent: 50, charging: true, plugged: true)
        var s2 = s1
        s2.timestamp = s1.timestamp.addingTimeInterval(2)
        s2.batteryPowerW = s1.batteryPowerW + 0.01
        check(s1.isDisplayEquivalent(to: s2), "timestamp/jitter ignored")
        s2.percent = 51
        check(!s1.isDisplayEquivalent(to: s2), "percent change detected")
        s1.temperatureC = 30
        var s3 = s1
        s3.temperatureC = 30.5
        check(!s1.isDisplayEquivalent(to: s3), "visible temperature change detected")

        // MARK: Schedule weekday picker: empty = every day
        check(ScheduleWeekdayPicker.toggled(2, in: []) == Set([1, 3, 4, 5, 6, 7]), "deselect from every day")
        check(ScheduleWeekdayPicker.toggled(2, in: [1, 3, 4, 5, 6, 7]).isEmpty, "all seven = every day")
        check(ScheduleWeekdayPicker.toggled(3, in: [2]) == Set([2, 3]), "add a day")

        // MARK: Privileged command
        let cmd = PrivilegedScriptRunner.stagedCommand(bundlePath: "/Users/x/My Apps/ChargeGuard.app", cdhash: "ab12",
                                                       scriptName: "install-helper.sh", passStagedBundle: true,
                                                       arguments: ["it's"], architecture: "arm64")
        check(cmd.contains("--arch 'arm64' -R='cdhash H\"ab12\"'"), "pins the running cdhash")
        check(cmd.contains("/usr/bin/ditto '/Users/x/My Apps/ChargeGuard.app' \"$d/ChargeGuard.app\""), "stages the bundle")
        check(cmd.hasSuffix("/bin/bash \"$d/ChargeGuard.app/Contents/Resources/install-helper.sh\" \"$d/ChargeGuard.app\" 'it'\\''s'"),
              "runs the staged script with quoted arguments")
        check(!cmd.contains("\n"), "one line")
        check(PrivilegedScriptRunner.conciseMessage("Installing…\rStarting…\rChargeGuard helper installation failed: boom")
              == "ChargeGuard helper installation failed: boom", "concise message picks the failure line")
        check(PrivilegedScriptRunner.conciseMessage("a\nb\n") == "b", "concise message falls back to the last line")

        // MARK: Misc
        check(AppModel.isProtocolRejection("Unsupported protocol version 2; this helper supports version 1. Please update the helper."),
              "protocol rejection detected")
        check(HealthLogEntry(csvLine: "2026-01-02,120,6200,6249,99.2")?.cycleCount == 120, "health.csv line parses")
        check(HealthLogEntry(csvLine: "date,cycleCount,maxCapacitymAh,designCapacitymAh,healthPercent") == nil, "header skipped")
        check(ShortcutsCatalog.needsConfirmation("chargeguard://calibrate"), "calibrate asks first")
        check(!ShortcutsCatalog.needsConfirmation("chargeguard://open/dashboard"), "open runs directly")

        // Discharge availability.
        let m = AppModel.preview(mode: .limitReached, percent: 80, limit: 80)
        check(!m.canStartDischarge && m.dischargeUnavailableReason == "Already at or below your 80% limit",
              "discharge disabled at the limit: \(m.dischargeUnavailableReason ?? "nil")")
        let m2 = AppModel.preview(mode: .charging, percent: 91, limit: 80)
        check(m2.canStartDischarge, "discharge available above the limit")
        let m3 = AppModel.preview(mode: .limitReached, percent: 80, limit: 100)
        check(m3.dischargeUnavailableReason == "Set a limit below 100% first", "no discharge without a limit")
        return failures
    }
}

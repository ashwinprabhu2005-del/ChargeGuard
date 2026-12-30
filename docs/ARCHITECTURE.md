# ChargeGuard — Architecture & Behaviour Spec (source of truth for all agents)

ChargeGuard is a free, original battery-charge manager for Apple Silicon Macs with feature
parity with commercial tools (charge limit, discharge, top up, sailing, heat protection,
calibration, sleep handling, MagSafe LED, low power mode, schedules, shortcuts) plus extras
(history charts, power flow, health tracking, notifications, CLI, URL scheme).

Do NOT copy any other product's name, branding, icons or text. All copy is our own.

## Target machine (verified)
- Mac17,2, Apple M5, macOS 26.6.2, Xcode 27.2, Swift 6.4 (package uses Swift 5 language mode).
- SMC keys present: `CHTE` (ui32, charging inhibit), `CHIE` (hex_, adapter disable), `ACLC`
  (ui8, MagSafe LED), `TB0T/TB1T/TB2T` (flt, battery temps), `B0AC` (si16 mA), `B0AV` (ui16 mV),
  `B0CT` (cycles), `BRSC` (ui8 hw %), `PSTR` (flt, system W), `PDTR` (flt, adapter in W),
  `B0AP` (si32 battery power mW?), `AC-W` (si8, adapter present? -1 when none).
- `CH0B`, `CH0C`, `CH0I`, `BCLM` are NOT present on this Mac (older firmware only).
- Apple Silicon SMC numbers are LITTLE-endian. Full key dump: `docs/smc-keys-M5-macOS26.txt`.
- Battery registry sample: `docs/ioreg-AppleSmartBattery-sample.plist`.
- AlDente (another tool) leaves an on-demand root helper behind
  (`/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist`); by 2026-11-29 its app
  was gone and the helper not loaded. Two tools writing the same SMC keys would fight. We only
  DETECT and WARN (while it runs, or while app and helper are both installed:
  `ConflictingTool`); we never modify/remove it.

## Hard safety rules (every agent)
1. Never run `sudo`, never write SMC keys on this machine, never run `pmset` with write args,
   never install launchd jobs, never touch /Library. Writing needs root; we only test reads,
   unit tests with fakes, and the helper in `--dry-run` mode as the normal user with
   `CHARGEGUARD_SOCKET`, `CHARGEGUARD_SUPPORT_DIR`, `CHARGEGUARD_LOG_DIR` pointing into a temp dir.
2. Forced discharge (adapter disabled) must always be undone: on sleep, on SIGTERM/SIGINT, on
   control disabled, on uninstall, when reaching the target, when percent <= discharge floor
   (`CGConstants.dischargeFloorPercent`), and when the adapter is not physically connected
   anymore is NOT required (harmless) but discharge mode should still end at target.
3. The helper exposes only whitelisted, validated operations over IPC (no raw SMC writes, no
   paths, no shell). All config values are clamped with `ChargeConfig.validated()`.
4. On SIGTERM/SIGINT the helper restores macOS defaults: adapter enabled, charging enabled,
   LED system (`ChargingHardware.restoreDefaults()`), releases power assertions, then exits.

## Module ownership
| Module | Files | Owner |
|---|---|---|
| CSMC, SMCKit/SMC.swift, SMCKit/ChargingHardware.swift | done (contract) | reviewed later |
| ChargeGuardShared/* | done (contract) | changes only by integrator |
| ChargeCore | `Sources/ChargeCore/*` (keep ChargeController.swift API) | ChargeCore agent |
| BatteryKit | `Sources/BatteryKit/*` (keep BatteryReader.swift API) | BatteryKit agent |
| HelperKit + ChargeGuardHelper | `Sources/HelperKit/*`, `Sources/ChargeGuardHelper/*` | Helper agent |
| UI shell | `Sources/ChargeGuardUI/Shell/*`, `Sources/ChargeGuardUI/Model/AppModel+*.swift`, `Sources/ChargeGuardApp/*`, Onboarding, App Intents | Shell agent |
| UI pages A | `Pages/DashboardPage.swift`, `ChargeControlPage.swift`, `SleepBehaviorPage.swift`, `EnergyUsePage.swift`, `Components/*` (styling only; signatures frozen) | Pages-A agent |
| UI pages B | `Pages/SchedulePage.swift`, `ShortcutsPage.swift`, `PopoverSettingsPage.swift`, `MenubarSettingsPage.swift`, `OtherPage.swift`, `SettingsPage.swift`, `HelpPage.swift` | Pages-B agent |
| Packaging + CLI | `scripts/*`, `Resources/*`, `Sources/ChargeGuardCLI/*`, `README.md` | Packaging agent |

Frozen contracts: `ChargeGuardShared/*`, `ChargeCore/ChargeController.swift` (public API),
`BatteryKit/BatteryReader.swift` (public API), `HelperKit/HelperDaemon.swift` (HelperOptions +
HelperDaemon init/run), `ChargeGuardUI/Model/AppModel.swift`, `AppPreferences.swift`,
`Components/Components.swift` (public signatures), `Pages/PageView.swift`, `UISnapshots/main.swift`.
If a contract truly needs a change, add a NEW API in your own files instead, and mention it in
your report.

## Charge control behaviour (ChargeCore)
Let `p = reading.effectivePercent(useHardware: config.useHardwarePercentage)`, `L = chargeLimit`.

Priority order inside `evaluate` (first match wins):
1. `!config.controlEnabled` → `.systemDefault` (charging on, adapter on, LED system,
   mode `.disabled`). Also clears discharge/topUp holds? NO — topUp/discharge/calibration flags
   are cleared by the `.disableControl` command, not here.
2. `!capabilities.supportsChargeLimit` (no charging key AND no adapter key) → mode
   `.unsupported`, everything enabled. With only the adapter key the limit is held in adapter
   mode (below).
3. Calibration active → per-step behaviour (below).
4. Top Up active → charging enabled, adapter enabled, mode `.topUp` (or `.full` when
   fullyCharged/p>=100). Top Up ends (event `.topUpFinished`) when the adapter goes from plugged →
   unplugged (detected with `state.wasPluggedIn`) — NOT when reaching 100% (otherwise automatic
   discharge would immediately drain it). Heat protection still applies during Top Up (not with
   Bypass, see rule 8).
5. Discharge active (manual or automatic) → if `!capabilities.supportsDischarge` end it.
   Target = max(L, dischargeFloor). If p > target: adapter disabled, charging disabled, mode
   `.discharging`, preventIdleSleep = config.preventSleepDuringDischarge. If p <= target: end
   discharge (event `.dischargeFinished`), fall through to normal logic this same evaluation.
   - Lid closed (`reading.lidClosed`, AppleClamshellState): the discharge is PAUSED, not ended —
     adapter on, charging off, no wake assertion, flags kept, message "Discharge paused while
     the lid is closed …" (cutting the adapter would sleep a Mac in clamshell mode). Automatic
     discharge never starts with the lid closed. Calibration discharge steps pause the same way.
   - Progress watchdog (`ProgressWatchdog`, `state.progressWatch`, checkpointed ≈ once a
     minute): after 90 min of supervised time without the level moving in the expected
     direction, a discharge ends (adapter on, `automaticDischargeSuppressed`, event
     `.dischargeStalled(p)`) and a calibration charge/discharge step is cancelled with a reason.
     Gaps > 5 min (sleep, helper downtime), backwards clock jumps and deliberate pauses (lid,
     heat, unplugged, macOS Charge Limit) restart the watch.
6. Paused (`pauseChargingUntil > now`) → charging disabled, mode `.paused`. When expired, clear
   it and emit `.pauseEnded`.
7. Not plugged in → mode `.onBattery`, adapter enabled. Charging stays INHIBITED when L < 100
   and p >= L, or inside the sailing band (`LimitRule.holdsChargingOnBattery`), so plugging in
   while the Mac sleeps cannot charge past the limit; otherwise enabled. Reset sailingHold if
   p < sailing lower bound. (Do not touch holds otherwise.) The plug reading is trusted only
   when the live CHIE value reads enabled (`reading.adapterInputDisabled == false`; the applied
   state is the fallback when it is unknown), and AC-W counts as attached only when > 0.
8. Heat protection: if `config.heatProtection` and temp >= maxTemperatureC → heatHold = true;
   while heatHold, charging disabled, mode `.heatProtection`; heatHold clears when
   temp <= maxTemperatureC - 2 (hysteresis). Emit start/end events. Never with Bypass (`HeatRule`):
   without a charging key the only pause is cutting the adapter, i.e. running the Mac on the battery,
   which ChargeGuard never does by itself with Bypass (macOS manages the charging temperature). A heat
   hold left over from before is dropped. Calibration (started by the user) keeps its heat pause.
9. Limit logic (L < 100):
   - If automaticDischarge && supportsDischarge && p >= L + 2 → start automatic discharge
     (dischargeActive = true, dischargeIsAutomatic = true), apply rule 5 immediately. Never with
     Bypass (macOS brings the battery down itself); a running automatic discharge stops when Bypass
     takes over.
   - With Bypass, charging past the limit is left to macOS (`MacOSCharging`, see "No fallback" below).
   - If p >= L → charging disabled, mode `.limitReached`; if sailingMode, set sailingHold = true.
     Emit `.limitReached(L)` only on the transition. With Bypass nothing is disabled, and from
     `L + 2` (and on to the last point while the battery supplies) the mode is `.lowering`.
   - Else if sailingMode && sailingHold && p > config.sailingLowerBound → charging disabled,
     mode `.sailing`, message "Sailing — charging resumes at X%".
   - Else, in Bypass, if macOS has not been charging the battery for `BypassRest.delay` (2 min; see
     "Resting below the limit" below) → charging enabled, adapter on, mode `.resting`.
   - Else → sailingHold = false, charging enabled, mode `.charging`.
   - Debounce: once charging was disabled because of the limit, do not re-enable it until
     `chargingToggleDebounce` seconds have passed since `lastChargingToggleAt` (stay
     `.limitReached`). User commands (setLimit/topUp/enable) bypass the debounce by clearing
     `lastChargingToggleAt`.
10. L == 100 → charging enabled; mode `.full` if fullyCharged else `.charging`.

Weak adapter (`AdapterShortfallRule`, applied to what 9/10 decided): the battery supplying
(`batteryPowerW <= -1`) although plugged in, for `enterDelay` (2 minutes) → mode `.weakAdapter`
("The 20 W adapter can't keep up right now — the battery is helping", or "The charger isn't
delivering power …" when under 1 W comes in or the adapter input reads off). Hardware values are
unchanged; no keep-awake. It ends once the battery has been spared for `leaveDelay` (1 minute),
and the timing restarts on plug or unplug and after a gap of over 3 minutes (sleep). Not counted
while ChargeGuard itself cuts the input (discharge, calibration, pause, heat, an adapter-mode
hold), while Bypass has macOS running the Mac on the battery above the limit, or while macOS
charges to full without taking anything from the adapter.

Record `state.appliedChargingEnabled/appliedAdapterEnabled` is the HELPER's job (after writing);
the controller only maintains `lastChargingToggleAt` (set when the decided charging value
differs from `state.appliedChargingEnabled`) and `wasPluggedIn` (= reading.pluggedIn at end).

LED (`decision.led`): ledMode `.system` → `.system`; `.alwaysOff` → `.off`; `.chargeAware` →
discharging: `ledBlinkDuringDischarge ? .orangeBlinkSlow : .orange`; charging enabled and
actually charging (or topUp/calibration charge steps) → `.orange`; limit reached / sailing /
paused / heat / full → `ledIndicateChargeLimit ? .green : .orange`; not plugged → `.off`.

preventIdleSleep: true during discharge (if preventSleepDuringDischarge), calibration (if
preventSleepDuringCalibration), topUp (if preventSleepDuringTopUp), and when
sleepBehavior == .preventSleepUntilLimit && mode == .charging.

Messages: short human sentences, e.g. "Charging to 80%", "Charge limit reached (80%)",
"Sailing — charging resumes at 75%", "Discharging to 80% (now 91%)", "Battery hot (38.2°C) —
charging paused", "Calibration 2/5 — discharging to 10%", "Topping up to 100%",
"Charging paused until 14:30", "On battery".

### Calibration (5 steps)
Start (`startCalibration`): requires supportsDischarge && supportsChargeLimit else reject with
message. Sets calibration = CalibrationState(step: .chargeToFull, …), clears topUp/discharge.
- chargeToFull / rechargeToFull: charging enabled, adapter enabled. Done when fullyCharged or
  p >= 100 (use UI percent for "full" checks). If unplugged: stay in step, message
  "Plug in to continue calibration".
- dischargeToLow: adapter disabled, charging disabled until p <= calibrationLowPercent (10).
  If the adapter isn't connected, battery drains naturally — same check.
- holdAtFull: charging enabled; holdStartedAt set on entry; done after calibrationHoldSeconds.
- dischargeToLimit: adapter disabled until p <= max(L, floor). Then calibration = nil,
  lastCalibrationDate = now, event `.calibrationFinished`.
Each transition emits `.calibrationStepChanged(newStep)`. `cancelCalibration` clears it.

### Commands (`apply`)
- startTopUp: topUp=true, clear discharge, clear pause, clear debounce. Reject if control off,
  or while the macOS Charge Limit (`reading.systemChargeLimit`, from `pmset -g battlimit`,
  macOS 26.4+) is below 100 — macOS would stop it short of full. startCalibration likewise. A
  running Top Up / calibration charge step shows the fix and stops keeping the Mac awake.
- stopTopUp: topUp=false.
- startDischarge: reject if !supportsDischarge or control off or p <= target; else
  dischargeActive=true, isAutomatic=false, clear topUp.
- stopDischarge: dischargeActive=false (if it was automatic and p is still above L+2, automatic
  discharge must NOT immediately restart: set sailing-like suppression — simplest: when the user
  stops an automatic discharge, keep `dischargeIsAutomatic=false` and do not restart automatic
  discharge until p drops below L+2 or the plug state changes).
- startCalibration / cancelCalibration: as above.
- enableControl / disableControl: config.controlEnabled; disable also clears topUp, discharge,
  calibration, pause.
- setLimit(value): config.chargeLimit = clamp(value), clears debounce & sailingHold.
- pauseCharging(value minutes, default 60): pauseChargingUntil = now + minutes.
- resumeCharging: pauseChargingUntil = nil.
- reapply: no state change (helper re-applies hardware).

### Sleep decision
`sleepDecision` (`OutputPolicy.sleepAdjusted`): compute evaluate(); then FORCE adapterEnabled =
true (no discharge while asleep). If the decision was discharging, also force chargingEnabled =
false (we are above the limit). If sleepBehavior == .stopChargingBeforeSleep and control
enabled → chargingEnabled = false. Whatever the sleepBehavior, while control is enabled with
L < 100 and p >= L → chargingEnabled = false, except during Top Up or calibration (invariant:
never charge past the limit while asleep). With `.continueAsBefore`, charging below the limit
stays on, so a long sleep can still charge up to 100% (the explanation says so). If
ledOffWhileSleeping and ledMode != .system → led = .off. preventIdleSleep = false.
Calibration/discharge flags remain set so they resume after wake.

### Schedules
`dueSchedules` (`ScheduleEvaluator`): `lastScheduleFire` is keyed by `fireKey` = entry id +
hour:minute + weekdays, so editing an entry's time/days makes it a new key. Keys of deleted,
disabled or edited entries are pruned (old id-only keys are dropped without firing). For each
enabled entry, take its most recent scheduled occurrence at or before `now` (calendar in the
current time zone; looks back one day):
- first sighting of a key (new, edited, re-enabled, or a stored time in the future after a
  clock change) → due only if the occurrence is < 60 s old; otherwise record `now` as the
  baseline (never fire for a time that already passed);
- known key → due once per occurrence later than the stored time, if it is < 60 s late, or
  < `ScheduleEntry.catchUpWindow` (2 h) late when `entry.runIfMissed` (default true; decoded as
  true from older files). This catches up runs missed while asleep or off.
Due entries are returned in scheduled order (list order within a minute); the stored time is
set to `now`. DST: a time in the repeated hour runs once; one in the skipped hour runs right
after the gap (tests in AutomationTests). Schedules decode element by element
(`LossyScheduleList`): an undecodable entry is skipped, the helper logs the count on load.
HelperKit maps ScheduleActionKind → HelperCommand (setLimit uses value, pauseCharging uses value).

### Low Power Mode target
unmanaged → nil; alwaysOff → false; alwaysOn → true; onBatteryOnly → !pluggedIn;
onBatteryBelowThreshold → !pluggedIn && p <= lowPowerThreshold.

## Adapter mode and Bypass (macOS 26.7 / 27 firmware)
macOS 27 removed the charging-inhibit keys (`CHTE`, `CHTL`, `CHTM`, `CHTU`, `CHNI`); only the
adapter-input key `CHIE` is left. Capability detection then reports `ChargingKeyScheme.adapterOnly`
(`HardwareCapabilities.limitsViaAdapter`) instead of "unsupported".

**Adapter mode** (default there): every hold while plugged in (limit, sailing, pause, heat) cuts
the adapter input (`OutputPolicy.adapterEnabled`), so the Mac runs on its battery; the sailing
band is forced on (`max(sailingRange, 4)`, `EvaluationContext.adapterModeMinimumBand`) so the
adapter does not flip every percent. Not with the lid closed, and always re-enabled before sleep.

**Bypass** (`ChargeConfig.bypassMode`; `bypassActive` = on + charge control on + limit below 100%):
at the limit macOS's OWN Charge Limit (System Settings › Battery, macOS 26.4+) stops the charge and
the Mac keeps running on the adapter, so the battery rests.
- **How the limit is set** (`BatteryKit/MacOSLimit.swift`, driven by the ROOT HELPER from
  `HelperEngine.updateMacOSLimit`). Settings and the XPC call `setMCLLimit:` only accept 80–95%/100%
  (lower fails with PowerUI error 4), and `IOPSLimitBatteryLevel*`, the call underneath, needs the
  Apple-private entitlement `com.apple.private.iokit.soc-limit` even for root. But the limit is kept as
  an ordinary stored setting, `mclLimitValue` (plus `MCLFeatureState` = 1), in the root-owned preference
  domain `com.apple.smartcharging.topoffprotection`. PowerUIAgent (a root LaunchDaemon, system domain)
  reloads it on the Darwin notification `com.apple.smartcharging.defaultschanged` and registers it with
  powerd WITHOUT the 80% check. The helper writes the value (CFPreferences, as root) and posts the
  notification, as batt ≥ 0.9 and a Battery Toolkit macOS 27 fork do. Verified on this Mac (M5, macOS
  27.2.1, firmware 20457.41.3): a stored 79 was listed by `pmset -g battlimit` within seconds and macOS ran
  the Mac on battery (adapter input ≈ 0.4 W) to get there. Not yet seen: a battery RESTING at a limit
  below 80% (that test ended while still draining); verify after the first long descent.
- **Verified, not assumed**: a limit counts as set only when `pmset -g battlimit` lists it
  (`MacOSLimitPolicy.matches`). Otherwise `MacOSLimitStatus.problem` is reported (helper `lastError`, the
  Bypass card, `chargeguard status`) and the write is retried every 5 minutes. The status reaches the
  app/CLI as `HelperStatus.macOSLimit`.
- **What macOS does**: at the limit it stops charging with the adapter powering the Mac
  (`NotChargingReason` bit 24, battery current 0). Above the limit it DRAINS: the registered limit carries
  `chargeSocLimitDrain = 1`, so macOS stops drawing from the adapter and runs the Mac on battery (CHIE stays
  00; `ExternalConnected` stays true and VD0R shows the cable, while PDTR and the registry's telemetry read
  next to nothing; seen 2026-11-30) down to the limit (about 8–9 minutes per percent at ~5 W; 80% → 50% takes a few hours). The engine reports
  mode `.lowering` there: "Lowering to L% (now P%) — macOS runs the Mac on battery…" while the battery
  supplies, "Above the L% limit … waiting for macOS to bring it down" before that. Now and then macOS
  also charges to 100% on its own (see "Recalibration charge" below). The shown percentage runs about
  2 points above the gauge.
- **No charger visible to macOS**: while ChargeGuard has the adapter input cut (automatic discharge, pause, heat
  protection) or the cable is out, macOS drops its limit entries (observed about five minutes after a CHIE cut:
  `pmset -g battlimit` went from `[50 50]` to empty) and takes them up again when the charger is back.
  `MacOSLimitManager.update(chargerVisible:)` therefore only writes the stored value meanwhile; it never verifies
  or reports a problem (`MacOSLimitStatus.waitingForCharger`) and sends the reload signal again when the charger
  returns. The engine derives `chargerVisible` from `state.appliedAdapterEnabled`, `reading.adapterInputDisabled`
  and `reading.pluggedIn` (which stays true during a CHIE cut). A macOS-led drain keeps the entries registered
  (verified with 79% on this Mac).
- **Engine** (`EvaluationContext.nativeHold`, `LimitRule.holdAtLimit`): outcome `chargingEnabled: true,
  adapterEnabled: true`, mode `.limitReached` or `.lowering`. Sailing and the hardware percentage are ignored (macOS
  decides by the percentage it shows). Pause, discharge, Top Up and calibration behave as before (they
  still use the adapter). Heat protection and automatic discharge never do (`HeatRule`,
  `startsAutomaticDischarge`).
- **Resting below the limit** (`BypassRest`, mode `.resting`, `ControllerState.notChargingSince`): macOS
  holds the battery at its limit and does not top it up by itself when the level slips under it. Seen on
  the Mac17,2: after eight hours at rest the gauge re-adjusted in a single dark wake (hardware 59.0 → 55.3%,
  shown 60 → 58%, no current), and `pmset -g battlimit` / PowerUIAgent ("Continue limiting to 60%") kept
  holding; only replugging the adapter made macOS charge to the limit again (58 → 60% in about five
  minutes). `reading.isCharging` tells whether macOS really charges: when the adapter input is on and the
  battery has not been charging for `BypassRest.delay` (2 minutes: macOS needs a moment after plug-in and
  wake), the engine says `.resting` ("Resting at 58% — macOS isn't topping it up to 60%…") instead of
  "Charging to 60%", with `chargingEnabled: true, adapterEnabled: true`. It also stops
  "prevent sleep until the limit is reached" from keeping the Mac awake for a charge that never
  comes (`OutputPolicy.preventsIdleSleep` only looks at mode `.charging`). The clock starts at the first
  look that sees the battery not charging and is cleared when it charges, on plug or unplug, while the
  adapter input is held off by ChargeGuard (a pause or discharge — that is not macOS resting),
  while the battery supplies the Mac (a weak adapter, not rest), during Top Up, discharge,
  calibration, pauses and a recalibration charge. It also runs at or above the limit,
  so a battery that was already resting there is not "charging" again for two minutes when its gauge drops.
  `.chargingResumed` is emitted when it charges again.
- **What macOS itself shows** (observed on the Mac17,2, macOS 27.2.1, 2026-11-20; none of it can be changed from
  outside): PowerUIAgent reports a UI state per limit situation — `ChargingToMCL`, `PausedForMCL` (at the limit),
  `CloakingForMCL` (the level is two or more points under the limit, inside the five-point band; Apple documents
  that charging resumes after a drop of more than 5 points) and `NotEngaged`. The menu bar battery icon keeps its
  charging bolt while the state is `PausedForMCL` although `IsCharging` is 0 and no current flows, and System
  Settings › Battery words a limit below 80% as "Charged to 0% Limit" (its slider is relative to 80–100%).
  ChargeGuard goes by the real current and says so: `PowerNote` (popover and dashboard) and the "bolt" FAQ.
- **Applying a changed limit**: PowerUIAgent logs "Reloading defaults" at once when the reload signal arrives, but it
  hands the new limit to powerd at its next battery event (a percentage change or a plug event): five minutes after
  the write on a 20 W charger. `MacOSLimitManager` therefore keeps a written limit "pending" for `verifyTimeout`
  (15 minutes) before it is a problem, looks at it every evaluation for the first minute and then every 30 seconds
  (each look runs `pmset`), and sends the reload signal once more after 20 seconds.
- **Is a charger attached** (`BatterySnapshotParser.adapterPhysicallyConnected`): macOS's flags and adapter
  description, then the live SMC readings (AC-W, PDTR, VD0R). The registry's power telemetry counts only
  without VD0R: it lagged a pulled cable by up to a minute (2026-11-30).
- **Plug events and the adapter key**: with the cable out (or just moved) the SMC reports CHIE as off whatever
  ChargeGuard wrote. `HelperEngine.adapterIsSettled` (an adapter is connected and was not plugged or unplugged in the
  last 30 seconds) is passed to `HardwareActuator.apply(adapterSettled:)`, which then neither attributes the read to
  another program (no ten-minute "AlDente changed it" warning) nor reports a read-back mismatch; the value stays
  unknown and is written again on the next pass. The charging key is not affected. That window misses
  what happens a moment later: observed 2026-11-24 to 28, CHIE read off about a second after a replug
  or a wake (and 47 s after a plug-in) while the helper had not seen the cable move. So, unless AlDente
  is running, one such moment is only logged: a read-back mismatch of the adapter key is reported when
  it is still there `ConflictTracker.episodeGap` (5 s) later, and "another program changed it" once it
  happened on three separate occasions in ten minutes (worded as "another battery tool, or a loose or
  faulty charger or cable").
- **Any charger**: the limit is held the same way with every adapter. What differs is what it delivers: the
  battery helps whenever the Mac uses more (a 20 W adapter with a 36–45 W load; seen as −30 W from the battery
  while 1.3.4 said "Resting … the Mac runs on adapter power"). No software setting prevents it; `PowerNote` names
  short spells the rating explains, and `AdapterShortfallRule` (above) the lasting ones. macOS's internal
  adapter "Description" ("pd charger") is not shown as a name: unnamed chargers read "65 W adapter".
- **No fallback** (`MacOSCharging`, 1.3.6): ChargeGuard never switches the Mac to battery power by itself while
  Bypass is on — no adapter-mode band, no automatic discharge, no heat pause. A battery still charging at
  `limit + 2` is reported ("Charging past L% … macOS isn't holding the limit right now", mode `.charging`,
  adapter on) and nothing is cut; Settings › Bypass off holds the limit by switching to battery power again.
  Up to 1.3.4 a safety net did cut the adapter there; it turned macOS's recalibration charge into a loop
  (cut at limit + 2, drain a band, reconnect, macOS charges again), shown as "Sailing".
- **Recalibration charge** (observed 2026-11-29): when an adapter was plugged in, two weeks after the last full
  charge, powerd logged "HandleBatteryDataUpdate AC change detected … Last DOD0 change 3.1 days ago — charge to
  full … ChargeToFull Enabled", suspended the SOC limit policy ("mitigation active") and PowerUIAgent reported
  `ChargingUpForGauging`; the 65 W adapter charged past the 55% limit at 54 W. While it lasts, the Darwin
  notification `com.apple.system.powersources.chargingtofulloverride` carries a non-zero state (readable by
  anyone). `ChargeToFullOverride` reads it into `BatteryReading.macOSChargingToFull` and the helper re-evaluates
  when it changes. The engine then says "macOS is charging to 100% to recalibrate the battery — L% applies again
  afterwards" (adapter on, no "limit reached" event, no keep-awake past the limit, no resting clock), and
  `MacOSLimitManager` does not count a limit macOS doesn't list as overdue. The trigger is the age of the
  gauge's last rest measurement, not the adapter: powerd's `batterygauging` policy looks hourly and at every
  AC change and asks for the charge once "Last DOD0 change" is 3 days old (logged on battery too; it took
  effect at the next plug-in). At a 55% limit the measurement was renewed on 11-20, 11-23, 11-24 and 11-26,
  and not by the long rests of 11-28/29.
  **How it ends** (seen 2026-11-29/30): the charge finished at 20:24; the gauge re-measured itself at rest at
  100% between 01:06 and 02:06; macOS did not notice, because its policy runs only at AC changes and in a
  check about every 12 hours (last at 00:06). Unplugging at 07:21 ran it: "Charge To Full Request: 0 …
  HandleBatteryDataUpdate ChargeToFull Disabled". A software adapter cut (CHIE) is an AC change to powerd
  too. `PowerNote` suggests the replug while the full charge only waits.
- **Skip macOS's full charges** (`config.skipMacOSFullCharges`, off by default; `GaugeCheckManager`, 1.4.0):
  powerd's rules (read from `/System/Library/CoreServices/powerd.bundle/powerd`, macOS 27.2) ask for a full
  charge when the last rest measurement ("DOD0") is 3 days old, when the capacity estimate ("Qmax") is 14
  days old, and when the battery has not been full for 21 days. The first two accept stand-in dates from
  powerd's own preference domain `com.apple.powerd.batterygauging` (`testDOD0UpdateDate`,
  `testQmaxUpdateDate`), read only when powerd starts; the helper stores 1 January 2100 as root while the
  switch is on (with charge control on and a limit below 100%), remembers when it changed it
  (`full-charge-setting.json`, for "restart your Mac"), and removes it when the switch goes off or on
  uninstall (`restore-defaults --macos-limit`). The 21-day rule has no stand-in. Undocumented: confirm with
  powerd's log line "(Test) Last DOD0 change … too recent" after a restart.
- **Wanted limit** (`MacOSLimitPolicy.wanted`): the charge limit; 100 while Top Up or calibration run; nil
  when Bypass ends. The user's own stored limit is remembered once in `macos-limit.json` (support dir) and
  put back when Bypass ends, on `resetDefaults`, and by `chargeguard restore-defaults --macos-limit` (the
  uninstaller only: a helper update, restart or stop leaves macOS's limit in place so the battery keeps
  being held; the installer's `restore-defaults` must not pass the flag). A leftover ChargeGuard 1.2 note
  (`~/Library/Application Support/ChargeGuard/native-limit.json`, when the app set the limit) is adopted once.
- `EvaluationContext.systemChargeLimit` and the Top Up / calibration rejection ignore a macOS limit that
  equals ChargeGuard's own limit while bypass is active (it is ours). Nothing is changed while the Mac
  sleeps; dry-run only logs.

## Helper daemon (HelperKit)
- Runs as root via LaunchDaemon `com.chargeguard.helper` (RunAtLoad, KeepAlive), binary at
  `CGConstants.helperInstallPath`, args `--daemon`.
- Loads config.json/state.json from `CGConstants.supportDirectory` (create 0755 dir; files 0644;
  atomic writes). Corrupt files → defaults (keep a .bak).
- Main loop on a serial DispatchQueue: evaluate every 10 s, immediately on power-source change
  (BatteryKit.PowerSourceMonitor), on wake, on config/command. Also runs due schedules each
  evaluation (timer aligned to check at least every 30 s).
- Startup: the SMC is opened and the control keys probed with up to 5 attempts 1 s apart while
  AppleSMC cannot be opened or a key lookup fails transiently (`SMCStartup`); absent keys and
  firmware placeholders are definite. Capabilities are then fixed for the process lifetime and
  logged with model, firmware (`system-firmware-version`), OS and key formats. A key counts only
  with the exact size/type and the writable bit (`ControlKeySpec`); otherwise
  `capabilities.unsupportedReason` explains why. The first evaluation is forced.
- Actuation (`HardwareActuator`): only write when the decided value differs from what was
  applied (or on first run / after wake / `reapply` → force write). Every write is read back; a
  mismatch counts as a failed write (value marked unknown, error in `lastError`, retried next
  pass). Order: re-enable the adapter first; when a discharge starts, inhibit charging first
  and cut the adapter last. Non-forced passes also READ CHTE and CHIE (and ACLC while a custom
  colour is applied): a value that differs from what was applied was changed by another
  program; it is logged, corrected and recorded (`ConflictTracker`, `lastError` "Another
  program changed the … setting", naming AlDente while it runs; clears after 10 quiet
  minutes; for the adapter key see "Plug events" above). After disagreements on 3 separate occasions
  in 10 min a key is re-applied at most every 5 min — except
  re-enabling the adapter, which is never postponed. Differences found around sleep are
  corrected without blame. Status reports the live read-back values. LED: only write when
  ledMode != .system or when switching back to system (write `.system` once); on
  startup/reapply/reset, or while the owner is unknown, a colour ChargeGuard did not set is
  handed back (0x00) once.
- A discharge or calibration that ChargeCore ended by itself (`.dischargeStalled`, an
  evaluation's `.calibrationCancelled`) is shown in `lastError` for 1 h, or until a new
  discharge/calibration starts.
- Power assertions: IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep)
  while decision.preventIdleSleep; release otherwise.
- Sleep: IORegisterForSystemPower. On kIOMessageCanSystemSleep → IOAllowPowerChange. On
  kIOMessageSystemWillSleep → FIRST `ensureAdapterEnabled` (read, then write + read back with
  short pauses for up to 5 s), then apply `sleepDecision` synchronously (writes), persist, then
  IOAllowPowerChange. Sleep phase awake / asleep / darkWake: between WillSleep and the wake,
  and during a maintenance dark wake (IOPMrootDomain "System Capabilities" without the
  graphics bit 0x02), every evaluation uses the sleep decision with the adapter on and no
  power assertion. A full wake (kIOMessageSystemHasPoweredOn, or a dark wake promoted to full,
  noticed by timer polling; fallback after 6 evaluations without a wake notification) forces
  re-apply + evaluate; going back to sleep from a dark wake writes only differences.
- Low Power Mode: managed per power source. When the target differs from the current
  per-source values (`pmset -g custom`, read-only) run `/usr/bin/pmset -b|-c lowpowermode 0|1`
  only for the profiles that differ (`-a` when both get the same value). Before the first
  change the user's own values are saved to `lowpowermode-baseline.json`; they are restored
  when the policy becomes unmanaged, on reset, and when the helper stops. Only when policy !=
  unmanaged. Never in dry-run. LPM is independent of the charge-control master switch.
- History: append a `HistorySample.csvLine` every 120 s to history.csv (if historyEnabled);
  trim to the last 14 days on startup and once a day. Health log: once per day append
  `date,cycleCount,maxCapacitymAh,designCapacitymAh,healthPercent` to health.csv.
- IPC server: AF_UNIX socket at `CGConstants.socketPath`, unlink stale socket at start, chmod
  0666, accept on a background queue, per-connection read with 5 s timeout and size limit, one
  request → one response → close. The response is written non-blocking with poll() against
  one overall deadline (a slow reader cannot hold a slot). Slots are reserved for privileged
  peers (root/admin, cached 60 s), unprivileged peers are capped at 4 connections per uid, and
  a FIFO waiting list is answered "busy" after the timeout. ping/getStatus are served from a
  lock-protected status snapshot (never wait for the control queue); getHistory runs on a
  separate serial queue with a parsed-samples cache keyed by dev/inode/size/mtime. Peer check via getpeereid(): reads (ping/getStatus/getHistory)
  allowed for anyone; mutating requests (setConfig/command/resetDefaults) require uid 0 or
  membership in group `admin` (use getgrouplist / mbr_check_membership). Respond
  `HelperResponse.failure("…")` on errors. Reject protocolVersion > ours.
- Status: build `HelperStatus` after each evaluation (mode, message, applied values, reading,
  capabilities, config, state, lastError, dryRun, sleepPrevented, lowPowerModeEnabled).
- Signals: SIGTERM/SIGINT/SIGHUP via DispatchSourceSignal (on the control queue) →
  restoreDefaults (adapter, then charging, each verified and retried for up to 5 s), restore
  the user's Low Power Mode values, release assertions, remove socket. Exit 0, or 1 (logged
  loudly) when the defaults could not be confirmed. A stop before the first evaluation still
  restores (idempotent; a crashed predecessor may have left the adapter off). Worst case the
  control queue is busy with a pmset call (10 s timeout + 2 s) first — within ExitTimeOut 30.
- Logging: timestamped lines to stderr (launchd redirects to helper.log) — events, writes,
  errors; verbose mode logs every evaluation. Keep it terse. IPC warnings are rate-limited
  per uid (5 per minute, then one "suppressed N" line). The helper rotates helper.log itself at
  10 MB keeping 3 old files (checked every 60 s, only when stderr is that file).
- Time zone: the schedule calendar is built on every use; the com.apple.system.timezone
  notification resets the system time zone and the logger's formatter.
- `--dry-run` uses ChargingHardware(dryRun: true) — reads real SMC/battery, logs intended writes.
- `--run-seconds N` exits after N seconds (for tests).

## App (ChargeGuardUI + ChargeGuardApp)
- Menu bar app with optional Dock icon (NSApp.setActivationPolicy .regular / .accessory).
- NSStatusItem with custom-rendered icon (StatusIconRenderer): battery outline with fill level,
  overlay glyph for mode (bolt charging, pause at limit, minus discharging, flame heat, sailboat
  sailing), optional "78%" text, optional power/temperature/time text. Template image when
  monochrome. Click → NSPopover with `PopoverView`; right-click → menu (Open ChargeGuard, Top
  Up, Discharge, Pause/Resume, "Charge Limit ▸" presets submenu, "Hold at X%", Quit).
- The popover over another app's full-screen Space (1.3.5): with the Dock icon on ChargeGuard is a
  regular app, and macOS keeps a regular app's windows on desktop Spaces. The popover's window
  (collection behaviour `ignoresCycle` only) therefore "opened" on a desktop Space while a full-screen
  app was in front, and the click on the menu bar icon seemed to do nothing. `PopoverSpaces` adds
  `.canJoinAllSpaces` + `.fullScreenAuxiliary` to the popover window in `popoverWillShow` (and again
  right after `show`). Both flags are needed, and they must be set before the window is ordered in.
  Measured with a full-screen test app and a real click on the menu bar icon (CGEvent, menu bar
  revealed first): old code → no popover window on the full-screen Space; with the flags → the
  popover shows at once, stays up when the pointer leaves the menu bar, closes on the next click;
  the same with the Dock icon off, and with a ChargeGuard window open on the desktop (activating the
  app does not switch Spaces). The main window is different: it still opens on a desktop Space, so
  "Open ChargeGuard" from the popover takes you out of the full-screen app. That is how any regular
  app behaves.
- PopoverView: like a compact control center: "Limit: 80%" pill, Discharge (−) and Top Up (+)
  pill buttons (active state highlighted while running), dashboard button (opens main window),
  limit slider 20…100 (step 1, commits on release), preset chips, status line (mode colour dot +
  message), battery details row (percent, time remaining, power W), temperature row, optional
  health row and adapter section (watts, amps, volts), busiest apps, optional sailing/heat
  toggles; banners for helper missing or AlDente conflict. All rows controlled by
  AppPreferences popover* flags.
- Live values (1.4.1, `AppModel+Live`): AppleSmartBattery's registry only changes about every
  60 s (watch its `UpdateTime`), so polling it faster shows nothing new. While the popover is
  open the app reads the SMC sensors every second (`LivePower`) and every 2 s compares the CPU
  and GPU time each process has used (`AppUsageSampler`; CPU, GPU or both, only what is shown).
  CPU: the user's own processes through `proc_pid_rusage`, and only the PIDs the kernel refuses
  through `ps`, which is setuid (`ProcessCPUTimes`). GPU: `AppUsage` of the accelerator's user
  clients in the I/O registry (`ProcessGPUTimes`). The loop is cancelled when the popover
  closes. The helper is not involved and still decides from `BatteryReader.snapshot()`.
- Keeping it cheap: changes below the shown precision are not published, and the numbers that
  change every second are painted by `LivePaintedView`s that follow the model themselves
  (`LivePainting.swift`): a changed SwiftUI `Text` re-measures the popover and is redrawn
  through Metal. Two traps found on the way: a model value read inside `updateNSView` makes
  SwiftUI follow it after all, and a bitmap not in the display's colour space is rendered a
  second time by Core Animation. Nothing uses `Text(_, style: .relative)` (it redraws its window
  every second). Measure with `ui-snapshots --live-bench` in a release build and compare
  instructions, not CPU percent, which varies with core and clock: 54 M/s for the first
  version (CPU list only), 13 M/s now with CPU and GPU, 9 M/s with CPU only (M5).
- Main window (≈ 900×680, min 760×560): NavigationSplitView; sidebar like: Dashboard; section
  "Battery Care": Charge Control, Sleep Behavior, Energy Use; "Automations": Schedule,
  Shortcuts; "Appearance": Popover, Menubar, Other. Sidebar bottom bar: power button (master
  enable toggle, coloured when on), help (?), settings (gear). NO paywall, NO "Pro" anywhere —
  every feature is free. Footer of Settings: "ChargeGuard <CGConstants.appVersion> — free & open".
- Pages (content summary):
  - Dashboard: big battery ring/gauge with %, mode chip + message, limit indicator; stat tiles
    (health %, cycle count / design cycles, temperature, power flow adapter→system→battery,
    time remaining, voltage/current, capacity mAh, adapter name/W); history chart (Swift
    Charts) with 6h/24h/7d picker (percent line + charging shading; temperature/power toggle);
    cell voltages; helper status card.
  - Charge Control: Charge Limit (number field + slider + stepper), Automatic Discharge toggle,
    Sailing Mode toggle + range stepper + explanation card, Heat Protection toggle + max temp
    stepper + explanation card, Use Hardware Percentage toggle, Calibration Mode section (steps
    diagram: Charge to 100% → Discharge to 10% → Charge to 100% → Hold 1h → Discharge to limit,
    live progress when active, Start/Cancel button, "Last Calibration: …"), Pause Charging
    (30m/1h/2h/until resumed) + Resume.
  - Sleep Behavior: picker for SleepBehavior with explanation note; "Show Advanced Settings"
    disclosure: prevent sleep during discharge / calibration / top up toggles, LED off while
    sleeping.
  - Energy Use: Low Power Mode picker (+ threshold stepper when below-threshold), Background
    Dashboard Updates toggle + refresh interval, Apps Using Significant Energy list with
    threshold picker, refresh button, app icons, "Quit" button per app (NSRunningApplication
    terminate — only for regular apps, with confirmation).
  - Schedule: list of ScheduleEntry rows (toggle, time, days chips S M T W T F S, action +
    value), add/edit sheet, delete, duplicate; explanation that schedules run in the helper even
    when the app is closed.
  - Shortcuts: explains three ways: (1) Shortcuts app actions (App Intents: Set Charge Limit,
    Top Up, Discharge, Stop, Enable/Disable Charge Control, Get Battery Status), (2) URL scheme
    `chargeguard://limit/80`, `chargeguard://topup`, `chargeguard://discharge`,
    `chargeguard://stop`, `chargeguard://enable`, `chargeguard://disable`,
    `chargeguard://pause/60`, `chargeguard://resume`, `chargeguard://calibrate`,
    `chargeguard://open/<page>` (copy buttons), (3) CLI `chargeguard` (status, limit N, topup,
    discharge, stop, pause N, resume, enable, disable, calibrate, led <mode>, history, smc).
  - Popover: toggles for every popover* pref + preset editor (edit list of 3–6 values) + live
    preview of PopoverView.
  - Menubar: style picker (with rendered previews), toggles for glyph/power/temp/time/colourful,
    live preview. The menu bar follows the Other page's "Show Hardware Percentage" (a row points
    there); Charge Control has "Decide Using Hardware Percentage".
  - Other: Hardware Battery Percentage toggle (display), Show Dock Icon, Reduce Transparency,
    Appearance Mode (System/Light/Dark circles), MagSafe LED card (LED Setting picker:
    System/Always Off/Always On(charge-aware); Indicate Charge Limit; Blink Orange during
    Discharge; Off while sleeping), Notifications card (toggles).
  - Settings (gear): Quick Action grid (Onboarding, Save Debug File, Reset Settings, Remove
    Helper/Uninstall [red]), Helper card (status, version, Install/Reinstall/Update button,
    AlDente conflict warning with explanation), License card ("All features are free"), About
    (version, What's New sheet), Other (Launch at Login toggle).
  - Help: FAQ (how limits work, why ~1% overshoot, Optimized Battery Charging should be turned
    off in System Settings > Battery, discharge needs MagSafe/USB-C power connected, lid-closed
    caveats, calibration), troubleshooting, log file locations.
- Onboarding sheet (first launch): welcome → how it works → install helper (password prompt)
  → recommended settings (limit 80%, sleep behaviour) → done. Also warns if AlDente is
  installed or running ("quit AlDente and disable its helper to avoid conflicts").
- Notifications (UNUserNotificationCenter) on status transitions: limit reached, top up done,
  discharge done, heat protection, calibration step/finish, helper not reachable — per prefs.
- URL scheme handling (`chargeguard://…`) via NSAppleEventManager kAEGetURL.
- App Intents (AppIntents framework) in ChargeGuardUI or ChargeGuardApp.
- Launch at login: SMAppService.mainApp.register()/unregister(); fall back to a LaunchAgent
  plist in ~/Library/LaunchAgents only if SMAppService throws.
- Helper install/uninstall (`PrivilegedScriptRunner`, `BundleIntegrity`): get the running app's
  cdhash (csops CS_OPS_CDHASH) and check the bundle statically (strict + nested). Warn before
  the password prompt when the bundle, key files or a parent dir is writable by a non-root
  user. The `do shell script … with administrator privileges` command ditto's the whole bundle
  into a root-only mktemp dir (/private/tmp/chargeguard-run.XXXXXX), verifies it with
  `codesign --verify --deep --strict --arch <running> -R='cdhash H"…"'` (exit 4 on mismatch)
  and runs `/bin/bash` on the staged script (install: with the staged bundle as argument;
  uninstall: no argument, the script uses its own staged bundle's CLI). Exit 3 from the
  installer means "installed, still starting": keep waiting up to 30 s; otherwise poll the
  socket for up to 10 s. "Remove Helper & Data" uninstalls, reads CHTE/CHIE back read-only, and
  runs `--purge` only when charging and the adapter read as enabled.
- Notes: a banner/note while `status.reading.systemChargeLimit < 100` (popover, Dashboard and
  Settings helper cards); `capabilities.unsupportedReason` in the Settings Helper card.
- Debug file: JSON with app version, prefs, helper status, capabilities, battery snapshot,
  BatteryReader.rawProperties (stringified), last 200 lines of helper log, SMC charging keys.

## Bundle layout (scripts/build_app.sh)
```
build/ChargeGuard.app/Contents/
  Info.plist            (CFBundleIdentifier com.chargeguard.app, CFBundleExecutable ChargeGuard,
                         LSMinimumSystemVersion 14.0, CFBundleURLTypes chargeguard,
                         NSHumanReadableCopyright, LSApplicationCategoryType utilities)
  MacOS/ChargeGuard     (from .build/release/ChargeGuardApp)
  Resources/chargeguard-helper, Resources/chargeguard (CLI),
  Resources/install-helper.sh, Resources/uninstall-helper.sh,
  Resources/com.chargeguard.helper.plist (reference copy), Resources/AppIcon.icns
```
Ad-hoc codesign, inner binaries first with their own identifiers; the helper and CLI with
`--options runtime` (hardened runtime, no DYLD_* injection into root processes).

LaunchDaemon: Label, ProgramArguments [helper, --daemon], RunAtLoad, KeepAlive,
ThrottleInterval 5, ExitTimeOut 30 (launchd's default is 5 s before SIGKILL, and a SIGKILL skips
the SIGTERM restore), StandardOut/ErrorPath helper.log. install-helper.sh writes this plist
itself from fixed content; Resources/com.chargeguard.helper.plist must stay identical
(Tests/PackagingTests checks it).

install-helper.sh (run as root): validate the bundle (signed helper + CLI identifiers) → stage
root-owned copies → if loaded: `launchctl bootout`, then wait until `launchctl print` fails
(UNLOAD_TIMEOUT 40 s > ExitTimeOut); still loaded → fail before touching any file →
`chargeguard restore-defaults` (staged CLI; a failure here is only a note) → copy helper →
/Library/PrivilegedHelperTools/com.chargeguard.helper (root:wheel 755), CLI →
/usr/local/bin/chargeguard (unless a foreign file), plist → /Library/LaunchDaemons (root:wheel
644), mkdir support/log dirs, move helper.log > 5 MB to helper.log.1 → `launchctl enable`,
`launchctl bootstrap system <plist>` (RunAtLoad starts it; NO kickstart -k) with one retry after
waiting for unload → wait until `chargeguard status` succeeds (START_TIMEOUT 15 s, else exit 3).
If anything fails after the old job was booted out and before the new one is loaded, an EXIT
trap bootstraps the installed plist again, or failing that runs `restore-defaults`. Prints a
warning if AlDente's helper plist exists.

uninstall-helper.sh [--purge] [--force] [app]: find the restore tool (the CLI in the given app,
the bundle the script is in, or /usr/local/bin/chargeguard; staged and signature-checked) →
bootout + wait until unloaded (fail, keep everything, if it stays loaded) →
`chargeguard restore-defaults`. It runs whether or not the job was loaded, so a crashed or
SIGKILLed helper is covered. If it does not exit 0, remove nothing, bootstrap the helper again
if it was loaded, and exit 1, unless --force. → remove files, keep or remove the support/log dirs
based on `--purge`. The final message depends on the verified read-back.

`chargeguard restore-defaults [--check]` (CLI, the only CLI path that writes SMC keys): refuses
(exit 4) if the helper answers a ping. Opens a fresh SMC connection (5 attempts). For each of
CHIE, CH0I, CHTE, CH0B, CH0C, ACLC that exists: read; if not all-zero and running as root, write
zeros of the key's size and read back, up to 5 attempts 1 s apart. Exit 0 iff every adapter and
charging key reads back as zero. ACLC is best effort (macOS may report its own colour there).
It never writes without root or with --check.

## Testing commands
- `swift build` (debug), `swift test`, `swift build -c release`.
- `Tests/ChargeGuardUITests` runs `UISelfTest.run()` (also `ui-snapshots --selftest`) plus
  small AppModel checks on preview models; `ui-snapshots --sync-e2e <helper>` is the dry-run
  config-sync end-to-end check.
- `Tests/PackagingTests` runs install-helper.sh / uninstall-helper.sh against a fake root in a
  temp dir (all system paths and launchctl/codesign/install/id rewritten to sandbox stubs; a
  guard fails the test if any line still names a real system path), plus the restore logic
  against a fake SMC. They never need or use root.
- `chargeguard restore-defaults --check` is read-only and safe to run anywhere. Never run
  `restore-defaults` without `--check` as root on a development Mac (it writes SMC keys).
- Use a private scratch path per agent if building concurrently: `--scratch-path .build-<name>`.
- UI snapshots: `.build/debug/ui-snapshots <dir> [filter]` then view PNGs with the Read tool.
- Dry-run helper as user:
  `D=$(mktemp -d); CHARGEGUARD_SOCKET=$D/s.sock CHARGEGUARD_SUPPORT_DIR=$D CHARGEGUARD_LOG_DIR=$D .build/debug/chargeguard-helper --dry-run --verbose --run-seconds 20`
  and in parallel `CHARGEGUARD_SOCKET=$D/s.sock .build/debug/chargeguard status`.

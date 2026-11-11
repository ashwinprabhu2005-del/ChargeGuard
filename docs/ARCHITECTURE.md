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
- AlDente (another tool) is installed with an on-demand root helper
  (`/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist`). Two tools writing the
  same SMC keys will fight. We only DETECT and WARN; we never modify/remove it.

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
2. `capabilities.chargingScheme == .none` → mode `.unsupported`, everything enabled.
3. Calibration active → per-step behaviour (below).
4. Top Up active → charging enabled, adapter enabled, mode `.topUp` (or `.full` when
   fullyCharged/p>=100). Top Up ends (event `.topUpFinished`) when the adapter goes from plugged →
   unplugged (detected with `state.wasPluggedIn`) — NOT when reaching 100% (otherwise automatic
   discharge would immediately drain it). Heat protection still applies during Top Up.
5. Discharge active (manual or automatic) → if `!capabilities.supportsDischarge` end it.
   Target = max(L, dischargeFloor). If p > target: adapter disabled, charging disabled, mode
   `.discharging`, preventIdleSleep = config.preventSleepDuringDischarge. If p <= target: end
   discharge (event `.dischargeFinished`), fall through to normal logic this same evaluation.
6. Paused (`pauseChargingUntil > now`) → charging disabled, mode `.paused`. When expired, clear
   it and emit `.pauseEnded`.
7. Not plugged in → mode `.onBattery`; keep charging "enabled" (no point inhibiting), adapter
   enabled; reset sailingHold if p < sailing lower bound. (Do not touch holds otherwise.)
8. Heat protection: if `config.heatProtection` and temp >= maxTemperatureC → heatHold = true;
   while heatHold, charging disabled, mode `.heatProtection`; heatHold clears when
   temp <= maxTemperatureC - 2 (hysteresis). Emit start/end events.
9. Limit logic (L < 100):
   - If automaticDischarge && supportsDischarge && p >= L + 2 → start automatic discharge
     (dischargeActive = true, dischargeIsAutomatic = true), apply rule 5 immediately.
   - If p >= L → charging disabled, mode `.limitReached`; if sailingMode, set sailingHold = true.
     Emit `.limitReached(L)` only on the transition.
   - Else if sailingMode && sailingHold && p > config.sailingLowerBound → charging disabled,
     mode `.sailing`, message "Sailing — charging resumes at X%".
   - Else → sailingHold = false, charging enabled, mode `.charging`.
   - Debounce: once charging was disabled because of the limit, do not re-enable it until
     `chargingToggleDebounce` seconds have passed since `lastChargingToggleAt` (stay
     `.limitReached`). User commands (setLimit/topUp/enable) bypass the debounce by clearing
     `lastChargingToggleAt`.
10. L == 100 → charging enabled; mode `.full` if fullyCharged else `.charging`.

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
- startTopUp: topUp=true, clear discharge, clear pause, clear debounce. Reject if control off.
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
`sleepDecision`: compute evaluate(); then FORCE adapterEnabled = true (no discharge while
asleep). If the decision was discharging, also force chargingEnabled = false (we are above the
limit). If sleepBehavior == .stopChargingBeforeSleep and control enabled → chargingEnabled =
false. If ledOffWhileSleeping and ledMode != .system → led = .off. preventIdleSleep = false.
Calibration/discharge flags remain set so they resume after wake.

### Schedules
`dueSchedules`: for each enabled entry where (weekdays empty or contains calendar weekday) and
hour/minute match `now` and `lastScheduleFire[id]` is nil or older than 90 s → due; set
lastScheduleFire[id] = now. Prune lastScheduleFire keys of deleted entries.
HelperKit maps ScheduleActionKind → HelperCommand (setLimit uses value, pauseCharging uses value).

### Low Power Mode target
unmanaged → nil; alwaysOff → false; alwaysOn → true; onBatteryOnly → !pluggedIn;
onBatteryBelowThreshold → !pluggedIn && p <= lowPowerThreshold.

## Helper daemon (HelperKit)
- Runs as root via LaunchDaemon `com.chargeguard.helper` (RunAtLoad, KeepAlive), binary at
  `CGConstants.helperInstallPath`, args `--daemon`.
- Loads config.json/state.json from `CGConstants.supportDirectory` (create 0755 dir; files 0644;
  atomic writes). Corrupt files → defaults (keep a .bak).
- Main loop on a serial DispatchQueue: evaluate every 10 s, immediately on power-source change
  (BatteryKit.PowerSourceMonitor), on wake, on config/command. Also runs due schedules each
  evaluation (timer aligned to check at least every 30 s).
- Actuation: only write when the decided value differs from what was applied (or on first run /
  after wake / `reapply` → force write). After writing, read back and log mismatches. On write
  error set `lastError` and retry next tick. LED: only write when ledMode != .system or when
  switching back to system (write `.system` once).
- Power assertions: IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep)
  while decision.preventIdleSleep; release otherwise.
- Sleep: IORegisterForSystemPower. On kIOMessageCanSystemSleep → IOAllowPowerChange. On
  kIOMessageSystemWillSleep → apply `sleepDecision` synchronously (writes), then
  IOAllowPowerChange. On kIOMessageSystemHasPoweredOn → force re-apply + evaluate.
- Low Power Mode: when the target differs from current (`ProcessInfo.isLowPowerModeEnabled` or
  `pmset -g` parse) run `/usr/bin/pmset -a lowpowermode 0|1` (onBatteryOnly may use `-b 1 -c 0`
  once). Only when policy != unmanaged. Never in dry-run.
- History: append a `HistorySample.csvLine` every 120 s to history.csv (if historyEnabled);
  trim to the last 14 days on startup and once a day. Health log: once per day append
  `date,cycleCount,maxCapacitymAh,designCapacitymAh,healthPercent` to health.csv.
- IPC server: AF_UNIX socket at `CGConstants.socketPath`, unlink stale socket at start, chmod
  0666, accept on a background queue, per-connection read with 5 s timeout and size limit, one
  request → one response → close. Peer check via getpeereid(): reads (ping/getStatus/getHistory)
  allowed for anyone; mutating requests (setConfig/command/resetDefaults) require uid 0 or
  membership in group `admin` (use getgrouplist / mbr_check_membership). Respond
  `HelperResponse.failure("…")` on errors. Reject protocolVersion > ours.
- Status: build `HelperStatus` after each evaluation (mode, message, applied values, reading,
  capabilities, config, state, lastError, dryRun, sleepPrevented, lowPowerModeEnabled).
- Signals: SIGTERM/SIGINT/SIGHUP via DispatchSourceSignal → restoreDefaults, release
  assertions, remove socket, exit 0.
- Logging: timestamped lines to stderr (launchd redirects to helper.log) — events, writes,
  errors; verbose mode logs every evaluation. Keep it terse.
- `--dry-run` uses ChargingHardware(dryRun: true) — reads real SMC/battery, logs intended writes.
- `--run-seconds N` exits after N seconds (for tests).

## App (ChargeGuardUI + ChargeGuardApp)
- Menu bar app with optional Dock icon (NSApp.setActivationPolicy .regular / .accessory).
- NSStatusItem with custom-rendered icon (StatusIconRenderer): battery outline with fill level,
  overlay glyph for mode (bolt charging, pause at limit, minus discharging, flame heat, sailboat
  sailing), optional "78%" text, optional power/temperature/time text. Template image when
  monochrome. Click → NSPopover with `PopoverView`; right-click → menu (Open ChargeGuard, Top
  Up, Discharge, Pause/Resume, Quit).
- PopoverView: like a compact control center: "Limit: 80%" pill, Discharge (−) and Top Up (+)
  pill buttons (active state highlighted while running), dashboard button (opens main window),
  limit slider 20…100 (step 1, commits on release), preset chips, status line (mode colour dot +
  message), battery details row (percent, time remaining, power W, temperature, adapter W),
  optional health/adapter rows, optional sailing/heat toggles; banners for helper missing or
  AlDente conflict. All rows controlled by AppPreferences popover* flags.
- Main window (≈ 900×680, min 760×560): NavigationSplitView; sidebar like: Dashboard; section
  "Battery Care": Charge Control, Sleep Behavior, Energy Use; "Automations": Schedule,
  Shortcuts; "Appearance": Popover, Menubar, Other. Sidebar bottom bar: power button (master
  enable toggle, coloured when on), help (?), settings (gear). NO paywall, NO "Pro" anywhere —
  every feature is free. Footer of Settings: "ChargeGuard 1.0 — free & open".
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
  - Menubar: style picker (with rendered previews), toggles for glyph/power/temp/time/colourful/
    hardware percent, live preview.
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
  → recommended settings (limit 80%, sleep behaviour) → done. Also warns if AlDente's helper is
  present ("quit AlDente and disable its helper to avoid conflicts").
- Notifications (UNUserNotificationCenter) on status transitions: limit reached, top up done,
  discharge done, heat protection, calibration step/finish, helper not reachable — per prefs.
- URL scheme handling (`chargeguard://…`) via NSAppleEventManager kAEGetURL.
- App Intents (AppIntents framework) in ChargeGuardUI or ChargeGuardApp.
- Launch at login: SMAppService.mainApp.register()/unregister(); fall back to a LaunchAgent
  plist in ~/Library/LaunchAgents only if SMAppService throws.
- Helper install: `NSAppleScript("do shell script \"'<bundle>/Contents/Resources/install-helper.sh' '<bundle path>'\" with administrator privileges")`.
  Uninstall: same with `uninstall-helper.sh`. After install, poll the socket for up to 10 s
  (the script itself already waits until the helper answers a status request).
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

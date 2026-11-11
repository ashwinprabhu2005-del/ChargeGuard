# ChargeGuard User Guide

ChargeGuard limits how far your Mac's battery charges and gives you tools to manage it:
top up, discharge, sailing, heat protection, calibration, sleep handling, MagSafe LED control,
Low Power Mode management, schedules, history and automation. Every feature is free.

Contents

1. [How ChargeGuard is put together](#1-how-chargeguard-is-put-together)
2. [Requirements](#2-requirements)
3. [Installing](#3-installing)
4. [Recommended first steps](#4-recommended-first-steps)
5. [Features in detail](#5-features-in-detail)
6. [Command-line tool](#6-command-line-tool)
7. [URL scheme](#7-url-scheme)
8. [Shortcuts](#8-shortcuts)
9. [Safety design](#9-safety-design)
10. [Uninstalling](#10-uninstalling)
11. [Troubleshooting](#11-troubleshooting)
12. [File locations](#12-file-locations)
13. [Building from source](#13-building-from-source)

---

## 1. How ChargeGuard is put together

ChargeGuard has three parts:

| Part | Runs as | Job |
|---|---|---|
| **ChargeGuard.app** | you | Menu bar icon, popover and main window. Shows battery data, edits settings, installs the helper. |
| **Helper** (`com.chargeguard.helper`) | root, started by launchd | Decides every few seconds whether the battery may charge, and switches charging, the adapter input and the MagSafe LED accordingly. Runs schedules and records history. |
| **`chargeguard` CLI** | you | Command-line access to the same controls, for scripts and terminals. |

The Mac's charging hardware is controlled through the System Management Controller (SMC).
Changing SMC values needs root privileges, which is why the helper exists. The app and CLI
never write to the SMC; they send requests to the helper over a local socket.

The helper keeps working when the app is closed, and it starts automatically at boot. Your
limit is enforced even if you never open the app again.

## 2. Requirements

- A Mac with Apple silicon (M1 or later) with a built-in battery. Desktop Macs have nothing to
  manage.
- macOS 14 Sonoma or later.
- An administrator account to install the helper (once) and to change settings.

ChargeGuard detects at startup which charging controls your Mac's firmware offers. Recent
firmware uses the keys `CHTE` (charging) and `CHIE` (adapter input); older Apple Silicon
firmware uses `CH0B`/`CH0C` and `CH0I`. Each key must also have the expected size and type
and be writable. If no usable set is present, ChargeGuard shows "Unsupported hardware" with the
reason (for example that the firmware turned `CHTE` into an empty placeholder, as is reported
for macOS 26.7 / 27) and leaves charging alone. Run `chargeguard smc` to see what your Mac has.

## 3. Installing

1. Build the app (see [Building from source](#13-building-from-source)) or copy a built
   `ChargeGuard.app` to `/Applications`.
2. Open ChargeGuard. On first launch the setup assistant explains how it works.
3. Choose **Install Helper** and enter your administrator password. macOS shows its standard
   password prompt; ChargeGuard never sees the password.
4. Pick a charge limit (80% is a good everyday choice) and a sleep behaviour.

What the installer does (the script is `Contents/Resources/install-helper.sh` inside the app):

- verifies that the bundle contains the ChargeGuard helper and CLI, signed with the expected
  identifiers;
- stops an older helper if one is running, and waits until launchd has unloaded it (up to 40
  seconds; nothing is changed if it does not stop);
- resets the charging controls to the macOS defaults (`chargeguard restore-defaults`), which
  clears anything a crashed helper left behind;
- copies the helper to `/Library/PrivilegedHelperTools/com.chargeguard.helper` and the CLI to
  `/usr/local/bin/chargeguard` (unless another program already uses that name). It writes the
  LaunchDaemon `/Library/LaunchDaemons/com.chargeguard.helper.plist` itself, with fixed content,
  rather than copying a file from the bundle;
- creates `/Library/Application Support/ChargeGuard` and `/Library/Logs/ChargeGuard`, and moves
  a helper log larger than 5 MB aside to `helper.log.1`;
- starts the helper with `launchctl` and waits until it answers a status request.

If a step fails after the old helper was stopped, the installer starts the installed helper
again. If that is not possible, it leaves the charging controls at the macOS defaults.

After updating ChargeGuard, the app notices when the running helper is older than the one it
contains and offers to update it (the same steps as above).

## 4. Recommended first steps

**Turn off Optimized Battery Charging.** Open System Settings › Battery, click the ⓘ button
next to Battery Health and switch off Optimized Battery Charging. macOS's own schedule
otherwise holds the battery at 80% at times and releases it at others, which works against a
fixed limit and makes ChargeGuard's behaviour hard to follow.

**Leave the macOS Charge Limit at 100%.** macOS 26.4 and later have their own Charge Limit
in System Settings › Battery. ChargeGuard reads it (`pmset -g battlimit`); while it is below
100%, Top Up and calibration are refused because macOS would stop them short of full.

**Run one battery manager at a time.** If AlDente (or another charge limiter) is installed,
quit it and disable or remove its helper. Both tools would write the same SMC controls and keep
overriding each other. ChargeGuard shows a warning when it finds AlDente's helper; it never
changes or removes other software.

**Leave the adapter connected for discharge and calibration.** Forced discharge works by
switching the adapter's input off while it stays physically connected.

## 5. Features in detail

### Charge limit

When the battery reaches the limit, the helper inhibits charging. The Mac keeps running from
the adapter, so the battery simply stays where it is (it may lose a little over hours and is
recharged once it drops below the limit). Set the limit from 20% to 100%; 100% means no limit.

- **Small overshoot.** The battery may end up one percent above the limit. The helper reacts
  to macOS power notifications and checks at least every 10 seconds, and the gauge can tick
  over to the next percent before charging has fully stopped.
- **Displayed vs hardware percentage.** macOS displays a percentage that is scaled and smoothed.
  The battery's own gauge (the "hardware" percentage) usually differs by a few percent. By
  default ChargeGuard follows the displayed value; turn on **Use Hardware Percentage** in
  Charge Control to follow the gauge instead.
- **No flapping.** After charging stops at the limit, it is not re-enabled for a short while,
  so the battery does not toggle on and off around the threshold. Changing the limit, starting
  a top up or re-enabling control takes effect immediately.

### Pause charging

Stops charging for 30 minutes, 1 hour, 2 hours or until you resume. The Mac keeps running
from the adapter. Useful when you want the adapter's full power for work, or to keep the battery
cool.

### Top Up

Charges to 100% once, ignoring the limit — for a long day away from power. Top Up ends when
you unplug the adapter (not when the battery reaches 100%), so the battery stays full until
you leave. Stop it early with **Stop** or `chargeguard stop-topup`. Heat protection still
applies during a top up.

### Discharge

Switches the adapter's input off so the Mac runs from its battery while still plugged in,
until the battery is back at the limit. Then the adapter is switched back on and the limit is
held.

- **Manual:** the − button in the popover, or `chargeguard discharge`.
- **Automatic:** with **Automatic Discharge** on, discharge starts by itself whenever the
  battery is 2% or more above the limit while plugged in (for example after a top up).
- Discharge never goes below 10%, whatever the limit.
- It is suspended while the Mac sleeps (the adapter is switched back on before sleep), and it
  is cancelled when you turn charge control off or the helper stops.
- By default ChargeGuard keeps the Mac from idle-sleeping during a discharge so it can finish;
  this can be changed under Sleep Behavior › Advanced.
- Requires firmware with an adapter-disable control (`CHIE` or `CH0I`).

### Sailing mode

Without sailing, a battery held at 80% is recharged every time it drops below 80% — many tiny
charge cycles. With sailing on, once the limit is reached the battery may drift down by the
sailing range (default 5%, so to 75%) before charging starts again. The Mac still runs from the
adapter the whole time; the battery just isn't topped up constantly.

### Heat protection

Charging pauses while the battery temperature is at or above your maximum (default 35 °C) and
resumes once it has cooled by 2 °C. Heat accelerates battery wear most while charging, so this
is useful in warm rooms or during heavy workloads.

### Calibration

Over time the battery's gauge can drift, so the percentage becomes less accurate. Calibration
runs the battery through a full cycle so the gauge can re-learn its range:

1. Charge to 100%
2. Discharge to 10% (adapter input switched off)
3. Charge to 100%
4. Hold at 100% for one hour
5. Discharge back to your charge limit

Keep the adapter connected; the whole routine usually takes several hours. Progress is shown
in Charge Control and in notifications. Calibration survives helper restarts and reboots, can
be cancelled at any time, and the date of the last completed run is shown. Once every few
months is plenty.

### Sleep behaviour

When the Mac sleeps, the helper cannot react to battery changes until it wakes. Choose what
happens:

- **Continue like before** — the charging state at the moment of sleep is kept. If the Mac
  falls asleep while charging, the battery can go above the limit until it wakes.
- **Stop charging before sleep** — charging is inhibited just before sleep and re-evaluated
  after wake. The limit is never exceeded during sleep.
- **Prevent sleep until limit is reached** — while charging toward the limit, the Mac is kept
  from *idle* sleep, then sleeps normally. Closing the lid still sleeps the Mac.

Under **Show Advanced Settings** you can choose whether to keep the Mac awake during
discharge, calibration and top up, and whether the MagSafe LED turns off during sleep.
Discharge is always paused during sleep regardless of these settings.

### MagSafe LED

On Macs with a MagSafe port:

- **System Default** — macOS controls the LED.
- **Always Off** — the LED stays dark.
- **Always On** (charge-aware) — ChargeGuard sets the colour: orange while charging, green
  once the limit is reached or charging is held (turn **Indicate Charge Limit** off to keep it
  orange), blinking orange during discharge (optional), and optionally off while sleeping.

When charge control is turned off or the helper stops, the LED returns to system control.

### Low Power Mode

ChargeGuard can switch macOS Low Power Mode for you: **Don't manage** (default), **Always Off**,
**Always On**, **On Battery Only**, or **On Battery Below Threshold** (for example below 20%).

### Schedules

Run an action at a set time on chosen weekdays: set a charge limit, top up, discharge, start
calibration, enable or disable charge control, pause charging for a number of minutes, or
resume charging. Schedules are stored and executed by the helper, so they run even when the
app is closed — as long as the Mac is awake at that time. Example: a 7:30 top up on weekdays
and a 60% limit on weekends.

### History and health

The helper records a sample every two minutes (charge, hardware percentage, temperature,
battery power, system power, adapter state, mode) and keeps the last 14 days. The dashboard
charts it over 6 hours, 24 hours or 7 days. Once a day it also logs cycle count and capacity
so you can follow battery health over months. History recording can be turned off.

### Notifications

Optional notifications for: limit reached, top up finished, discharge finished, heat protection
started, calibration steps and completion, and the helper becoming unreachable. Choose which
ones in Appearance › Other.

### Turning charge control off

The power button at the bottom of the sidebar (or `chargeguard disable`) is the master switch.
Off means macOS charges normally: charging and adapter enabled, LED under system control, and
any top up, discharge, calibration or pause cancelled. Your settings are kept.

## 6. Command-line tool

`chargeguard` is installed to `/usr/local/bin` with the helper and is also inside the app at
`ChargeGuard.app/Contents/Resources/chargeguard`. Read-only commands (`battery`, `smc`,
`version`, `help`) work without the helper. Commands that change something need the helper and
an administrator account (the helper checks this; no `sudo` needed).

Add `--json` to any command for machine-readable output. Use `chargeguard help <command>` for
details on one command.

### Information

| Command | Description |
|---|---|
| `chargeguard status` | Mode, status message, battery, charge-control state, settings and helper details. Without a running helper, shows a local battery reading and exits with status 3. |
| `chargeguard battery` | Detailed battery reading: charge, health, cycles, capacity, temperature, voltage, current, power flow, adapter. |
| `chargeguard history [hours] [--csv] [--all]` | Recorded history (default 24 h, up to 336). The table shows up to 48 evenly spaced samples; `--all` shows every one; `--csv` prints the raw samples. Falls back to reading the history file if the helper is not running. |
| `chargeguard schedule list` | Scheduled automations. |
| `chargeguard smc [KEY ...]` | Read-only dump of the charging-related SMC keys (`CHTE CH0B CH0C CHIE CH0I ACLC BRSC TB0T B0AC B0AV`), raw and decoded. Name other four-character keys to read those instead. |
| `chargeguard version` | CLI and helper versions. |
| `chargeguard restore-defaults [--check]` | Recovery: set charging, the adapter input and the MagSafe LED back to the macOS defaults and read them back. It needs root (`sudo`), works without the helper and refuses while the helper is running. `--check` only reads. See [Uninstalling](#10-uninstalling). |

### Charging

| Command | Description |
|---|---|
| `chargeguard limit [20-100]` | Set the charge limit (no value: print it). |
| `chargeguard topup` / `stop-topup` | Start or stop a top up to 100%. |
| `chargeguard discharge` | Discharge to the limit (adapter stays connected). |
| `chargeguard stop` | Stop both discharge and top up. |
| `chargeguard pause [minutes]` | Pause charging (default 60; 1–1440; `90m` and `2h` also work). |
| `chargeguard resume` | Resume charging after a pause. |
| `chargeguard enable` / `disable` | Turn charge control on or off. |
| `chargeguard calibrate` / `cancel-calibration` | Start or cancel calibration. |

### Settings

Run any of these without arguments to print the current value.

| Command | Description |
|---|---|
| `chargeguard sailing on\|off [range]` | Sailing mode; range 1–20% (default 5). |
| `chargeguard heat on\|off [maxC]` | Heat protection; maximum 25–50 °C (default 35). |
| `chargeguard autodischarge on\|off` | Automatic discharge above the limit. |
| `chargeguard sleep continue\|stop\|prevent` | Sleep behaviour (see above). |
| `chargeguard led system\|off\|on [--blink on\|off] [--indicate on\|off] [--sleep-off on\|off]` | MagSafe LED mode and options. Options can also be changed without the mode. |
| `chargeguard lpm unmanaged\|off\|on\|battery\|below <pct>` | Low Power Mode policy; threshold 5–95%. |

Examples:

```sh
chargeguard limit 75
chargeguard pause 2h
chargeguard heat on 37.5
chargeguard led on --blink off
chargeguard lpm below 25
chargeguard history 72 --csv > battery-3-days.csv
chargeguard status --json | jq '.mode, .config.chargeLimit'
```

### JSON output

`--json` output uses the same encoding as the helper's socket protocol (dates are seconds since
1970), pretty-printed with sorted keys:

- `status`, and every command that changes something: the helper's full status object
  (`mode`, `statusMessage`, `config`, `state`, `capabilities`, `reading`, …).
- `status` without a helper: `{"helperAvailable": false, "battery": {…}, "capabilities": {…}, …}`.
- `battery`: the battery snapshot. `history`: an array of samples. `schedule list`: an array of
  schedule entries. `smc`: `{"capabilities": {…}, "keys": [{"key", "present", "type", "bytes",
  "value", "meaning"}, …]}`.
- Errors: `{"ok": false, "error": "…", "exitCode": N}` on standard output, with the message
  also on standard error.

### Exit status

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Unexpected error |
| 2 | Invalid command or argument |
| 3 | Helper not installed, not running or not responding |
| 4 | The helper refused the request (for example: not an administrator, hardware without discharge support, battery already below the discharge target). `restore-defaults`: the helper is running, or root is needed |
| 5 | The SMC could not be opened (`smc`, `restore-defaults`) |

`restore-defaults` exits with 0 when charging and the adapter input are at the macOS defaults (a
MagSafe LED that cannot be reset is only a warning), and with 1 when they are not or a write
failed.

### Environment

`CHARGEGUARD_SOCKET` points the CLI at a different helper socket (used for development with a
dry-run helper). `NO_COLOR` turns off bold text.

## 7. URL scheme

Open these from Terminal (`open "chargeguard://limit/80"`), a browser, a note or another app:

| URL | Action |
|---|---|
| `chargeguard://limit/80` | Set the charge limit to 80% |
| `chargeguard://topup` | Start a top up |
| `chargeguard://discharge` | Start a discharge |
| `chargeguard://stop` | Stop discharge and top up |
| `chargeguard://enable` / `chargeguard://disable` | Turn charge control on / off |
| `chargeguard://pause/60` | Pause charging for 60 minutes |
| `chargeguard://resume` | Resume charging |
| `chargeguard://calibrate` | Start calibration |
| `chargeguard://open/<page>` | Open the main window at a page: `dashboard`, `chargeControl`, `sleepBehavior`, `energyUse`, `schedule`, `shortcuts`, `popover`, `menubar`, `other`, `settings`, `help` |

The Shortcuts page in the app lists these with copy buttons.

## 8. Shortcuts

ChargeGuard adds actions to the Shortcuts app: **Set Charge Limit**, **Top Up**,
**Discharge**, **Stop**, **Enable Charge Control**, **Disable Charge Control** and **Get
Battery Status**. Use them in your own shortcuts, automations (for example "when I connect to
the office Wi-Fi, set the limit to 80%") or with Siri. If they don't appear right away, launch
ChargeGuard once and reopen Shortcuts.

## 9. Safety design

ChargeGuard is designed so that the worst case is "macOS charges normally".

**What the helper can do** — only these, through a fixed set of requests: enable or inhibit
charging, enable or disable the adapter input, set the MagSafe LED, hold a power assertion that
prevents idle sleep, switch Low Power Mode (only if you asked it to manage it), and read and
write its own settings, state and history files.

**What it cannot do** — it accepts no raw SMC writes, no file paths and no shell commands from
clients. Every setting it receives is clamped to a safe range (for example the limit to
20–100%). Requests that change anything are accepted only from root or members of the `admin`
group; any user may read the status.

**Discharge is always undone.** The adapter input is switched back on when the target is
reached, below 10%, before sleep, when charge control is turned off, when calibration is
cancelled, and when the helper stops.

**Restore on exit.** When the helper is stopped — uninstall, update, shutdown, or
`launchctl bootout` — it first restores the macOS defaults: charging enabled, adapter enabled,
LED under system control, sleep assertions released. launchd waits up to 30 seconds for this
(`ExitTimeOut`) before it kills the helper.

**Checked uninstall.** The uninstaller does not rely on the helper's own restore, which a
crash, a hang or a forced kill would skip. Once the helper has stopped, it runs
`chargeguard restore-defaults` as root. That command writes the default value of every
charging control present (`CHIE`/`CH0I`, `CHTE`/`CH0B`/`CH0C`, `ACLC`) and reads each one back.
The uninstaller removes nothing unless charging and the adapter input read back as enabled.

**Validated installation.** The installer only accepts a `.app` bundle whose helper and CLI
carry the expected code-signing identifiers. With the ad-hoc signature of a local build this is
a sanity check, not proof of origin (anyone can sign ad hoc with any identifier); a Developer ID
signature pinned to a Team ID would be the real check. To narrow the gap, the app copies its
whole bundle into a root-only temporary folder, verifies the copy against the code hash of the
running app, and runs the script from that copy; it also warns before asking for the password
when the bundle is writable by a non-root user. The helper and CLI are signed with the hardened
runtime. The installer writes the LaunchDaemon definition itself, so a modified bundle cannot
change what launchd runs as root. It works on root-owned copies so the files cannot be swapped
during installation.

**Dry run.** `chargeguard-helper --dry-run` computes and logs every decision against the real
battery and sensors without writing anything, which is how development and testing are done.

## 10. Uninstalling

**From the app:** Settings › Remove Helper. Charging returns to normal macOS behaviour
immediately. Choose **Remove Helper & Data** to also delete settings, history and logs; the app
reads back that charging and the adapter are enabled before it deletes them. Then quit
ChargeGuard and move it to the Trash.

**From Terminal:**

```sh
sudo /Applications/ChargeGuard.app/Contents/Resources/uninstall-helper.sh           # keep settings and history
sudo /Applications/ChargeGuard.app/Contents/Resources/uninstall-helper.sh --purge   # remove them too
```

The uninstaller:

1. stops the helper and waits until launchd has unloaded it (the helper restores default
   charging as it exits);
2. runs `chargeguard restore-defaults` (the CLI inside the app, or `/usr/local/bin/chargeguard`).
   This sets charging, the adapter input and the MagSafe LED back to the macOS defaults and
   reads them back. It works even if the helper had crashed or was not running;
3. removes the helper, its LaunchDaemon file, the socket, and `/usr/local/bin/chargeguard` (only
   if it is ChargeGuard's). `--purge` also deletes `/Library/Application Support/ChargeGuard`
   and `/Library/Logs/ChargeGuard`.

If step 2 cannot confirm the defaults, the uninstaller removes nothing, starts the helper again
if it was running, and exits with an error. Restart the Mac and run it again. To remove the
helper anyway, add `--force`, and restart the Mac afterwards if the battery does not charge.

If Launch at Login was on, turn it off in the app first, or remove ChargeGuard under System
Settings › General › Login Items.

## 11. Troubleshooting

**"Helper not installed" or "helper not running".** Install or reinstall it from Settings.
`chargeguard status` tells you whether the helper is missing or installed but not answering.
In the second case, look at `/Library/Logs/ChargeGuard/helper.log`, and check that it is
loaded with `launchctl print system/com.chargeguard.helper`.

**The battery charges past the limit.**
- Make sure Optimized Battery Charging is off and no other battery tool is running.
- One percent over the limit is normal (see [Charge limit](#charge-limit)).
- If it happened during sleep, choose "Stop charging before sleep" in Sleep Behavior.
- Check whether you follow the displayed or the hardware percentage.
- Check that charge control is on and nothing (top up, calibration) is running:
  `chargeguard status`.

**The battery doesn't charge at all.** Look at the mode in the popover or `chargeguard status`:
charging may be paused, heat protection may be active, sailing may be letting the battery drift
down, or a discharge may be running. `chargeguard resume`, `chargeguard stop` or turning charge
control off and on clears these.

**The battery doesn't charge, or the Mac runs from battery while plugged in, and the helper is
not running** (it crashed, or its files were deleted by hand). `chargeguard restore-defaults
--check` shows whether a charging control was left changed. `sudo chargeguard restore-defaults`
sets them back to the macOS defaults. A restart also resets them.

**Discharge does not start.** The battery must be above the limit (and above 10%), the adapter
must be connected, and your Mac's firmware must offer an adapter-disable control
(`chargeguard smc` shows `CHIE` or `CH0I`).

**MagSafe LED does not change.** The LED setting has to be "Always Off" or "Always On"; "System
Default" leaves it to macOS. Macs without MagSafe have no LED to control.

**Shortcuts actions are missing.** Launch ChargeGuard once, then quit and reopen Shortcuts.

**macOS says the app can't be opened.** A copy built on another Mac and downloaded is not
notarized. Open System Settings › Privacy & Security and choose **Open Anyway**, or build it
yourself with `make app`.

**`chargeguard: command not found`.** `/usr/local/bin` must be in your `PATH` (it is by
default). The tool is also at `/Applications/ChargeGuard.app/Contents/Resources/chargeguard`.

**Settings changes are refused (exit status 4).** Only administrator accounts may change
helper settings. Standard accounts can still read the status.

**Collecting details for a bug report.** Settings › Save Debug File writes a JSON file with
the app and helper state, battery data, the last lines of the helper log and the SMC charging
keys. `chargeguard status --json` and `chargeguard smc` are also helpful.

## 12. File locations

| Path | Contents |
|---|---|
| `/Library/PrivilegedHelperTools/com.chargeguard.helper` | The helper (root:wheel, 0755) |
| `/Library/LaunchDaemons/com.chargeguard.helper.plist` | LaunchDaemon definition (root:wheel, 0644) |
| `/usr/local/bin/chargeguard` | Command-line tool |
| `/var/run/com.chargeguard.helper.sock` | Socket the app and CLI use to talk to the helper |
| `/Library/Application Support/ChargeGuard/config.json` | Settings (limit, modes, schedules, …) |
| `/Library/Application Support/ChargeGuard/state.json` | Runtime state (running top up, discharge, calibration, pause) |
| `/Library/Application Support/ChargeGuard/history.csv` | Charge history, 14 days |
| `/Library/Application Support/ChargeGuard/health.csv` | Daily battery health log |
| `/Library/Logs/ChargeGuard/helper.log` | Helper log |
| `~/Library/Preferences/com.chargeguard.app.plist` | App-only preferences (menu bar style, popover layout, notifications) |

## 13. Building from source

Requirements: Xcode 16 or later on an Apple Silicon Mac.

```sh
make app                 # release build + bundle + ad-hoc signature → build/ChargeGuard.app
make test                # unit tests
make dryrun              # helper in dry-run mode with a temporary socket and data directory
make snapshots           # render every screen to build/snapshots/*.png
```

`scripts/build_app.sh` assembles the bundle:

```
ChargeGuard.app/Contents/
  Info.plist                      com.chargeguard.app, URL scheme "chargeguard", macOS 14+
  MacOS/ChargeGuard               the app
  Resources/chargeguard-helper    helper (signed as com.chargeguard.helper)
  Resources/chargeguard           CLI (signed as com.chargeguard.cli)
  Resources/install-helper.sh     run as root by the app to install the helper
  Resources/uninstall-helper.sh   run as root by the app to remove it
  Resources/com.chargeguard.helper.plist   LaunchDaemon, for reference (the installer writes the same content itself)
  Resources/AppIcon.icns
  Resources/Metadata.appintents   Shortcuts metadata (when it can be generated)
```

The bundle is signed ad hoc (no developer certificate is needed to run it on your own Mac); the
helper and CLI also get the hardened runtime.
`Metadata.appintents` lets Shortcuts list ChargeGuard's actions before the app is first
launched; generating it needs a full Xcode installation and is skipped with a warning if it
fails. Use `--skip-intents` to skip it deliberately and `--install-to-applications` to copy
the result to `/Applications`.

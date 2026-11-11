<p align="center">
  <img src="Resources/AppIcon.png" width="128" height="128" alt="ChargeGuard icon">
</p>

<h1 align="center">ChargeGuard</h1>

<p align="center">
  A free, native battery charge manager for Apple Silicon Macs.<br>
  Menu bar app · privileged helper · command-line tool
</p>

---

Lithium-ion batteries age fastest when they sit at 100% while warm. Many Macs spend most of
their life plugged in, so they spend most of their life full. ChargeGuard lets you choose how
full your battery gets, and keeps it there — the Mac keeps running from the power adapter
once the limit is reached.

Everything is free. There are no accounts, no subscriptions, no paid tiers and no locked
features.

## Features

- **Charge limit** — stop charging at any level from 20% to 100%.
- **Top Up** — charge to 100% once, for a day away from a power outlet; ends when you unplug.
- **Discharge** — run from the battery while plugged in until it is back at the limit, either
  on demand or automatically.
- **Sailing mode** — after the limit is reached, let the charge drift down a few percent before
  charging again, instead of topping up every percent.
- **Heat protection** — pause charging while the battery is hot.
- **Pause charging** — for 30 minutes, an hour, two hours or until you resume.
- **Calibration** — a guided five-step routine (full, low, full, hold, back to the limit) that
  helps the battery's gauge report accurate levels.
- **Sleep handling** — keep charging as it was, stop charging before sleep, or keep the Mac
  awake until the limit is reached.
- **MagSafe LED control** — system default, always off, or a charge-aware mode that shows green
  at the limit and blinks orange while discharging.
- **Low Power Mode management** — always on, always off, on battery only, or on battery below a
  threshold.
- **Schedules** — run actions at set times (set a limit, top up, pause, …), executed by the helper
  even when the app is closed.
- **Insights** — live power flow (adapter → system → battery), battery health and cycle count,
  temperature, cell voltages, and 14 days of charge history with charts.
- **Notifications** for limit reached, top up and discharge finished, heat protection and
  calibration progress.
- **Automation** — Shortcuts actions, a `chargeguard://` URL scheme and the `chargeguard`
  command-line tool.
- **Conflict detection** — warns when another battery tool's helper is installed.

## Requirements

- A Mac with Apple silicon (M1 or later) and a built-in battery.
- macOS 14 Sonoma or later. Developed and tested on macOS 26 (M5).
- An administrator account (to install the helper once).
- To build: Xcode 16 or later (Swift 6 toolchain; the package uses the Swift 5 language mode).

## Build and install

```sh
git clone <this repository> ChargeGuard
cd ChargeGuard
make app                      # builds and signs build/ChargeGuard.app
open build/ChargeGuard.app
```

On first launch ChargeGuard walks you through setup. Choose **Install Helper** and enter your
administrator password when macOS asks. The helper is what actually changes charging; without
it the app can only display battery information.

To keep the app, copy it to Applications (`scripts/build_app.sh --install-to-applications`
does this for you) and turn on **Launch at Login** in Settings. The helper keeps working when
the app is closed; the app is only the control panel.

### Before you start

1. **Turn off Optimized Battery Charging** in System Settings › Battery (click the ⓘ next to
   Battery Health). macOS's own charge scheduling works against a fixed limit. On macOS 26.4
   and later, also leave **Charge Limit** in System Settings › Battery at 100%: a lower macOS
   limit stops Top Up and calibration from charging to full (ChargeGuard warns when it is set).
2. **Use one battery tool at a time.** If AlDente is installed, quit it and disable its helper.
   Two tools writing the same charging controls will undo each other's changes. ChargeGuard
   only detects and warns about this; it never modifies other software.

## Quick tour of the command line

The helper installer places `chargeguard` in `/usr/local/bin`.

```sh
chargeguard status            # what is happening right now
chargeguard limit 80          # charge to 80%
chargeguard topup             # charge to 100% once
chargeguard discharge         # run on battery down to the limit
chargeguard stop              # end discharge and top up
chargeguard pause 90          # pause charging for 90 minutes
chargeguard sailing on 5      # let it drift 5% below the limit before recharging
chargeguard battery --json    # detailed battery reading as JSON
chargeguard help              # everything else
```

URL scheme examples: `chargeguard://limit/80`, `chargeguard://topup`, `chargeguard://pause/60`,
`chargeguard://open/chargeControl`. Shortcuts actions appear under ChargeGuard in the Shortcuts
app.

The full reference — every feature, CLI command, URL and exit code — is in the
[User Guide](docs/USER_GUIDE.md).

## How it stays safe

- The app never touches the hardware. Only the helper, running as root, writes the few
  charging controls ChargeGuard uses (charging on/off, adapter input on/off, MagSafe LED).
  The one exception is `sudo chargeguard restore-defaults`, a recovery command that can only
  write the macOS default values. The uninstaller uses it.
- The helper accepts only a fixed list of high-level requests over a local socket — no raw
  hardware writes, no file paths, no shell commands — and clamps every setting to a safe range.
  Changes are only accepted from administrators.
- A forced discharge never goes below 10% and is always undone: when the target is reached,
  before sleep, when charge control is turned off, and when the helper stops.
- Whenever the helper stops — uninstall, update, shutdown — it restores the macOS defaults
  first: charging enabled, adapter enabled, LED back under system control. launchd gives it 30
  seconds for this. The uninstaller does not rely on it: once the helper has stopped, it resets
  the controls itself and reads them back, and it removes nothing until that succeeds.

## Firmware dependency

ChargeGuard controls charging through SMC keys that Apple does not document (`CHTE` and `CHIE`
on current firmware). They are verified at startup (size, type and writability). Firmware that
comes with later macOS releases (reportedly 26.7 / 27) may turn them into empty placeholders or
block access; ChargeGuard then reports *why* charge limiting is unavailable (`chargeguard
status`, the Helper card in Settings) and leaves charging to macOS instead of guessing.

## Uninstall

In ChargeGuard, open Settings and choose **Remove Helper**, then delete the app. To keep
settings for a later reinstall, choose **Remove Helper**; to also delete settings, history and
logs, choose **Remove Helper & Data** (it only deletes them after reading back that charging
and the adapter are enabled again). From Terminal:

```sh
sudo "/Applications/ChargeGuard.app/Contents/Resources/uninstall-helper.sh" --purge
```

Charging returns to normal macOS behaviour as soon as the helper stops. The uninstaller checks
this before it removes anything. If a helper ever crashed or was removed by hand and the battery
no longer charges, `sudo chargeguard restore-defaults` resets the controls.

## Development

| Command | What it does |
|---|---|
| `make build` / `make release` | Debug or release build of every product |
| `make test` | Unit tests |
| `make app` | Builds, assembles and ad-hoc signs `build/ChargeGuard.app` |
| `make icon` | Redraws `Resources/AppIcon.png` and `AppIcon.icns` from `scripts/make_icon.swift` |
| `make snapshots` | Renders every screen to PNG in `build/snapshots` |
| `make dryrun` | Runs the helper as you in dry-run mode: reads real sensors, never writes |
| `make lint` | Syntax-checks scripts and property lists |

Set `SCRATCH=.build-something` to use a separate build directory. The architecture and module
responsibilities are described in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

```
Sources/
  ChargeGuardApp/      app entry point          ChargeGuardUI/   SwiftUI views and app model
  ChargeGuardHelper/   helper entry point       HelperKit/       daemon: socket, actuation, schedules
  ChargeGuardCLI/      `chargeguard` tool       ChargeCore/      charging decisions (pure, tested)
  ChargeGuardShared/   models + IPC             BatteryKit/      battery and power readings
  SMCKit/, CSMC/       System Management Controller access
scripts/               build_app.sh, make_icon.swift, install/uninstall-helper.sh, dryrun.sh
Resources/             app icon, LaunchDaemon property list
```

ChargeGuard is an independent project and is not affiliated with Apple or with any other
battery utility.

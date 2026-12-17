import Foundation
import ChargeGuardShared

/// Text content of the Help page: FAQ, troubleshooting steps and file locations.
/// Behaviour described here follows docs/ARCHITECTURE.md (helper evaluation interval,
/// discharge floor, sleep handling, calibration steps…).
enum HelpContent {
    struct FAQ: Identifiable, Sendable {
        let id: String
        let question: String
        let answer: String
        /// Extra search terms that do not appear in the text.
        var keywords: String = ""
        /// Optional button under the answer (title, URL).
        var link: (title: String, url: String)? = nil

        func matches(_ query: String) -> Bool {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return [question, answer, keywords].contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    struct Category: Identifiable, Sendable {
        let title: String
        let symbol: String
        let items: [FAQ]
        var id: String { title }
    }

    struct FileLocation: Identifiable, Sendable {
        let title: String
        let symbol: String
        let path: String
        var id: String { title }
    }

    static let batterySettingsURL = "x-apple.systempreferences:com.apple.Battery-Settings.extension"

    static let categories: [Category] = [
        Category(title: "Charging Basics", symbol: "battery.75percent", items: [
            FAQ(id: "limit",
                question: "How does the charge limit work?",
                answer: "When your Mac is plugged in and the battery reaches the limit, the ChargeGuard helper tells the battery controller to stop charging. The Mac keeps running from the power adapter, so the battery simply holds its level. If the level drops below the limit, charging resumes. Set the limit to 100% to charge normally.\n\nKeeping a lithium-ion battery below full most of the time reduces wear, which is why 80% is a popular choice.",
                keywords: "maximum stop charging 80 percent longevity"),
            FAQ(id: "overshoot",
                question: "Why does the battery go 1–2% over the limit?",
                answer: "The helper checks the battery every 10 seconds (and immediately when the power source changes), and the battery reports its level in whole percent, so charging stops a moment after the limit is crossed. The reading also settles a little after charging stops. A small overshoot is normal and harmless. It can be larger if the Mac falls asleep while charging — see the sleep question below.",
                keywords: "over above higher 81 82 exceed"),
            FAQ(id: "optimized",
                question: "Should I turn off Optimized Battery Charging?",
                answer: "Yes. macOS’s Optimized Battery Charging also holds the battery at around 80% based on your routine, and it can interfere with your own limit — for example by pausing at 80% when you asked for 90%. Open System Settings > Battery, click the info button next to Battery Health (on some macOS versions it is under Charging) and turn Optimized Battery Charging off.",
                keywords: "apple system settings optimised conflict",
                link: ("Open Battery Settings", batterySettingsURL)),
            FAQ(id: "macoslimit",
                question: "What about the Charge Limit in macOS Battery settings?",
                answer: "macOS 26.4 and later have their own Charge Limit in System Settings > Battery. macOS enforces it no matter what ChargeGuard says, so while it is below 100%:\n• a ChargeGuard limit above it has no effect,\n• Top Up and calibration can’t charge to full, so ChargeGuard refuses to start them.\n\nLeave the macOS Charge Limit at 100% and set your limit in ChargeGuard. ChargeGuard shows a note while the macOS limit is lower.",
                keywords: "macos 26 system charge limit battlimit 80 sequoia tahoe",
                link: ("Open Battery Settings", batterySettingsURL)),
            FAQ(id: "hardware",
                question: "What is the difference between the hardware and displayed percentage?",
                answer: "macOS shows a smoothed percentage that reaches 100% slightly before the battery is completely full and stays there for a while. The hardware percentage is the battery’s own raw reading — current charge divided by full-charge capacity — and is often a few points lower near the top.\n\nOn the Other page you choose which one ChargeGuard displays. On the Charge Control page you choose which one the limit is measured against.",
                keywords: "raw gas gauge real actual displayed"),
            FAQ(id: "closed",
                question: "Does the limit still work when ChargeGuard is closed?",
                answer: "Yes. The helper runs in the background as a system service. It applies the limit and runs schedules whether or not the app or its menu bar icon is open — even before you log in.",
                keywords: "quit background daemon running"),
        ]),
        Category(title: "Features", symbol: "sparkles", items: [
            FAQ(id: "sailing",
                question: "What is Sailing Mode?",
                answer: "Once the limit is reached, Sailing Mode lets the battery drift down by a range you choose (for example from 80% to 75%) before charging starts again. Meanwhile the Mac keeps running from the adapter. Without it, charging could restart for every 1% drop, causing many tiny charge cycles.",
                keywords: "range drift micro cycles"),
            FAQ(id: "bypass",
                question: "What is Bypass, and why is it only on some Macs?",
                answer: "Newer macOS versions (26.7 and 27) removed the setting apps used to stop charging while the adapter keeps powering the Mac. There ChargeGuard holds your limit by switching the Mac to battery power at the limit and back to the adapter a few percent lower.\n\nBypass instead uses macOS’s own Charge Limit (System Settings › Battery): at the limit macOS stops charging and the Mac keeps running on the adapter, so the battery rests. System Settings only offers 80–95%, but ChargeGuard’s helper can give macOS any limit from 20 to 99%. It puts your previous macOS setting back when you turn Bypass off.\n\nWhen the battery is above the new limit (for example 80% with a 50% limit), macOS runs the Mac on battery until it is down there; that takes a few hours. macOS may also charge to 100% on its own every few weeks. Setting limits below 80% relies on an undocumented macOS setting, so a macOS update could stop it from working. ChargeGuard tells you if macOS charges past the limit; it never switches the Mac to battery power by itself while Bypass is on, so automatic discharge, sailing and heat protection don’t act (your own Discharge, Pause and Calibration still do).\n\nThe battery can also end up a point or two under the limit (its gauge re-adjusts after a long rest). macOS does not top it up by itself then: ChargeGuard shows “Resting” instead of “Charging”, leaves the adapter on and does not keep the Mac awake. Unplugging the adapter and plugging it in again makes macOS charge up to the limit.",
                keywords: "adapter power rest battery bypass macos charge limit below 80 50 60 sailing macos 27"),
            FAQ(id: "bolt",
                question: "macOS shows a bolt or “Charging”, but ChargeGuard says Resting. Which is right?",
                answer: "ChargeGuard goes by the battery's real current. While macOS's Charge Limit holds the battery, macOS still draws the charging bolt although nothing is charging, and its Battery settings word a limit below 80% as “Charged to 0% Limit” (their slider only knows 80–100%). If ChargeGuard says Resting or Limit reached and the battery power reads 0 W, the battery is at rest and the adapter powers the Mac.\n\nA battery that helps a weak adapter is a different matter (see “Can I use any charger?”).\n\nIf two battery icons confuse you, you can hide macOS's in System Settings › Control Center › Battery. ChargeGuard's icon shows the percentage and what the battery is really doing.",
                keywords: "bolt lightning charging resting macos status icon menu bar settings 0% limit slow charger weak adapter"),
            FAQ(id: "chargers",
                question: "Can I use any charger?",
                answer: "Yes. Any USB‑C or MagSafe charger, dock or monitor that powers your Mac works, and the limit is held the same way with all of them. What differs is how much power each one gives. When the Mac uses more than that (a small phone charger, many hub and monitor ports, or a 20 W adapter under load), the battery supplies the rest. Short spells are noted under the status line; after two minutes ChargeGuard shows “Weak adapter”, stops keeping the Mac awake for a charge that can't happen, and goes back to normal once the charger covers the Mac again. “The charger isn't delivering power” means nothing arrives at all: check the cable and the charger.",
                keywords: "charger adapter watt weak slow dock monitor usb-c magsafe power bank cable 20w 65w new adapter"),
            FAQ(id: "heat",
                question: "How does Heat Protection work?",
                answer: "When it is on, charging pauses while the battery temperature is at or above your maximum (35 °C by default) and resumes once the battery has cooled 2 °C below it. Heat speeds up battery wear, especially when the battery is nearly full. Heat Protection also applies during Top Up.\n\nWith Bypass on it only acts during calibration: on this kind of Mac, pausing a charge means running on the battery, which Bypass never does by itself. macOS manages the charging temperature on its own.",
                keywords: "temperature hot warm celsius thermal bypass"),
            FAQ(id: "fullcharge",
                question: "Why is my Mac charging to 100% although my limit is lower?",
                answer: "Now and then macOS charges the battery to full to recalibrate its gauge, and ignores any charge limit while it does. It does this when the gauge hasn't re-measured the battery for a while; it often starts when you plug in, whatever the charger. With Bypass, ChargeGuard shows “macOS is charging to 100% to recalibrate the battery” and leaves it alone: interrupting it would run the Mac on the battery, and macOS would start again at the next chance. Afterwards your limit applies again, and macOS brings the battery down to it by running the Mac on the battery for a while.\n\nmacOS ends the full charge only after it has re-measured the battery, which takes a few hours at rest, and it checks for that when a charger connects or disconnects, or about every 12 hours. If it still shows the full charge after a few hours at 100%, unplug the charger for 10 seconds and plug it back in.\n\nIf you don't want these charges, turn on “Skip macOS's full charges” on the Charge Control page and restart once. macOS may still charge fully if the battery hasn't been full for three weeks.",
                keywords: "100 full charge limit ignored recalibrate gauge bypass new adapter"),
            FAQ(id: "discharge",
                question: "What does Discharge need?",
                answer: "Discharge runs your Mac from its battery while the power adapter stays connected, until the battery is down to your limit. It needs the helper, a Mac whose firmware lets the adapter input be switched off (shown as “Adapter keys” in Settings), and a power adapter connected via MagSafe or USB‑C.\n\nFor safety, discharge never goes below \(CGConstants.dischargeFloorPercent)%, and the adapter is always switched back on when the target is reached, before the Mac sleeps, when charge control is turned off and when the helper quits. By default the Mac is kept awake while discharging. If the battery level does not drop for 90 minutes (for example because another battery tool keeps switching the adapter back on), ChargeGuard ends the discharge and says so in Settings.",
                keywords: "drain adapter magsafe usb-c automatic stalled stuck"),
            FAQ(id: "topup",
                question: "What does Top Up do?",
                answer: "Top Up charges to 100% once, ignoring the limit — handy before a long day away from power. It ends when you unplug the adapter; the next time you plug in, your limit applies again.",
                keywords: "full 100 trip travel"),
            FAQ(id: "calibration",
                question: "What does calibration do, and how long does it take?",
                answer: "Calibration runs the battery through a full cycle so its percentage reading stays accurate: charge to 100%, discharge to \(CGConstants.calibrationLowPercent)%, charge to 100% again, hold there for one hour, then discharge back to your limit. It usually takes several hours. Keep the adapter connected; the Mac is kept awake while it runs. You can cancel at any time on the Charge Control page. Once every few months is plenty.",
                keywords: "recalibrate accuracy cycle"),
        ]),
        Category(title: "Sleep & Hardware", symbol: "moon", items: [
            FAQ(id: "sleep",
                question: "What happens when my Mac sleeps or the lid is closed?",
                answer: "While the Mac is asleep the helper can’t react, so right before sleep it applies your Sleep Behavior:\n• Continue like before — charging keeps its current state, so the battery can pass the limit if it was charging.\n• Stop charging before sleep — charging is paused, so the limit is never exceeded.\n• Prevent sleep until limit is reached — the Mac stays awake while charging toward the limit. Closing the lid still puts it to sleep.\n\nA running discharge is paused during sleep (the adapter is switched back on) and continues after wake. It is also paused while the lid is closed: the Mac then runs from the adapter with charging off, so a Mac used with an external display stays awake, and the discharge continues when you open the lid.",
                keywords: "lid closed clamshell asleep wake overnight external display"),
            FAQ(id: "magsafe",
                question: "Why can’t I change the MagSafe LED?",
                answer: "Only Macs with a MagSafe 3 port have the LED, and ChargeGuard can control it only when the helper finds the LED key on your Mac. Settings shows whether it was found. With “System Default”, macOS controls the light as usual.",
                keywords: "light led orange green"),
        ]),
        Category(title: "Compatibility & Removal", symbol: "puzzlepiece.extension", items: [
            FAQ(id: "otherapps",
                question: "Can I use ChargeGuard together with other battery apps?",
                answer: "Not at the same time. Battery apps such as AlDente change the same hardware settings, so two of them keep overriding each other and the limit becomes unreliable. Quit the other app and turn off its helper before using ChargeGuard. Settings shows a warning when another tool’s helper is detected.",
                keywords: "aldente conflict fight two"),
            FAQ(id: "firmware",
                question: "Why does ChargeGuard say charge limiting is unavailable?",
                answer: "ChargeGuard controls charging through battery-controller (SMC) keys that Apple does not document. At startup the helper checks that each key exists with the expected size and type and can be written. Some firmware versions — reportedly the ones that come with macOS 26.7 and 27 — turn these keys into empty placeholders or block access. ChargeGuard then shows the reason in Settings and leaves charging to macOS instead of guessing. Run “chargeguard smc” in Terminal to see the keys on your Mac.",
                keywords: "unsupported firmware update 26.7 27 chte smc keys placeholder"),
            FAQ(id: "uninstall",
                question: "How do I uninstall ChargeGuard?",
                answer: "Open Settings (gear button) and click Remove Helper. This restores macOS default charging and removes the helper, its launch daemon and the command-line tool. Then quit ChargeGuard and move it to the Trash. To also delete settings, history and logs, choose Remove Helper & Data instead — they are only deleted after charging reads back as restored, so the log survives if something went wrong.",
                keywords: "remove delete uninstall trash restore default"),
            FAQ(id: "free",
                question: "Is ChargeGuard really free?",
                answer: "Yes — every feature is free, with no account, no subscription and no tracking.",
                keywords: "price cost pro paid"),
        ]),
    ]

    static let troubleshooting: [String] = [
        "Open Settings and check that the helper shows Connected. If it doesn’t, click Install Helper (or Reinstall Helper).",
        "Make sure charge control is on (the power button at the bottom of the sidebar) and that the limit is below 100%.",
        "Quit any other battery app and turn off its helper.",
        "Turn off Optimized Battery Charging in System Settings > Battery. On macOS 26.4 or later, also set the Charge Limit there to 100%.",
        "Still stuck? Click Save Debug File in Settings and attach it when you report the problem.",
    ]

    static var files: [FileLocation] {
        [
            FileLocation(title: "Configuration", symbol: "doc.text", path: CGConstants.configPath),
            FileLocation(title: "Controller state", symbol: "doc.badge.gearshape", path: CGConstants.statePath),
            FileLocation(title: "Battery history", symbol: "chart.xyaxis.line", path: CGConstants.historyPath),
            FileLocation(title: "Health log", symbol: "heart.text.square", path: CGConstants.healthLogPath),
            FileLocation(title: "Helper log", symbol: "text.alignleft", path: CGConstants.helperLogPath),
            FileLocation(title: "Helper program", symbol: "gearshape.2", path: CGConstants.helperInstallPath),
            FileLocation(title: "Launch daemon", symbol: "doc.plaintext", path: CGConstants.launchDaemonPlistPath),
            FileLocation(title: "Command-line tool", symbol: "terminal", path: CGConstants.cliInstallPath),
            FileLocation(title: "Helper socket", symbol: "point.3.connected.trianglepath.dotted", path: CGConstants.socketPath),
        ]
    }
}

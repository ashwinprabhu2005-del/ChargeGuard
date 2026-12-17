import Foundation
import ChargeGuardShared

/// Commands that edit the helper configuration (getStatus → modify config → setConfig).
/// Run without arguments, each prints the current value instead.
enum SettingCommands {
    static let all: [Command] = [sailing, bypass, fullCharges, heat, autoDischarge, sleep, led, lowPower]

    // MARK: Sailing

    static let sailing = Command(
        name: "sailing",
        synopsis: "sailing [on|off] [range]",
        summary: "Let the battery drift below the limit before recharging",
        details: """
        With sailing on, once the limit is reached the battery is allowed to drop by 'range'
        percent (1–20, default 5) before charging starts again, instead of topping up every
        time it loses a percent. Example: chargeguard sailing on 8
        """,
        group: .settings, arguments: 0...2, mutates: true,
        run: { inv in
            guard let state = inv.positional(0) else {
                return try show(inv) { "Sailing mode: \(StatusRenderer.sailingText($0.config))" }
            }
            let on = try ArgumentValue.onOff(state, name: "Sailing", command: "sailing")
            let range = try inv.positional(1).map {
                try ArgumentValue.integer($0, name: "The sailing range", range: 1...20, command: "sailing")
            }
            let status = try inv.session.updateConfig { config in
                config.sailingMode = on
                if let range { config.sailingRange = range }
            }
            let config = status.config
            return try ControlCommands.finish(inv, status, on
                ? "Sailing mode on — after reaching \(config.chargeLimit)%, charging resumes at \(config.sailingLowerBound)%."
                : "Sailing mode off.")
        })

    // MARK: Bypass

    static let bypass = Command(
        name: "bypass",
        synopsis: "bypass [on|off]",
        summary: "Let the battery rest at the limit on adapter power (macOS Charge Limit)",
        details: """
        Instead of switching the Mac to battery power at the limit, macOS's own Charge Limit
        holds the battery there and the Mac keeps running on the adapter. The helper sets
        macOS's limit to your charge limit (any value from 20 to 99%; System Settings itself
        only offers 80–95%) and puts your previous macOS setting back when bypass is turned off.
        When the battery is above the new limit, macOS runs the Mac on battery until it is
        down there (a few hours from 80% to 50%). Only applies to Macs whose firmware has no
        charging-inhibit key. Example: chargeguard bypass on
        """,
        group: .settings, arguments: 0...1, mutates: true,
        run: { inv in
            guard let state = inv.positional(0) else {
                return try show(inv) { "Bypass: \(StatusRenderer.bypassText($0))" }
            }
            let on = try ArgumentValue.onOff(state, name: "Bypass", command: "bypass")
            if on {
                let current = try inv.session.status()
                if !current.capabilities.limitsViaAdapter {
                    throw CLIError.rejected("Bypass isn't needed on this Mac: its charge limit already keeps the adapter powering the Mac while the battery rests.")
                }
                guard current.macOSLimit?.supported == true else {
                    throw CLIError.rejected(current.macOSLimit == nil
                        ? "The helper is older than this tool and can't set macOS's Charge Limit. Update the helper from the ChargeGuard app (Settings)."
                        : "macOS's Charge Limit isn't available on this Mac (it needs macOS 26.4 or later).")
                }
            }
            let status = try inv.session.updateConfig { $0.bypassMode = on }
            let limit = status.config.chargeLimit
            return try ControlCommands.finish(inv, status, on
                ? "Bypass on — macOS will hold the battery at \(limit)% and the Mac runs on the adapter."
                    + (status.config.hasLimit ? "" : " (Your limit is 100%, so there is nothing to hold yet.)")
                : "Bypass off — the limit is held by switching to battery power again.")
        })

    // MARK: macOS's full charges

    static let fullCharges = Command(
        name: "skip-full-charges",
        synopsis: "skip-full-charges [on|off]",
        summary: "Keep macOS from ordering charges to 100% to re-measure the battery",
        details: """
        macOS charges to 100% over any limit when it has not measured the battery for a few
        days. This stores a hidden macOS setting that stops that. It takes effect after you
        restart the Mac. macOS may still charge fully if the battery has not been full for
        three weeks, the percentage may be a little less accurate, and a macOS update may
        stop honouring the setting. Example: chargeguard skip-full-charges on
        """,
        group: .settings, arguments: 0...1, mutates: true,
        run: { inv in
            guard let state = inv.positional(0) else {
                return try show(inv) { "Skip macOS's full charges: \(StatusRenderer.fullChargeText($0))" }
            }
            let on = try ArgumentValue.onOff(state, name: "Skip full charges", command: "skip-full-charges")
            if on, try inv.session.status().fullChargeSkip == nil {
                throw CLIError.rejected("The helper is older than this tool. Update the helper from the ChargeGuard app (Settings).")
            }
            let status = try inv.session.updateConfig { $0.skipMacOSFullCharges = on }
            return try ControlCommands.finish(inv, status, on
                ? "Skipping macOS's full charges. Restart your Mac once for it to take effect."
                : "macOS orders full charges again. Restart your Mac once for it to take effect.")
        })

    // MARK: Heat protection

    static let heat = Command(
        name: "heat",
        synopsis: "heat [on|off] [maxC]",
        summary: "Pause charging while the battery is hot",
        details: """
        With heat protection on, charging pauses while the battery temperature is at or above
        maxC (25–50 °C, default 35) and resumes once it has cooled by 2 °C.
        Example: chargeguard heat on 38
        """,
        group: .settings, arguments: 0...2, mutates: true,
        run: { inv in
            guard let state = inv.positional(0) else {
                return try show(inv) { "Heat protection: \(StatusRenderer.heatText($0.config))" }
            }
            let on = try ArgumentValue.onOff(state, name: "Heat protection", command: "heat")
            let maxC = try inv.positional(1).map {
                try ArgumentValue.decimal($0, name: "The maximum temperature", range: 25...50, command: "heat")
            }
            let status = try inv.session.updateConfig { config in
                config.heatProtection = on
                if let maxC { config.maxTemperatureC = maxC }
            }
            return try ControlCommands.finish(inv, status, on
                ? "Heat protection on — charging pauses at \(Format.number(status.config.maxTemperatureC)) °C."
                : "Heat protection off.")
        })

    // MARK: Automatic discharge

    static let autoDischarge = Command(
        name: "autodischarge", aliases: ["auto-discharge"],
        synopsis: "autodischarge [on|off]",
        summary: "Discharge automatically when plugged in above the limit",
        details: """
        When on and the battery is 2% or more above the limit while plugged in, the adapter
        input is switched off until the battery is back at the limit.
        """,
        group: .settings, arguments: 0...1, mutates: true,
        run: { inv in
            guard let state = inv.positional(0) else {
                return try show(inv) { "Automatic discharge: \(Format.onOff($0.config.automaticDischarge))" }
            }
            let on = try ArgumentValue.onOff(state, name: "Automatic discharge", command: "autodischarge")
            let status = try inv.session.updateConfig { $0.automaticDischarge = on }
            if on && !status.capabilities.supportsDischarge && !inv.json {
                Output.warning("this Mac does not support forced discharge; the setting will have no effect.")
            }
            return try ControlCommands.finish(inv, status, "Automatic discharge \(on ? "on" : "off").")
        })

    // MARK: Sleep behaviour

    private static let sleepChoices: [(String, SleepBehavior)] = [
        ("continue", .continueAsBefore), ("stop", .stopChargingBeforeSleep), ("prevent", .preventSleepUntilLimit),
    ]

    static let sleep = Command(
        name: "sleep",
        synopsis: "sleep [continue|stop|prevent]",
        summary: "Choose what happens to charging when the Mac sleeps",
        details: """
          continue  keep the current charging state (a long sleep can charge past the limit)
          stop      stop charging right before sleep; resume after wake if needed
          prevent   keep the Mac from idle-sleeping until the limit is reached
                    (closing the lid still sleeps the Mac)
        Forced discharge is always suspended during sleep.
        """,
        group: .settings, arguments: 0...1, mutates: true,
        run: { inv in
            guard let text = inv.positional(0) else {
                return try show(inv) { "Sleep behavior: \($0.config.sleepBehavior.title)" }
            }
            let behavior = try ArgumentValue.choice(text, sleepChoices, name: "Sleep behavior", command: "sleep")
            let status = try inv.session.updateConfig { $0.sleepBehavior = behavior }
            return try ControlCommands.finish(inv, status, "Sleep behavior: \(behavior.title).")
        })

    // MARK: MagSafe LED

    private static let ledChoices: [(String, MagSafeLEDMode)] = [
        ("system", .system), ("off", .alwaysOff), ("on", .chargeAware),
    ]

    static let led = Command(
        name: "led",
        synopsis: "led [system|off|on] [--blink on|off] [--indicate on|off] [--sleep-off on|off]",
        summary: "Control the MagSafe charging LED",
        details: """
          system      macOS controls the LED (default)
          off         LED always off
          on          ChargeGuard sets the colour: orange while charging, green at the limit
          --indicate  green when the limit is reached (off: stay orange)
          --blink     blink orange while discharging
          --sleep-off switch the LED off while the Mac sleeps
        Example: chargeguard led on --blink off
        """,
        group: .settings, flags: ["blink", "indicate", "sleep-off"], arguments: 0...1, mutates: true,
        run: { inv in
            let blink = try inv.args.options["blink"].map { try ArgumentValue.onOff($0, name: "--blink", command: "led") }
            let indicate = try inv.args.options["indicate"].map { try ArgumentValue.onOff($0, name: "--indicate", command: "led") }
            let sleepOff = try inv.args.options["sleep-off"].map { try ArgumentValue.onOff($0, name: "--sleep-off", command: "led") }
            let mode = try inv.positional(0).map { try ArgumentValue.choice($0, ledChoices, name: "LED mode", command: "led") }
            guard mode != nil || blink != nil || indicate != nil || sleepOff != nil else {
                return try show(inv) { "MagSafe LED: \(StatusRenderer.ledSettingText($0.config))" }
            }
            let status = try inv.session.updateConfig { config in
                if let mode { config.ledMode = mode }
                if let blink { config.ledBlinkDuringDischarge = blink }
                if let indicate { config.ledIndicateChargeLimit = indicate }
                if let sleepOff { config.ledOffWhileSleeping = sleepOff }
            }
            if !status.capabilities.hasMagSafeLED && !inv.json {
                Output.warning("no MagSafe LED was detected on this Mac; the setting will have no effect.")
            }
            return try ControlCommands.finish(inv, status, "MagSafe LED: \(StatusRenderer.ledSettingText(status.config)).")
        })

    // MARK: Low Power Mode

    private static let lowPowerChoices: [(String, LowPowerModePolicy)] = [
        ("unmanaged", .unmanaged), ("off", .alwaysOff), ("on", .alwaysOn), ("battery", .onBatteryOnly),
        ("below", .onBatteryBelowThreshold),
    ]

    static let lowPower = Command(
        name: "lpm", aliases: ["lowpower", "low-power"],
        synopsis: "lpm [unmanaged|off|on|battery|below <pct>]",
        summary: "Let ChargeGuard manage macOS Low Power Mode",
        details: """
          unmanaged    leave Low Power Mode alone (default)
          off / on     keep it always off / always on
          battery      on while running on battery, off when plugged in
          below <pct>  on while on battery and at or below pct (5–95)
        Example: chargeguard lpm below 25
        """,
        group: .settings, arguments: 0...2, mutates: true,
        run: { inv in
            guard let text = inv.positional(0) else {
                return try show(inv) { "Low Power Mode policy: \(Format.lowPowerPolicy($0.config))" }
            }
            let policy = try ArgumentValue.choice(text, lowPowerChoices, name: "Low Power Mode policy", command: "lpm")
            var threshold: Int?
            if policy == .onBatteryBelowThreshold {
                guard let pct = inv.positional(1) else {
                    throw CLIError.usage("'lpm below' needs a percentage, e.g. chargeguard lpm below 20", command: "lpm")
                }
                threshold = try ArgumentValue.integer(pct, name: "The threshold", range: 5...95, command: "lpm")
            } else if inv.positional(1) != nil {
                throw CLIError.usage("Only 'lpm below' takes a percentage.", command: "lpm")
            }
            let status = try inv.session.updateConfig { config in
                config.lowPowerMode = policy
                if let threshold { config.lowPowerThreshold = threshold }
            }
            return try ControlCommands.finish(inv, status, "Low Power Mode policy: \(Format.lowPowerPolicy(status.config)).")
        })

    // MARK: Helpers

    /// Prints the current value of a setting (or the full status as JSON).
    private static func show(_ inv: Invocation, _ describe: (HelperStatus) -> String) throws -> ExitCode {
        let status = try inv.session.status()
        if inv.json { try Output.json(status) } else { Output.line(describe(status)) }
        return .success
    }
}

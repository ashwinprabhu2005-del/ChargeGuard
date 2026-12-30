import AppKit
import SwiftUI
import ChargeGuardShared
import ChargeGuardUI

// Renders every page / the popover / menu bar icons offscreen to PNG files using preview
// models (no helper, no I/O). Usage: ui-snapshots <output-dir> [filter-substring]
//        ui-snapshots --selftest   (runs the app-side logic checks; exit 1 on failure)
//        ui-snapshots --live-bench [seconds]   (CPU cost of the open popover)
//        ui-snapshots --sync-e2e <chargeguard-helper>   (see SyncE2E.swift)
//
// Output: <dir>/page-<name>-<dark|light>.png, popover-<variant>-<appearance>.png,
//         menubar-<variant>.png, window-<appearance>.png, window-min-<page>-<appearance>.png,
//         onboarding-<step>-<appearance>.png

@MainActor
func render<V: View>(_ view: V, size: NSSize, appearance: NSAppearance.Name, to url: URL) {
    let hosting = NSHostingView(rootView: view
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
    hosting.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: appearance)
    window.backgroundColor = appearance == .darkAqua ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.96, alpha: 1)
    window.contentView = hosting
    window.orderFrontRegardless()
    hosting.layoutSubtreeIfNeeded()
    // Let SwiftUI settle (async layout, onAppear, charts).
    for _ in 0..<6 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    hosting.layoutSubtreeIfNeeded()
    guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
        print("FAILED bitmap for \(url.lastPathComponent)"); return
    }
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    window.orderOut(nil)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    do { try png.write(to: url); print("wrote \(url.path)") } catch { print("FAILED \(url.path): \(error)") }
}

@MainActor
func writeImage(_ image: NSImage, to url: URL, appearance: NSAppearance.Name) {
    let size = NSSize(width: max(image.size.width, 1) * 4, height: max(image.size.height, 1) * 4)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let bg: NSColor = appearance == .darkAqua ? NSColor(white: 0.15, alpha: 1) : NSColor(white: 0.92, alpha: 1)
    bg.setFill()
    NSRect(origin: .zero, size: size).fill()
    NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
        if image.isTemplate {
            let tinted = NSImage(size: image.size, flipped: false) { r in
                image.draw(in: r)
                (appearance == .darkAqua ? NSColor.white : NSColor.black).set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(origin: .zero, size: size))
        } else {
            image.draw(in: NSRect(origin: .zero, size: size))
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: url)
        print("wrote \(url.path)")
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)

    let args = CommandLine.arguments
    if CommandLine.arguments.dropFirst().first == "--live-bench" {
        LiveBenchmark.run(seconds: CommandLine.arguments.dropFirst(2).first.flatMap(Double.init) ?? 10)
        exit(0)
    }
    if args.count > 1 && args[1] == "--selftest" {
        let failures = UISelfTest.run()
        for f in failures { print("FAIL \(f)") }
        print(failures.isEmpty ? "selftest: all checks passed" : "selftest: \(failures.count) failure(s)")
        exit(failures.isEmpty ? 0 : 1)
    }
    if args.count > 2 && args[1] == "--sync-e2e" {
        exit(SyncE2E.run(helperPath: args[2]) ? 0 : 1)
    }
    let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "snapshots")
    let filter = args.count > 2 ? args[2] : nil
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    func wanted(_ name: String) -> Bool { filter == nil || name.contains(filter!) }

    let appearances: [(NSAppearance.Name, String)] = [(.darkAqua, "dark"), (.aqua, "light")]

    for (appearance, tag) in appearances {
        // Pages
        for page in SidebarPage.allCases {
            let name = "page-\(page.rawValue)-\(tag)"
            guard wanted(name) else { continue }
            let model = AppModel.preview()
            render(PageView(page: page, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                   size: NSSize(width: 980, height: 1000), appearance: appearance,
                   to: outDir.appendingPathComponent(name + ".png"))
        }
        // Full window
        if wanted("window-\(tag)") {
            let model = AppModel.preview()
            render(MainWindowView(model: model), size: NSSize(width: 1100, height: 760), appearance: appearance,
                   to: outDir.appendingPathComponent("window-\(tag).png"))
        }
        if wanted("window-nohelper-\(tag)") {
            let model = AppModel.preview(helper: .notInstalled)
            render(MainWindowView(model: model), size: NSSize(width: 1100, height: 760), appearance: appearance,
                   to: outDir.appendingPathComponent("window-nohelper-\(tag).png"))
        }
        // The whole dashboard (health trend and history below the fold).
        if wanted("page-dashboard-tall-\(tag)") {
            let model = AppModel.preview()
            render(PageView(page: .dashboard, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                   size: NSSize(width: 980, height: 2300), appearance: appearance,
                   to: outDir.appendingPathComponent("page-dashboard-tall-\(tag).png"))
        }
        // Minimum window size (760×560): sidebar fit, wrapping chips.
        for page in [SidebarPage.dashboard, .chargeControl, .settings] {
            let name = "window-min-\(page.rawValue)-\(tag)"
            guard wanted(name) else { continue }
            let model = AppModel.preview()
            model.selectedPage = page
            render(MainWindowView(model: model), size: NSSize(width: 760, height: 560), appearance: appearance,
                   to: outDir.appendingPathComponent(name + ".png"))
        }
        if wanted("page-settings-systemlimit-\(tag)") {
            let model = AppModel.preview()
            model.helperStatus?.reading?.systemChargeLimit = 80
            render(PageView(page: .settings, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                   size: NSSize(width: 980, height: 1000), appearance: appearance,
                   to: outDir.appendingPathComponent("page-settings-systemlimit-\(tag).png"))
        }
        // Charge Control on a Mac without a charging key: Bypass on / off / lowering to a new limit / unavailable.
        for (variant, bypass, percent, limit, available) in [("bypass-on", true, 80, 80, true), ("bypass-off", false, 80, 80, true),
                                                              ("bypass-lowering", true, 80, 50, true),
                                                              ("bypass-unavailable", false, 80, 80, false)] {
            let name = "page-chargecontrol-\(variant)-\(tag)"
            guard wanted(name) else { continue }
            let model = AppModel.preview(mode: .limitReached, percent: percent, limit: limit)
            model.setPreviewAdapterMode(bypass: bypass, limit: limit, macOSLimitAvailable: available)
            render(PageView(page: .chargeControl, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                   size: NSSize(width: 980, height: 1500), appearance: appearance,
                   to: outDir.appendingPathComponent(name + ".png"))
        }
        if wanted("page-chargecontrol-skipfull-\(tag)") {
            let model = AppModel.preview(mode: .limitReached, percent: 60, limit: 60)
            model.setPreviewAdapterMode(bypass: true, limit: 60)
            model.setPreviewFullChargeSkip(needsRestart: true)
            render(PageView(page: .chargeControl, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                   size: NSSize(width: 980, height: 1100), appearance: appearance,
                   to: outDir.appendingPathComponent("page-chargecontrol-skipfull-\(tag).png"))
        }
        if wanted("page-chargecontrol-bypass-recalibrating-\(tag)") {
            // macOS charging to full over the limit, with the settings Bypass leaves unused switched on.
            let model = AppModel.preview(mode: .charging, percent: 71, limit: 55)
            model.setPreviewAdapterMode(bypass: true, limit: 55)
            model.config.heatProtection = true
            model.config.automaticDischarge = true
            model.helperStatus?.reading?.macOSChargingToFull = true
            render(PageView(page: .chargeControl, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                   size: NSSize(width: 980, height: 1500), appearance: appearance,
                   to: outDir.appendingPathComponent("page-chargecontrol-bypass-recalibrating-\(tag).png"))
        }
        for (variant, mode, percent, message) in [
            ("lowering", ControlMode.lowering, 91, "Lowering to 55% (now 91%) — macOS runs the Mac on battery until it gets there"),
            ("weakadapter", ControlMode.weakAdapter, 52, "The 20 W adapter can't keep up right now — the battery is helping (52%)"),
        ] {
            let name = "page-dashboard-\(variant)-\(tag)"
            guard wanted(name) else { continue }
            let model = AppModel.preview(mode: mode, percent: percent, limit: 55)
            model.setPreviewAdapterMode(bypass: true, limit: 55)
            model.battery.isCharging = false
            model.battery.batteryPowerW = -12
            model.battery.systemPowerW = 30
            model.battery.externalConnected = mode == .weakAdapter
            model.battery.adapter = AdapterInfo(watts: mode == .weakAdapter ? 20 : 65)
            model.helperStatus?.statusMessage = message
            render(PageView(page: .dashboard, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light),
                   size: NSSize(width: 980, height: 760), appearance: appearance,
                   to: outDir.appendingPathComponent(name + ".png"))
        }
        if wanted("sheet-schedule-\(tag)") {
            let entry = ScheduleEntry(weekdays: [2, 3, 4, 5, 6], hour: 7, minute: 30, action: .setLimit, value: 90,
                                      name: "Before work")
            render(ScheduleEditorSnapshot.view(entry: entry),
                   size: NSSize(width: 480, height: 640), appearance: appearance,
                   to: outDir.appendingPathComponent("sheet-schedule-\(tag).png"))
        }
        if wanted("window-error-\(tag)") {
            let model = AppModel.preview()
            model.lastError = "Battery is already at or below 80%"
            model.setPreviewErrorIsRefusal(true)
            render(MainWindowView(model: model), size: NSSize(width: 1100, height: 760), appearance: appearance,
                   to: outDir.appendingPathComponent("window-error-\(tag).png"))
        }
        for step in 0..<5 {
            let name = "onboarding-\(step)-\(tag)"
            guard wanted(name) else { continue }
            let model = AppModel.preview(helper: .notInstalled)
            model.setPreviewConflict(installed: true, running: false)
            render(OnboardingView.snapshot(model: model, stepIndex: step), size: NSSize(width: 620, height: 560),
                   appearance: appearance, to: outDir.appendingPathComponent(name + ".png"))
        }
        // Popover variants
        let popoverVariants: [(String, AppModel)] = [
            ("limit", AppModel.preview(mode: .limitReached, percent: 80, limit: 80)),
            ("charging", AppModel.preview(mode: .charging, percent: 62, limit: 80)),
            ("discharging", AppModel.preview(mode: .discharging, percent: 91, limit: 80)),
            ("nohelper", AppModel.preview(mode: .onBattery, percent: 45, limit: 45, plugged: false, helper: .notInstalled)),
            ("topup", AppModel.preview(mode: .topUp, percent: 86, limit: 80)),
            ("conflict-running", {
                let m = AppModel.preview(mode: .limitReached, percent: 80, limit: 80)
                m.setPreviewConflict(installed: true, running: true)
                return m
            }()),
            ("conflict-installed", {
                let m = AppModel.preview(mode: .charging, percent: 62, limit: 80)
                m.setPreviewConflict(installed: true, running: false)
                m.lastError = "Battery is already at or below 80%"
                m.setPreviewErrorIsRefusal(true)
                return m
            }()),
            ("extras", {
                let m = AppModel.preview(mode: .charging, percent: 62, limit: 80)
                m.prefs.popoverShowHealth = true
                m.prefs.popoverShowAdapter = true
                return m
            }()),
            ("bypass-note", {
                // Bypass holds the battery at the limit: the note says macOS may still draw a bolt.
                let m = AppModel.preview(mode: .limitReached, percent: 55, limit: 55)
                m.setPreviewAdapterMode(bypass: true, limit: 55)
                m.battery.isCharging = false
                m.battery.batteryPowerW = 0
                m.helperStatus?.statusMessage = "Limit 55% reached — battery resting, the Mac runs on adapter power"
                return m
            }()),
            ("weak-adapter", {
                // A 20 W adapter with a 38 W load: the battery helps.
                let m = AppModel.preview(mode: .limitReached, percent: 55, limit: 55)
                m.setPreviewAdapterMode(bypass: true, limit: 55)
                m.battery.isCharging = false
                m.battery.batteryPowerW = -18
                m.battery.systemPowerW = 38
                m.battery.adapter = AdapterInfo(watts: 20, name: "20W USB-C Power Adapter")
                m.helperStatus?.statusMessage = "Limit 55% reached — battery resting, the Mac runs on adapter power"
                return m
            }()),
            ("lasting-weak-adapter", {
                // The helper's status once a charger has fallen short for two minutes.
                let m = AppModel.preview(mode: .weakAdapter, percent: 52, limit: 55)
                m.setPreviewAdapterMode(bypass: true, limit: 55)
                m.battery.isCharging = false
                m.battery.batteryPowerW = -14
                m.battery.systemPowerW = 31
                m.battery.adapter = AdapterInfo(watts: 20, name: "20W USB-C Power Adapter")
                m.helperStatus?.statusMessage = "The 20 W adapter can't keep up right now — the battery is helping (52%)"
                return m
            }()),
            ("lowering", {
                // macOS brings the battery down to the limit after charging to full (65 W third-party charger).
                let m = AppModel.preview(mode: .lowering, percent: 91, limit: 55)
                m.setPreviewAdapterMode(bypass: true, limit: 55)
                m.battery.isCharging = false
                m.battery.externalConnected = false
                m.battery.batteryPowerW = -7
                m.battery.systemPowerW = 7
                m.battery.adapter = AdapterInfo(watts: 65)
                m.helperStatus?.statusMessage = "Lowering to 55% (now 91%) — macOS runs the Mac on battery until it gets there"
                return m
            }()),
            ("resting", {
                // Bypass: macOS isn't charging the battery a little under the limit.
                let m = AppModel.preview(mode: .resting, percent: 58, limit: 60)
                m.helperStatus?.statusMessage = "Resting at 58% — macOS isn't topping it up to 60%, the Mac runs on adapter power"
                return m
            }()),
            ("recalibrating", {
                // macOS charges to full over the Bypass limit to recalibrate the battery.
                let m = AppModel.preview(mode: .charging, percent: 71, limit: 55)
                m.setPreviewAdapterMode(bypass: true, limit: 55)
                m.battery.adapter = AdapterInfo(watts: 65)
                m.helperStatus?.reading?.macOSChargingToFull = true
                m.helperStatus?.statusMessage = "macOS is charging to 100% to recalibrate the battery — 55% applies again afterwards"
                return m
            }()),
            ("systemlimit", {
                // macOS 26.4+ Charge Limit below 100% (System Settings › Battery).
                let m = AppModel.preview(mode: .limitReached, percent: 80, limit: 80)
                m.helperStatus?.reading?.systemChargeLimit = 80
                return m
            }()),
        ]
        for (variant, model) in popoverVariants {
            let name = "popover-\(variant)-\(tag)"
            guard wanted(name) else { continue }
            render(PopoverView(model: model), size: NSSize(width: 460, height: 760), appearance: appearance,
                   to: outDir.appendingPathComponent(name + ".png"))
        }
    }

    // Menu bar icons
    let iconVariants: [(String, AppModel)] = [
        ("charging", AppModel.preview(mode: .charging, percent: 62)),
        ("limit", AppModel.preview(mode: .limitReached, percent: 80)),
        ("resting", AppModel.preview(mode: .resting, percent: 58, limit: 60)),
        ("lowering", AppModel.preview(mode: .lowering, percent: 91, limit: 55)),
        ("weak", AppModel.preview(mode: .weakAdapter, percent: 52, limit: 55)),
        ("discharging", AppModel.preview(mode: .discharging, percent: 91)),
        ("battery", AppModel.preview(mode: .onBattery, percent: 23, plugged: false)),
        ("heat", AppModel.preview(mode: .heatProtection, percent: 70)),
    ]
    for (variant, model) in iconVariants {
        for style in MenuBarIconStyle.allCases {
            let name = "menubar-\(variant)-\(style.rawValue)"
            guard wanted(name) else { continue }
            model.prefs.menuBarStyle = style
            model.prefs.menuBarShowPower = (variant == "charging")
            let img = StatusIconRenderer.image(for: model)
            writeImage(img, to: outDir.appendingPathComponent(name + ".png"), appearance: .darkAqua)
        }
    }
    print("done")
}

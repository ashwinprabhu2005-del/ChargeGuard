import AppKit
import SwiftUI
import ChargeGuardShared
import ChargeGuardUI

// Renders every page / the popover / menu bar icons offscreen to PNG files using preview
// models (no helper, no I/O). Usage: ui-snapshots <output-dir> [filter-substring]
//
// Output: <dir>/page-<name>-<dark|light>.png, popover-<variant>-<appearance>.png,
//         menubar-<variant>.png, window-<appearance>.png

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
        // Popover variants
        let popoverVariants: [(String, AppModel)] = [
            ("limit", AppModel.preview(mode: .limitReached, percent: 80, limit: 80)),
            ("charging", AppModel.preview(mode: .charging, percent: 62, limit: 80)),
            ("discharging", AppModel.preview(mode: .discharging, percent: 91, limit: 80)),
            ("nohelper", AppModel.preview(mode: .onBattery, percent: 45, limit: 45, plugged: false, helper: .notInstalled)),
        ]
        for (variant, model) in popoverVariants {
            let name = "popover-\(variant)-\(tag)"
            guard wanted(name) else { continue }
            render(PopoverView(model: model), size: NSSize(width: 460, height: 560), appearance: appearance,
                   to: outDir.appendingPathComponent(name + ".png"))
        }
    }

    // Menu bar icons
    let iconVariants: [(String, AppModel)] = [
        ("charging", AppModel.preview(mode: .charging, percent: 62)),
        ("limit", AppModel.preview(mode: .limitReached, percent: 80)),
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

import AppKit
import SwiftUI

/// `ui-snapshots --live-bench [seconds]`: what the open popover costs. Shows the real
/// `PopoverView` with live sampling (preview settings, no helper) in a small window that does
/// not take focus, once per setup, so the cost of each part can be read off.
///
/// Compare instructions, not CPU percent: the same work takes a very different share of time
/// depending on which core and clock speed macOS picks.
@MainActor
public enum LiveBenchmark {
    public static func run(seconds: Double) {
        // Looks up the names and icons of the apps in use, a one-time cost per app.
        measure(nil, seconds) { $0.popoverAppColumns = .both }
        measure("sensors only", seconds) { $0.popoverShowApps = false }
        measure("+ apps: CPU", seconds) { $0.popoverAppColumns = .cpu }
        measure("+ apps: GPU", seconds) { $0.popoverAppColumns = .gpu }
        measure("+ apps: both", seconds) { $0.popoverAppColumns = .both }
    }

    private static func measure(_ title: String?, _ seconds: Double, setup: (inout AppPreferences) -> Void) {
        let model = AppModel.preview(mode: .limitReached, percent: 55, limit: 55)
        model.prefs.popoverShowAdapter = true
        setup(&model.prefs)
        model.appUsage = []
        let hosting = NSHostingController(rootView: PopoverView(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        window.level = .floating
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        window.orderFrontRegardless()
        model.runtime.popoverVisible = true
        model.updateLiveSampling()

        spin(3) // opening the window and the first samples are not the steady state
        let before = instructions(), children = childCPUSeconds(), start = Date()
        spin(seconds)
        let elapsed = Date().timeIntervalSince(start)
        if let title { print(String(format: "%@: %.1f M instructions/s in the app, ps %.2f%% CPU",
                     title.padding(toLength: 13, withPad: " ", startingAt: 0),
                     Double(instructions() - before) / elapsed / 1_000_000,
                     (childCPUSeconds() - children) / elapsed * 100)) }
        model.runtime.popoverVisible = false
        model.updateLiveSampling()
        window.contentViewController = nil
        window.close()
    }

    private static func spin(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(mode: .default, before: end) }
    }

    private static func instructions() -> UInt64 {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return info.ri_instructions
    }

    private static func childCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_CHILDREN, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
}

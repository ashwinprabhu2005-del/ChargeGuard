import AppKit
import SwiftUI
import BatteryKit

/// The rows of the popover's app list, drawn by one plain view (see LivePainting). Only the
/// rows that changed are repainted.
struct PopoverAppUsageRows: NSViewRepresentable {
    static let rowHeight: CGFloat = 21
    static let columnWidth: CGFloat = 54
    static let columnSpacing: CGFloat = 8

    let model: AppModel
    let columns: AppUsageColumns

    static var height: CGFloat { CGFloat(AppModel.appUsageRows) * rowHeight }

    func makeNSView(context: Context) -> PopoverAppUsageView { PopoverAppUsageView() }

    func updateNSView(_ view: PopoverAppUsageView, context: Context) { view.follow(model, columns: columns) }

    static func dismantleNSView(_ view: PopoverAppUsageView, coordinator: ()) { view.stopFollowing() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PopoverAppUsageView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: Self.height)
    }
}

final class PopoverAppUsageView: LivePaintedView {
    private weak var model: AppModel?
    private var apps: [AppUsage] = []
    private var columns: AppUsageColumns = .both
    private var rows: [CALayer] = []

    private static let nameFont = NSFont.systemFont(ofSize: 12)
    private let names = LineCache(font: nameFont)
    private let values = LineCache(font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold))

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Apps using power")
    }

    required init?(coder: NSCoder) { nil }

    func follow(_ model: AppModel, columns: AppUsageColumns) {
        guard model !== self.model || columns != self.columns else { return }
        self.model = model
        show(apps, columns: columns)
        startFollowing()
    }

    override func refresh() {
        if let model { show(model.appUsage, columns: columns) }
    }

    /// Returns the rows whose content changed (all of them when the columns do).
    @discardableResult
    func show(_ new: [AppUsage], columns: AppUsageColumns) -> [Int] {
        let old = apps, columnsChanged = columns != self.columns
        apps = new
        self.columns = columns
        let changed = (0..<max(old.count, new.count)).filter { index in
            columnsChanged || index >= old.count || index >= new.count || old[index] != new[index]
        }
        // The first row doubles as the "Measuring…" note.
        if old.isEmpty != new.isEmpty { repaint() } else { paint(changed) }
        return changed
    }

    // MARK: Painting

    override func repaint() { paint(Array(0..<AppModel.appUsageRows)) }

    private func paint(_ indices: [Int]) {
        guard !indices.isEmpty else { return }
        painting { window, layer in
            while rows.count < AppModel.appUsageRows {
                let row = CALayer()
                layer.addSublayer(row)
                rows.append(row)
            }
            for index in indices where index < rows.count {
                rows[index].frame = rect(ofRow: index)
                rows[index].contentsScale = window.backingScaleFactor
                rows[index].contents = image(ofRow: index, in: window)
            }
        }
    }

    private func rect(ofRow index: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(index) * PopoverAppUsageRows.rowHeight, width: bounds.width,
               height: PopoverAppUsageRows.rowHeight)
    }

    /// nil for an empty row.
    private func image(ofRow index: Int, in window: NSWindow) -> CGImage? {
        let size = NSSize(width: bounds.width, height: PopoverAppUsageRows.rowHeight)
        let baseline = (size.height - Self.nameFont.capHeight) / 2
        if apps.isEmpty && index == 0 {
            return LivePainting.image(size: size, in: window) { context in
                LivePainting.draw(names.line("Measuring…"), .secondaryLabelColor, at: CGPoint(x: 0, y: baseline), in: context)
            }
        }
        guard index < apps.count else { return nil }
        let app = apps[index]
        return LivePainting.image(size: size, in: window) { context in
            let icon = CGRect(x: 0, y: (size.height - 16) / 2, width: 16, height: 16)
            if let image = PopoverAppIcon.icon(for: app) { context.draw(image, in: icon) }

            var right = size.width
            @MainActor func value(_ percent: Double) {
                let line = values.line(String(format: "%.1f%%", percent))
                LivePainting.draw(line, percent > 0 ? .labelColor : .tertiaryLabelColor,
                                  at: CGPoint(x: right - LivePainting.width(of: line), y: baseline), in: context)
                right -= PopoverAppUsageRows.columnWidth + PopoverAppUsageRows.columnSpacing
            }
            if columns.showsGPU { value(app.gpuPercent) }
            if columns.showsCPU { value(app.cpuPercent) }

            let left = icon.maxX + 8
            var name = names.line(app.name)
            if LivePainting.width(of: name) > right - left {
                name = CTLineCreateTruncatedLine(name, right - left, .middle, names.line("…")) ?? name
            }
            LivePainting.draw(name, .labelColor, at: CGPoint(x: left, y: baseline), in: context)
        }
    }

    // MARK: Accessibility: one element per row, made only when VoiceOver asks

    override func accessibilityChildren() -> [Any]? {
        apps.enumerated().map { index, app in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityParent(self)
            element.setAccessibilityLabel(Self.description(of: app, columns: columns))
            var frame = rect(ofRow: index)
            frame.origin.y = bounds.height - frame.maxY // relative to the parent, from the bottom
            element.setAccessibilityFrameInParentSpace(frame)
            return element
        }
    }

    static func description(of app: AppUsage, columns: AppUsageColumns) -> String {
        var parts = [app.name]
        if columns.showsCPU { parts.append(String(format: "CPU %.1f percent", app.cpuPercent)) }
        if columns.showsGPU { parts.append(String(format: "GPU %.1f percent", app.gpuPercent)) }
        return parts.joined(separator: ", ")
    }
}

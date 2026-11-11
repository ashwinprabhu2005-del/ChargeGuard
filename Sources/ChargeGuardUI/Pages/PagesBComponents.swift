import AppKit
import SwiftUI
import ChargeGuardShared

// Small building blocks shared by the "Pages B" screens (Schedule, Shortcuts, Popover,
// Menubar, Other, Settings, Help). Everything here is prefixed `PB` so it can never clash
// with types other UI modules add to ChargeGuardUI. These complement — never replace —
// the frozen kit in Components.swift (CGCard, SettingRow, ToggleRow, …).

// MARK: - Page header

/// Large title + one-line explanation shown at the top of a page.
struct PBPageHeader: View {
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 26, weight: .bold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Bindings

@MainActor
enum PBBinding {
    /// Two-way binding to a `ChargeConfig` field that routes every write through
    /// `AppModel.updateConfig` (validation + debounced push to the helper).
    static func config<T>(_ model: AppModel, _ keyPath: WritableKeyPath<ChargeConfig, T>) -> Binding<T> {
        Binding(
            get: { model.config[keyPath: keyPath] },
            set: { newValue in model.updateConfig { $0[keyPath: keyPath] = newValue } }
        )
    }
}

// MARK: - Dividers, notes, badges

/// Hairline divider used between rows inside a card.
struct PBDivider: View {
    var leadingInset: CGFloat = 0
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
            .padding(.leading, leadingInset)
    }
}

/// Inline explanation with an icon, e.g. "Schedules run inside the helper…".
struct PBNote: View {
    let text: String
    var symbol: String = "info.circle"
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Coloured capsule with a dot, used for connection states and small flags.
struct PBStatusBadge: View {
    let text: String
    let color: Color
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.caption.weight(.bold))
            } else {
                Circle().frame(width: 7, height: 7)
            }
            Text(text).font(.callout.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(color.opacity(0.14)))
        .accessibilityElement(children: .combine)
    }
}

/// Icon in a tinted rounded square (list leading icon).
struct PBIconTile: View {
    let symbol: String
    var tint: Color = .accentColor
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                    .fill(tint.opacity(0.15))
            )
            .accessibilityHidden(true)
    }
}

/// Monospaced code snippet in a subtle rounded box (URLs, commands, paths).
struct PBCodeText: View {
    let text: String
    var lineLimit: Int? = 1

    var body: some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .lineLimit(lineLimit)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            )
    }
}

/// Key/value line used in info cards ("Helper version   1.0.0").
struct PBInfoRow<Value: View>: View {
    let label: String
    let value: Value

    init(_ label: String, @ViewBuilder value: () -> Value) {
        self.label = label
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            value.multilineTextAlignment(.trailing)
        }
        .font(.callout)
    }
}

extension PBInfoRow where Value == Text {
    init(_ label: String, _ value: String) {
        self.init(label) { Text(value) }
    }
}

// MARK: - Buttons

/// Compact capsule button style for secondary actions inside rows (Copy, Run, Reveal…).
struct PBSmallButtonStyle: ButtonStyle {
    var tint: Color = .primary
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        PBSmallButtonBody(configuration: configuration, tint: tint, prominent: prominent)
    }
}

private struct PBSmallButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.callout.weight(.medium))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(prominent ? Color.white : tint)
            .background(
                Capsule().fill(prominent
                               ? Color.accentColor.opacity(configuration.isPressed ? 0.75 : 1)
                               : Color.primary.opacity(configuration.isPressed ? 0.16 : (hovering ? 0.12 : 0.08)))
            )
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

/// Round icon-only button that appears on row hover (duplicate, delete…).
struct PBIconButton: View {
    let symbol: String
    let help: String
    var tint: Color = .secondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// "Copy" button that puts `text` on the general pasteboard and briefly confirms.
struct PBCopyButton: View {
    let text: String
    var label: String = "Copy"
    @State private var copied = false

    var body: some View {
        Button {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
                .frame(minWidth: 62)
        }
        .buttonStyle(PBSmallButtonStyle(tint: copied ? .green : .primary))
        .help("Copy “\(text)” to the clipboard")
    }
}

// MARK: - Layout helpers

/// Places two subviews side by side (leading flexible, trailing fixed width) when the
/// proposed width is at least `breakpoint`; otherwise stacks every subview vertically.
/// Used for "settings + live preview" pages so they work from 760 to 1200 pt wide.
struct PBAdaptiveColumns: Layout {
    var breakpoint: CGFloat = 820
    var trailingWidth: CGFloat = 360
    var spacing: CGFloat = 22

    private func isSideBySide(_ width: CGFloat, count: Int) -> Bool {
        count == 2 && width >= breakpoint
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? breakpoint
        if isSideBySide(width, count: subviews.count) {
            let lead = subviews[0].sizeThatFits(ProposedViewSize(width: width - trailingWidth - spacing, height: nil))
            let trail = subviews[1].sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil))
            return CGSize(width: width, height: max(lead.height, trail.height))
        }
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let total = heights.reduce(0, +) + spacing * CGFloat(max(subviews.count - 1, 0))
        return CGSize(width: width, height: total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if isSideBySide(bounds.width, count: subviews.count) {
            let leadWidth = bounds.width - trailingWidth - spacing
            subviews[0].place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: leadWidth, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX + leadWidth + spacing, y: bounds.minY), anchor: .topLeading,
                              proposal: ProposedViewSize(width: trailingWidth, height: nil))
            return
        }
        var y = bounds.minY
        for subview in subviews {
            let proposal = ProposedViewSize(width: bounds.width, height: nil)
            let size = subview.sizeThatFits(proposal)
            subview.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: proposal)
            y += size.height + spacing
        }
    }
}

/// Renders `content` at its natural (ideal) size and scales it down uniformly so it fits
/// the available width — used for the live popover preview.
struct PBScaledToFit<Content: View>: View {
    var maxScale: CGFloat = 1
    @ViewBuilder var content: Content

    @State private var naturalSize: CGSize = .zero
    @State private var availableWidth: CGFloat = 0

    private var scale: CGFloat {
        guard naturalSize.width > 0, availableWidth > 0 else { return 1 }
        return min(maxScale, availableWidth / naturalSize.width)
    }

    var body: some View {
        content
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { naturalSize = $0 }
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: naturalSize.width * scale, height: naturalSize.height * scale, alignment: .topLeading)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }
}

// MARK: - Files

@MainActor
enum PBFiles {
    /// Shows `path` selected in Finder; when it does not exist yet, opens the closest
    /// existing parent folder instead. Returns false when nothing could be shown.
    @discardableResult
    static func reveal(_ path: String) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            return true
        }
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty, parent != "/" {
            if fm.fileExists(atPath: parent) {
                NSWorkspace.shared.open(URL(fileURLWithPath: parent, isDirectory: true))
                return true
            }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }

    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

// MARK: - Formatting

enum PBFormat {
    /// "30 min", "1 h", "1 h 30 min".
    static func duration(minutes: Int) -> String {
        let m = max(0, minutes)
        if m < 60 { return "\(m) min" }
        let hours = m / 60, rest = m % 60
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }
}

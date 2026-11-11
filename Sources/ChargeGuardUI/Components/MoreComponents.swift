import SwiftUI
import ChargeGuardShared

// Additional shared UI pieces (owned by the Pages-A agent). Everything here is additive:
// the frozen kit in Components.swift keeps its signatures, these are new building blocks
// that any page may use.

// MARK: - Page header

/// Large page title with a one-line description, shown at the top of settings pages.
public struct CGPageHeader: View {
    let title: String
    let subtitle: String?
    let symbol: String?
    /// `symbol` adds the same accent icon tile the other pages use in their headers.
    public init(_ title: String, subtitle: String? = nil, symbol: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
    }
    public var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                    )
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: symbol == nil ? 4 : 3) {
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(symbol == nil ? .body : .callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 2)
    }
}

// MARK: - Section

/// A `SectionHeader` with its cards, spaced tighter than the gaps between sections so
/// each header visibly belongs to the content under it.
public struct CGSection<Content: View>: View {
    let title: String
    let symbol: String?
    let help: String?
    let content: Content
    public init(_ title: String, symbol: String? = nil, help: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.help = help
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title, symbol: symbol, help: help)
            content
        }
    }
}

// MARK: - Progress bar

/// Thin rounded progress bar with an explicit tint (the system ProgressView drops its
/// tint in inactive windows).
public struct CGProgressBar: View {
    let value: Double
    let tint: Color
    public init(value: Double, tint: Color = .accentColor) {
        self.value = value
        self.tint = tint
    }
    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(tint.opacity(0.16))
                Capsule().fill(tint)
                    .frame(width: max(geo.size.width * min(max(value, 0), 1), 6))
            }
        }
        .frame(height: 6)
        .animation(.smooth(duration: 0.4), value: value)
        .accessibilityElement()
        .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded())) percent")
    }
}

// MARK: - Card header

/// Title row inside a card: tinted glyph + headline, with an optional trailing accessory
/// (pickers, buttons, badges).
public struct CGCardHeader<Accessory: View>: View {
    let title: String
    let symbol: String?
    let accessory: Accessory
    public init(_ title: String, symbol: String? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.symbol = symbol
        self.accessory = accessory()
    }
    public var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 22)
            }
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory
        }
    }
}

extension CGCardHeader where Accessory == EmptyView {
    public init(_ title: String, symbol: String? = nil) {
        self.init(title, symbol: symbol) { EmptyView() }
    }
}

// MARK: - Mode chip

/// Capsule showing the current control mode with its glyph and colour.
public struct CGModeChip: View {
    let mode: ControlMode
    let title: String?
    public init(mode: ControlMode, title: String? = nil) {
        self.mode = mode
        self.title = title
    }
    public var body: some View {
        let tint = CGTheme.color(for: mode)
        HStack(spacing: 6) {
            Image(systemName: CGTheme.symbol(for: mode))
                .font(.caption.weight(.bold))
            Text(title ?? mode.title)
                .font(.callout.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.15)))
        .overlay(Capsule().strokeBorder(tint.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mode: \(title ?? mode.title)")
    }
}

// MARK: - Status dot

/// Small filled circle used next to state labels ("Connected", "Enabled", …).
public struct CGStatusDot: View {
    let color: Color
    public init(_ color: Color) { self.color = color }
    public var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .overlay(Circle().strokeBorder(color.opacity(0.35), lineWidth: 3).scaleEffect(1.6))
            .accessibilityHidden(true)
    }
}

// MARK: - Note box

/// Inset explanation box inside a card: icon + text on a lightly tinted background.
public struct CGNoteBox: View {
    let title: String?
    let text: String
    let symbol: String
    let tint: Color
    public init(_ text: String, title: String? = nil, symbol: String = "info.circle", tint: Color = .accentColor) {
        self.text = text
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }
    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(title).font(.callout.weight(.semibold))
                }
                Text(text)
                    .font(.callout)
                    .foregroundStyle(title == nil ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tint.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.16), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Card divider

/// Hairline separator between rows inside a card.
public struct CGRowDivider: View {
    let inset: CGFloat
    public init(inset: CGFloat = 0) { self.inset = inset }
    public var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
            .padding(.leading, inset)
    }
}

// MARK: - Equal-height cards

private struct CGCardFillsHeightKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// When true, `CGCard` stretches to the height it is offered (used inside
    /// `CGAdaptiveGrid` so all cards in a row share one height).
    public var cgCardFillsHeight: Bool {
        get { self[CGCardFillsHeightKey.self] }
        set { self[CGCardFillsHeightKey.self] = newValue }
    }
}

extension View {
    /// Lets `CGCard`s inside this view stretch to the height offered by their container.
    public func cgCardFillsHeight(_ fills: Bool = true) -> some View {
        environment(\.cgCardFillsHeight, fills)
    }
}

// MARK: - Adaptive grid

/// Lays children out in equal-width columns, as many as fit (at least `minColumnWidth`
/// each, at most `maxColumns`), with every child in a row given the row's height.
/// With `balanced`, the column count is reduced until the rows are evenly filled
/// (8 tiles → 4×2 or 2×4, never 3+3+2). Falls back to a single column on narrow widths.
public struct CGAdaptiveGrid: Layout {
    var minColumnWidth: CGFloat
    var maxColumns: Int
    var spacing: CGFloat
    var balanced: Bool

    public init(minColumnWidth: CGFloat = 180, maxColumns: Int = 4, spacing: CGFloat = 14, balanced: Bool = true) {
        self.minColumnWidth = minColumnWidth
        self.maxColumns = max(1, maxColumns)
        self.spacing = spacing
        self.balanced = balanced
    }

    func columnCount(width: CGFloat, items: Int) -> Int {
        guard items > 0 else { return 1 }
        var cols = Int((width + spacing) / (minColumnWidth + spacing))
        cols = min(max(cols, 1), maxColumns, items)
        if balanced {
            while cols > 1 && items % cols != 0 { cols -= 1 }
        }
        return cols
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> (cols: Int, colWidth: CGFloat, heights: [CGFloat]) {
        let cols = columnCount(width: width, items: subviews.count)
        let colWidth = max(0, (width - spacing * CGFloat(cols - 1)) / CGFloat(cols))
        var heights: [CGFloat] = []
        var index = 0
        while index < subviews.count {
            let end = min(index + cols, subviews.count)
            let h = subviews[index..<end]
                .map { $0.sizeThatFits(ProposedViewSize(width: colWidth, height: nil)).height }
                .max() ?? 0
            heights.append(h)
            index = end
        }
        return (cols, colWidth, heights)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? (minColumnWidth * CGFloat(min(maxColumns, max(subviews.count, 1))))
        let layout = rows(subviews, width: width)
        let height = layout.heights.reduce(0, +) + spacing * CGFloat(max(layout.heights.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = rows(subviews, width: bounds.width)
        var y = bounds.minY
        for (row, height) in layout.heights.enumerated() {
            for col in 0..<layout.cols {
                let i = row * layout.cols + col
                guard i < subviews.count else { break }
                let x = bounds.minX + CGFloat(col) * (layout.colWidth + spacing)
                subviews[i].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                  proposal: ProposedViewSize(width: layout.colWidth, height: height))
            }
            y += height + spacing
        }
    }
}

// MARK: - Choice chips

/// Row of small selectable capsules (e.g. charge-limit presets).
public struct CGChoiceChips<Value: Hashable>: View {
    let options: [Value]
    let selection: Value?
    let label: (Value) -> String
    let action: (Value) -> Void
    public init(_ options: [Value], selection: Value?, label: @escaping (Value) -> String,
                action: @escaping (Value) -> Void) {
        self.options = options
        self.selection = selection
        self.label = label
        self.action = action
    }
    public var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.self) { option in
                CGChoiceChip(title: label(option), selected: option == selection) { action(option) }
            }
        }
    }
}

private struct CGChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(selected ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(
                    Capsule().fill(selected ? Color.accentColor
                                   : Color.primary.opacity(hovering ? 0.12 : 0.07))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Config bindings

extension AppModel {
    /// A binding to one `ChargeConfig` field that writes through `updateConfig`
    /// (validated, pushed to the helper).
    public func chargeConfigBinding<Value>(_ keyPath: WritableKeyPath<ChargeConfig, Value>) -> Binding<Value> {
        Binding(get: { self.config[keyPath: keyPath] },
                set: { newValue in self.updateConfig { $0[keyPath: keyPath] = newValue } })
    }
}

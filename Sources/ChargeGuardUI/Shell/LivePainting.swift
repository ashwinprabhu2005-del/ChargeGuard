import AppKit
import SwiftUI

// Painting for the popover's second-by-second values.
//
// A changed `Text` makes SwiftUI re-evaluate, re-measure and re-render the popover, and Core
// Animation then redraws the text through Metal; that cost several times more than reading the
// sensors did. The views here watch the model themselves and put a small bitmap,
// already in the display's colours, straight into their layer. Measure changes with
// `ui-snapshots --live-bench`.

@MainActor
enum LivePainting {
    /// A bitmap for a layer's contents, painted with the origin at the bottom left.
    static func image(size: NSSize, in window: NSWindow, _ paint: (CGContext) -> Void) -> CGImage? {
        let scale = window.backingScaleFactor
        // In the display's own colours, or Core Animation renders every image again to convert it.
        guard size.width >= 1, size.height >= 1,
              let space = window.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((size.width * scale).rounded(.up)),
                                      height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                          | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        paint(context)
        return context.makeImage()
    }

    static func draw(_ line: CTLine, _ color: NSColor, at point: CGPoint, in context: CGContext) {
        context.setFillColor(color.cgColor)
        context.textPosition = point
        CTLineDraw(line, context)
    }

    static func width(of line: CTLine) -> CGFloat { CTLineGetTypographicBounds(line, nil, nil, nil) }
}

/// Typeset text by content: percentages and names repeat a lot.
@MainActor
final class LineCache {
    private let font: NSFont
    private var lines: [String: CTLine] = [:]

    init(font: NSFont) { self.font = font }

    func line(_ text: String) -> CTLine {
        if let known = lines[text] { return known }
        if lines.count > 300 { lines.removeAll() }
        // The colour comes from the context, so a line fits light and dark, busy and idle.
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        lines[text] = line
        return line
    }
}

/// Base of the views that paint model values: repaints when the values read in `refresh`
/// change, and completely when size, display or appearance do.
class LivePaintedView: NSView {
    /// Tells the current observation from one that was replaced or stopped.
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.isGeometryFlipped = true
        layer = root // set before wantsLayer: the view manages its own layer contents
        wantsLayer = true
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// Reads the model and repaints what changed. Subclasses override.
    func refresh() {}
    /// Repaints everything from the values read last. Subclasses override.
    func repaint() {}

    func startFollowing() {
        generation += 1
        // Not right here: SwiftUI records what is read during its own updates, and would
        // re-evaluate the popover on every change after all.
        DispatchQueue.main.async { [weak self, generation] in self?.follow(generation) }
    }

    func stopFollowing() { generation += 1 }

    private func follow(_ current: Int) {
        guard generation == current else { return }
        withObservationTracking { refresh() } onChange: { [weak self] in
            // Called just before the value changes; read it on the next turn.
            Task { @MainActor [weak self] in self?.follow(current) }
        }
    }

    /// Runs `body` with the view's light or dark colours and without layer cross-fades.
    func painting(_ body: (NSWindow, CALayer) -> Void) {
        guard let window, let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance { body(window, layer) }
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { repaint() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        repaint()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        repaint()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { repaint() }
    }
}

/// One line of text that follows the model values read in `text`. Fills the width it is given.
struct LiveText: NSViewRepresentable {
    var size: CGFloat = 12
    var alignment: NSTextAlignment = .right
    let text: @MainActor () -> String

    func makeNSView(context: Context) -> LiveTextView { LiveTextView(size: size, alignment: alignment) }

    func updateNSView(_ view: LiveTextView, context: Context) {
        view.text = text
        view.startFollowing()
    }

    static func dismantleNSView(_ view: LiveTextView, coordinator: ()) { view.stopFollowing() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveTextView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 80, height: (size * 1.25).rounded(.up))
    }
}

final class LiveTextView: LivePaintedView {
    var text: @MainActor () -> String = { "" }
    private(set) var shown = ""
    private let font: NSFont
    private let alignment: NSTextAlignment
    private let lines: LineCache

    init(size: CGFloat, alignment: NSTextAlignment) {
        font = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        self.alignment = alignment
        lines = LineCache(font: font)
        super.init(frame: .zero)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { nil }

    override func refresh() {
        let new = text()
        guard new != shown else { return }
        shown = new
        repaint()
    }

    override func repaint() {
        painting { window, layer in
            layer.contentsScale = window.backingScaleFactor
            layer.contents = LivePainting.image(size: bounds.size, in: window) { context in
                let line = lines.line(shown)
                let x = alignment == .right ? bounds.width - LivePainting.width(of: line) : 0
                LivePainting.draw(line, .labelColor, at: CGPoint(x: x, y: (bounds.height - font.capHeight) / 2), in: context)
            }
        }
    }

    override func accessibilityValue() -> Any? { shown }
}

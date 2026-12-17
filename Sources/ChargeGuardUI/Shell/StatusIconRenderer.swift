import AppKit
import ChargeGuardShared

/// Draws the menu bar icon: a battery outline with a proportional fill, an optional mode
/// glyph knocked out of the battery (bolt, pause, minus, flame, sailboat…), and optional text
/// (percent, battery power, temperature, time remaining).
///
/// The image is vector-drawn through a drawing handler, so it is re-rendered at the screen's
/// backing scale and stays crisp. Monochrome icons are template images (macOS tints them for
/// light/dark menu bars and the highlighted state); colourful icons resolve dynamic colours
/// against the menu bar's appearance at draw time.
public enum StatusIconRenderer {
    /// Renders the menu bar image (template or colored) for the current model + prefs.
    @MainActor
    public static func image(for model: AppModel) -> NSImage {
        image(for: content(for: model))
    }

    // MARK: Content (what to draw), separated from drawing so callers can diff it cheaply.

    enum Glyph: String, Sendable {
        case bolt = "bolt.fill"
        case pause = "pause.fill"
        case minus = "minus"
        case flame = "flame.fill"
        case sailboat = "sailboat.fill"
        case plug = "powerplug.fill"
        case calibrate = "arrow.triangle.2.circlepath"
        case warning = "exclamationmark"

        /// Bar-shaped glyphs are cut out of the fill instead of drawn on top of it.
        var cutsOutOfFill: Bool { self == .pause || self == .minus }
    }

    enum Tint: Sendable {
        case neutral, green, blue, orange, red, purple

        var color: NSColor {
            switch self {
            case .neutral: return .labelColor
            case .green: return .systemGreen
            case .blue: return .systemBlue
            case .orange: return .systemOrange
            case .red: return .systemRed
            case .purple: return .systemPurple
            }
        }
    }

    struct Content: Equatable, Sendable {
        var style: MenuBarIconStyle
        var hasBattery: Bool
        var fraction: Double
        var percentText: String
        var extras: [String]
        var glyph: Glyph?
        var colorful: Bool
        var tint: Tint
        var accessibilityLabel: String
    }

    @MainActor
    static func content(for model: AppModel) -> Content {
        let prefs = model.prefs
        let b = model.battery
        // One display setting for the whole app (Other › Show Hardware Percentage).
        let percent = model.displayPercent
        let clamped = min(max(percent, 0), 100)
        let mode = model.mode

        var extras: [String] = []
        if b.hasBattery {
            if prefs.menuBarShowPower { extras.append(ShellFormat.compactWatts(b.batteryPowerW)) }
            if prefs.menuBarShowTemperature, b.temperatureC > 0 { extras.append(String(format: "%.0f°", b.temperatureC)) }
            if prefs.menuBarShowTimeRemaining, let m = ShellFormat.remainingMinutes(model) { extras.append(ShellFormat.clock(minutes: m)) }
        }

        let glyph = prefs.menuBarShowStatusGlyph ? glyph(for: mode, battery: b) : nil
        var tint = tint(for: mode)
        if !b.externalConnected && clamped <= 10 { tint = .red }

        let label = b.hasBattery ? "Battery \(clamped)%, \(model.statusMessage)" : "ChargeGuard, \(model.statusMessage)"
        return Content(style: prefs.menuBarStyle, hasBattery: b.hasBattery, fraction: Double(clamped) / 100,
                       percentText: "\(clamped)%", extras: extras, glyph: glyph, colorful: prefs.menuBarColorful,
                       tint: tint, accessibilityLabel: label)
    }

    static func glyph(for mode: ControlMode, battery b: BatterySnapshot) -> Glyph? {
        switch mode {
        case .charging, .topUp: return .bolt
        case .full: return .plug
        case .limitReached, .resting, .paused: return .pause
        case .sailing: return .sailboat
        case .discharging, .lowering: return .minus
        case .weakAdapter: return .warning
        case .heatProtection: return .flame
        case .calibrating: return .calibrate
        case .unsupported: return .warning
        case .disabled, .onBattery:
            // macOS is in charge: mirror what the system battery icon would show.
            if b.isCharging { return .bolt }
            return b.externalConnected ? .plug : nil
        }
    }

    static func tint(for mode: ControlMode) -> Tint {
        switch mode {
        case .charging, .topUp, .full: return .green
        case .limitReached, .resting, .sailing, .paused: return .blue
        case .discharging, .lowering, .weakAdapter: return .orange
        case .heatProtection: return .red
        case .calibrating: return .purple
        case .disabled, .unsupported, .onBattery: return .neutral
        }
    }

    // MARK: Drawing

    /// Menu bar height; the image is vertically centred by the status bar button.
    static let height: CGFloat = 22

    enum Metrics {
        static let bodySize = CGSize(width: 23, height: 11.5)
        static let stroke: CGFloat = 1
        static let cornerRadius: CGFloat = 3.4
        static let nubSize = CGSize(width: 1.6, height: 4.4)
        static let fillInset: CGFloat = 2
        static let textGap: CGFloat = 4
        static let extraGap: CGFloat = 5
        static let outlineAlpha: CGFloat = 0.45
        static var batteryWidth: CGFloat { bodySize.width + 0.6 + nubSize.width }
    }

    static func image(for content: Content) -> NSImage {
        let primaryFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        let extraFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)

        let showBattery = content.hasBattery && (content.style == .batteryWithPercent || content.style == .batteryOnly)
        let showPercent = content.hasBattery && (content.style == .batteryWithPercent || content.style == .percentOnly)
        let showAppGlyph = !content.hasBattery || content.style == .appIcon
        let leadingGlyph = content.style == .percentOnly && content.hasBattery ? content.glyph : nil

        // Measure.
        let extraSizes = content.extras.map { textSize($0, font: extraFont) }
        let percentSize = showPercent ? textSize(content.percentText, font: primaryFont) : .zero
        let appGlyphImage = showAppGlyph ? appGlyph() : nil
        let leadingGlyphImage = leadingGlyph.flatMap { symbol($0.rawValue, pointSize: 10, weight: .bold) }

        var width: CGFloat = 1
        for s in extraSizes { width += s.width + Metrics.extraGap }
        if let img = leadingGlyphImage { width += img.size.width + 2 }
        if showPercent { width += percentSize.width + (showBattery ? Metrics.textGap : 0) }
        if showBattery { width += Metrics.batteryWidth }
        if let img = appGlyphImage { width += img.size.width }
        if extraSizes.isEmpty && !showPercent && !showBattery && appGlyphImage == nil { width += 16 }
        width = ceil(width + 1)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let ink: NSColor = content.colorful ? .labelColor : .black
            var x: CGFloat = 1

            for (text, size) in zip(content.extras, extraSizes) {
                drawText(text, font: extraFont, color: ink.withAlphaComponent(content.colorful ? 0.85 : 0.8), x: x, size: size)
                x += size.width + Metrics.extraGap
            }
            if let img = leadingGlyphImage {
                let color = content.colorful && content.tint != .neutral ? content.tint.color : ink
                let rect = NSRect(x: x, y: (height - img.size.height) / 2, width: img.size.width, height: img.size.height)
                tinted(img, color).draw(in: rect)
                x += img.size.width + 2
            }
            if showPercent {
                drawText(content.percentText, font: primaryFont, color: ink, x: x, size: percentSize)
                x += percentSize.width + (showBattery ? Metrics.textGap : 0)
            }
            if showBattery {
                drawBattery(at: x, content: content, ink: ink)
                x += Metrics.batteryWidth
            }
            if let img = appGlyphImage {
                let color = content.colorful ? NSColor.controlAccentColor : ink
                let rect = NSRect(x: x, y: (height - img.size.height) / 2, width: img.size.width, height: img.size.height)
                tinted(img, color).draw(in: rect)
            }
            return true
        }
        image.isTemplate = !content.colorful
        // Colourful icons use dynamic colours: re-render whenever drawn so they follow the
        // menu bar's light/dark appearance instead of a cached bitmap.
        if content.colorful { image.cacheMode = .never }
        image.accessibilityDescription = content.accessibilityLabel
        return image
    }

    private static func drawBattery(at x: CGFloat, content: Content, ink: NSColor) {
        let body = NSRect(x: x, y: (height - Metrics.bodySize.height) / 2,
                          width: Metrics.bodySize.width, height: Metrics.bodySize.height)

        // Outline.
        let outline = NSBezierPath(roundedRect: body.insetBy(dx: Metrics.stroke / 2, dy: Metrics.stroke / 2),
                                   xRadius: Metrics.cornerRadius - 0.5, yRadius: Metrics.cornerRadius - 0.5)
        outline.lineWidth = Metrics.stroke
        ink.withAlphaComponent(Metrics.outlineAlpha).setStroke()
        outline.stroke()

        // Terminal nub: square on the battery side, rounded on the outside.
        let nub = NSRect(x: body.maxX + 0.6, y: body.midY - Metrics.nubSize.height / 2,
                         width: Metrics.nubSize.width, height: Metrics.nubSize.height)
        let nubPath = NSBezierPath(roundedRect: nub, xRadius: nub.width * 0.75, yRadius: nub.width * 0.75)
        nubPath.append(NSBezierPath(rect: NSRect(x: nub.minX, y: nub.minY, width: nub.width / 2, height: nub.height)))
        ink.withAlphaComponent(Metrics.outlineAlpha).setFill()
        nubPath.fill()

        // Proportional fill.
        let interior = body.insetBy(dx: Metrics.fillInset, dy: Metrics.fillInset)
        var fillRect = NSRect(x: interior.minX, y: interior.minY, width: 0, height: interior.height)
        if content.fraction > 0.005 {
            fillRect.size.width = max(interior.width * content.fraction, 2)
            let fillColor = content.colorful ? content.tint.color : ink
            fillColor.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: 1.6, yRadius: 1.6).fill()
        }

        if let glyph = content.glyph {
            drawGlyph(glyph, centeredIn: body, fillRect: fillRect, colorful: content.colorful)
        }
    }

    /// Draws the mode glyph over the battery in one of two styles:
    ///  - outlined shapes (bolt, flame, plug…): solid glyph with a thin transparent halo that
    ///    separates it from the fill and the outline — the familiar charging-bolt look;
    ///  - bar shapes (pause, minus): "inverted" — cut out of the fill as a transparent hole and
    ///    solid only where there is no fill. Solid bars on a solid fill would read as stripes.
    /// Both stay legible at any charge level, in template and colourful modes.
    private static func drawGlyph(_ glyph: Glyph, centeredIn body: NSRect, fillRect: NSRect, colorful: Bool) {
        guard let img = symbol(glyph.rawValue, pointSize: glyphPointSize(glyph), weight: .heavy) else { return }
        let size = img.size
        let rect = NSRect(x: body.midX - size.width / 2, y: body.midY - size.height / 2,
                          width: size.width, height: size.height).integralIfRetina()
        guard let context = NSGraphicsContext.current else { return }
        let glyphColor: NSColor = colorful ? .labelColor : .black
        let invert = glyph.cutsOutOfFill && fillRect.width > 0

        context.saveGraphicsState()
        if invert {
            // Restrict halo + solid glyph to the area outside the fill.
            let outsideFill = NSBezierPath(rect: rect.insetBy(dx: -4, dy: -4))
            outsideFill.append(NSBezierPath(rect: fillRect))
            outsideFill.windingRule = .evenOdd
            outsideFill.addClip()
        }
        let halo: CGFloat = 1.1
        for angle in stride(from: 0.0, to: 360.0, by: 45.0) {
            let dx = cos(angle * .pi / 180) * halo, dy = sin(angle * .pi / 180) * halo
            img.draw(in: rect.offsetBy(dx: dx, dy: dy), from: .zero, operation: .destinationOut, fraction: 1)
        }
        tinted(img, glyphColor).draw(in: rect)
        context.restoreGraphicsState()

        if invert {
            context.saveGraphicsState()
            NSBezierPath(rect: fillRect).addClip()
            img.draw(in: rect, from: .zero, operation: .destinationOut, fraction: 1)
            context.restoreGraphicsState()
        }
    }

    private static func glyphPointSize(_ glyph: Glyph) -> CGFloat {
        switch glyph {
        case .bolt: return 9.5
        case .flame: return 9
        case .minus, .warning: return 8.5
        case .sailboat, .calibrate, .plug: return 8
        case .pause: return 7.5
        }
    }

    // MARK: Helpers

    private static func textSize(_ text: String, font: NSFont) -> CGSize {
        let s = (text as NSString).size(withAttributes: [.font: font])
        return CGSize(width: ceil(s.width), height: ceil(s.height))
    }

    private static func drawText(_ text: String, font: NSFont, color: NSColor, x: CGFloat, size: CGSize) {
        // Centre on the cap height rather than the line box so digits sit optically centred.
        let baseline = (height - font.capHeight) / 2
        let y = baseline + font.descender
        (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
    }

    private static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    /// The ChargeGuard mark: a shield with a bolt.
    private static func appGlyph() -> NSImage? {
        symbol("bolt.shield.fill", pointSize: 15, weight: .medium) ?? symbol("bolt.circle.fill", pointSize: 15, weight: .medium)
    }

    /// Recolours a template/symbol image (draws `color` through the image's alpha).
    private static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

private extension NSRect {
    /// Snaps to half points so 2× displays get whole device pixels.
    func integralIfRetina() -> NSRect {
        NSRect(x: (origin.x * 2).rounded() / 2, y: (origin.y * 2).rounded() / 2, width: size.width, height: size.height)
    }
}

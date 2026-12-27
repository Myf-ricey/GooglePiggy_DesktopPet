import AppKit

/// Shared layout and palette for the Nightfall wardrobe, in AppKit points.
struct WardrobeTheme {
    let tone = wardrobeTint(0x9fc2ff)
    let ink = wardrobeTint(0xf5f6fc)
    let dim = wardrobeTint(0xb1b5c4)
    let base = wardrobeTint(0x20222b)
    let tile = wardrobeTint(0x2c2f3b)
    let pale = wardrobeTint(0x303e56)
    var rule: NSColor { ink.withAlphaComponent(0.15) }
    let contrast = wardrobeTint(0x10213a)
    let stage = wardrobeRect(0, 0, 526, 636)
    let foot: CGFloat = 422
    let scale: CGFloat = 1.85
    let columns = 2
    let shelf = wardrobeRect(552, 130, 422, 232)
    let gap: CGFloat = 8
    let itemHeight: CGFloat = 52
    let inspector = wardrobeRect(552, 382, 422, 173)
}
func wardrobeRect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: x, y: y, width: w, height: h)
}
func wardrobeTint(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func wardrobeBox(_ r: NSRect, _ rad: CGFloat, _ fill: NSColor, _ stroke: NSColor? = nil, _ thickness: CGFloat = 1)
{
    let p = NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
    fill.setFill()
    p.fill()
    if let stroke {
        stroke.setStroke()
        p.lineWidth = thickness
        p.stroke()
    }
}
func wardrobeRule(_ start: NSPoint, _ end: NSPoint, _ color: NSColor, _ width: CGFloat = 1) {
    let p = NSBezierPath()
    p.move(to: start)
    p.line(to: end)
    p.lineWidth = width
    p.lineCapStyle = .round
    color.setStroke()
    p.stroke()
}
func wardrobeText(
    _ string: String, _ box: NSRect, _ font: NSFont, _ color: NSColor,
    _ alignment: NSTextAlignment = .left
) {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    style.alignment = alignment
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
    let h = (string as NSString).size(withAttributes: attributes).height
    (string as NSString).draw(
        in: wardrobeRect(box.minX, round(box.midY - h / 2), box.width, ceil(h) + 2), withAttributes: attributes)
}
func wardrobeArtwork(_ image: NSImage, _ box: NSRect) {
    guard image.size.width > 0 && image.size.height > 0 else { return }
    let factor = min(box.width / image.size.width, box.height / image.size.height)
    let w = image.size.width * factor
    let h = image.size.height * factor
    image.draw(
        in: wardrobeRect(box.midX - w / 2, box.midY - h / 2, w, h), from: .zero,
        operation: .sourceOver, fraction: 1, respectFlipped: true,
        hints: [.interpolation: NSImageInterpolation.high])
}
func wardrobeGlyph(_ name: String, _ box: NSRect, _ color: NSColor, _ weight: NSFont.Weight = .medium) {
    if name == "hat" {
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by: box.minX, yBy: box.midY - box.width / 2)
        t.scale(by: box.width / 24)
        t.concat()
        let p = NSBezierPath()
        p.move(to: .init(x: 4.8, y: 13.3))
        p.curve(
            to: .init(x: 8, y: 5.5), controlPoint1: .init(x: 5.4, y: 11.2), controlPoint2: .init(x: 5.3, y: 5.5))
        p.line(to: .init(x: 16, y: 5.5))
        p.curve(
            to: .init(x: 19.2, y: 13.3), controlPoint1: .init(x: 18.7, y: 5.5),
            controlPoint2: .init(x: 18.6, y: 11.2))
        p.move(to: .init(x: 5.3, y: 10.9))
        p.curve(
            to: .init(x: 18.7, y: 10.9), controlPoint1: .init(x: 8, y: 12.6), controlPoint2: .init(x: 16, y: 12.6))
        p.move(to: .init(x: 5, y: 13))
        p.curve(to: .init(x: 19, y: 13), controlPoint1: .init(x: 8, y: 14.8), controlPoint2: .init(x: 16, y: 14.8))
        p.curve(to: .init(x: 12, y: 19), controlPoint1: .init(x: 26, y: 15), controlPoint2: .init(x: 22, y: 19))
        p.curve(to: .init(x: 5, y: 13), controlPoint1: .init(x: 2, y: 19), controlPoint2: .init(x: -2, y: 15))
        color.setStroke()
        p.lineWidth = 1.75
        p.lineJoinStyle = .round
        p.stroke()
        NSGraphicsContext.restoreGraphicsState()
    } else if let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: box.height, weight: weight))?
        .withSymbolConfiguration(.init(paletteColors: [color]))
    {
        wardrobeArtwork(icon, box)
    }
}

class WardrobeContainer: NSView { override var isFlipped: Bool { true } }
final class WardrobeCanvas: WardrobeContainer {
    var paint: ((NSRect) -> Void)?
    override func draw(_ dirtyRect: NSRect) { paint?(bounds) }
}

class WardrobeButton: NSButton {
    var drawInk: ((NSRect, Bool, Bool) -> Void)?
    var pressed: ((WardrobeButton) -> Void)?
    private var tracked: NSTrackingArea?
    private var over = false { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    init(_ frame: NSRect, _ label: String) {
        super.init(frame: frame)
        title = label
        setButtonType(.momentaryChange)
        isBordered = false
        focusRingType = .exterior
        setAccessibilityLabel(label)
        target = self
        action = #selector(activate)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { if isEnabled { pressed?(self) } }
    override func updateTrackingAreas() {
        if let tracked { removeTrackingArea(tracked) }
        let area = NSTrackingArea(
            rect: bounds, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        tracked = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event: NSEvent) { over = true }
    override func mouseExited(with event: NSEvent) { over = false }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        if !isEnabled { NSGraphicsContext.current?.cgContext.setAlpha(0.48) }
        if isHighlighted {
            let t = NSAffineTransform()
            t.translateX(by: bounds.midX, yBy: bounds.midY)
            t.scale(by: 0.97)
            t.translateX(by: -bounds.midX, yBy: -bounds.midY)
            t.concat()
        }
        drawInk?(bounds, over && isEnabled, isHighlighted)
        NSGraphicsContext.restoreGraphicsState()
    }
    override func drawFocusRingMask() { wardrobeBox(bounds, 9, .black) }
    override var focusRingMaskBounds: NSRect { bounds }
}

extension WardrobeTheme {
    func studioLight(at baseline: CGFloat? = nil) -> NSImage {
        let layout = self
        return NSImage(size: stage.size, flipped: true) { bounds in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            let x = bounds.midX
            let y = baseline ?? layout.foot
            let w = bounds.width
            let h = bounds.height
            func spot(
                _ px: CGFloat, _ py: CGFloat, _ rx: CGFloat, _ ry: CGFloat,
                _ colour: UInt32, _ alpha: CGFloat
            ) {
                let color = wardrobeTint(colour)
                let colors = [alpha, alpha * 0.64, alpha * 0.19, 0].map { color.withAlphaComponent($0).cgColor }
                let gradient = CGGradient(
                    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                    colors: colors as CFArray, locations: [0, 0.35, 0.72, 1])!
                c.saveGState()
                c.translateBy(x: px, y: py)
                c.scaleBy(x: rx, y: ry)
                c.drawRadialGradient(
                    gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
                c.restoreGState()
            }
            func oval(_ rx: CGFloat, _ ry: CGFloat, _ py: CGFloat, _ tint: NSColor, _ edge: NSColor? = nil) {
                let p = NSBezierPath(ovalIn: wardrobeRect(x - rx, py - ry, 2 * rx, 2 * ry))
                tint.setFill()
                p.fill()
                if let edge {
                    edge.setStroke()
                    p.lineWidth = 0.8
                    p.stroke()
                }
            }
            func wash(_ a: UInt32, _ b: UInt32) {
                NSGradient(starting: wardrobeTint(a), ending: wardrobeTint(b))?.draw(in: bounds, angle: 90)
            }
            func beam(_ tint: UInt32, _ strength: CGFloat) {
                for i in 0..<36 {
                    let s = CGFloat(i) / 35
                    let hw = w * (0.08 + s * 0.16)
                    let spread = w * (0.22 + 0.32 * s)
                    c.saveGState()
                    c.move(to: CGPoint(x: x - hw, y: 0))
                    c.addLine(to: .init(x: x + hw, y: 0))
                    c.addLine(to: .init(x: x + spread, y: y + 44))
                    c.addLine(to: .init(x: x - spread, y: y + 44))
                    c.closePath()
                    c.clip()
                    let px = wardrobeTint(tint)
                    let colors = [px.withAlphaComponent(strength / 36).cgColor, px.withAlphaComponent(0).cgColor]
                    let g = CGGradient(
                        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                        colors: colors as CFArray, locations: [0, 1])!
                    c.drawLinearGradient(g, start: CGPoint(x: x, y: 0), end: CGPoint(x: x, y: y + 44), options: [])
                    c.restoreGState()
                }
            }
            wash(0x161e32, 0x11131e)
            spot(x, y * 0.58, w * 0.83, h * 0.62, 0x455c86, 0.73)
            beam(0xa4c9ff, 0.32)
            spot(x, -32, w * 0.58, 188, 0x9ec9ff, 0.57)
            spot(x, y + 6, w * 0.63, 115, 0x6486cc, 0.35)
            for i in 0...2 {
                let vx = 202.0 - Double(i) * 19
                oval(
                    vx, vx * 0.208, y + 12, wardrobeTint(0x91b8f5, 0.03),
                    wardrobeTint(0xaccdfd, i == 1 ? 0.28 : 0.12))
            }
            spot(x, y + 4, 182, 43, 0x98bffd, 0.30)
            spot(x, y + 5, 155, 25, 0x151627, 0.85)
            spot(x, y + 6, 108, 11, 0x070c18, 0.73)
            return true
        }
    }
}

extension WardrobeSlot {
    var icon: String {
        switch self {
        case .head: return "hat"
        case .face: return "eyeglasses"
        case .back: return "backpack"
        }
    }
}

final class WardrobeItemTile: WardrobeButton {
    var chosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(chosen ? 1 : 0)
        }
    }
    init(_ bounds: NSRect, name: String, art: NSImage?, theme: WardrobeTheme) {
        super.init(bounds, name)
        toolTip = name
        drawInk = { [weak self] box, over, down in
            guard let self else { return }
            let selected = self.chosen
            let color = selected ? theme.tone : theme.ink
            let highlight = selected ? theme.pale : over ? theme.ink.withAlphaComponent(0.08) : theme.tile
            let radius: CGFloat = 9
            let frame = box.insetBy(dx: 1.25, dy: 1.25)
            let size: CGFloat = 13
            if art == nil {
                let p = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
                (over ? theme.pale : .clear).setFill()
                p.fill()
                p.lineWidth = 1.25
                p.setLineDash([4, 4], count: 2, phase: 0)
                theme.tone.withAlphaComponent(0.46).setStroke()
                p.stroke()
            } else {
                wardrobeBox(frame, radius, highlight, selected ? theme.tone : nil, 1.6)
            }
            let imageBox: NSRect
            let labelBox: NSRect
            imageBox = wardrobeRect(12, 9, 49, 34)
            if art != nil { wardrobeBox(wardrobeRect(6, 5, 61, 42), 6, wardrobeTint(0xffffff, 0.075)) }
            labelBox = wardrobeRect(74, 0, box.width - 98, box.height)
            if let art {
                wardrobeArtwork(art, over ? imageBox.insetBy(dx: -1.7, dy: -1.2) : imageBox)
            } else {
                wardrobeGlyph("plus", wardrobeRect(imageBox.midX - 11, imageBox.midY - 11, 22, 22), theme.tone)
            }
            wardrobeText(
                name, labelBox, .systemFont(ofSize: size, weight: selected ? .semibold : .regular),
                art == nil ? theme.tone : color, .left)
            if selected {
                let center = NSPoint(x: box.width - 15, y: box.midY)
                wardrobeBox(wardrobeRect(center.x - 7.5, center.y - 7.5, 15, 15), 7.5, theme.tone)
                wardrobeGlyph(
                    "checkmark", wardrobeRect(center.x - 4.5, center.y - 4.5, 9, 9), theme.contrast, .bold)
            }
        }
    }
    required init?(coder: NSCoder) { nil }
}

final class WardrobeSliderCell: NSSliderCell {
    var theme = WardrobeTheme()
    override func drawBar(inside r: NSRect, flipped: Bool) {
        let bar = wardrobeRect(r.minX + 3, round(r.midY) - 1.5, r.width - 6, 3)
        wardrobeBox(bar, 1.5, theme.ink.withAlphaComponent(0.16))
        let neutral = minValue < 0 ? 0.0 : 1.0
        let pin = max(0, min(1, (neutral - minValue) / (maxValue - minValue))) * bar.width + bar.minX
        let k = knobRect(flipped: flipped).midX
        wardrobeBox(wardrobeRect(min(k, pin), bar.minY, max(0.7, abs(k - pin)), bar.height), 1.5, theme.tone)
        wardrobeBox(wardrobeRect(pin - 0.65, bar.midY - 3.2, 1.3, 6.4), 0.65, theme.dim.withAlphaComponent(0.68))
    }
    override func drawKnob(_ knobRect: NSRect) {
        let r = wardrobeRect(knobRect.midX - 6.4, knobRect.midY - 6.4, 12.8, 12.8)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = wardrobeTint(0x000000, 0.17)
        shadow.shadowOffset = .init(width: 0, height: -0.5)
        shadow.shadowBlurRadius = 1.6
        shadow.set()
        wardrobeBox(r, 6.4, theme.tone, theme.tone, 1.4)
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class WardrobeField: WardrobeContainer, NSTextFieldDelegate {
    let slider = NSSlider()
    let field = NSTextField()
    private var formatter: (Double) -> String
    private var step: Double
    var onChange: ((Double) -> Void)?
    var current = 0.0
    init(_ frame: NSRect, theme: WardrobeTheme, index: Int) {
        let label = ["水平", "垂直", "大小", "旋转"][index]
        let minimum = [-100.0, -100.0, 0.35, -180.0][index]
        let maximum = [100.0, 100.0, 2.2, 180.0][index]
        step = index == 2 ? 0.01 : 1
        formatter = { v in
            if index == 2 { return String(format: "%.0f%%", v * 100) }
            if index == 3 { return String(format: "%.0f°", v.rounded() == 0 ? 0 : v) }
            return String(format: "%.0f", v.rounded() == 0 ? 0 : v)
        }
        super.init(frame: frame)
        let caption = NSTextField(labelWithString: label)
        caption.frame = wardrobeRect(-2, 6, 42, 19)
        caption.font = .systemFont(ofSize: 12, weight: .medium)
        caption.textColor = theme.dim
        addSubview(caption)
        slider.cell = WardrobeSliderCell()
        (slider.cell as? WardrobeSliderCell)?.theme = theme
        slider.frame = wardrobeRect(50, 3, frame.width - 124, 24)
        slider.minValue = minimum
        slider.maxValue = maximum
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(slide(_:))
        slider.setAccessibilityLabel(label)
        addSubview(slider)
        let box = WardrobeCanvas(frame: wardrobeRect(frame.width - 58, 3, 58, 23))
        box.paint = { r in wardrobeBox(r, 6, theme.tile, theme.rule, 0.6) }
        addSubview(box)
        field.frame = wardrobeRect(1, 2, 56, 19)
        field.alignment = .center
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        field.textColor = theme.ink
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .exterior
        field.delegate = self
        field.setAccessibilityLabel(label)
        field.tag = index
        box.addSubview(field)
    }
    required init?(coder: NSCoder) { nil }
    func reflect(_ number: Double) {
        current = number
        slider.doubleValue = number
        if field.currentEditor() == nil { field.stringValue = formatter(number) }
    }
    @objc private func slide(_ sender: NSSlider) {
        window?.makeFirstResponder(nil)
        let v = (sender.doubleValue / step).rounded() * step
        onChange?(v)
    }
    private func parse(_ string: String) -> Double? {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "°", with: "").replacingOccurrences(of: "%", with: "").replacingOccurrences(
                of: "−", with: "-")
        guard let v = Double(s), v.isFinite else { return nil }
        return v * step
    }
    func controlTextDidEndEditing(_ info: Notification) {
        if let value = parse(field.stringValue) { onChange?(value) }
        field.stringValue = formatter(current)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy cmd: Selector) -> Bool {
        if cmd == #selector(NSResponder.moveUp(_:)) || cmd == #selector(NSResponder.moveDown(_:)) {
            let delta = (cmd == #selector(NSResponder.moveUp(_:)) ? step : -step)
            let factor = NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? 10.0 : 1.0
            onChange?((parse(textView.string) ?? current) + delta * factor)
            textView.string = formatter(current)
            textView.selectAll(nil)
            return true
        }
        if cmd == #selector(NSResponder.cancelOperation(_:)) {
            textView.string = formatter(current)
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }
}

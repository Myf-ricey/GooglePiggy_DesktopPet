import AppKit

struct WardrobePreviewAction {
    let key: String
    let label: String
    var mirrored = false
}

struct WardrobePreviewLayer {
    let file: String
    let image: NSImage
    let target: NSRect

    func draw() {
        image.draw(
            in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high])
    }
}

struct WardrobePreviewFrame {
    let body: WardrobePreviewLayer
    let overlays: [WardrobePreviewLayer]
    var file: String { body.file }
    let mirrored: Bool
}

private func wardrobeColor(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

private final class WardrobeStage: NSView {
    override var isFlipped: Bool { true }

    private enum Handle { case move, scale, rotate }
    private struct Drag {
        let handle: Handle
        let start: NSPoint
        let piece: WardrobePiece
        let placement: WardrobePlacement
        let anchor: WardrobeRig.Attachment
    }

    private let store: WardrobeStore
    private let theme = WardrobeTheme()
    private var displayScale = WardrobeTheme().scale
    private var baseline = WardrobeTheme().foot
    private var horizontalOffset: CGFloat = 0
    // Pick a single framing for the whole clip. Movement within a frame never changes zoom.
    func fitClip(_ action: WardrobePreviewAction?, draft: WardrobeOutfit) {
        let clip = action?.key == "sleep_tail" ? "sleep_body" : action?.key ?? "idle"
        let still = action == nil
        var area = NSRect(x: 302, y: 377, width: 216, height: 216)
        if var worn = store.outfitBounds(for: draft, clip: clip, includeMirror: false) {
            if action?.mirrored == true { worn.origin.x = 820 - worn.maxX }
            area = area.union(worn)
        }
        let inset: CGFloat = still ? 17 : 13
        let low: CGFloat = still ? 90.0 : inset
        let scale = min(
            theme.scale, (bounds.width - 2 * inset) / area.width, (bounds.height - inset - low) / area.height)
        let leftLimit = inset - (area.minX - 410) * scale
        let rightLimit = bounds.width - inset - (area.maxX - 410) * scale
        horizontalOffset = min(rightLimit, max(leftLimit, bounds.midX)) - bounds.midX
        let y = min(
            bounds.height - low - (area.maxY - 570) * scale, max(theme.foot, inset + (570 - area.minY) * scale))
        displayScale = scale
        if abs(baseline - y) > 0.01 {
            baseline = y
            light = theme.studioLight(at: y)
        }
        needsDisplay = true
    }
    var showOriginal = false { didSet { needsDisplay = true } }
    private var light = WardrobeTheme().studioLight()
    var frameImage: WardrobePreviewFrame?
    var outfit = WardrobeOutfit()
    var selectedSlot = WardrobeSlot.head
    var editsEnabled = false {
        didSet {
            if !editsEnabled { cancelDrag() }
            if oldValue != editsEnabled { window?.invalidateCursorRects(for: self) }
        }
    }
    var onTransform: ((WardrobePlacement) -> Void)?
    private var drag: Drag?
    private var snappedAngle: Double?

    init(frame: NSRect, store: WardrobeStore) {
        self.store = store
        super.init(frame: frame)
        setAccessibilityLabel("试穿预览")
    }

    required init?(coder: NSCoder) { nil }

    private var spriteTransform: NSAffineTransform {
        let transform = NSAffineTransform()
        transform.translateX(by: bounds.midX + horizontalOffset, yBy: baseline)
        transform.scale(by: displayScale)
        transform.translateX(by: -410, yBy: -570)
        return transform
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        bounds.clip()
        light.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let outfit = showOriginal ? WardrobeOutfit() : self.outfit
        if let frameImage {
            NSGraphicsContext.saveGraphicsState()
            spriteTransform.concat()
            if frameImage.mirrored {
                let mirror = NSAffineTransform()
                mirror.translateX(by: 820, yBy: 0)
                mirror.scaleX(by: -1, yBy: 1)
                mirror.concat()
            }
            store.drawBehind(frame: frameImage.file, outfit: outfit)
            frameImage.body.draw()
            store.drawInFront(
                frame: frameImage.file, body: frameImage.body.image, outfit: outfit,
                target: frameImage.body.target, interpolation: .high)
            for overlay in frameImage.overlays { overlay.draw() }
            if let piece = editablePiece { drawHandles(for: piece) }
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private var editablePiece: WardrobePiece? {
        guard !showOriginal, editsEnabled, let frameImage else { return nil }
        return store.piece(in: selectedSlot, frame: frameImage.file, outfit: outfit)
    }

    private func handleGeometry(_ piece: WardrobePiece) -> (rect: NSRect, corners: [NSPoint], rotation: NSPoint) {
        let rect = piece.rect.insetBy(dx: -4, dy: -4)
        let corners = [
            NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY),
            NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.maxY),
        ]
        return (rect, corners, NSPoint(x: rect.midX, y: rect.minY - 16))
    }

    private func drawHandles(for piece: WardrobePiece) {
        if let snappedAngle {
            let guide = NSBezierPath()
            let axis =
                (snappedAngle / 90).rounded().truncatingRemainder(dividingBy: 2) == 0
                ? NSPoint(x: 230, y: 0) : NSPoint(x: 0, y: 190)
            guide.move(to: NSPoint(x: piece.center.x - axis.x, y: piece.center.y - axis.y))
            guide.line(to: NSPoint(x: piece.center.x + axis.x, y: piece.center.y + axis.y))
            guide.setLineDash([3, 4], count: 2, phase: 0)
            guide.lineWidth = 0.65
            wardrobeColor(0xe0cb92, alpha: 0.76).setStroke()
            guide.stroke()
        }

        piece.transform.concat()
        let geometry = handleGeometry(piece)
        let ivory = wardrobeColor(0xfffefb)
        let edge = wardrobeTint(0x273f61, 0.94)
        for corner in geometry.corners {
            let dx = corner.x < 0 ? 6.8 : -6.8
            let dy = corner.y < 0 ? 6.8 : -6.8
            let bracket = NSBezierPath()
            bracket.lineJoinStyle = .round
            bracket.lineCapStyle = .round
            bracket.move(to: NSPoint(x: corner.x + dx, y: corner.y))
            bracket.line(to: corner)
            bracket.line(to: NSPoint(x: corner.x, y: corner.y + dy))
            edge.setStroke()
            bracket.lineWidth = 2.4
            bracket.stroke()
            ivory.setStroke()
            bracket.lineWidth = 1.15
            bracket.stroke()
        }

        let stem = NSBezierPath()
        stem.move(to: NSPoint(x: geometry.rotation.x, y: geometry.rect.minY))
        stem.line(to: geometry.rotation)
        edge.setStroke()
        stem.lineWidth = 2.2
        stem.stroke()
        ivory.setStroke()
        stem.lineWidth = 0.85
        stem.stroke()
        let circle = NSBezierPath(
            ovalIn: NSRect(x: geometry.rotation.x - 5, y: geometry.rotation.y - 5, width: 10, height: 10))
        edge.setFill()
        circle.fill()
        circle.lineWidth = 1.1
        circle.stroke()
        NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 5.6, weight: .semibold))?
            .withSymbolConfiguration(.init(paletteColors: [ivory]))?
            .draw(in: circle.bounds.insetBy(dx: 1.8, dy: 1.8))
    }

    override func resetCursorRects() {
        guard let piece = editablePiece else { return }
        let canvas = spriteTransform
        let transform = piece.transform
        let geometry = handleGeometry(piece)
        let middle = canvas.transform(piece.center)
        addCursorRect(NSRect(x: middle.x - 16, y: middle.y - 16, width: 32, height: 32), cursor: .openHand)
        for point in geometry.corners + [geometry.rotation] {
            let view = canvas.transform(transform.transform(point))
            addCursorRect(NSRect(x: view.x - 8, y: view.y - 8, width: 16, height: 16), cursor: .crosshair)
        }
    }

    private func spritePoint(for event: NSEvent) -> NSPoint {
        let transform = spriteTransform
        transform.invert()
        return transform.transform(convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        guard let frameImage, let piece = editablePiece else { return }
        let point = spritePoint(for: event)
        let inverse = piece.transform
        inverse.invert()
        let local = inverse.transform(point)
        let g = handleGeometry(piece)
        let handle: Handle
        if hypot(local.x - g.rotation.x, local.y - g.rotation.y) <= 8 {
            handle = .rotate
        } else if g.corners.contains(where: { hypot(local.x - $0.x, local.y - $0.y) <= 8 }) {
            handle = .scale
        } else if g.rect.contains(local) {
            handle = .move
        } else {
            return
        }
        drag = Drag(
            handle: handle, start: point, piece: piece,
            placement: outfit.placement[piece.item.id] ?? WardrobePlacement(),
            anchor: store.rig.attachment(for: selectedSlot, frame: frameImage.file))
    }

    override func mouseDragged(with event: NSEvent) {
        guard editsEnabled, let drag else { return }
        var placement = drag.placement
        let point = spritePoint(for: event)
        let start = drag.start
        let center = drag.piece.center
        switch drag.handle {
        case .move:
            let local = physicsRotated(
                PhysicsVector(point.x - start.x, point.y - start.y),
                by: -drag.anchor.angle * .pi / 180)
            placement.x += local.x / drag.anchor.scale
            placement.y += local.y / drag.anchor.scale
        case .scale:
            let startOffset = PhysicsVector(start.x - center.x, start.y - center.y)
            let offset = PhysicsVector(point.x - center.x, point.y - center.y)
            let radialScale =
                (offset.x * startOffset.x + offset.y * startOffset.y)
                / max(1, startOffset.x * startOffset.x + startOffset.y * startOffset.y)
            placement.scale *= radialScale
        case .rotate:
            guard hypot(point.x - center.x, point.y - center.y) > 4 else { return }
            let radians =
                atan2(point.y - center.y, point.x - center.x) - atan2(start.y - center.y, start.x - center.x)
            let raw = drag.piece.angle + radians * 180 / .pi
            let target = (raw / 90).rounded() * 90
            let threshold = snappedAngle == target ? 8.0 : 5.0
            snappedAngle = !event.modifierFlags.contains(.option) && abs(raw - target) <= threshold ? target : nil
            placement.angle = Self.normalizedAngle(
                (snappedAngle ?? raw) - drag.anchor.angle - drag.piece.item.baseAngle)
        }
        onTransform?(placement.bounded)
    }

    fileprivate static func normalizedAngle(_ angle: Double) -> Double {
        let turn = angle.truncatingRemainder(dividingBy: 360)
        return turn > 180 ? turn - 360 : (turn < -180 ? turn + 360 : turn)
    }

    override func mouseUp(with event: NSEvent) { cancelDrag() }

    private func cancelDrag() {
        drag = nil
        snappedAngle = nil
        needsDisplay = true
    }
}

final class WardrobePanel: NSObject, NSWindowDelegate {
    private let panel = NSPanel(
        contentRect: wardrobeRect(0, 0, 1000, 636),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    private let root = WardrobeCanvas(frame: wardrobeRect(0, 0, 1000, 636))
    private let store: WardrobeStore
    private let stage: WardrobeStage
    private let actions: [WardrobePreviewAction]
    private let previewFrame: (WardrobePreviewAction?, TimeInterval) -> WardrobePreviewFrame?
    private let theme = WardrobeTheme()
    private var actionButton: WardrobeButton!
    private let actionMenu = NSMenu(title: "动作")
    private let inspector = WardrobeCanvas(frame: .zero)
    private var fields: [WardrobeField] = []
    private var tiles: [WardrobeItemTile] = []
    private var categories: [WardrobeButton] = []
    private var thumbnails: [WardrobeButton] = []
    private var dock: WardrobeCanvas?
    private var disclosure: WardrobeButton!
    private var apply: WardrobeButton!
    private var clear: WardrobeButton!
    private var showAll: WardrobeButton!
    private var reset: WardrobeButton!
    private var addButton: WardrobeButton!
    private var cancel: WardrobeButton!
    private var status = WardrobeCanvas(frame: .zero)
    private let shelf = NSScrollView(frame: .zero)
    private var draft = WardrobeOutfit()
    private var slot: WardrobeSlot = .head
    private var expanded = false
    private var playing: WardrobePreviewAction?
    private var timer: Timer?
    private var epoch: TimeInterval = 0
    private var importer: WardrobeImportPanel?
    private var scrollOffsets: [WardrobeSlot: CGFloat] = [:]
    var onApply: (() -> Void)?
    private var selected: WardrobeItem? { item(slot) }
    private func item(_ key: WardrobeSlot) -> WardrobeItem? {
        store.items(in: key).first(where: { $0.id == draft.worn[key] })
    }
    init(
        store: WardrobeStore, actions: [WardrobePreviewAction],
        previewFrame: @escaping (WardrobePreviewAction?, TimeInterval) -> WardrobePreviewFrame?
    ) {
        self.store = store
        self.actions = actions
        self.previewFrame = previewFrame
        stage = WardrobeStage(frame: WardrobeTheme().stage, store: store)
        super.init()
        panel.title = "换衣间"
        panel.titleVisibility = .hidden
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = root
        panel.titlebarSeparatorStyle = .none
        stage.onTransform = { [weak self] placement in self?.edit { $0 = placement } }
        shelf.drawsBackground = false
        shelf.hasVerticalScroller = true
        shelf.autohidesScrollers = true
        shelf.scrollerStyle = .overlay
        shelf.borderType = .noBorder
        shelf.contentView.drawsBackground = false
        configureActions()
        buildPanel()
    }
    func show() {
        if !panel.isVisible {
            // Closing or cancelling must discard every unsaved edit, including playback.
            draft = store.outfit
            slot = WardrobeSlot.allCases.first(where: { draft.worn[$0] != nil }) ?? .head
            expanded = false
            scrollOffsets.removeAll()
            reloadItems(scrollToSelection: true)
            setAction(nil)
            panel.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(nil)
    }
    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
    @discardableResult
    private func button(
        _ frame: NSRect, _ title: String, inside parent: NSView? = nil,
        _ onPress: @escaping (WardrobePanel) -> Void,
        paint: @escaping (WardrobePanel, NSRect, Bool) -> Void
    ) -> WardrobeButton {
        let b = WardrobeButton(frame, title)
        b.pressed = { [weak self] _ in if let self { onPress(self) } }
        b.drawInk = { [weak self] r, h, d in if let self { paint(self, r, h || d) } }
        (parent ?? root).addSubview(b)
        return b
    }
    private func buildPanel() {
        panel.appearance = NSAppearance(named: .darkAqua)
        root.paint = { [weak self] bounds in self?.paintBackground(bounds) }
        root.needsDisplay = true
        panel.backgroundColor = theme.base
        root.addSubview(stage)
        makeHeader()
        makeCategories()
        shelf.frame = theme.shelf
        root.addSubview(shelf)
        makeInspector()
        makeTools()
        makeFooter()
    }
    private func paintBackground(_ bounds: NSRect) {
        let t = theme
        t.base.setFill()
        bounds.fill()
        let heading = wardrobeRect(552, 22, 254, 40)
        let font = NSFont.systemFont(ofSize: 21, weight: .semibold)
        wardrobeText("换衣间", heading, font, t.ink)
        let left = t.inspector.minX
        wardrobeRule(
            .init(x: left, y: t.inspector.minY - 9), .init(x: t.inspector.maxX, y: t.inspector.minY - 9), t.rule)
        wardrobeRule(.init(x: left, y: 565), .init(x: bounds.width - 28, y: 565), t.rule)
    }
    private func makeHeader() {
        let t = theme
        let width: CGFloat = playing == nil ? 108 : 186
        actionButton = button(
            wardrobeRect(t.shelf.maxX - width, 26, width, 34), "动作",
            { owner in
                let button = owner.actionButton!
                owner.actionMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
            }
        ) { owner, box, over in
            let title = owner.playing.map { $0.label } ?? "动作"
            wardrobeBox(box.insetBy(dx: 0.6, dy: 0.6), 10, over ? t.pale : t.tile, t.rule, 0.65)
            wardrobeGlyph("play.circle", wardrobeRect(14, 8, 18, 18), t.tone)
            wardrobeText(
                title, wardrobeRect(39, 0, box.width - 66, box.height), .systemFont(ofSize: 13, weight: .medium),
                t.ink, .center)
            wardrobeGlyph("chevron.down", wardrobeRect(box.maxX - 24, 12, 11, 10), t.dim, .semibold)
        }
    }
    private func makeCategories() {
        let t = theme
        let strip = WardrobeCanvas(frame: wardrobeRect(552, 75, 422, 38))
        strip.paint = { r in wardrobeBox(r, 10, wardrobeTint(0x161820)) }
        root.addSubview(strip)
        for (index, key) in WardrobeSlot.allCases.enumerated() {
            let box = wardrobeRect(555 + 139 * CGFloat(index), 78, 138, 32)
            let tab = button(box, key.label, { $0.setCategory(key) }) { owner, r, over in
                let active = owner.slot == key
                let ink = active ? t.tone : t.dim
                if active || over { wardrobeBox(r, 8, active ? t.pale : t.tile) }
                wardrobeGlyph(key.icon, wardrobeRect(r.midX - 31, r.midY - 10, 18, 18), ink)
                wardrobeText(
                    key.label, wardrobeRect(r.midX - 2, 0, 45, r.height - 2),
                    .systemFont(ofSize: 14, weight: active ? .semibold : .medium), ink)
            }
            categories.append(tab)
        }
    }
    private func makeInspector() {
        let t = theme
        inspector.frame = t.inspector
        root.addSubview(inspector)
        let w = inspector.bounds.width
        disclosure = button(
            wardrobeRect(0, 2, w - 146, 34), "调整装扮", inside: inspector,
            { owner in
                guard owner.playing == nil && owner.selected != nil else { return }
                owner.panel.makeFirstResponder(nil)
                owner.expanded.toggle()
                owner.reflect()
            }
        ) { owner, r, over in
            guard let item = owner.selected else { return }
            wardrobeGlyph(
                owner.expanded ? "chevron.down" : "chevron.right", wardrobeRect(1, 11, 11, 12),
                over ? t.tone : t.dim, .semibold)
            wardrobeText(
                item.name, wardrobeRect(22, 0, r.width - 24, r.height), .systemFont(ofSize: 16, weight: .semibold),
                over ? t.tone : t.ink)
        }
        reset = button(
            wardrobeRect(w - 137, 4, 63, 30), "复位", inside: inspector,
            { owner in
                owner.panel.makeFirstResponder(nil)
                owner.edit { $0 = WardrobePlacement() }
            }
        ) { _, r, over in
            if over { wardrobeBox(r, 7, t.tile) }
            wardrobeGlyph("arrow.counterclockwise", wardrobeRect(8, 8, 13, 14), t.dim)
            wardrobeText("复位", wardrobeRect(27, 0, 31, 30), .systemFont(ofSize: 12.5), t.dim)
        }
        clear = button(wardrobeRect(w - 65, 4, 65, 30), "卸下", inside: inspector, { $0.select(nil) }) {
            _, r, over in
            wardrobeBox(r, 7, over ? t.pale : t.tile)
            wardrobeGlyph("minus.circle", wardrobeRect(9, 8, 14, 14), t.tone)
            wardrobeText("卸下", wardrobeRect(29, 0, 32, 30), .systemFont(ofSize: 12.5, weight: .medium), t.tone)
        }
        for index in 0..<4 {
            let frame = wardrobeRect(0, 42 + CGFloat(index) * 33, w, 30)
            let field = WardrobeField(frame, theme: t, index: index)
            field.onChange = { [weak self] value in
                self?.edit {
                    switch index {
                    case 0: $0.x = value
                    case 1: $0.y = value
                    case 2: $0.scale = value
                    default: $0.angle = value
                    }
                }
            }
            inspector.addSubview(field)
            fields.append(field)
        }
        status = WardrobeCanvas(frame: wardrobeRect(0, 44, w, 108))
        status.paint = { [weak self] r in
            guard let self else { return }
            let headline =
                self.playing != nil ? "动作预览中" : self.selected == nil ? "\(self.slot.label)未佩戴装扮" : "已收起调整"
            let detail = self.playing != nil ? "退出预览后可以继续调整" : self.selected == nil ? "选一件试穿" : "点按名称即可继续调整"
            wardrobeGlyph(self.playing != nil ? "lock" : self.slot.icon, wardrobeRect(2, 19, 26, 26), t.tone)
            wardrobeText(
                headline, wardrobeRect(41, 9, w - 41, 23), .systemFont(ofSize: 14, weight: .medium), t.ink)
            wardrobeText(detail, wardrobeRect(41, 35, w - 41, 22), .systemFont(ofSize: 12), t.dim)
        }
        inspector.addSubview(status)
    }
    private func makeTools() {
        let t = theme
        let tint = NSColor.white
        let top = t.stage.minY + 18
        let side = t.stage.minX + 19
        showAll = button(
            wardrobeRect(side, top, 38, 34), "对比原样",
            { owner in
                owner.panel.makeFirstResponder(nil)
                owner.stage.showOriginal.toggle()
                owner.reflect()
            }
        ) { owner, r, over in
            let original = owner.stage.showOriginal
            wardrobeBox(
                r.insetBy(dx: 0.5, dy: 0.5), 11, tint.withAlphaComponent(over || original ? 0.19 : 0.085),
                tint.withAlphaComponent(0.15), 0.6)
            wardrobeGlyph(original ? "eye.slash" : "eye", wardrobeRect(9, 7, 20, 20), tint)
        }
        showAll.toolTip = "暂时隐藏装扮，再按一次恢复"
        let deckCenter = t.stage.midX
        let deckY = t.stage.maxY - 83
        let cell: CGFloat = 61
        let height: CGFloat = 52
        let deck = WardrobeCanvas(
            frame: wardrobeRect(deckCenter - cell * 1.5 - 5, deckY - 5, cell * 3 + 10, height + 10))
        deck.paint = { bounds in
            let color: NSColor = wardrobeTint(0x192337, 0.6)
            wardrobeBox(bounds.insetBy(dx: 0.5, dy: 0.5), 17, color, wardrobeTint(0xffffff, 0.18), 0.8)
        }
        dock = deck
        root.addSubview(deck)
        for (index, key) in WardrobeSlot.allCases.enumerated() {
            let box = wardrobeRect(deckCenter - cell * 1.5 + CGFloat(index) * cell + 2, deckY, cell - 4, height)
            let chip = button(
                box, key.label,
                { owner in
                    owner.setCategory(key, editWorn: true)
                }
            ) { owner, r, over in
                let picked = owner.slot == key
                if picked || over {
                    let fill: NSColor = wardrobeTint(0xffffff, picked ? 0.15 : 0.09)
                    wardrobeBox(
                        r.insetBy(dx: 0.6, dy: 0.6), 12, fill, picked ? tint.withAlphaComponent(0.45) : nil, 0.9)
                }
                if let item = owner.item(key), let img = owner.store.image(for: item) {
                    wardrobeArtwork(img, r.insetBy(dx: 9, dy: 10))
                } else {
                    wardrobeGlyph(
                        key.icon, wardrobeRect(r.midX - 10, r.midY - 10, 20, 20), tint.withAlphaComponent(0.58))
                }
            }
            thumbnails.append(chip)
        }
    }
    private func makeFooter() {
        let t = theme
        let right = t.shelf.maxX
        let left: CGFloat = t.shelf.minX
        addButton = button(wardrobeRect(left, 581, 116, 37), "导入装扮", { $0.importItem() }) { _, r, over in
            let path = NSBezierPath(roundedRect: wardrobeRect(1, 4, 29, 29), xRadius: 8, yRadius: 8)
            path.setLineDash([3, 2.25], count: 2, phase: 0)
            path.lineWidth = 1.1
            t.tone.withAlphaComponent(0.65).setStroke()
            path.stroke()
            if over {
                t.pale.setFill()
                path.fill()
            }
            wardrobeGlyph("plus", wardrobeRect(9, 12, 13, 13), t.tone)
            wardrobeText(
                "导入装扮", wardrobeRect(39, 0, 77, r.height), .systemFont(ofSize: 13, weight: .medium), t.tone)
        }
        cancel = button(wardrobeRect(right - 186, 581, 76, 37), "取消", { $0.discard() }) { owner, r, over in
            if over { wardrobeBox(r, 10, t.tile) }
            wardrobeText(
                owner.playing == nil ? "取消" : "退出预览", r, .systemFont(ofSize: 13, weight: .medium), t.dim, .center)
        }
        cancel.keyEquivalent = "\u{1b}"
        apply = button(wardrobeRect(right - 98, 581, 98, 37), "应用", { $0.applyOutfit() }) { _, r, over in
            wardrobeBox(r, 10, over ? t.tone.blended(withFraction: 0.12, of: .black) ?? t.tone : t.tone)
            wardrobeText("应用", r, .systemFont(ofSize: 14, weight: .semibold), t.contrast, .center)
        }
        apply.keyEquivalent = "\r"
        apply.toolTip = "保存搭配并应用到桌宠"
    }
    private func reloadItems(scrollToSelection: Bool = false) {
        let t = theme
        let items = store.items(in: slot)
        let hasImport = items.count % t.columns != 0
        let count = items.count + (hasImport ? 1 : 0)
        let rows = (count + t.columns - 1) / t.columns
        let width = shelf.contentSize.width
        let cellWidth = (width - CGFloat(t.columns - 1) * t.gap) / CGFloat(t.columns)
        let step = t.itemHeight + t.gap
        let height = max(shelf.contentSize.height, CGFloat(rows) * step - t.gap)
        let grid = WardrobeContainer(frame: wardrobeRect(0, 0, width, height))
        var offset = scrollOffsets[slot] ?? 0
        tiles.removeAll()
        for i in 0..<count {
            let item = i < items.count ? items[i] : nil
            let name = item?.name ?? "导入"
            let col = i % t.columns
            let row = i / t.columns
            let cell = wardrobeRect(
                CGFloat(col) * (cellWidth + t.gap), CGFloat(row) * step, cellWidth, t.itemHeight)
            let tile = WardrobeItemTile(cell, name: name, art: item.flatMap(store.image(for:)), theme: t)
            tile.identifier = NSUserInterfaceItemIdentifier(item?.id ?? "add")
            tile.pressed = { [weak self] _ in
                if let item { self?.select(item) } else { self?.importItem() }
            }
            tile.chosen = item != nil && draft.worn[slot] == item?.id
            if scrollToSelection && tile.chosen {
                if cell.minY < offset { offset = cell.minY }
                if cell.maxY > offset + shelf.contentSize.height { offset = cell.maxY - shelf.contentSize.height }
            }
            grid.addSubview(tile)
            tiles.append(tile)
        }
        shelf.documentView = grid
        shelf.contentView.scroll(
            to: NSPoint(x: 0, y: min(max(0, offset), max(0, height - shelf.contentSize.height))))
        shelf.reflectScrolledClipView(shelf.contentView)
        addButton.isHidden = hasImport
    }

    private func configureActions() {
        let menu = actionMenu
        menu.autoenablesItems = false
        let edit = menu.addItem(withTitle: "返回静态试穿", action: #selector(selectAction(_:)), keyEquivalent: "")
        edit.target = self
        edit.state = .on
        menu.addItem(.separator())
        let packing = NSMenu(title: "整理文件")
        packing.autoenablesItems = false
        for action in actions {
            let destination = action.key.hasPrefix("packing_") ? packing : menu
            let item = destination.addItem(
                withTitle: action.label, action: #selector(selectAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
        }
        if !packing.items.isEmpty {
            let group = menu.addItem(withTitle: packing.title, action: nil, keyEquivalent: "")
            group.submenu = packing
        }
    }

    private func markActiveAction(in menu: NSMenu, action: WardrobePreviewAction?) {
        for item in menu.items {
            if let submenu = item.submenu {
                markActiveAction(in: submenu, action: action)
            } else if let clip = item.representedObject as? WardrobePreviewAction {
                item.state = clip.key == action?.key && clip.mirrored == action?.mirrored ? .on : .off
            } else if item.action == #selector(selectAction(_:)) {
                item.state = action == nil ? .on : .off
            }
        }
    }

    private func tick() {
        let elapsed = playing == nil ? 0 : ProcessInfo.processInfo.systemUptime - epoch
        guard let next = previewFrame(playing, elapsed) else { return }
        if let previous = stage.frameImage, previous.file == next.file, previous.mirrored == next.mirrored,
            previous.overlays.count == next.overlays.count,
            zip(previous.overlays, next.overlays).allSatisfy({ $0.file == $1.file })
        {
            return
        }
        stage.frameImage = next
        stage.needsDisplay = true
    }

    @objc private func selectAction(_ sender: NSMenuItem) {
        setAction(sender.representedObject as? WardrobePreviewAction)
    }
    private func setAction(_ action: WardrobePreviewAction?) {
        panel.makeFirstResponder(nil)
        timer?.invalidate()
        timer = nil
        playing = action
        stage.fitClip(action, draft: draft)
        epoch = ProcessInfo.processInfo.systemUptime
        markActiveAction(in: actionMenu, action: action)
        let width: CGFloat = action == nil ? 108 : 186
        actionButton.frame = wardrobeRect(theme.shelf.maxX - width, 26, width, 34)
        stage.showOriginal = false
        tick()
        reflect()
        if action != nil {
            let next = Timer(timeInterval: 1 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(next, forMode: .common)
            timer = next
        }
    }
    private func setCategory(_ key: WardrobeSlot, editWorn: Bool = false) {
        guard playing == nil else { return }
        panel.makeFirstResponder(nil)
        scrollOffsets[slot] = shelf.contentView.bounds.minY
        slot = key
        stage.showOriginal = false
        expanded = selected != nil && (editWorn || expanded)
        reloadItems(scrollToSelection: true)
        reflect()
    }
    private func select(_ item: WardrobeItem?) {
        guard playing == nil else { return }
        panel.makeFirstResponder(nil)
        draft.worn[slot] = item?.id
        stage.fitClip(nil, draft: draft)
        stage.showOriginal = false
        expanded = item != nil
        reflect()
    }
    private func edit(_ change: (inout WardrobePlacement) -> Void) {
        guard playing == nil, expanded, !stage.showOriginal, let id = draft.worn[slot] else { return }
        var p = draft.placement[id] ?? WardrobePlacement()
        change(&p)
        draft.placement[id] = p.bounded
        reflect()
    }
    private func reflect() {
        let canEdit = playing == nil
        dock?.isHidden = !canEdit
        let selectedItem = selected
        let adjust = canEdit && selectedItem != nil
        let edit = adjust && expanded && !stage.showOriginal
        let id = selectedItem?.id ?? ""
        stage.selectedSlot = slot
        stage.outfit = draft
        stage.editsEnabled = edit
        stage.needsDisplay = true
        stage.window?.invalidateCursorRects(for: stage)
        for tile in tiles {
            tile.isEnabled = canEdit
            tile.chosen = tile.identifier?.rawValue == id
        }
        for (index, key) in WardrobeSlot.allCases.enumerated() {
            let tab = categories[index]
            tab.isEnabled = canEdit
            tab.setAccessibilityValue(slot == key ? 1 : 0)
            tab.needsDisplay = true
            let thumb = thumbnails[index]
            let label = item(key)?.name ?? "未佩戴"
            thumb.toolTip = "\(key.label) · \(label)"
            thumb.setAccessibilityLabel(thumb.toolTip)
            thumb.isEnabled = canEdit
            thumb.isHidden = !canEdit
            thumb.needsDisplay = true
        }
        actionButton.needsDisplay = true
        showAll.needsDisplay = true
        showAll.setAccessibilityValue(stage.showOriginal ? 1 : 0)
        showAll.isEnabled = !draft.worn.isEmpty
        clear.isHidden = !adjust
        disclosure.isHidden = !adjust
        disclosure.setAccessibilityValue(expanded ? "已展开" : "已收起")
        disclosure.setAccessibilityLabel(selectedItem.map { "调整\($0.name)" } ?? "调整装扮")
        disclosure.needsDisplay = true
        reset.isHidden = !adjust || !expanded
        reset.isEnabled = edit
        cancel.needsDisplay = true
        cancel.setAccessibilityLabel(canEdit ? "取消" : "退出预览")
        addButton.isEnabled = canEdit
        apply.isEnabled = canEdit && !stage.showOriginal
        let p = draft.placement[id] ?? WardrobePlacement()
        let values = [p.x, p.y, p.scale, p.angle]
        for (index, field) in fields.enumerated() {
            field.isHidden = !adjust || !expanded
            field.slider.isEnabled = edit
            field.field.isEnabled = edit
            field.alphaValue = edit ? 1 : 0.48
            field.reflect(values[index])
        }
        status.isHidden = adjust && expanded
        status.needsDisplay = true
    }
    private func importItem() {
        guard playing == nil, importer == nil else { return }
        let destination = slot
        let next = WardrobeImportPanel()
        next.onFile = { [weak self] url in
            guard let self else { return }
            let item = try self.store.importItem(from: url, slot: destination)
            self.select(item)
            self.reloadItems(scrollToSelection: true)
            self.reflect()
        }
        importer = next
        next.show(for: panel) { [weak self] in self?.importer = nil }
    }
    private func applyOutfit() {
        guard playing == nil, !stage.showOriginal else { return }
        panel.makeFirstResponder(nil)
        do {
            try store.apply(draft)
            onApply?()
            panel.close()
        } catch {
            NSAlert(error: error).beginSheetModal(for: panel)
        }
    }
    private func discard() {
        if playing != nil { setAction(nil) } else { panel.close() }
    }
}

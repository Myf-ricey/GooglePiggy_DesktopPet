import AppKit

func petPhysicsSquash(_ hit: PetPhysicsImpact, compression: Double,
                      pivot: PhysicsVector, scale: Double) -> NSAffineTransform {
    let anchor = pivot + PhysicsVector(hit.arm.x, -hit.arm.y) / scale
    let axis = atan2(-hit.normal.y, hit.normal.x)
    let transform = NSAffineTransform()
    transform.translateX(by: anchor.x, yBy: anchor.y)
    transform.rotate(byRadians: axis)
    transform.scaleX(by: 1 - compression, yBy: 1 + compression * 0.52)
    transform.rotate(byRadians: -axis)
    transform.translateX(by: -anchor.x, yBy: -anchor.y)
    return transform
}

final class PigletPhysicsView: NSView {
    private unowned let controller: PetController
    private let id: String
    private var image: NSImage?
    private var pivot = PhysicsVector.zero
    private var angle = 0.0
    private var scale = 1.0
    private var impact: PetPhysicsImpact?
    private var compression = 0.0
    private var opacity = 1.0

    init(id: String, controller: PetController) {
        self.id = id
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        allowedTouchTypes = [.indirect]
        wantsRestingTouches = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func display(image: NSImage?, pivot: PhysicsVector, angle: Double, scale: Double,
                 impact: PetPhysicsImpact?, compression: Double, opacity: Double) {
        guard self.image !== image || self.pivot != pivot || self.angle != angle || self.scale != scale
                || self.compression != compression || self.opacity != opacity else { return }
        self.image = image
        self.pivot = pivot
        self.angle = angle
        self.scale = scale
        self.impact = impact
        self.compression = compression
        self.opacity = opacity
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: bounds.midX, yBy: bounds.midY)
        transform.scale(by: scale)
        transform.concat()
        if let impact, compression > 0 {
            petPhysicsSquash(impact, compression: compression, pivot: .zero, scale: scale).concat()
        }
        let rotation = NSAffineTransform()
        rotation.rotate(byRadians: -angle)
        rotation.concat()
        image.draw(in: NSRect(x: -pivot.x, y: -pivot.y, width: 640, height: 640), from: .zero,
                   operation: .sourceOver, fraction: opacity, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high])
        NSGraphicsContext.restoreGraphicsState()
    }

    private func cursor(for event: NSEvent) -> NSPoint {
        event.cgEvent?.unflippedLocation ?? window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func mouseDown(with event: NSEvent) {
        controller.handlePigletDown(id, cursor: cursor(for: event), at: event.timestamp,
                                    fromTouch: event.subtype == .touch, clickCount: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        controller.handlePigletDrag(id, cursor: cursor(for: event), at: event.timestamp, fromTouch: event.subtype == .touch)
    }

    override func mouseUp(with event: NSEvent) {
        controller.handlePigletUp(id, cursor: cursor(for: event), at: event.timestamp)
    }

    override func rightMouseDown(with event: NSEvent) {
        controller.showContextMenu(at: convert(event.locationInWindow, from: nil), in: self)
    }

    private func trackContacts(_ event: NSEvent, ended: Bool = false) {
        let indirect = event.touches(matching: .touching, in: self).filter { $0.type == .indirect }
        let devices = Dictionary(grouping: indirect) { ObjectIdentifier($0.device as AnyObject) }
        controller.handleTrackpadContacts(devices.values.map(\.count).max() ?? 0, ended: ended, at: event.timestamp)
    }

    override func touchesBegan(with event: NSEvent) { trackContacts(event) }
    override func touchesMoved(with event: NSEvent) { trackContacts(event) }
    override func touchesEnded(with event: NSEvent) { trackContacts(event, ended: true) }
    override func touchesCancelled(with event: NSEvent) { controller.handleTrackpadCancellation(at: event.timestamp) }
}

final class PigletPhysicsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

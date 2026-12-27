import AppKit
import Foundation

private let windowSize: CGFloat = 640
private let statusPollInterval: TimeInterval = 0.25
private let thinkingStaleInterval: TimeInterval = 45
private let permissionStaleInterval: TimeInterval = 620
private let heartbeatInterval: TimeInterval = 1
private let successEffectDuration: TimeInterval = 1.35
private let dragThreshold: CGFloat = 4
private let permissionBodyWidth: CGFloat = 280
private let permissionBodyHeight: CGFloat = 230
private enum EdgeTransition: Equatable {
    case hiding
    case revealing
}

private struct EdgeMotion {
    let start: NSPoint
    let target: NSPoint
    let startedAt: TimeInterval
    let completion: () -> Void
}

private struct EdgePlacement {
    let edge: DesktopEdge
    let edgeFrame: NSRect
    let revealFrame: NSRect
    let tailFrame: NSRect
}

private func permissionBodyText(_ detail: String, color: NSColor? = nil) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byCharWrapping
    paragraph.lineSpacing = 3
    let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14),
        .foregroundColor: color ?? NSColor(
            calibratedRed: 76 / 255,
            green: 67 / 255,
            blue: 70 / 255,
            alpha: 1
        ),
        .paragraphStyle: paragraph,
    ]
    return NSAttributedString(string: detail, attributes: attributes)
}

private func permissionBodyMeasuredHeight(_ detail: String) -> CGFloat {
    permissionBodyText(detail).boundingRect(
        with: NSSize(width: permissionBodyWidth, height: 1000),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
    ).height
}

private struct FrameRecord: Decodable {
    let file: String
    let duration_ms: Int
    let visible_bounds: [Int]?
}

private struct AnimationRecord: Decodable {
    let label: String
    let source: String
    let frames: [FrameRecord]
    let loop_start: Int?
}

private struct AnimationManifest: Decodable {
    let format_version: Int
    let window_size: Int
    let animations: [String: AnimationRecord]
}

private struct FamilyChildVisual: Equatable {
    let file: String
    let point: NSPoint
    let opacity: CGFloat
    let mirrored: Bool
}

private struct PetFrameVisual: Equatable {
    let key: String
    let file: String?
    let mirrored: Bool
    let sleepLayers: [String]
    let children: [FamilyChildVisual]
    let extraChildren: Int
    let celebrating: Bool
}

private struct VisualSnapshot {
    let transientKey: String?
    let transientOnce: Bool
    let frameIndex: Int
    let successEffectStarted: TimeInterval?
}

private final class PhysicsPiglet {
    let id: String
    let panel: PigletPhysicsPanel
    let view: PigletPhysicsView
    var body: PetRigidBody
    var screen: NSScreen
    var impact: (hit: PetPhysicsImpact, started: Double)?
    var autoRightingClock = PetAutoRightingClock()

    init(id: String, body: PetRigidBody, screen: NSScreen, controller: PetController, parent: NSWindow) {
        self.id = id
        self.body = body
        self.screen = screen
        panel = PigletPhysicsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        view = PigletPhysicsView(id: id, controller: controller)
        panel.title = "猪猪桌宠 · 小猪"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = parent.level
        panel.collectionBehavior = parent.collectionBehavior
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.contentView = view
    }
}

private struct PigletGrab {
    let id: String
    let start: PhysicsVector
    let clickCount: Int
    let canHop: Bool
    var dragged = false
}

private final class ImageStore {
    private let cache = NSCache<NSString, NSImage>()
    private let resourceURL: URL

    init(resourceURL: URL) {
        self.resourceURL = resourceURL
        cache.countLimit = 80
    }

    func image(relativePath: String) -> NSImage? {
        let key = relativePath as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let url = resourceURL.appendingPathComponent(relativePath)
        guard let image = NSImage(contentsOf: url) else {
            return nil
        }
        cache.setObject(image, forKey: key)
        return image
    }
}

private final class PetPanel: NSPanel {
    var usesSpriteScreenBounds = false

    override var canBecomeKey: Bool {
        (contentView as? PetView)?.allowedTouchTypes.contains(.indirect) == true || super.canBecomeKey
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // The transparent canvas may cross an edge while the pig itself stays inside.
        usesSpriteScreenBounds ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

final class PetView: NSView {
    unowned let controller: PetController

    init(frame: NSRect, controller: PetController) {
        self.controller = controller
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        controller.drawCurrentFrame(in: bounds)
    }

    override func mouseDown(with event: NSEvent) {
        controller.handleMouseDown(
            point: convert(event.locationInWindow, from: nil),
            cursor: cursorLocation(for: event), timestamp: event.timestamp,
            fromTouch: event.subtype == .touch, clickCount: event.clickCount
        )
    }

    override func mouseDragged(with event: NSEvent) {
        controller.handleMouseDragged(cursor: cursorLocation(for: event), timestamp: event.timestamp,
                                      fromTouch: event.subtype == .touch)
    }

    override func mouseUp(with event: NSEvent) {
        controller.handleMouseUp(
            point: convert(event.locationInWindow, from: nil),
            cursor: cursorLocation(for: event), timestamp: event.timestamp
        )
    }

    override func touchesBegan(with event: NSEvent) {
        trackContacts(in: event)
    }

    override func touchesMoved(with event: NSEvent) {
        trackContacts(in: event)
    }

    override func touchesEnded(with event: NSEvent) {
        trackContacts(in: event, ended: true)
    }

    override func touchesCancelled(with event: NSEvent) {
        controller.handleTrackpadCancellation(at: event.timestamp)
    }

    private func trackContacts(in event: NSEvent, ended: Bool = false) {
        let touching = event.touches(matching: .touching, in: self).filter { $0.type == .indirect }
        let devices = Dictionary(grouping: touching) { ObjectIdentifier($0.device as AnyObject) }
        let count = devices.values.map(\.count).max() ?? 0
        controller.handleTrackpadContacts(count, ended: ended, at: event.timestamp)
    }

    private func cursorLocation(for event: NSEvent) -> NSPoint {
        event.cgEvent?.unflippedLocation
            ?? event.window?.convertPoint(toScreen: event.locationInWindow)
            ?? NSEvent.mouseLocation
    }

    override func rightMouseDown(with event: NSEvent) {
        controller.showContextMenu(
            at: convert(event.locationInWindow, from: nil),
            in: self
        )
    }
}

final class TailView: NSView {
    unowned let controller: PetController

    init(frame: NSRect, controller: PetController) {
        self.controller = controller
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool {
        true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        controller.drawEdgeTail(in: bounds)
    }

    override func mouseDown(with event: NSEvent) {
        controller.handleTailClick()
    }

    override func rightMouseDown(with event: NSEvent) {
        controller.showContextMenu(
            at: convert(event.locationInWindow, from: nil),
            in: self
        )
    }
}

final class PetController: NSObject, NSApplicationDelegate {
    private var manifest: AnimationManifest?
    private var imageStore: ImageStore?
    private var wardrobe: WardrobeStore?
    private var wardrobeOriginals: WardrobeOriginalPreview?
    private var wardrobePanel: WardrobePanel?
    private var wardrobeBounds: NSRect?
    private var resourceURL: URL?
    private var window: PetPanel?
    private var petView: PetView?
    private var tailWindow: NSPanel?
    private var tailView: TailView?
    private var instanceLock: InstanceLock?
    private var animationTimer: Timer?
    private var edgeMotionTimer: Timer?
    private var isQuitting = false
    private let startupEdgePreview: DesktopEdge?
    private let physicsSettings = PhysicsSettings()
    private lazy var physicsPanel: PhysicsSettingsPanel = {
        let panel = PhysicsSettingsPanel(settings: physicsSettings)
        panel.onChange = { [weak self] in self?.applyPhysicsSettings() }
        panel.onAutoRightingChange = { [weak self] in self?.resetAutoRightingClocks() }
        return panel
    }()
    private var physicsShapes: [String: PetCollisionShape] = [:]
    private var physicsCanvas = NSRect.zero
    private var physicsBody: PetRigidBody?
    private var autoRightingClock = PetAutoRightingClock()
    private var physicsPose = ""
    private var physicsScreen: NSScreen?
    private var physicsArena = NSRect.zero
    private var physicsTimer: Timer?
    private var physicsTime = 0.0
    private var physicsAccumulator = 0.0
    private var physicsTarget: PhysicsVector?
    private var physicsPointerMotion = PetPointerMotion()
    private var physicsTrackpadDrag = PetTrackpadDrag()
    private lazy var trackpadContacts = PetTrackpadContacts()
    private var contactObservation: PetTrackpadContacts.Observation?
    private var trackpadContactGrab: Double?
    private var physicsImpact: (hit: PetPhysicsImpact, started: Double)?
    private var physicsSuspendedForDialog = false
    private var physicsMenuOpen = false
    private var physicsPiglets: [PhysicsPiglet] = []
    private var pigletGrab: PigletGrab? {
        didSet {
            if (oldValue == nil) != (pigletGrab == nil) {
                families.automaticSelectionDeferred = isHoldingPet
            }
        }
    }
    private var familyPhysicsPreviewMenu: NSStatusItem?
    private var previewPigletCount = 3
    private let previewPiglets = (1...3).map {
        let node = FamilyNode(id: "preview-piglet-\($0)", parent: "preview-family", title: "小猪 \($0)")
        node.status = "working"
        node.active = true
        node.changed = Date().addingTimeInterval(-Double($0 - 1) * 0.25)
        return node
    }

    private var physicsEnabled: Bool { physicsTimer != nil }
    private var physicsShape: PetCollisionShape? { physicsShapes[physicsPose] }
    private var isPhysicsTestCopy: Bool { Bundle.main.object(forInfoDictionaryKey: "GooglePiggyPhysicsTestCopy") as? Bool == true }
    private var isFamilyPhysicsPreview: Bool {
        isPhysicsTestCopy && Bundle.main.object(forInfoDictionaryKey: "GooglePiggyFamilyPhysicsPreview") as? Bool == true
    }
    private var displayedFamilyChildren: [FamilyNode] {
        if isFamilyPhysicsPreview { return Array(previewPiglets.prefix(previewPigletCount)) }
        var children = families.children(families.selectedID)
        if let grab = pigletGrab, let held = families.nodes[grab.id],
           !children.prefix(3).contains(where: { $0.id == held.id }) {
            children.removeAll { $0.id == held.id }
            children.insert(held, at: min(2, children.count))
        }
        return children
    }

    private var isHoldingPet: Bool { mouseDown || pigletGrab != nil }

    private var leisure = LeisureRoutine()
    private var leisureTaskTurns: [String: String] = [:]
    private var leisureTasksInitialized = false
    private var sleepPreviewEpoch: TimeInterval = 0
    private let leisureLayerKeys: Set<String> = ["sleep_body", "sleep_z", "sleep_tail"]
    private var mode = "responsive"
    private var frameIndex = 0
    private var lastFrameVisual: PetFrameVisual?
    private var transientKey: String?
    private var transientOnce = false
    private var successEffectStarted: TimeInterval?

    private let threadAnimations = ThreadAnimationClock()
    private var families = FamilyStore()
    private var loadingFamilyHistory = true
    private let familySelector = FamilySelector()
    private let appearance = PetAppearance.shared
    private let appearancePanel = AppearancePanel()
    private let appearancePreview = AppearancePreview()

    // Dialogs scale about the pointer, independently of the sprite scale.
    private var dialogTransform: NSAffineTransform {
        let transform = NSAffineTransform()
        transform.translateX(by: 410, yBy: 358 - appearance.dialogGap / appearance.petScale)
        transform.scale(by: appearance.dialogScale / appearance.petScale)
        transform.translateX(by: -410, yBy: -358)
        return transform
    }
    private func dialogBounds(_ rect: NSRect) -> NSRect {
        let t = dialogTransform
        let a = t.transform(rect.origin)
        let b = t.transform(NSPoint(x: rect.maxX, y: rect.maxY))
        return NSRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y)
    }
    private func dialogPoint(_ point: NSPoint) -> NSPoint {
        let t = dialogTransform; t.invert(); return t.transform(point)
    }
    private func applyAppearance() {
        guard let window, let petView else { return }
        let anchor = screenBounds(for: NSRect(x: 410, y: 570, width: 0, height: 0))?.origin
        // Reserve the largest dialog, including shadow, so no scale clips text.
        let canvas = NSRect(x: 0, y: 0, width: 640, height: 640)
            .union(dialogBounds(NSRect(x: 218, y: -12, width: 384, height: 442)))
            .union(physicsEnabled ? physicsCanvas : .null)
            .union(wardrobeCanvas())
        let scale = appearance.petScale
        window.setContentSize(NSSize(width: canvas.width * scale, height: canvas.height * scale))
        petView.frame = NSRect(origin: .zero, size: window.frame.size)
        petView.bounds = canvas
        if let anchor, let next = screenBounds(for: NSRect(x: 410, y: 570, width: 0, height: 0))?.origin {
            window.setFrameOrigin(NSPoint(x: window.frame.minX + anchor.x-next.x, y: window.frame.minY + anchor.y-next.y))
        }
        familySelector.configure(scale: appearance.taskScale, color: appearance.taskColor,
                                 opacity: appearance.number("taskOpacity", fallback: 0.9), textColor: appearance.taskTextColor)
        if let shape = physicsShape, let updatedCenter = physicsScreenPoint(shape.pivot) {
            physicsBody?.cancelEdgeCompression(at: updatedCenter)
            physicsBody?.center = updatedCenter
            physicsBody?.cancelUprightHop()
            physicsBody?.grab = nil
            physicsTarget = nil
            stopTrackpadObservation()
            physicsBody?.wake()
        }
        refreshFamilyState(force: true); renderCurrent(); keepUpdateVisible()
        appearancePreview.refresh()
        positionAppearancePreview()
    }
    @objc private func showAppearance(_ sender: NSMenuItem) {
        appearancePanel.onChange = { [weak self] in self?.applyAppearance() }
        appearancePanel.onPreview = { [weak self] dialog, tasks, _ in
            guard let self else { return }
            self.appearancePreview.show(dialog: dialog, tasks: tasks)
            self.refreshFamilyState(force: true)
            self.positionAppearancePreview()
        }
        appearancePanel.show()
    }
    @objc private func showWardrobe(_ sender: NSMenuItem) {
        guard let wardrobe else { return }
        if wardrobePanel == nil {
            let panel = WardrobePanel(store: wardrobe, actions: wardrobeActions()) { [weak self] action, elapsed in
                self?.wardrobePreviewFrame(action, elapsed: elapsed)
            }
            panel.onApply = { [weak self] in
                guard let self else { return }
                let bounds = self.wardrobe?.outfitBounds()
                if bounds != self.wardrobeBounds {
                    self.wardrobeBounds = bounds
                    self.applyAppearance()
                } else {
                    self.renderCurrent()
                }
            }
            wardrobePanel = panel
        }
        wardrobePanel?.show()
    }

    private func wardrobeActions() -> [WardrobePreviewAction] {
        guard let manifest else { return [] }
        let preferred = ["idle", "carrot", "left", "jump", "flat", "question", "reading",
                         "sleep_entry", "sleep_body", "sleep_tail", "snack", "edge_reveal"]
        let others = manifest.animations.keys.filter { $0 != "sleep_z" && !preferred.contains($0) }.sorted()
        return (preferred + others).flatMap { key -> [WardrobePreviewAction] in
            guard let clip = manifest.animations[key] else { return [] }
            if key == "left" {
                return [WardrobePreviewAction(key: key, label: "向左拱动"),
                        WardrobePreviewAction(key: key, label: "向右拱动", mirrored: true)]
            }
            let label = key == "sleep_entry" ? "入睡" : key == "sleep_body" ? "睡觉" : clip.label
            return [WardrobePreviewAction(key: key, label: label)]
        }
    }

    private func wardrobePreviewFrame(_ action: WardrobePreviewAction?, elapsed: TimeInterval) -> WardrobePreviewFrame? {
        guard let imageStore else { return nil }
        let key = action?.key ?? "idle"
        let tailMotion = key == "sleep_tail"
        let bodyKey = tailMotion ? "sleep_body" : key
        guard let animation = manifest?.animations[bodyKey], let clip = threadAnimations.clips[bodyKey] else { return nil }
        let index = clip.frame(elapsed: elapsed)
        guard animation.frames.indices.contains(index) else { return nil }
        let record = animation.frames[index]
        let canvas = NSRect(x: 0, y: 0, width: 640, height: 640)
        func originalOrDesktop(_ frame: FrameRecord) -> WardrobePreviewLayer? {
            wardrobeOriginals?.layer(file: frame.file)
                ?? imageStore.image(relativePath: frame.file).map {
                    WardrobePreviewLayer(file: frame.file, image: $0, target: canvas)
                }
        }

        let body: WardrobePreviewLayer?
        if let crop = record.visible_bounds, crop.count == 4, ["flat", "idle", "edge_reveal"].contains(bodyKey),
           let original = wardrobeOriginals?.flatImage(index: bodyKey == "flat" ? index : 0) {
            let target = NSRect(x: crop[0], y: crop[1], width: crop[2] - crop[0], height: crop[3] - crop[1])
            body = WardrobePreviewLayer(file: record.file, image: original, target: target)
        } else {
            body = originalOrDesktop(record)
        }
        guard let body else { return nil }
        let overlays = bodyKey == "sleep_body"
            ? [leisureLayer("sleep_tail", elapsed: tailMotion ? elapsed : 0, loop: tailMotion),
               leisureLayer("sleep_z", elapsed: elapsed)].compactMap { $0.flatMap(originalOrDesktop) }
            : []
        return WardrobePreviewFrame(body: body, overlays: overlays, mirrored: action?.mirrored == true)
    }

    private func wardrobeCanvas() -> NSRect {
        guard let bounds = wardrobeBounds else { return .null }
        guard physicsEnabled, let pivot = physicsShapes["upright"]?.pivot else { return bounds }
        let dx = max(abs(bounds.minX - pivot.x), abs(bounds.maxX - pivot.x))
        let dy = max(abs(bounds.minY - pivot.y), abs(bounds.maxY - pivot.y))
        let offset = physicsShapes.values.map { hypot($0.pivot.x - pivot.x, $0.pivot.y - pivot.y) }.max() ?? 0
        let radius = ceil(hypot(dx, dy) + 2 * offset + 12)
        return NSRect(x: pivot.x - radius, y: pivot.y - radius, width: 2 * radius, height: 2 * radius)
    }

    private var familyTimer: Timer?
    private var familyPollAt: TimeInterval = 0
    private var familyHoverUntil: TimeInterval = 0
    private var childPositions: [String: NSPoint] = [:]
    private var focusedChildID = ""
    private var appliedFamilyID = ""
    private var selectedFamilyPayload: [String: Any]?
    private var bridgeToken = ""
    private var bridgeStatus = "idle"
    private var packingKey = "packing_01"
    private var packingCycle = 0
    private var lastStatusPoll: TimeInterval = 0
    private var lastHeartbeat: TimeInterval = 0

    private let updateChecker = UpdateChecker()
    private let updateInstaller = UpdateInstaller()
    private var updateNotice: UpdateNotice?
    private var pendingWardrobeTip = false
    private var updateMouseDown = false
    private var visibleUpdateNotice: UpdateNotice? { permissionRequest == nil ? updateNotice : nil }
    private var permissionRequest: [String: Any]?
    private var permissionRequestID = ""
    private var permissionButtonDown: String?
    private var permissionBubbleDown = false

    private var mouseDown = false {
        didSet { families.automaticSelectionDeferred = isHoldingPet }
    }
    private var dragging = false
    private var nudgeFacesRight = false
    private var nudgeLastCursor: NSPoint?
    private var dragStartCursor: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var dragPrevious: VisualSnapshot?
    private var dragCanPlayFlat = false
    private var dragCanHopUpright = false
    private var dragClickCount = 1
    private var pendingPetClick: Timer?

    private var hiddenWorkTokens = Set<String>()
    private var hiddenTaskFamily: String?
    private var hiddenTaskSince = Date.distantPast
    private var hiddenTaskCelebratingUntil: TimeInterval = 0
    private var celebrateAfterReveal = false
    private var familyRevealStarted: TimeInterval?
    private var dragAnimationStarted: TimeInterval = 0
    private var edgePlacement: EdgePlacement?
    private var edgeTransition: EdgeTransition?
    private var revealAfterHiding = false
    private var edgeMotion: EdgeMotion?

    private var currentKey: String {
        if permissionRequest != nil {
            return "question"
        }
        if let transientKey {
            return transientKey
        }
        if mode == "responsive" {
            if let position = threadAnimationPosition { return position.key }
            switch bridgeStatus {
            case "thinking": return manifest?.animations["reading"] != nil ? "reading" : "carrot"
            case "working": return "carrot"
            case "compacting": return packingKey
            case "interrupted": return "question"
            default:
                switch leisure.phase {
                case .entering: return "sleep_entry"
                case .sleeping: return "sleep_body"
                case .snacking: return "snack"
                case .waking: return "left"
                case .awake: return "idle"
                }
            }
        }
        if mode == "sleep_entry" {
            return leisureNow - sleepPreviewEpoch < sleepEntryDuration ? "sleep_entry" : "sleep_body"
        }
        return mode == "packing_random" ? packingKey : mode
    }

    private var selectedAnimationActor: String {
        if let node = families.nodes[focusedChildID], node.status == "permission" { return node.id }
        return families.selectedID
    }

    private var threadAnimationPosition: ThreadAnimationClock.Position? {
        guard mode == "responsive", transientKey == nil, permissionRequest == nil,
              let position = threadAnimations.position(id:selectedAnimationActor,now:leisureNow) else { return nil }
        // Physical interactions / leisure remain their own higher-priority track.
        if position.key == "idle", leisure.phase != .awake { return nil }
        return position
    }

    private func syncThreadAnimations() {
        let now=leisureNow
        for node in families.nodes.values {
            let state: String
            if !node.active, families.children(node.id).contains(where: { $0.active && !families.childIsPaused($0) }) {
                state="carrot"
            } else {
                switch node.status {
                case "thinking": state=manifest?.animations["reading"] != nil ? "reading" : "carrot"
                case "working": state="carrot"
                case "compacting": state="packing"
                case "interrupted", "permission", "error": state="question"
                case "success": state="jump"
                default: state="idle"
                }
            }
            threadAnimations.observe(id:node.id,turn:node.turn,state:state,now:now,
                                     age:max(0,Date().timeIntervalSince(node.changed)))
        }
        threadAnimations.retain(ids:Set(families.nodes.keys))
    }

    private var currentAnimation: AnimationRecord? {
        manifest?.animations[currentKey]
    }

    private var canHideAtDesktopEdge: Bool {
        !physicsEnabled && canEnterEdgeHide(mode: mode, bridgeStatus: bridgeStatus, hasPermissionRequest: permissionRequest != nil || updateNotice != nil, hasTransientAnimation: transientKey != nil) && edgePlacement == nil && edgeTransition == nil
    }

    private var currentWorkTokens: Set<String> {
        let nodes = [families.selected].compactMap { $0 } + families.children(families.selectedID)
        let working = nodes.filter { ["thinking", "working", "compacting", "permission"].contains($0.status) }
        if !nodes.isEmpty { return Set(working.map { $0.id + ":" + $0.turn }) }
        return ["thinking", "working", "compacting", "permission"].contains(bridgeStatus) ? ["bridge"] : []
    }

    private func familyBodyBounds() -> NSRect {
        var result = currentPetLocalBounds()
        guard !physicsEnabled else { return result }
        let slots = [NSPoint(x:310,y:575), NSPoint(x:410,y:615), NSPoint(x:510,y:575)]
        for (i,node) in displayedFamilyChildren.prefix(3).enumerated() {
            let point = childPositions[node.id] ?? slots[i]
            result = result.union(NSRect(x:point.x-44,y:point.y-64,width:88,height:70))
        }
        return result
    }

    private func revealContentBounds() -> NSRect {
        // Reserve all three child slots, even if a new agent arrives after the reveal.
        currentContentLocalBounds().union(NSRect(x:258,y:400,width:310,height:230))
    }

    private var activityRequiresVisiblePet: Bool {
        ["thinking", "working", "compacting", "interrupted"].contains(bridgeStatus)
            || permissionRequest != nil
            || successEffectStarted != nil
    }

    private var permissionTextHeight: CGFloat {
        let summary = permissionRequest?["summary"] as? String ?? "Codex 正在请求权限"
        return min(permissionBodyHeight, max(22, ceil(permissionBodyMeasuredHeight(summary)) + 2))
    }

    private var permissionBubbleRect: NSRect {
        let height = 104 + permissionTextHeight
        // Keep the pointer anchored above the pig as the text grows upwards.
        return NSRect(x: 250, y: 348 - height, width: 320, height: height)
    }

    private var permissionButtons: [String: NSRect] {
        let rect = permissionBubbleRect
        return [
            "deny": NSRect(x: rect.minX + 20, y: rect.maxY - 48, width: 100, height: 32),
            "allow": NSRect(x: rect.maxX - 136, y: rect.maxY - 48, width: 116, height: 32),
        ]
    }

    init(startupEdgePreview: DesktopEdge? = nil) {
        self.startupEdgePreview = startupEdgePreview
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        instanceLock = InstanceLock()
        guard instanceLock != nil else {
            NSApp.terminate(nil)
            return
        }
        do {
            try loadResources()
            pendingWardrobeTip = WardrobeUpgradeTip.prepare(
                previousHeartbeat: readJSONDictionary(heartbeatURL()),
                appName: appDisplayName, currentVersion: UpdateChecker.currentVersion)
            restartLeisureClock()
            createWindow()
            if isFamilyPhysicsPreview {
                physicsSettings.enabled = true
                configureFamilyPhysicsPreviewMenu()
            }
            applyPhysicsSettings()
            updateInstaller.canRelaunch = { [weak self] in
                guard let self else { return false }
                return !self.loadingFamilyHistory && self.permissionRequest == nil && !self.dragging && self.pigletGrab == nil
                    && !self.families.nodes.values.contains { $0.active && $0.status == "permission" }
            }
            updateInstaller.onChange = { [weak self] event in
                guard let self, let notice = self.updateNotice else { return }
                switch event {
                case .working(let message, let progress, let cancel):
                    notice.progressMessage = message; notice.progress = progress
                    notice.canCancel = cancel; notice.installationError = nil
                case .failed(let message):
                    notice.progressMessage = nil; notice.installationError = message; notice.canCancel = false
                case .cancelled: self.updateNotice = nil
                }
                self.renderCurrent()
            }
            familySelector.onSelect = { [weak self] id in
                guard let self else { return }
                guard let node = self.families.nodes[id],
                      let url = URL(string: "codex://threads/\(id)?hostId=local"),
                      NSWorkspace.shared.open(url) else { return }
                if node.unread && !node.active {
                    // Remove only after Codex confirms its actual read state.
                    self.familySelector.panel.orderOut(nil)
                    return
                }
                self.families.select(id); self.focusedChildID = ""
                self.bridgeToken = ""; self.transientKey = nil
                self.refreshFamilyState(force: true)
                self.familySelector.panel.orderOut(nil)
            }
            familySelector.onDismiss = { [weak self] id, completedAt in
                guard let self else { return }
                self.families.dismissResult(id, completedAt: completedAt)
                self.refreshFamilyState()
            }
            let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
                if let self, !self.mouseDown {
                    if self.currentKey == "left", self.leisure.phase != .waking { self.updateNudgeDirection(NSEvent.mouseLocation) }
                    else { self.nudgeLastCursor = NSEvent.mouseLocation }
                }
                self?.refreshFamilyState()
                self?.updateLeisure()
                self?.renderCurrent(ifChanged: true)
            }
            RunLoop.main.add(timer, forMode: .common); familyTimer = timer
            applyBridgePayload(readJSONDictionary(defaultStatusURL()) ?? [:])
            writeHeartbeat(force: true)
            renderCurrent()
            scheduleCurrent()
            if isFamilyPhysicsPreview { loadingFamilyHistory = false }
            else { loadFamilyHistory() }
            if let preview = CommandLine.arguments.firstIndex(of: "--preview-update"), CommandLine.arguments.count > preview+1 {
                let state = CommandLine.arguments[preview+1]
                let result: UpdateResult = state == "current" ? .current : state == "error" ? .failed : .available(PiggyRelease(version: "0.5.0", notes: "• 新增启动检查与手动检查更新\n• 发光小灯泡，及时告诉你新版消息\n• 优化猪猪的互动体验", url: URL(string: "https://github.com/Myf-ricey/GooglePiggy_DesktopPet/releases")!))
                presentUpdate(result)
            } else if !isPhysicsTestCopy { checkForUpdates(manual: false) }
        } catch {
            presentStartupError(error)
            NSApp.terminate(nil)
        }
    }

    private func loadFamilyHistory() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // The restored store belongs to this queue until replay finishes.
            let restored = FamilyStore()
            restored.automaticSelectionDeferred = true
            restored.poll()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isQuitting else { return }
                self.families = restored
                self.families.automaticSelectionDeferred = self.isHoldingPet
                self.loadingFamilyHistory = false
                self.familyPollAt = self.leisureNow
                self.reconcileFamilyState()
                self.refreshFamilyState()
                self.renderCurrent()
                self.writeHeartbeat(force: true)
                if let edge = self.startupEdgePreview { self.previewEdgeHide(edge) }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication
    ) -> Bool {
        return false
    }

    private func loadResources() throws {
        guard let resources = Bundle.main.resourceURL else {
            throw NSError(
                domain: appBundleIdentifier,
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "App resources are missing."]
            )
        }
        let manifestURL = resources.appendingPathComponent(
            "animation-manifest.json"
        )
        let data = try Data(contentsOf: manifestURL)
        let decoded = try JSONDecoder().decode(AnimationManifest.self, from: data)
        threadAnimations.clips = decoded.animations.mapValues {
            ThreadAnimationClock.Clip(durations:$0.frames.map { Double($0.duration_ms)/1000 }, loopStart:$0.loop_start ?? 0)
        }
        guard
            decoded.format_version == 1,
            decoded.window_size == Int(windowSize),
            Set(decoded.animations.keys).filter({ !$0.hasPrefix("packing_") }).subtracting(["reading", "sleep_entry", "sleep_body", "sleep_z", "sleep_tail", "snack"])
                == Set([
                    "idle", "left", "carrot", "jump", "flat", "question",
                    "edge_reveal",
                ])
        else {
            throw NSError(
                domain: appBundleIdentifier,
                code: 3,
                userInfo: [
                    NSLocalizedDescriptionKey: "Animation manifest is invalid."
                ]
            )
        }
        for animation in decoded.animations.values where animation.frames.isEmpty {
            throw NSError(
                domain: appBundleIdentifier,
                code: 4,
                userInfo: [
                    NSLocalizedDescriptionKey: "An animation has no frames."
                ]
            )
        }
        for edge in DesktopEdge.allCases {
            let tailURL = resources.appendingPathComponent(
                "edge-tail/\(edge.rawValue).png"
            )
            guard NSImage(contentsOf: tailURL) != nil else {
                throw NSError(
                    domain: appBundleIdentifier,
                    code: 5,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            "Edge tail asset is missing: \(edge.rawValue)"
                    ]
                )
            }
        }
        resourceURL = resources
        manifest = decoded
        imageStore = ImageStore(resourceURL: resources)
        let wardrobe = WardrobeStore(resource: resources, state: defaultStateDirectory())
        wardrobeBounds = wardrobe.outfitBounds()
        self.wardrobe = wardrobe
        wardrobeOriginals = WardrobeOriginalPreview(resource: resources)
        loadPhysicsShapes(from: resources, manifest: decoded)
    }

    private func createWindow() {
        let visibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: visibleFrame.maxX - windowSize - 36,
            y: visibleFrame.minY + 36
        )
        let panel = PetPanel(
            contentRect: NSRect(
                origin: origin,
                size: NSSize(width: windowSize, height: windowSize)
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = appDisplayName
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
        ]
        panel.isReleasedWhenClosed = false

        let view = PetView(
            frame: NSRect(x: 0, y: 0, width: windowSize, height: windowSize),
            controller: self
        )
        panel.contentView = view
        panel.orderFrontRegardless()
        window = panel
        petView = view

        let tailPanel = NSPanel(
            contentRect: NSRect(
                origin: .zero,
                size: NSSize(
                    width: EdgeHidePolicy.tailWindowSize,
                    height: EdgeHidePolicy.tailWindowSize
                )
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        tailPanel.title = "\(appDisplayName) · 隐藏"
        tailPanel.isOpaque = false
        tailPanel.backgroundColor = .clear
        tailPanel.hasShadow = false
        // The tail is anchored to the physical display edge, including areas
        // occupied by the Dock/menu bar, so keep its small click target above
        // those system windows while the full pet remains at `.floating`.
        tailPanel.level = .statusBar
        tailPanel.hidesOnDeactivate = false
        tailPanel.becomesKeyOnlyIfNeeded = true
        tailPanel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
        ]
        tailPanel.isReleasedWhenClosed = false
        let edgeView = TailView(
            frame: NSRect(
                x: 0,
                y: 0,
                width: EdgeHidePolicy.tailWindowSize,
                height: EdgeHidePolicy.tailWindowSize
            ),
            controller: self
        )
        tailPanel.contentView = edgeView
        tailPanel.orderOut(nil)
        tailWindow = tailPanel
        tailView = edgeView
        applyAppearance()
    }

    private func presentStartupError(_ error: Error) {
        let logURL = defaultStateDirectory().appendingPathComponent(
            "pig-pet-error.log"
        )
        try? "\(utcTimestamp())\n\(error)\n".write(
            to: logURL,
            atomically: true,
            encoding: .utf8
        )
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "猪猪桌宠启动失败"
        alert.informativeText = "请查看：\(logURL.path)"
        alert.runModal()
    }

    private func currentFrameRecord() -> FrameRecord? {
        if let position = threadAnimationPosition,
           let animation = manifest?.animations[position.key], animation.frames.indices.contains(position.index) {
            frameIndex = position.index
            return animation.frames[position.index]
        }
        if mode == "sleep_entry" {
            let elapsed = leisureNow - sleepPreviewEpoch
            return leisureLayer(currentKey, elapsed: currentKey == "sleep_entry" ? elapsed : elapsed - sleepEntryDuration,
                                loop: currentKey != "sleep_entry")
        }
        if mode == "responsive", leisure.phase == .sleeping, currentKey == "sleep_body" {
            return leisureLayer("sleep_body", elapsed: leisureNow - leisure.sleepEpoch)
        }
        guard let animation = currentAnimation, !animation.frames.isEmpty else {
            return nil
        }
        if frameIndex >= animation.frames.count {
            frameIndex = 0
        }
        return animation.frames[frameIndex]
    }

    private func currentPetLocalBounds() -> NSRect {
        let bounds = currentUnrotatedPetBounds()
        guard let transform = physicsDrawTransform() else { return bounds }
        let corners = [
            NSPoint(x: bounds.minX, y: bounds.minY), NSPoint(x: bounds.minX, y: bounds.maxY),
            NSPoint(x: bounds.maxX, y: bounds.minY), NSPoint(x: bounds.maxX, y: bounds.maxY),
        ].map { transform.transform($0) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return NSRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    private func currentUnrotatedPetBounds() -> NSRect {
        guard
            let values = currentFrameRecord()?.visible_bounds,
            values.count == 4,
            values[2] > values[0],
            values[3] > values[1]
        else {
            // Compatibility fallback for locally cached pre-edge-hide manifests.
            return NSRect(x: 300, y: 375, width: 200, height: 210)
        }
        return NSRect(
            x: CGFloat(currentKey == "left" && nudgeFacesRight ? 820 - values[2] : values[0]),
            y: CGFloat(values[1]),
            width: CGFloat(values[2] - values[0]),
            height: CGFloat(values[3] - values[1])
        )
    }

    private func currentContentLocalBounds(petBounds: NSRect? = nil) -> NSRect {
        var result = petBounds ?? currentPetLocalBounds()
        if let notice = visibleUpdateNotice {
            result = result.union(dialogBounds(notice.dialogBounds))
            if let decoration = notice.petDecorationBounds { result = result.union(decoration) }
        }
        if permissionRequest != nil {
            // Include the bubble pointer so an automatic work reveal never
            // leaves an actionable permission prompt behind an edge.
            let bubbleWithPointer = NSRect(
                x: permissionBubbleRect.minX,
                y: permissionBubbleRect.minY,
                width: permissionBubbleRect.width,
                height: permissionBubbleRect.height + 25
            )
            result = result.union(dialogBounds(bubbleWithPointer))
        }
        if !physicsEnabled, !displayedFamilyChildren.isEmpty {
            result = result.union(NSRect(x: 260, y: 500, width: 305, height: 120))
        }
        return result
    }

    private func screenBounds(for localBounds: NSRect) -> NSRect? {
        guard let window else {
            return nil
        }
        guard let petView else { return nil }
        return window.convertToScreen(petView.convert(localBounds, to: nil))
    }

    private func bottomRevealDrop(for edge: DesktopEdge) -> CGFloat {
        guard edge == .bottom else {
            return 0
        }
        let petHeight = screenBounds(for: currentPetLocalBounds())?.height
            ?? currentPetLocalBounds().height
        return petHeight * EdgeHidePolicy.bottomRevealDropHeightMultiplier
    }

    private func settleRevealedWindow(for placement: EdgePlacement) {
        guard
            let window,
            let contentFrame = screenBounds(for: revealContentBounds())
        else {
            return
        }
        let correction = revealedDelta(
            edge: placement.edge,
            contentFrame: contentFrame,
            desktopFrame: placement.revealFrame,
            bottomDrop: 0
        )
        guard abs(correction.x) >= 0.5 || abs(correction.y) >= 0.5 else {
            return
        }
        window.setFrameOrigin(NSPoint(
            x: window.frame.origin.x + correction.x,
            y: window.frame.origin.y + correction.y
        ))
    }

    private func interactionScreen() -> NSScreen? {
        let cursor = NSEvent.mouseLocation
        if let underCursor = NSScreen.screens.first(where: {
            $0.frame.contains(cursor)
        }) {
            return underCursor
        }
        if let screen = window?.screen {
            return screen
        }
        guard let petFrame = screenBounds(for: currentPetLocalBounds()) else {
            return NSScreen.main
        }
        return NSScreen.screens.max(by: { lhs, rhs in
            let leftIntersection = lhs.frame.intersection(petFrame)
            let rightIntersection = rhs.frame.intersection(petFrame)
            let leftArea = leftIntersection.isNull
                ? 0 : leftIntersection.width * leftIntersection.height
            let rightArea = rightIntersection.isNull
                ? 0 : rightIntersection.width * rightIntersection.height
            return leftArea < rightArea
        }) ?? NSScreen.main
    }

    private func exposedEdges(
        of screen: NSScreen,
        near petFrame: NSRect
    ) -> Set<DesktopEdge> {
        let physicalFrame = screen.frame
        let probeOffset: CGFloat = 2
        let probeX = min(
            max(petFrame.midX, physicalFrame.minX + 1),
            physicalFrame.maxX - 1
        )
        let probeY = min(
            max(petFrame.midY, physicalFrame.minY + 1),
            physicalFrame.maxY - 1
        )
        let probes: [DesktopEdge: NSPoint] = [
            .left: NSPoint(
                x: physicalFrame.minX - probeOffset,
                y: probeY
            ),
            .right: NSPoint(
                x: physicalFrame.maxX + probeOffset,
                y: probeY
            ),
            .bottom: NSPoint(
                x: probeX,
                y: physicalFrame.minY - probeOffset
            ),
            .top: NSPoint(
                x: probeX,
                y: physicalFrame.maxY + probeOffset
            ),
        ]
        let otherFrames = NSScreen.screens.compactMap { candidate -> NSRect? in
            candidate === screen ? nil : candidate.frame.insetBy(dx: -1, dy: -1)
        }
        return Set(DesktopEdge.allCases.filter { edge in
            guard let probe = probes[edge] else {
                return false
            }
            return !otherFrames.contains(where: { $0.contains(probe) })
        })
    }

    private func stopEdgeMotion() {
        edgeMotionTimer?.invalidate()
        edgeMotionTimer = nil
        edgeMotion = nil
    }

    @discardableResult
    private func startEdgeMotion(
        to origin: NSPoint,
        completion: @escaping () -> Void
    ) -> Bool {
        guard let window else {
            return false
        }

        stopEdgeMotion()
        edgeMotion = EdgeMotion(
            start: window.frame.origin,
            target: origin,
            startedAt: ProcessInfo.processInfo.systemUptime,
            completion: completion
        )
        let timer = Timer(
            timeInterval: EdgeHidePolicy.motionFrameInterval,
            repeats: true
        ) { [weak self] _ in
            self?.advanceEdgeMotion()
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeMotionTimer = timer
        return true
    }

    private func advanceEdgeMotion() {
        guard let motion = edgeMotion, let window else {
            stopEdgeMotion()
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - motion.startedAt
        let progress = min(
            1,
            max(0, elapsed / EdgeHidePolicy.transitionDuration)
        )
        let eased = edgeMotionEasedProgress(CGFloat(progress))
        let origin = NSPoint(
            x: motion.start.x
                + (motion.target.x - motion.start.x) * eased,
            y: motion.start.y
                + (motion.target.y - motion.start.y) * eased
        )
        window.setFrameOrigin(origin)
        guard progress >= 1 else {
            return
        }

        window.setFrameOrigin(motion.target)
        stopEdgeMotion()
        DispatchQueue.main.async(execute: motion.completion)
    }

    @discardableResult
    private func beginEdgeHideIfNeeded(
        forcedEdge: DesktopEdge? = nil,
        forcedScreen: NSScreen? = nil
    ) -> Bool {
        guard
            canHideAtDesktopEdge,
            let window,
            let petFrame = screenBounds(for: familyBodyBounds()),
            let screen = forcedScreen ?? interactionScreen()
        else {
            return false
        }
        let edgeFrame = screen.frame
        let revealFrame = screen.visibleFrame
        let allowedEdges = exposedEdges(of: screen, near: petFrame)
        let edge = forcedEdge ?? touchedDesktopEdge(
            petFrame: petFrame,
            desktopFrame: edgeFrame,
            allowedEdges: allowedEdges
        )
        guard let edge else {
            return false
        }

        let placement = EdgePlacement(
            edge: edge,
            edgeFrame: edgeFrame,
            revealFrame: revealFrame,
            tailFrame: tailWindowFrame(
                edge: edge,
                petFrame: petFrame,
                desktopFrame: edgeFrame
            )
        )
        hiddenWorkTokens = currentWorkTokens
        hiddenTaskFamily = hiddenWorkTokens.isEmpty ? nil : families.selectedID
        hiddenTaskSince = Date()
        hiddenTaskCelebratingUntil = 0
        celebrateAfterReveal = false
        edgePlacement = placement
        edgeTransition = .hiding
        revealAfterHiding = false
        successEffectStarted = nil
        switchVisual("edge_reveal", once: true)

        guard let movingPetFrame = screenBounds(for: familyBodyBounds()) else {
            edgePlacement = nil
            edgeTransition = nil
            return false
        }
        let delta = offscreenDelta(
            edge: edge,
            petFrame: movingPetFrame,
            desktopFrame: edgeFrame
        )
        let target = NSPoint(
            x: window.frame.origin.x + delta.x,
            y: window.frame.origin.y + delta.y
        )
        guard startEdgeMotion(to: target, completion: { [weak self] in
            guard
                let self,
                self.edgeTransition == .hiding,
                self.edgePlacement?.edge == placement.edge
            else {
                return
            }
            self.edgeTransition = nil
            if self.revealAfterHiding {
                self.revealAfterHiding = false
                _ = self.beginEdgeReveal(playRevealAnimation: false)
                return
            }
            self.window?.orderOut(nil)
            self.updateFamilyTailFrame()
            self.tailView?.needsDisplay = true
            self.tailWindow?.orderFrontRegardless()
            self.writeHeartbeat(force: true)
        }) else {
            edgePlacement = nil
            edgeTransition = nil
            return false
        }
        return true
    }

    private func previewEdgeHide(_ edge: DesktopEdge) {
        guard
            canHideAtDesktopEdge,
            let screen = NSScreen.main,
            let window,
            let petFrame = screenBounds(for: currentPetLocalBounds())
        else {
            return
        }
        let frame = screen.frame
        var delta = NSPoint.zero
        switch edge {
        case .left:
            delta.x = frame.minX - petFrame.minX
            delta.y = frame.midY - petFrame.midY
        case .right:
            delta.x = frame.maxX - petFrame.maxX
            delta.y = frame.midY - petFrame.midY
        case .bottom:
            delta.x = frame.midX - petFrame.midX
            delta.y = frame.minY - petFrame.minY
        case .top:
            delta.x = frame.midX - petFrame.midX
            delta.y = frame.maxY - petFrame.maxY
        }
        window.setFrameOrigin(NSPoint(
            x: window.frame.origin.x + delta.x,
            y: window.frame.origin.y + delta.y
        ))
        _ = beginEdgeHideIfNeeded(
            forcedEdge: edge,
            forcedScreen: screen
        )
    }

    @discardableResult
    private func beginEdgeReveal(playRevealAnimation: Bool) -> Bool {
        guard let placement = edgePlacement else {
            return false
        }
        if edgeTransition == .hiding {
            revealAfterHiding = true
            return true
        }
        if edgeTransition == .revealing {
            return false
        }
        guard let window else {
            return false
        }

        familyRevealStarted = ProcessInfo.processInfo.systemUptime
        edgeTransition = .revealing
        revealAfterHiding = false
        tailWindow?.orderOut(nil)
        if playRevealAnimation {
            successEffectStarted = nil
            switchVisual("edge_reveal", once: true)
        }
        window.orderFrontRegardless()
        guard let contentFrame = screenBounds(for: revealContentBounds()) else {
            edgePlacement = nil
            edgeTransition = nil
            return false
        }
        let delta = revealedDelta(
            edge: placement.edge,
            contentFrame: contentFrame,
            desktopFrame: placement.revealFrame,
            bottomDrop: 0
        )
        let target = NSPoint(
            x: window.frame.origin.x + delta.x,
            y: window.frame.origin.y + delta.y
        )
        guard startEdgeMotion(to: target, completion: { [weak self] in
            guard let self, self.edgeTransition == .revealing else {
                return
            }
            _ = self.pollBridge(force: true)
            self.settleRevealedWindow(for: placement)
            self.edgePlacement = nil
            self.edgeTransition = nil
            self.revealAfterHiding = false
            if self.celebrateAfterReveal {
                self.celebrateAfterReveal = false
                let duration = Double(self.manifest?.animations["jump"]?.frames.reduce(0) { $0 + $1.duration_ms } ?? 2840) / 1000
                self.hiddenTaskCelebratingUntil = self.leisureNow + duration
                self.successEffectStarted = self.leisureNow
                self.switchVisual("jump", once: true)
            }
            self.renderCurrent()
            self.scheduleCurrent()
            self.writeHeartbeat(force: true)
        }) else {
            edgePlacement = nil
            edgeTransition = nil
            return false
        }
        return true
    }

    @discardableResult
    private func revealForActivityIfNeeded() -> Bool {
        guard edgePlacement != nil else { return false }
        if let family = hiddenTaskFamily {
            // A manual hide belongs to the task, not its current animation or
            // current set of children. Only that family's completion releases it.
            guard edgeTransition != .revealing, !celebrateAfterReveal else { return false }
            let completed: Bool
            if let node = families.nodes[family] {
                completed = node.status == "success"
                    && (node.completion ?? .distantPast) >= hiddenTaskSince
                    && !families.children(family).contains(where: { $0.active })
            } else {
                completed = family.isEmpty && successEffectStarted != nil
            }
            guard completed else { return false }
            celebrateAfterReveal = true
            return beginEdgeReveal(playRevealAnimation: false)
        }
        let current = currentWorkTokens
        let started = !current.subtracting(hiddenWorkTokens).isEmpty
        hiddenWorkTokens = current
        guard started else { return false }
        return beginEdgeReveal(playRevealAnimation: true)
    }

    private var sleepEntryDuration: TimeInterval {
        Double(manifest?.animations["sleep_entry"]?.frames.reduce(0) { $0 + $1.duration_ms } ?? 6440) / 1000
    }

    private var leisureNow: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private var leisureBlocked: Bool {
        permissionRequest != nil || updateNotice != nil || dragging || edgePlacement != nil || edgeTransition != nil
            || transientKey != nil || activityRequiresVisiblePet
            || families.nodes.values.contains { $0.active && ["thinking", "working", "compacting", "permission"].contains($0.status) }
    }

    private func restartLeisureClock() {
        leisure.reset(now: leisureNow, interval: LeisureRoutine.interval { Double.random(in: 0..<1) },
                      choice: Double.random(in: 0..<1))
    }

    private func interruptLeisure(preserveDeadline: Bool = false) {
        guard leisure.phase != .awake else { return }
        if preserveDeadline || leisure.phase == .snacking { leisure.cancel() }
        else { restartLeisureClock() }
        frameIndex = 0
    }

    private func observeNewTasks() {
        var added = false
        for node in families.nodes.values {
            if leisureTasksInitialized,
               leisureTaskTurns[node.id] != node.turn,
               (!node.turn.isEmpty || node.active) { added = true }
            leisureTaskTurns[node.id] = node.turn
        }
        leisureTasksInitialized = true
        if added {
            let previous = currentKey
            restartLeisureClock()
            if previous != currentKey { frameIndex = 0; scheduleCurrent() }
        }
    }

    private func updateLeisure() {
        guard mode == "responsive" else { return }
        if transientKey == nil, successEffectStarted != nil, threadAnimationPosition?.key != "jump" {
            successEffectStarted = nil
        }
        if leisureBlocked && leisure.phase != .awake {
            interruptLeisure(); scheduleCurrent()
        }
        switch leisure.tick(now: leisureNow, eligible: !leisureBlocked && !mouseDown) {
        case .eat, .sleep: frameIndex = 0; renderCurrent(); scheduleCurrent()
        case .none: break
        }
    }

    private func startRest() {
        // Functional rest remains in responsive mode; it never suppresses Codex.
        guard !leisureBlocked else { return }
        mode = "responsive"; leisure.enter(); frameIndex = 0
        renderCurrent(); scheduleCurrent(); writeHeartbeat(force: true)
    }

    private func sleepClick() {
        let was = leisure.phase
        leisure.click(now: leisureNow, wake: Bool.random())
        if leisure.phase == .waking && was != .waking {
            nudgeFacesRight = false; frameIndex = 0; scheduleCurrent()
        }
        renderCurrent(); writeHeartbeat(force: true)
    }

    private func leisureLayer(_ key: String, elapsed: TimeInterval, loop: Bool = true) -> FrameRecord? {
        guard let animation = manifest?.animations[key], !animation.frames.isEmpty else { return nil }
        let duration = Double(animation.frames.reduce(0) { $0 + $1.duration_ms }) / 1000
        var remaining = loop ? max(0, elapsed).truncatingRemainder(dividingBy: duration) : min(max(0, elapsed), max(0,duration-0.001))
        for frame in animation.frames {
            remaining -= Double(frame.duration_ms) / 1000
            if remaining < 0 { return frame }
        }
        return animation.frames.last
    }

    private func sleepLayerFiles() -> [String] {
        let elapsed = mode == "sleep_entry" ? leisureNow - sleepPreviewEpoch - sleepEntryDuration : leisureNow - leisure.sleepEpoch
        let tailAge = mode == "responsive" ? leisure.tailEpoch.map { leisureNow - $0 } : nil
        let age = tailAge.flatMap { $0 < 1.44 ? $0 : nil } ?? 0
        return [leisureLayer("sleep_tail", elapsed: age, loop: false),
                leisureLayer("sleep_z", elapsed: elapsed)].compactMap { $0?.file }
    }

    private func positionAppearancePreview() {
        let idle = manifest?.animations["idle"]?.frames.first?.visible_bounds ?? [334,436,486,570]
        let anchor = NSRect(x: CGFloat(idle[0]), y: CGFloat(idle[1]),
            width: CGFloat(idle[2]-idle[0]), height: CGFloat(idle[3]-idle[1])).insetBy(dx: -8, dy: -8)
        appearancePreview.position(
            dialogFrame: screenBounds(for: dialogBounds(appearancePreview.dialogLogicalBounds)),
            taskAnchor: screenBounds(for: anchor),
            screen: (window?.screen ?? NSScreen.main)?.visibleFrame,
            visible: window?.isVisible == true && edgePlacement == nil && edgeTransition == nil,
            realDialogVisible: permissionRequest != nil || visibleUpdateNotice != nil)
    }

    private func renderCurrent(ifChanged: Bool = false) {
        var dialogChanged = false
        if pendingWardrobeTip && !loadingFamilyHistory && updateNotice == nil
            && permissionRequest == nil && !mouseDown && edgePlacement == nil && edgeTransition == nil {
            pendingWardrobeTip = false
            WardrobeUpgradeTip.markPresented()
            updateNotice = .wardrobeUpgradeTip()
            dialogChanged = true
            interruptLeisure()
            familySelector.panel.orderOut(nil)
        }
        keepUpdateVisible()
        if appearancePreview.isActive { positionAppearancePreview() }
        let key = currentKey
        let children = displayedFamilyChildren
        let celebrating = key == "jump" && (successEffectStarted.map { leisureNow - $0 <= successEffectDuration } ?? false)
        let visual = PetFrameVisual(
            key: key, file: currentFrameRecord()?.file, mirrored: key == "left" && nudgeFacesRight,
            sleepLayers: key == "sleep_body" && (mode == "responsive" || mode == "sleep_entry") ? sleepLayerFiles() : [],
            children: physicsEnabled ? [] : familyChildVisuals(children.prefix(3)),
            extraChildren: max(0, children.count - 3), celebrating: celebrating
        )
        let animatedDecoration = visibleUpdateNotice?.release != nil
        guard !ifChanged || dialogChanged || celebrating || animatedDecoration || visual != lastFrameVisual else { return }
        lastFrameVisual = visual
        petView?.needsDisplay = true
    }

    private func scheduleCurrent() {
        animationTimer?.invalidate()
        guard let frame = currentFrameRecord() else {
            return
        }
        let interval = max(0.02, Double(frame.duration_ms) / 1000)
        let timer = Timer(
            timeInterval: interval,
            repeats: false
        ) { [weak self] _ in
            self?.advance()
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func switchVisual(_ key: String?, once: Bool = false) {
        if key != nil { interruptLeisure() }
        transientKey = key
        transientOnce = once
        frameIndex = 0
        renderCurrent()
        scheduleCurrent()
    }

    private func advance() {
        writeHeartbeat()
        if pollBridge() {
            return
        }
        guard let animation = currentAnimation else {
            return
        }
        if threadAnimationPosition != nil {
            _ = currentFrameRecord();renderCurrent(ifChanged: true);scheduleCurrent();return
        }
        frameIndex += 1
        if frameIndex >= animation.frames.count, mode == "responsive", transientKey == nil {
            switch leisure.phase {
            case .entering: leisure.settled(now: leisureNow); frameIndex = 0
            case .snacking: leisure.finishSnack(); frameIndex = 0
            case .waking:
                if leisure.finishedWakeLoop() { restartLeisureClock() }
                frameIndex = 0
            default: break
            }
        }
        if frameIndex >= animation.frames.count {
            // The preview is isolated from functional sleep interactions.
            if mode == "sleep_entry" { frameIndex = animation.frames.count - 1 }
            // Polling continues on the held frame so a new prompt wakes it.
            else if mode == "responsive", transientKey == nil,
                permissionRequest == nil, bridgeStatus == "interrupted" {
                frameIndex = animation.frames.count - 1
            } else if (mode == "packing_random" || (mode == "responsive" && bridgeStatus == "compacting")), transientKey == nil {
                selectPackingAnimation()
                frameIndex = 0
            } else if currentKey == "reading", mode == "responsive" {
                // Repeat only the settled reading section, without picking
                // the book up again or jumping through the idle pose.
                frameIndex = animation.loop_start ?? 0
            } else {
                frameIndex = 0
            }
            if transientKey != nil, transientOnce {
                transientKey = nil
                transientOnce = false
                successEffectStarted = nil
            }
        }
        renderCurrent(ifChanged: true)
        scheduleCurrent()
    }

    private func statusAge() -> TimeInterval {
        if let time = selectedFamilyPayload?["received_at"] as? Double {
            return max(0, Date().timeIntervalSince1970-time)
        }
        guard
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: defaultStatusURL().path
            ),
            let modified = attributes[.modificationDate] as? Date
        else {
            return .infinity
        }
        return max(0, Date().timeIntervalSince(modified))
    }

    private func selectPackingAnimation() {
        let keys = (manifest?.animations.keys.map { $0 } ?? [])
            .filter { $0.hasPrefix("packing_") }
        packingKey = keys.randomElement() ?? "carrot"
        packingCycle += 1
    }

    private func setBridgeStatus(_ status: String) -> Bool {
        let previousKey = currentKey
        if ["thinking", "working", "compacting", "interrupted"].contains(status) { interruptLeisure() }
        if status == "compacting", bridgeStatus != "compacting" { selectPackingAnimation() }
        bridgeStatus = ["thinking", "working", "compacting", "interrupted"].contains(status) ? status : "idle"
        if ["thinking", "working", "compacting", "interrupted"].contains(bridgeStatus), transientKey != nil {
            transientKey = nil
            transientOnce = false
            successEffectStarted = nil
        }
        if mode == "responsive", transientKey == nil, previousKey != currentKey {
            switchVisual(nil)
            return true
        }
        return false
    }

    private func clearPermissionRequest() -> Bool {
        guard permissionRequest != nil else { return false }
        let previousKey = currentKey
        permissionRequest = nil
        permissionRequestID = ""
        permissionButtonDown = nil
        permissionBubbleDown = false
        if previousKey == "question" {
            frameIndex = 0
            renderCurrent()
            scheduleCurrent()
            return true
        }
        return false
    }

    private func permissionRequestExpired(_ request: [String: Any]) -> Bool {
        guard
            let expiresAt = request["expires_at"] as? String,
            let expiry = parseTimestamp(expiresAt)
        else {
            return false
        }
        return Date() >= expiry
    }

    private func pendingPermission(id: String) -> [String: Any]? {
        guard !id.isEmpty else { return nil }
        let directory = permissionDirectoryURL()
        let response = directory.appendingPathComponent("\(id).response.json")
        guard !FileManager.default.fileExists(atPath: response.path),
              let request = readJSONDictionary(directory.appendingPathComponent("\(id).request.json")),
              !permissionRequestExpired(request) else { return nil }
        return request
    }

    @discardableResult
    private func showPermission(_ request: [String: Any], id: String) -> Bool {
        guard permissionRequestID != id else { return false }
        let previousKey = currentKey
        permissionButtonDown = nil
        permissionBubbleDown = false
        permissionRequest = request
        permissionRequestID = id
        if !isHoldingPet {
            interruptLeisure()
            bridgeStatus = "idle"
            transientKey = nil
            transientOnce = false
            successEffectStarted = nil
        }
        if previousKey != currentKey
            || frameIndex >= (currentAnimation?.frames.count ?? 0)
        {
            frameIndex = 0
            renderCurrent()
            scheduleCurrent()
            return true
        }
        renderCurrent()
        return false
    }

    @discardableResult
    private func applyBridgePayload(_ payload: [String: Any]) -> Bool {
        let token = payload["token"] as? String ?? ""
        let status = payload["status"] as? String ?? "idle"
        if token.isEmpty {
            _ = clearPermissionRequest()
            return setBridgeStatus("idle")
        }
        if status == "permission" {
            bridgeToken = token
            let id = payload["permission_request_id"] as? String ?? ""
            if statusAge() <= permissionStaleInterval, let request = pendingPermission(id: id) {
                return showPermission(request, id: id)
            }
            _ = clearPermissionRequest()
            return setBridgeStatus("idle")
        }
        if token == bridgeToken {
            if permissionRequest != nil {
                return clearPermissionRequest()
            }
            if ["thinking", "working"].contains(bridgeStatus), ["thinking", "working"].contains(status),
                selectedFamilyPayload == nil, statusAge() > thinkingStaleInterval
            {
                return setBridgeStatus("idle")
            }
            return false
        }
        if families.nodes.isEmpty, ["thinking", "working"].contains(status),
           !["thinking", "working", "compacting"].contains(bridgeStatus) { restartLeisureClock() }
        bridgeToken = token
        _ = clearPermissionRequest()
        if status == "success", statusAge() > 3 { return setBridgeStatus("idle") }
        if status == "success", mode != "responsive" { return setBridgeStatus("idle") }
        if status == "success", families.nodes[selectedAnimationActor] != nil {
            bridgeStatus = "idle";transientKey = nil;transientOnce = false
            if let position = threadAnimationPosition, position.key == "jump" {
                successEffectStarted = leisureNow - position.elapsed
            } else { successEffectStarted = nil }
            renderCurrent();scheduleCurrent();return true
        }
        if status == "success" {
            bridgeStatus = "idle"
            successEffectStarted = ProcessInfo.processInfo.systemUptime
            switchVisual("jump", once: true)
            return true
        }
        if ["interrupted", "compacting"].contains(status) {
            return setBridgeStatus(status)
        }
        if ["thinking", "working"].contains(status), selectedFamilyPayload != nil || statusAge() <= thinkingStaleInterval {
            return setBridgeStatus(status)
        }
        return setBridgeStatus("idle")
    }

    private func pollBridge(force: Bool = false) -> Bool {
        guard !dragging else { return false }
        if let payload = selectedFamilyPayload {
            return force && !showFamilyPermission() && applyBridgePayload(payload)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastStatusPoll < statusPollInterval {
            return false
        }
        lastStatusPoll = now
        let visualChanged = applyBridgePayload(
            readJSONDictionary(defaultStatusURL()) ?? [:]
        )
        let startedReveal = revealForActivityIfNeeded()
        return visualChanged || startedReveal
    }

    private func writeHeartbeat(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastHeartbeat < heartbeatInterval {
            return
        }
        lastHeartbeat = now
        _ = currentFrameRecord()
        var heartbeat: [String: Any] = [
            "app": appDisplayName,
            "app_version": UpdateChecker.currentVersion,
            "pid": ProcessInfo.processInfo.processIdentifier,
            "updated_at": utcTimestamp(),
            "status_path": defaultStatusURL().path,
            "current_key": currentKey,
            "frame_index": frameIndex,
            "packing_cycle": packingCycle,
            "bridge_status": bridgeStatus,
            "nudge_facing": nudgeFacesRight ? "right" : "left",
            "family_tail_count": 1 + min(3, displayedFamilyChildren.count),
            "paused_children": families.children(families.selectedID).filter { families.childIsPaused($0) }.map { $0.id },
            "unread_families": families.roots.filter { $0.unread }.map { $0.id },
            "hidden_work_tokens": Array(hiddenWorkTokens).sorted(),
            "selected_family": families.selectedID,
            "families": families.roots.map { $0.id },
            "children": displayedFamilyChildren.map(\.id),
            "leisure_phase": leisure.phase.rawValue,
            "sleep_in_seconds": max(0, leisure.deadline - now),
            "snack_in_seconds": leisure.snackTimes.map { max(0,$0-now) },
            "sleep_elapsed": leisure.phase == .sleeping ? now-leisure.sleepEpoch : 0,
            "tail_elapsed": leisure.tailEpoch.map { now-$0 } ?? -1,
            "wake_loops": leisure.wakeLoops,
            "mode": mode,
            "platform": "macOS",
        ]
        if let window {
            let frame = window.frame
            heartbeat["window_rect"] = [
                frame.minX, frame.minY, frame.maxX, frame.maxY,
            ]
            heartbeat["window_visible"] = window.isVisible
        }
        heartbeat["physics_enabled"] = physicsEnabled
        if isPhysicsTestCopy {
            heartbeat["physics_piglets"] = physicsPiglets.map {
                ["id": $0.id, "center": [$0.body.center.x, $0.body.center.y], "angle": $0.body.angle,
                 "velocity": [$0.body.velocity.x, $0.body.velocity.y], "visible": $0.panel.isVisible]
            }
        }
        if isPhysicsTestCopy, let trace = physicsTrackpadDrag.latestRelease, let source = trace.releaseSource {
            var timing: [String: Any] = [
                "release": source.rawValue,
                "max_fingers": trace.maxFingers,
                "touch_generated_mouse_event": trace.touchGeneratedMouseEvent,
            ]
            if let lastMove = trace.lastMouseDrag { timing["last_mouse_drag"] = lastMove }
            if let lift = trace.touchEnded { timing["touches_ended"] = lift }
            if let lift = trace.hardwareLift { timing["trackpad_lift"] = lift }
            if let observation = contactObservation {
                timing["trackpad_frames"] = observation.frames
                timing["trackpad_max_fingers"] = observation.maxFingers
            }
            timing["appkit_touches_cancelled"] = trace.cancelled
            if let up = trace.mouseUp { timing["mouse_up"] = up }
            if let lift = trace.hardwareLift ?? trace.touchEnded, let up = trace.mouseUp {
                timing["mouse_up_after_touch_ms"] = (up - lift) * 1000
            }
            heartbeat["physics_drag_timing"] = timing
        }
        if let body = physicsBody {
            heartbeat["physics_angle"] = body.angle
            heartbeat["physics_center"] = [body.center.x, body.center.y]
            heartbeat["physics_asleep"] = body.asleep
        }
        if let placement = edgePlacement {
            heartbeat["presentation"] = edgeTransition == .hiding
                ? "hiding"
                : edgeTransition == .revealing ? "revealing" : "hidden"
            heartbeat["hidden_edge"] = placement.edge.rawValue
        } else {
            heartbeat["presentation"] = "visible"
        }
        heartbeat["tail_visible"] = tailWindow?.isVisible == true
        if let tailWindow {
            let frame = tailWindow.frame
            heartbeat["tail_rect"] = [
                frame.minX, frame.minY, frame.maxX, frame.maxY,
            ]
        }
        try? writeJSONAtomic(heartbeat, to: heartbeatURL())
    }

    func drawCurrentFrame(in bounds: NSRect) {
        let bounds = NSRect(x: 0, y: 0, width: 640, height: 640)
        guard
            let visual = lastFrameVisual, let file = visual.file,
            let image = imageStore?.image(relativePath: file)
        else {
            return
        }
        NSGraphicsContext.saveGraphicsState()
        physicsSquashTransform()?.concat()
        physicsDrawTransform()?.concat()
        NSGraphicsContext.saveGraphicsState()
        if visual.mirrored {
            let transform = NSAffineTransform()
            transform.translateX(by: 820, yBy: 0)
            transform.scaleX(by: -1, yBy: 1)
            transform.concat()
        }
        let dressed = wardrobe.flatMap { $0.isWearingAccessories ? $0 : nil }
        if let dressed { dressed.drawBehind(frame: file, outfit: dressed.outfit) }
        image.draw(
            in: bounds,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.none]
        )
        if let dressed { dressed.drawInFront(frame: file, body: image, outfit: dressed.outfit) }
        NSGraphicsContext.restoreGraphicsState()
        for file in visual.sleepLayers {
            imageStore?.image(relativePath: file)?.draw(in: bounds, from: .zero, operation: .sourceOver,
                fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.none])
        }
        if visual.celebrating {
            drawSuccessEffects()
        }
        NSGraphicsContext.restoreGraphicsState()
        drawFamilyChildren()
        let extra = visual.extraChildren
        if extra > 0 {
            ("+\(extra)" as NSString).draw(at: NSPoint(x: 548, y: physicsEnabled ? 535 : 565),
                                          withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.gray])
        }
        if let notice = visibleUpdateNotice {
            NSGraphicsContext.saveGraphicsState()
            physicsDrawTransform()?.concat()
            notice.drawPetDecoration()
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.saveGraphicsState()
        dialogTransform.concat()
        if permissionRequest != nil {
            drawPermissionBubble()
        } else { visibleUpdateNotice?.draw(backgroundColor: appearance.customDialogColor, backgroundOpacity: appearance.number("dialogOpacity"), buttonOpacity: appearance.number("buttonOpacity"), textColor: appearance.dialogTextColor, buttonTextColor: appearance.buttonTextColor, includePetDecoration: false) }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func refreshFamilyState(force: Bool = false) {
        guard !loadingFamilyHistory, !isFamilyPhysicsPreview else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if force || now-familyPollAt > 0.20 {
            familyPollAt = now
            families.pollEvents()
            reconcileFamilyState()
            families.observeInBackground { [weak self] in
                guard let self, !self.isQuitting else { return }
                self.reconcileFamilyState()
            }
        }
        guard let window, edgePlacement == nil, edgeTransition == nil,
              permissionRequest == nil, visibleUpdateNotice == nil, !appearancePreview.previewsTasks else {
            if familySelector.panel.isVisible { familySelector.panel.orderOut(nil) }
            return
        }
        // Position is anchored to the first idle pose, not the animated frame.
        // Keep hover coverage separate so feet and extended poses remain usable.
        let idle = manifest?.animations["idle"]?.frames.first?.visible_bounds ?? [334,436,486,570]
        let anchor = NSRect(x:CGFloat(idle[0]),y:CGFloat(idle[1]),
            width:CGFloat(idle[2]-idle[0]),height:CGFloat(idle[3]-idle[1])).insetBy(dx:-8,dy:-8)
        let hover = currentPetLocalBounds().union(anchor).insetBy(dx:-8,dy:-8)
        guard let anchorScreen = screenBounds(for:anchor),
            let headScreen = screenBounds(for:hover) else { return }
        let mouse = NSEvent.mouseLocation
        let overPet = headScreen.contains(mouse)
        let visible = familySelector.panel.isVisible
        guard visible || overPet, let screen = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let nodes = families.roots
        familySelector.update(nodes, selected: families.selectedID,
            counts: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, families.children($0.id).count) }))
        let origin = familySelectorOrigin(anchor: anchorScreen, size: familySelector.panel.frame.size,
                                          screen: screen, gap: appearance.taskGap)
        if origin != familySelector.panel.frame.origin { familySelector.panel.setFrameOrigin(origin) }
        if overPet || (visible && headScreen.union(familySelector.panel.frame).contains(mouse)) {
            familyHoverUntil = now + 0.4
            if !visible { familySelector.panel.orderFrontRegardless() }
        } else if now > familyHoverUntil { familySelector.panel.orderOut(nil) }
    }

    private func reconcileFamilyState() {
        families.reconcileSelection()
        applyFamilyState()
    }

    private func showFamilyPermission() -> Bool {
        let now = Date()
        let candidates = families.nodes.values.filter {
            $0.active && $0.status == "permission" && now.timeIntervalSince($0.lastEventAt) <= permissionStaleInterval
        }.sorted { $0.lastEventAt < $1.lastEventAt }
        // Keep a displayed request stable until it is answered or expires.
        let preferred = candidates.first { ($0.payload["permission_request_id"] as? String) == permissionRequestID }
        let focused = candidates.first { $0.id == focusedChildID }
        let selected = candidates.first { $0.id == families.selectedID }
        var tried = Set<String>()
        for node in [preferred, focused, selected].compactMap({ $0 }) + candidates {
            guard let id = node.payload["permission_request_id"] as? String, tried.insert(id).inserted,
                  let request = pendingPermission(id: id) else { continue }
            showPermission(request, id: id)
            return true
        }
        return false
    }

    private func applyFamilyState() {
        // Auto-selection of another running task must not steal the hidden
        // task's completion or replace its celebration during the reveal.
        if let family = hiddenTaskFamily, !family.isEmpty,
           edgePlacement != nil || leisureNow < hiddenTaskCelebratingUntil {
            if families.selectedID != family { families.select(family) }
        } else if edgePlacement == nil {
            hiddenTaskFamily = nil
        }
        observeNewTasks()
        syncThreadAnimations()
        if families.selectedID != appliedFamilyID {
            appliedFamilyID = families.selectedID
            focusedChildID = ""; bridgeToken = ""; transientKey = nil
            transientOnce = false; successEffectStarted = nil; frameIndex = 0
        }
        let node = families.nodes[focusedChildID].flatMap { $0.status == "permission" ? $0 : nil } ?? families.selected
        selectedFamilyPayload = node?.payload ?? [:]
        if let node, !node.active,
            families.children(node.id).contains(where: { $0.active && !families.childIsPaused($0) }) {
            selectedFamilyPayload = ["status":"working", "token":"family-children-working-"+node.id,
                "session_id":node.id,"received_at":Date().timeIntervalSince1970]
        }
        if !showFamilyPermission(), let payload = selectedFamilyPayload {
            _ = clearPermissionRequest()
            if !dragging { _ = applyBridgePayload(payload) }
        }
        _ = revealForActivityIfNeeded()
        if edgePlacement != nil && edgeTransition == nil { updateFamilyTailFrame() }
    }

    private func childFrame(_ node: FamilyNode, dragging: Bool, holding: Bool = false, at now: Double, date: Date)
        -> (frame: FrameRecord, opacity: CGFloat, mirrored: Bool)? {
        let completion = holding ? nil : node.completion
        let revealElapsed = familyRevealStarted.map { now - $0 }
        let revealing = !physicsEnabled && (revealElapsed.map { $0 < 0.855 } ?? false)
        let key: String
        if dragging { key = "left" }
        else if revealing { key = "edge_reveal" }
        else if families.childIsPaused(node) { key = "idle" }
        else if completion != nil { key = "jump" }
        else if ["permission", "error"].contains(node.status) { key = "question" }
        else { key = "carrot" }
        guard let animation = manifest?.animations[key], !animation.frames.isEmpty else { return nil }
        let elapsed = dragging ? now - dragAnimationStarted
            : (revealing ? (revealElapsed ?? 0) : max(0, date.timeIntervalSince(completion ?? node.changed)))
        let duration = Double(animation.frames.reduce(0) { $0 + $1.duration_ms }) / 1000
        guard duration > 0 else { return nil }
        let animationElapsed = key == "carrot" ? elapsed * 1.25 : elapsed
        var time = (completion != nil || key == "question") ? min(animationElapsed, max(0, duration - 0.001))
            : animationElapsed.truncatingRemainder(dividingBy: duration)
        var frame = animation.frames.last!
        for candidate in animation.frames {
            let duration = Double(candidate.duration_ms) / 1000
            if time < duration { frame = candidate; break }
            time -= duration
        }
        let opacity = (dragging || revealing || completion == nil) ? 1 : min(1, max(0, (duration + 0.4 - elapsed) / 0.4))
        return (frame, CGFloat(opacity), dragging && Int(elapsed / max(0.02, duration)) % 2 == 1)
    }

    private func familyChildVisuals(_ nodes: ArraySlice<FamilyNode>) -> [FamilyChildVisual] {
        if childPositions.count > nodes.count {
            let ids = Set(nodes.map(\.id))
            childPositions = childPositions.filter { ids.contains($0.key) }
        }
        let slots = [NSPoint(x: 310, y: 575), NSPoint(x: 410, y: 615), NSPoint(x: 510, y: 575)]
        let now = ProcessInfo.processInfo.systemUptime
        let date = Date()
        return nodes.enumerated().compactMap { index, node in
            let target = slots[index], old = childPositions[node.id] ?? target
            let point = hypot(target.x - old.x, target.y - old.y) < 0.05 ? target
                : NSPoint(x: old.x + (target.x - old.x) * 0.14, y: old.y + (target.y - old.y) * 0.14)
            childPositions[node.id] = point
            guard let sample = childFrame(node, dragging: dragging, at: now, date: date) else { return nil }
            return FamilyChildVisual(file: sample.frame.file, point: point, opacity: sample.opacity, mirrored: sample.mirrored)
        }
    }

    private func drawFamilyChildren() {
        guard !physicsEnabled, let children = lastFrameVisual?.children else { return }
        let scale: CGFloat = 0.48
        for sample in children {
            let point = sample.point
            NSGraphicsContext.saveGraphicsState()
            let squeeze = NSAffineTransform()
            squeeze.translateX(by:point.x,yBy:0); squeeze.scaleX(by:0.85,yBy:1); squeeze.translateX(by:-point.x,yBy:0); squeeze.concat()
            if sample.mirrored {
                let mirror = NSAffineTransform(); mirror.translateX(by: point.x*2, yBy: 0)
                mirror.scaleX(by: -1, yBy: 1); mirror.concat()
            }
            imageStore?.image(relativePath: sample.file)?.draw(
                in: NSRect(x: point.x-410*scale, y: point.y-570*scale, width: 640*scale, height: 640*scale),
                from: .zero, operation: .sourceOver, fraction: sample.opacity, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private func currentFamilyTailRects() -> [NSRect] {
        guard let p = edgePlacement else { return [] }
        let scaledTail = tailWindowFrame(edge: p.edge, petFrame: p.tailFrame, desktopFrame: p.edgeFrame,
            size: EdgeHidePolicy.tailWindowSize * appearance.petScale,
            screenOverlap: EdgeHidePolicy.tailScreenOverlap * appearance.petScale)
        return familyTailRects(edge:p.edge,main:scaledTail,desktop:p.edgeFrame,
            children:families.children(families.selectedID).count)
    }

    private func updateFamilyTailFrame() {
        let rects = currentFamilyTailRects()
        guard let first = rects.first else { return }
        let frame = rects.dropFirst().reduce(first) { $0.union($1) }
        tailWindow?.setFrame(frame, display:true)
        tailView?.frame = NSRect(origin:.zero,size:frame.size)
        tailView?.needsDisplay = true
    }

    func drawEdgeTail(in bounds: NSRect) {
        guard let p = edgePlacement, let panel = tailWindow,
            let image = imageStore?.image(relativePath:"edge-tail/\(p.edge.rawValue).png") else { return }
        // Explicit clipping also keeps off-screen snapshot/render paths faithful.
        let visible = panel.frame.intersection(p.edgeFrame)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect:NSRect(x:visible.minX-panel.frame.minX,y:panel.frame.maxY-visible.maxY,
            width:visible.width,height:visible.height)).addClip()
        for rect in currentFamilyTailRects() {
            image.draw(in:NSRect(x:rect.minX-panel.frame.minX,y:panel.frame.maxY-rect.maxY,
                width:rect.width,height:rect.height),from:.zero,operation:.sourceOver,
                fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    func handleTailClick() {
        hiddenTaskFamily = nil
        celebrateAfterReveal = false
        hiddenTaskCelebratingUntil = 0
        _ = beginEdgeReveal(playRevealAnimation: true)
    }

    private func drawImage(
        _ relativePath: String,
        centeredAt center: NSPoint,
        width: CGFloat,
        opacity: CGFloat
    ) {
        guard
            width > 0,
            opacity > 0,
            let image = imageStore?.image(relativePath: relativePath)
        else {
            return
        }
        let ratio = image.size.height / max(1, image.size.width)
        let size = NSSize(width: width, height: width * ratio)
        let rect = NSRect(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        )
        image.draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: opacity,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )
    }

    private func drawSuccessEffects() {
        guard let started = successEffectStarted else {
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        guard elapsed >= 0, elapsed <= successEffectDuration else {
            return
        }
        let progress = elapsed / successEffectDuration
        let fade = min(1, progress / 0.18)
            * min(1, (1 - progress) / 0.28)
        let dx: CGFloat = 182
        let dy: CGFloat = 180
        let fireworkSize = 34 + 28 * min(1, progress / 0.42)
        drawImage(
            "effects/firework.png",
            centeredAt: NSPoint(x: 300 + dx, y: 282 + dy),
            width: fireworkSize,
            opacity: fade * 0.82
        )

        let sparkles: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (154 + dx, 266 + dy, 19, 0),
            (279 + dx, 235 + dy, 15, 0.13),
            (184 + dx, 224 + dy, 12, 0.26),
        ]
        for (x, y, baseSize, phase) in sparkles {
            let local = (progress - phase) / max(0.01, 1 - phase)
            guard local >= 0, local <= 1 else {
                continue
            }
            let pulse = sin(Double.pi * local)
            drawImage(
                "effects/sparkle.png",
                centeredAt: NSPoint(x: x, y: y),
                width: baseSize * (0.6 + 0.55 * pulse),
                opacity: fade * pulse
            )
        }
    }

    private func drawPermissionBubble() {
        guard let request = permissionRequest else {
            return
        }
        let rect = permissionBubbleRect
        let fill = appearance.customDialogColor ?? NSColor(calibratedRed: 0.99, green: 0.975, blue: 0.955, alpha: 1)
        let dark = (fill.usingColorSpace(.sRGB).map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 } ?? 1) < 0.45
        let ink = appearance.dialogTextColor ?? (dark ? NSColor.white : NSColor(calibratedRed: 0.27, green: 0.23, blue: 0.23, alpha: 1))
        let rose = NSColor(calibratedRed: 0.66, green: 0.39, blue: 0.43, alpha: 1)
        // A single closed contour keeps the speech tail's border continuous.
        let bubble = NSBezierPath()
        let radius: CGFloat = 20
        let control: CGFloat = radius * 0.55228475
        bubble.move(to: NSPoint(x: rect.minX + radius, y: rect.minY))
        bubble.line(to: NSPoint(x: rect.maxX - radius, y: rect.minY))
        bubble.curve(to: NSPoint(x: rect.maxX, y: rect.minY + radius), controlPoint1: NSPoint(x: rect.maxX - radius + control, y: rect.minY), controlPoint2: NSPoint(x: rect.maxX, y: rect.minY + radius - control))
        bubble.line(to: NSPoint(x: rect.maxX, y: rect.maxY - radius))
        bubble.curve(to: NSPoint(x: rect.maxX - radius, y: rect.maxY), controlPoint1: NSPoint(x: rect.maxX, y: rect.maxY - radius + control), controlPoint2: NSPoint(x: rect.maxX - radius + control, y: rect.maxY))
        bubble.line(to: NSPoint(x: 418, y: rect.maxY))
        bubble.curve(to: NSPoint(x: 410, y: rect.maxY + 10), controlPoint1: NSPoint(x: 415, y: rect.maxY + 4), controlPoint2: NSPoint(x: 412, y: rect.maxY + 10))
        bubble.curve(to: NSPoint(x: 402, y: rect.maxY), controlPoint1: NSPoint(x: 408, y: rect.maxY + 10), controlPoint2: NSPoint(x: 405, y: rect.maxY + 4))
        bubble.line(to: NSPoint(x: rect.minX + radius, y: rect.maxY))
        bubble.curve(to: NSPoint(x: rect.minX, y: rect.maxY - radius), controlPoint1: NSPoint(x: rect.minX + radius - control, y: rect.maxY), controlPoint2: NSPoint(x: rect.minX, y: rect.maxY - radius + control))
        bubble.line(to: NSPoint(x: rect.minX, y: rect.minY + radius))
        bubble.curve(to: NSPoint(x: rect.minX + radius, y: rect.minY), controlPoint1: NSPoint(x: rect.minX, y: rect.minY + radius - control), controlPoint2: NSPoint(x: rect.minX + radius - control, y: rect.minY))
        bubble.close()
        // Composite the complete background once; text is drawn after restoring alpha.
        NSGraphicsContext.saveGraphicsState()
        let backgroundContext = NSGraphicsContext.current?.cgContext
        backgroundContext?.setAlpha(appearance.number("dialogOpacity"))
        backgroundContext?.beginTransparencyLayer(auxiliaryInfo: nil)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.set()
        fill.setFill()
        bubble.fill()
        NSGraphicsContext.restoreGraphicsState()
        // The gradient and shadow follow the same complete silhouette.
        NSGraphicsContext.saveGraphicsState()
        bubble.addClip()
        let gradient = NSGradient(starting: fill, ending: appearance.customDialogColor ?? NSColor(calibratedRed: 0.985, green: 0.90, blue: 0.92, alpha: 1))!
        gradient.draw(
            from: NSPoint(x: rect.minX, y: rect.minY),
            to: NSPoint(x: rect.maxX, y: rect.maxY + 10),
            options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation]
        )
        NSGraphicsContext.restoreGraphicsState()
        NSColor(calibratedRed: 0.88, green: 0.59, blue: 0.67, alpha: 0.92).setStroke()
        bubble.lineWidth = 2
        bubble.stroke()
        backgroundContext?.endTransparencyLayer()
        NSGraphicsContext.restoreGraphicsState()

        let titleFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        let titleOrigin = NSPoint(x: rect.minX + 34, y: rect.minY + 17)
        // Align the dot optically to the capital letters, rather than the line box.
        let titleCapCenter = titleOrigin.y + titleFont.ascender - titleFont.capHeight / 2
        rose.withAlphaComponent(appearance.number("dialogOpacity")).setFill()
        NSBezierPath(ovalIn: NSRect(x: rect.minX + 20, y: titleCapCenter - 3, width: 6, height: 6)).fill()
        ("CODEX · 需要你的确认" as NSString).draw(
            at: titleOrigin,
            withAttributes: [.font: titleFont, .foregroundColor: appearance.dialogTextColor ?? (dark ? NSColor.white : rose)]
        )
        let summary = request["summary"] as? String ?? "Codex 正在请求权限"
        let bodyRect = NSRect(x: rect.minX + 20, y: rect.minY + 43, width: permissionBodyWidth, height: permissionTextHeight)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bodyRect).addClip()
        permissionBodyText(summary, color: ink).draw(with: bodyRect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
        NSGraphicsContext.restoreGraphicsState()

        for (action, buttonRect) in permissionButtons {
            let pressed = permissionButtonDown == action
            let adjusted = buttonRect.offsetBy(dx: 0, dy: pressed ? 1 : 0)
            let isAllow = action == "allow"
            (isAllow ? rose : NSColor(calibratedRed: 0.94, green: 0.91, blue: 0.88, alpha: 1)).withAlphaComponent(appearance.number("buttonOpacity")).setFill()
            NSBezierPath(roundedRect: adjusted, xRadius: 10, yRadius: 10).fill()
            let label = isAllow ? "允许一次" : "拒绝"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: appearance.buttonTextColor ?? (isAllow ? NSColor.white : NSColor.darkGray),
            ]
            let size = (label as NSString).size(withAttributes: attributes)
            (label as NSString).draw(at: NSPoint(x: adjusted.midX - size.width / 2, y: adjusted.midY - size.height / 2), withAttributes: attributes)
        }
    }

    func handleMouseDown(point: NSPoint, cursor eventCursor: NSPoint? = nil,
                         timestamp: Double = ProcessInfo.processInfo.systemUptime,
                         fromTouch: Bool = false, clickCount: Int = 1) {
        pendingPetClick?.invalidate()
        pendingPetClick = nil
        dragCanHopUpright = false
        let dialogPoint = dialogPoint(point)
        if let notice = visibleUpdateNotice, notice.dialogBounds.contains(dialogPoint) {
            updateMouseDown = true
            notice.pressed = notice.buttons.first(where: { $0.value.contains(dialogPoint) })?.key
            renderCurrent(); return
        }
        for node in (physicsEnabled ? [] : displayedFamilyChildren.prefix(3)) {
            if let center = childPositions[node.id], NSRect(x: center.x-45, y: center.y-70, width: 90, height: 76).contains(point), node.status == "permission" {
                focusedChildID = node.id; bridgeToken = ""; refreshFamilyState(force: true); return
            }
        }
        guard edgePlacement == nil, edgeTransition == nil else {
            return
        }
        if permissionRequest != nil {
            if let action = permissionButtons.first(where: {
                $0.value.contains(dialogPoint)
            })?.key {
                permissionButtonDown = action
                permissionBubbleDown = true
                renderCurrent()
                return
            }
            if permissionBubbleRect.contains(dialogPoint) {
                permissionBubbleDown = true
                return
            }
        }
        guard let window else {
            return
        }
        var cursor = NSEvent.mouseLocation
        if physicsEnabled {
            if let eventCursor {
                cursor = eventCursor
            } else if let clicked = physicsScreenPoint(PhysicsVector(point.x, point.y)) {
                cursor = NSPoint(x: clicked.x, y: clicked.y)
            }
            guard beginPhysicsGrab(at: cursor, timestamp: timestamp) else { return }
            physicsTrackpadDrag.begin(at: timestamp, fromTouch: fromTouch)
            // AppKit delivers indirect touches to a key window. This panel stays nonactivating.
            if fromTouch {
                observeTrackpadLift(for: timestamp)
                if !window.isKeyWindow { window.makeKey() }
            }
        }
        mouseDown = true
        dragging = false
        dragClickCount = clickCount
        dragStartCursor = cursor
        nudgeLastCursor = dragStartCursor
        dragStartWindowOrigin = window.frame.origin
        dragPrevious = VisualSnapshot(
            transientKey: transientKey,
            transientOnce: transientOnce,
            frameIndex: frameIndex,
            successEffectStarted: successEffectStarted
        )
        dragCanPlayFlat = mode == "responsive"
            && transientKey == nil
            && !["thinking", "working", "compacting", "interrupted"].contains(bridgeStatus)
    }

    private func updateNudgeDirection(_ cursor: NSPoint) {
        guard let previous = nudgeLastCursor else { nudgeLastCursor = cursor; return }
        let dx = cursor.x - previous.x
        // Accumulate small movements; vertical movement preserves the last facing.
        if abs(dx) >= 2 {
            nudgeFacesRight = dx > 0
            nudgeLastCursor = cursor
            if currentKey == "left" { renderCurrent() }
        }
    }

    func handleMouseDragged(cursor eventCursor: NSPoint? = nil,
                            timestamp: Double = ProcessInfo.processInfo.systemUptime, fromTouch: Bool = false) {
        if updateMouseDown { return }
        if permissionButtonDown != nil {
            renderCurrent()
            return
        }
        if permissionBubbleDown {
            return
        }
        guard
            mouseDown,
            let startCursor = dragStartCursor,
            let startOrigin = dragStartWindowOrigin,
            let window
        else {
            return
        }
        let cursor = physicsEnabled ? eventCursor ?? NSEvent.mouseLocation : NSEvent.mouseLocation
        if physicsEnabled, physicsBody?.grab != nil {
            let target = PhysicsVector(cursor.x, cursor.y)
            physicsTarget = target
            physicsPointerMotion.record(target, at: timestamp)
            physicsTrackpadDrag.moved(at: timestamp, fromTouch: fromTouch)
            if fromTouch { observeTrackpadLift(for: timestamp) }
        } else if !physicsEnabled {
            updateNudgeDirection(cursor)
        }
        let deltaX = cursor.x - startCursor.x
        let deltaY = cursor.y - startCursor.y
        if !dragging {
            guard
                abs(deltaX) >= dragThreshold || abs(deltaY) >= dragThreshold
            else {
                return
            }
            dragAnimationStarted = ProcessInfo.processInfo.systemUptime
            dragging = true
            physicsBody?.wake()
            if leisure.phase != .awake {
                // Dragging during the sleep-entry gesture only defers it;
                // it is not a new task and must not draw another idle interval.
                interruptLeisure(preserveDeadline: leisure.phase == .entering)
                dragPrevious = VisualSnapshot(transientKey: nil, transientOnce: false, frameIndex: 0, successEffectStarted: nil)
            }
            successEffectStarted = nil
            if !physicsEnabled { switchVisual("left") }
        }
        if physicsEnabled { return }
        window.setFrameOrigin(
            NSPoint(x: startOrigin.x + deltaX, y: startOrigin.y + deltaY)
        )
        if beginEdgeHideIfNeeded() {
            mouseDown = false; dragging = false
            dragStartCursor = nil; dragStartWindowOrigin = nil; dragPrevious = nil
        }
    }

    private func observeTrackpadLift(for timestamp: Double) {
        guard trackpadContactGrab == nil else { return }
        trackpadContactGrab = timestamp
        _ = trackpadContacts?.start { [weak self] time in
            guard let self, self.trackpadContactGrab == timestamp else { return }
            self.handleHardwareTrackpadLift(at: time)
        }
    }

    func handleHardwareTrackpadLift(at timestamp: Double) {
        if let pigletGrab {
            if pigletGrab.dragged, physicsTrackpadDrag.hardwareLift(at: timestamp) {
                finishPigletDrag(timestamp: timestamp, source: .trackpadContacts)
            }
            return
        }
        guard physicsEnabled, mouseDown, dragging, physicsBody?.grab != nil,
              physicsTrackpadDrag.hardwareLift(at: timestamp) else { return }
        finishPetDrag(cursor: nil, timestamp: timestamp, source: .trackpadContacts)
    }

    private func stopTrackpadObservation() {
        if trackpadContactGrab != nil {
            contactObservation = trackpadContacts?.stop()
            trackpadContactGrab = nil
        }
    }

    func handleTrackpadContacts(_ count: Int, ended: Bool, at timestamp: Double) {
        guard physicsEnabled else { return }
        let lifted = physicsTrackpadDrag.contacts(count, ended: ended, at: timestamp)
        if lifted, pigletGrab?.dragged == true {
            finishPigletDrag(timestamp: timestamp, source: .touchEnded)
        } else if lifted, mouseDown, dragging, physicsBody?.grab != nil {
            finishPetDrag(cursor: nil, timestamp: timestamp, source: .touchEnded)
        }
    }

    func handleTrackpadCancellation(at timestamp: Double) {
        if physicsEnabled { physicsTrackpadDrag.cancelContacts(at: timestamp) }
    }

    func handleMouseUp(point: NSPoint, cursor: NSPoint? = nil,
                       timestamp: Double = ProcessInfo.processInfo.systemUptime) {
        if physicsEnabled && physicsTrackpadDrag.receivedMouseUp(at: timestamp) { return }
        let dialogPoint = dialogPoint(point)
        if updateMouseDown {
            updateMouseDown = false
            if let notice = visibleUpdateNotice, let action = notice.pressed, notice.buttons[action]?.contains(dialogPoint) == true {
                if action == "update", let release = notice.release {
                    updateInstaller.install(release)
                } else if action == "cancel" { updateInstaller.cancel() }
                else { updateNotice = nil }
            }
            updateNotice?.pressed = nil
            renderCurrent(); return
        }
        if permissionButtonDown != nil || permissionBubbleDown {
            let action = permissionButtonDown
            permissionButtonDown = nil
            permissionBubbleDown = false
            if let action, permissionButtons[action]?.contains(dialogPoint) == true {
                writePermissionDecision(action)
            } else {
                renderCurrent()
            }
            return
        }
        guard mouseDown else {
            return
        }
        finishPetDrag(cursor: cursor, timestamp: timestamp, source: .mouseUp)
    }

    private func finishPetDrag(cursor: NSPoint?, timestamp: Double, source: PetTrackpadDrag.ReleaseSource) {
        if physicsEnabled, let shape = physicsShape {
            if let cursor {
                if !dragging, let start = dragStartCursor,
                   max(abs(cursor.x - start.x), abs(cursor.y - start.y)) >= dragThreshold {
                    // An extremely short gesture can arrive as down/up without a drag event.
                    handleMouseDragged(cursor: cursor, timestamp: timestamp)
                } else {
                    physicsPointerMotion.record(PhysicsVector(cursor.x, cursor.y), at: timestamp)
                }
            }
            if !dragging, physicsBody?.asleep == true {
                physicsBody?.grab = nil
            } else {
                physicsBody?.release(at: dragging ? physicsPointerMotion.velocity(at: timestamp) : .zero,
                                     shape: shape, scale: appearance.petScale)
            }
            if dragging { physicsTrackpadDrag.released(source) }
        }
        stopTrackpadObservation()
        physicsTarget = nil
        physicsPointerMotion = PetPointerMotion()
        let wasDragging = dragging
        let previous = dragPrevious
        let canPlayFlat = dragCanPlayFlat
        let canHop = dragCanHopUpright
        let clickCount = dragClickCount
        mouseDown = false
        dragging = false
        dragStartCursor = nil
        dragStartWindowOrigin = nil
        dragPrevious = nil
        dragCanPlayFlat = false
        dragCanHopUpright = false
        if wasDragging, let previous {
            transientKey = previous.transientKey
            transientOnce = previous.transientOnce
            frameIndex = previous.frameIndex
            successEffectStarted = previous.successEffectStarted
        }
        let previousFamily = families.selectedID
        refreshFamilyState(force: true)
        if wasDragging, previous != nil {
            _ = pollBridge(force: true)
            renderCurrent()
            scheduleCurrent()
            _ = beginEdgeHideIfNeeded()
            // Keep the original deadline while dragging; release immediately
            // starts a due sleep entry unless higher-priority work still owns it.
            updateLeisure()
        } else if previousFamily != families.selectedID || permissionRequest != nil {
            return
        } else if canHop, clickCount == 2, startUprightHop() {
            return
        } else if canHop, clickCount == 1 {
            let timer = Timer(timeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
                self?.pendingPetClick = nil
                self?.performPetClick(canPlayFlat: canPlayFlat)
            }
            pendingPetClick = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            performPetClick(canPlayFlat: canPlayFlat)
        }
    }

    private func startUprightHop() -> Bool {
        guard let shape = physicsShape, !physicsArena.isEmpty,
              var body = physicsBody else { return false }
        beginPetUprightHop(&body, shape: shape)
        physicsBody = body
        return true
    }

    private func beginPetUprightHop(_ body: inout PetRigidBody, shape: PetCollisionShape) {
        physicsImpact = nil
        autoRightingClock = PetAutoRightingClock()
        let protectedHeight: ClosedRange<Double>?
        if (permissionRequest != nil || visibleUpdateNotice != nil),
           let screen = physicsScreen, let pivot = physicsScreenPoint(shape.pivot),
           let frame = screenBounds(for: currentContentLocalBounds(petBounds: currentUnrotatedPetBounds())) {
            let safe = screen.visibleFrame.insetBy(dx: 12, dy: 12)
            let lower = pivot.y + safe.minY - frame.minY
            let upper = pivot.y + safe.maxY - frame.maxY
            protectedHeight = lower...max(lower, upper)
        } else {
            protectedHeight = nil
        }
        body.startUprightHop(shape: shape, scale: appearance.petScale, arena: physicsArena,
                             gravity: physicsSettings.parameters.gravity, protectedHeight: protectedHeight)
    }

    private func performPetClick(canPlayFlat: Bool) {
        if mode == "responsive", leisure.phase == .entering || leisure.phase == .sleeping {
            sleepClick()
        } else if canPlayFlat && !activityRequiresVisiblePet && permissionRequest == nil {
            switchVisual("flat", once: true)
        }
    }

    private func writePermissionDecision(_ decision: String) {
        guard
            !permissionRequestID.isEmpty,
            decision == "allow" || decision == "deny"
        else {
            return
        }
        var response: [String: Any] = [
            "request_id": permissionRequestID,
            "decision": decision,
            "updated_at": utcTimestamp(),
            "source": "pig-pet",
        ]
        if decision == "deny" {
            response["message"] = "已在猪猪桌宠中拒绝该权限请求。"
        }
        let responseURL = permissionDirectoryURL()
            .appendingPathComponent("\(permissionRequestID).response.json")
        guard (try? writeJSONAtomic(response, to: responseURL)) != nil else {
            return
        }
        _ = clearPermissionRequest()
    }

    @objc private func manualUpdateCheck(_ sender: NSMenuItem) { checkForUpdates(manual: true) }

    private func checkForUpdates(manual: Bool) {
        guard !isPhysicsTestCopy, !updateInstaller.busy else { return }
        updateChecker.check(manual: manual) { [weak self] result, requested in
            guard let self else { return }
            if case .available = result { self.presentUpdate(result) }
            else if requested { self.presentUpdate(result) }
        }
    }

    private func presentUpdate(_ result: UpdateResult) {
        updateNotice = UpdateNotice(result)
        interruptLeisure()
        familySelector.panel.orderOut(nil)
        if hiddenTaskFamily == nil { _ = beginEdgeReveal(playRevealAnimation: true) }
        keepUpdateVisible()
        renderCurrent()
    }

    private func keepUpdateVisible() {
        guard (visibleUpdateNotice != nil || permissionRequest != nil), edgePlacement == nil, edgeTransition == nil, !dragging,
              physicsBody?.isHoppingUpright != true,
              let window, let frame = screenBounds(for: currentContentLocalBounds()),
              let screen = physicsScreen ?? window.screen ?? NSScreen.main else { return }
        let safe = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let dx = frame.minX < safe.minX ? safe.minX-frame.minX : frame.maxX > safe.maxX ? safe.maxX-frame.maxX : 0
        let dy = frame.minY < safe.minY ? safe.minY-frame.minY : frame.maxY > safe.maxY ? safe.maxY-frame.maxY : 0
        if dx != 0 || dy != 0 { window.setFrameOrigin(NSPoint(x: window.frame.minX+dx, y: window.frame.minY+dy)) }
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu(title: appDisplayName)
        menu.autoenablesItems = false
        let entries: [(String, String)] = [
            ("状态互动（Codex）", "responsive"),
            ("休息模式", "rest"),
        ]
        for (label, modeValue) in entries {
            let item = NSMenuItem(
                title: label,
                action: #selector(selectMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = modeValue
            item.state = modeValue == "rest" ? ((leisure.phase == .entering || leisure.phase == .sleeping) && mode == "responsive" ? .on : .off) : (mode == modeValue ? .on : .off)
            if modeValue == "rest" { item.isEnabled = !leisureBlocked }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let appearanceItem = NSMenuItem(title: "外观…", action: #selector(showAppearance(_:)), keyEquivalent: "")
        appearanceItem.target = self
        menu.addItem(appearanceItem)
        let wardrobeItem = NSMenuItem(title: "换衣间…", action: #selector(showWardrobe(_:)), keyEquivalent: "")
        wardrobeItem.target = self
        wardrobeItem.isEnabled = wardrobe != nil
        menu.addItem(wardrobeItem)
        let physics = NSMenuItem(title: "物理属性", action: #selector(showPhysicsSettings(_:)), keyEquivalent: "")
        physics.target = self
        physics.isEnabled = !physicsShapes.isEmpty
        menu.addItem(physics)
        let autostart = NSMenuItem(
            title: isAutostartEnabled() ? "关闭开机自启动" : "开启开机自启动",
            action: #selector(toggleAutostart(_:)),
            keyEquivalent: ""
        )
        autostart.target = self
        if !isPhysicsTestCopy { menu.addItem(autostart) }
        let hookHelp = NSMenuItem(
            title: "Codex Hook 首次授权说明…",
            action: #selector(showCodexHookHelp(_:)),
            keyEquivalent: ""
        )
        hookHelp.target = self
        menu.addItem(hookHelp)
        menu.addItem(.separator())
        let update = NSMenuItem(title: updateChecker.checking ? "正在检查更新…" : "检查更新…", action: #selector(manualUpdateCheck(_:)), keyEquivalent: "")
        update.target = self
        update.isEnabled = !updateInstaller.busy
        if !isPhysicsTestCopy { menu.addItem(update) }
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: "退出猪猪桌宠",
            action: #selector(quitApplication(_:)),
            keyEquivalent: ""
        )
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    func showContextMenu(at point: NSPoint, in view: NSView) {
        physicsBody?.cancelUprightHop()
        physicsMenuOpen = true
        makeContextMenu().popUp(positioning: nil, at: point, in: view)
        physicsMenuOpen = false
        restorePetWindowAfterMenuDismissal()
    }

    private func restorePetWindowAfterMenuDismissal() {
        guard !isQuitting, let window else {
            return
        }
        if edgePlacement != nil, edgeTransition == nil {
            window.orderOut(nil)
            tailWindow?.orderFrontRegardless()
            tailView?.needsDisplay = true
            writeHeartbeat(force: true)
            return
        }
        window.orderFrontRegardless()
        renderCurrent()
        scheduleCurrent()
        writeHeartbeat(force: true)
    }

    private func loadPhysicsShapes(from resources: URL, manifest: AnimationManifest) {
        let file = resources.appendingPathComponent("physics-shapes.json")
        guard let data = try? Data(contentsOf: file),
              let outlines = try? JSONDecoder().decode([String: PetCollisionOutline].self, from: data) else { return }
        for (pose, outline) in outlines {
            physicsShapes[pose] = PetCollisionShape(outline: outline)
        }
        if let crouched = outlines["crouched"] {
            physicsShapes["crouchedRight"] = PetCollisionShape(outline: crouched, mirrored: true)
        }
        guard let upright = physicsShapes["upright"] else {
            physicsShapes.removeAll()
            return
        }

        // Reserve room for rotating opaque pixels, including animated props.
        let bounds = manifest.animations.values.flatMap(\.frames).compactMap(\.visible_bounds)
        let spread = bounds.filter { $0.count == 4 && $0[2] > $0[0] && $0[3] > $0[1] }.map { bounds in
            let dx = max(abs(Double(bounds[0]) - upright.pivot.x), abs(Double(bounds[2]) - upright.pivot.x))
            let dy = max(abs(Double(bounds[1]) - upright.pivot.y), abs(Double(bounds[3]) - upright.pivot.y))
            return hypot(dx, dy)
        }.max() ?? upright.radius
        let pivotShift = physicsShapes.values.map {
            hypot($0.pivot.x - upright.pivot.x, $0.pivot.y - upright.pivot.y)
        }.max() ?? 0
        let radius = ceil(spread + 2 * pivotShift)
        physicsCanvas = NSRect(x: upright.pivot.x - radius, y: upright.pivot.y - radius,
                               width: 2 * radius, height: 2 * radius)
    }

    @objc private func showPhysicsSettings(_ sender: NSMenuItem) {
        physicsPanel.show()
    }

    private func resetAutoRightingClocks() {
        autoRightingClock = PetAutoRightingClock()
        physicsPiglets.forEach { $0.autoRightingClock = PetAutoRightingClock() }
    }

    private func applyPhysicsSettings() {
        let enabled = physicsSettings.enabled && !physicsShapes.isEmpty
        guard enabled != physicsEnabled else {
            physicsBody?.wake()
            physicsPiglets.forEach { $0.body.wake() }
            return
        }
        pendingPetClick?.invalidate()
        pendingPetClick = nil
        window?.usesSpriteScreenBounds = enabled
        petView?.allowedTouchTypes = enabled ? [.indirect] : []
        petView?.wantsRestingTouches = enabled
        window?.level = enabled ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1) : .floating
        physicsTarget = nil
        pigletGrab = nil
        physicsPiglets.forEach { $0.panel.close() }
        physicsPiglets.removeAll()
        physicsPointerMotion = PetPointerMotion()
        stopTrackpadObservation()
        physicsTrackpadDrag = PetTrackpadDrag()
        contactObservation = nil
        physicsImpact = nil
        autoRightingClock = PetAutoRightingClock()
        physicsBody = nil
        physicsPose = ""
        physicsScreen = nil
        physicsArena = .zero
        physicsSuspendedForDialog = false
        if enabled {
            if edgePlacement != nil { handleTailClick() }
            physicsTime = ProcessInfo.processInfo.systemUptime
            physicsAccumulator = 0
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                self?.advancePhysics()
            }
            physicsTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            physicsTimer?.invalidate()
            physicsTimer = nil
        }
        applyAppearance()
        advancePhysics()
        writeHeartbeat(force: true)
    }

    private func physicsDrawTransform() -> NSAffineTransform? {
        guard let body = physicsBody, body.angle != 0, let pivot = physicsShape?.pivot else { return nil }
        let transform = NSAffineTransform()
        transform.translateX(by: pivot.x, yBy: pivot.y)
        transform.rotate(byRadians: -body.angle)
        transform.translateX(by: -pivot.x, yBy: -pivot.y)
        return transform
    }

    private func physicsSquashTransform() -> NSAffineTransform? {
        guard let impact = physicsImpact, let pivot = physicsShape?.pivot else { return nil }
        let compression = impact.hit.compression(at: ProcessInfo.processInfo.systemUptime - impact.started)
        guard compression > 0 else { return nil }
        return petPhysicsSquash(impact.hit, compression: compression, pivot: pivot, scale: appearance.petScale)
    }

    private func physicsScreenPoint(_ pivot: PhysicsVector) -> PhysicsVector? {
        guard let origin = screenBounds(for: NSRect(x: pivot.x, y: pivot.y, width: 0, height: 0))?.origin else { return nil }
        return PhysicsVector(origin.x, origin.y)
    }

    private func updatedPhysicsPose() -> String {
        let height = currentUnrotatedPetBounds().height
        switch currentKey {
        case "left": return nudgeFacesRight ? "crouchedRight" : "crouched"
        case "flat": return height < (physicsPose == "flat" ? 130 : 126) ? "flat" : "upright"
        case "sleep_entry": return height < 122 ? "lyingDown" : "upright"
        case "sleep_body": return "asleep"
        default: return "upright"
        }
    }

    @discardableResult
    private func updatePhysicsShape(scale: Double) -> Bool {
        let pose = updatedPhysicsPose()
        guard pose != physicsPose,
              let shape = physicsShapes[pose] ?? physicsShapes["upright"],
              let pivot = physicsScreenPoint(shape.pivot) else { return false }
        let nextPose = physicsShapes[pose] == nil ? "upright" : pose
        if var body = physicsBody, let previous = physicsShape {
            // Keep the rendered pose anchored when an animation changes the center of mass.
            let logical = shape.pivot - previous.pivot
            let local = PhysicsVector(logical.x, -logical.y) * scale
            body.movePivot(by: physicsRotated(local, by: body.angle))
            if let grab = body.grab { body.grab = grab - local }
            if body.isStandingUpright {
                if permissionRequest == nil, visibleUpdateNotice == nil, !physicsArena.isEmpty {
                    body.standOnFloor(shape: shape, scale: scale, arena: physicsArena)
                }
            } else if !body.isHoppingUpright {
                body.wake()
            }
            physicsBody = body
        } else {
            physicsBody = PetRigidBody(center: pivot)
        }
        physicsPose = nextPose
        return true
    }

    private func beginPhysicsGrab(at cursor: NSPoint, timestamp: Double) -> Bool {
        guard pigletGrab == nil else { return false }
        let scale = Double(appearance.petScale)
        updatePhysicsShape(scale: scale)
        guard var body = physicsBody, let shape = physicsShape else { return false }
        if physicsSuspendedForDialog, let visibleCenter = physicsScreenPoint(shape.pivot) { body.center = visibleCenter }
        let target = PhysicsVector(cursor.x, cursor.y)
        let collider = PetBodyCollider(shape: shape, scale: scale, mass: 1)
        let visibleCenter = body.displayedCenter(collider: collider, in: physicsArena)
        let local = physicsRotated(target - visibleCenter, by: -body.angle)
        let logical = NSPoint(x: shape.pivot.x + local.x / scale, y: shape.pivot.y - local.y / scale)
        guard shape.contains(local, scale: scale) || currentUnrotatedPetBounds().contains(logical) else { return false }
        dragCanHopUpright = body.canHopUpright || (physicsSuspendedForDialog && !body.isHoppingUpright)
        body.cancelEdgeCompression(at: visibleCenter)
        body.cancelUprightHop()
        body.grab = local
        physicsTarget = target
        physicsPointerMotion = PetPointerMotion()
        physicsPointerMotion.record(target, at: timestamp)
        physicsBody = body
        return true
    }

    private func configureFamilyPhysicsPreviewMenu() {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "猪猪测试"
        let menu = NSMenu(title: "猪猪测试")
        for count in 1...3 {
            let item = NSMenuItem(title: "\(count) 个子代理", action: #selector(selectPreviewPigletCount(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.tag = count
            item.state = count == previewPigletCount ? .on : .off
            menu.addItem(item)
        }
        statusItem.menu = menu
        familyPhysicsPreviewMenu = statusItem
    }

    @objc private func selectPreviewPigletCount(_ sender: NSMenuItem) {
        guard isFamilyPhysicsPreview, (1...3).contains(sender.tag) else { return }
        previewPigletCount = sender.tag
        for item in sender.menu?.items ?? [] { item.state = item.tag == previewPigletCount ? .on : .off }
        if !physicsEnabled {
            physicsSettings.enabled = true
            applyPhysicsSettings()
        }
        advancePhysics()
        renderCurrent()
        writeHeartbeat(force: true)
    }

    private func physicsBounds(of screen: NSScreen) -> NSRect {
        var bounds = screen.frame
        bounds.size.height = screen.visibleFrame.maxY - bounds.minY
        return bounds
    }

    private func syncPhysicsPiglets(nodes: ArraySlice<FamilyNode>, parent: PetRigidBody,
                                    parentCollider: PetBodyCollider, collider: PetBodyCollider,
                                    screen: NSScreen, window: NSWindow) {
        let ids = Set(nodes.map(\.id))
        for piglet in physicsPiglets where !ids.contains(piglet.id) {
            if pigletGrab?.id == piglet.id { finishPigletDrag(timestamp: physicsTime, source: .mouseUp) }
            piglet.panel.close()
        }
        physicsPiglets.removeAll { !ids.contains($0.id) }
        let childRadius = collider.shape.radius * collider.scale
        let firstDistance = parentCollider.shape.radius * parentCollider.scale + childRadius + 12
        let arena = physicsBounds(of: screen)
        let direction = parent.center.x > arena.midX ? -1.0 : 1.0
        let offsets = [firstDistance, -firstDistance, firstDistance + 2.15 * childRadius,
                       -firstDistance - 2.15 * childRadius, firstDistance + 4.3 * childRadius]
        for node in nodes where !physicsPiglets.contains(where: { $0.id == node.id }) {
            let y = parent.center.y - max(0, parentCollider.shape.radius * parentCollider.scale - childRadius) * 0.45
            let candidates = offsets.map { PhysicsVector(parent.center.x + direction * $0, y) }
            let center = candidates.first { candidate in
                candidate.x >= arena.minX + childRadius && candidate.x <= arena.maxX - childRadius
                    && physicsPiglets.allSatisfy { abs($0.body.center.x - candidate.x) > 1.6 * childRadius }
            } ?? candidates[0]
            var child = PetRigidBody(center: center)
            child.confine(collider: collider, to: arena)
            physicsPiglets.append(PhysicsPiglet(id: node.id, body: child, screen: screen, controller: self, parent: window))
        }
    }

    private func drawPhysicsPiglets(nodes: ArraySlice<FamilyNode>, collider: PetBodyCollider,
                                    now: Double, dialogVisible: Bool) {
        let cursor = NSEvent.mouseLocation
        let pointer = PhysicsVector(cursor.x, cursor.y)
        let date = Date()
        let diameter = ceil(max(physicsCanvas.width, physicsCanvas.height) * collider.scale)
        for piglet in physicsPiglets {
            guard let node = nodes.first(where: { $0.id == piglet.id }),
                  let sample = childFrame(node, dragging: false, holding: pigletGrab?.id == piglet.id,
                                          at: now, date: date) else { continue }
            let child = piglet.body
            let center = child.displayedCenter(collider: collider, in: physicsBounds(of: piglet.screen))
            let compression = piglet.impact.map { $0.hit.compression(at: now - $0.started) } ?? 0
            let frame = NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                               width: diameter, height: diameter)
            if piglet.panel.frame.size != frame.size {
                piglet.panel.setFrame(frame, display: false)
            } else if abs(piglet.panel.frame.minX - frame.minX) > 0.05 || abs(piglet.panel.frame.minY - frame.minY) > 0.05 {
                piglet.panel.setFrameOrigin(frame.origin)
            }
            let grabsThisPiglet = pigletGrab?.id == piglet.id
            let offset = physicsRotated(pointer - center, by: -child.angle)
            let canClick = !dialogVisible && !mouseDown && pigletGrab == nil && sample.opacity > 0.1
                && collider.shape.contains(offset, scale: collider.scale)
            piglet.panel.ignoresMouseEvents = !(grabsThisPiglet || canClick)
            piglet.view.display(image: imageStore?.image(relativePath: sample.frame.file), pivot: collider.shape.pivot,
                                angle: child.angle, scale: collider.scale, impact: piglet.impact?.hit,
                                compression: compression, opacity: sample.opacity)
            if !piglet.panel.isVisible { piglet.panel.orderFrontRegardless() }
        }
    }

    func handlePigletDown(_ id: String, cursor: NSPoint, at timestamp: Double, fromTouch: Bool, clickCount: Int) {
        guard physicsEnabled, !mouseDown, pigletGrab == nil, visibleUpdateNotice == nil,
              permissionRequest == nil, let shape = physicsShapes["upright"],
              let piglet = physicsPiglets.first(where: { $0.id == id }) else { return }
        let target = PhysicsVector(cursor.x, cursor.y)
        let scale = appearance.petScale * PetFamilyGravity.pigletScale
        let collider = PetBodyCollider(shape: shape, scale: scale, mass: PetFamilyGravity.pigletMass)
        let visibleCenter = piglet.body.displayedCenter(collider: collider, in: physicsBounds(of: piglet.screen))
        let local = physicsRotated(target - visibleCenter, by: -piglet.body.angle)
        guard shape.contains(local, scale: scale) else { return }
        if displayedFamilyChildren.first(where: { $0.id == id })?.status == "permission" {
            focusedChildID = id
            bridgeToken = ""
            refreshFamilyState(force: true)
            return
        }
        pigletGrab = PigletGrab(id: id, start: target, clickCount: clickCount, canHop: piglet.body.canHopUpright)
        piglet.body.cancelEdgeCompression(at: visibleCenter)
        piglet.body.cancelUprightHop()
        piglet.body.grab = local
        physicsTarget = target
        physicsPointerMotion = PetPointerMotion()
        physicsPointerMotion.record(target, at: timestamp)
        physicsTrackpadDrag.begin(at: timestamp, fromTouch: fromTouch)
        if fromTouch {
            observeTrackpadLift(for: timestamp)
            piglet.panel.makeKey()
        }
    }

    func handlePigletDrag(_ id: String, cursor: NSPoint, at timestamp: Double, fromTouch: Bool) {
        guard var grab = pigletGrab, grab.id == id else { return }
        let point = PhysicsVector(cursor.x, cursor.y)
        physicsTarget = point
        physicsPointerMotion.record(point, at: timestamp)
        physicsTrackpadDrag.moved(at: timestamp, fromTouch: fromTouch)
        let offset = point - grab.start
        grab.dragged = grab.dragged || max(abs(offset.x), abs(offset.y)) >= dragThreshold
        pigletGrab = grab
    }

    func handlePigletUp(_ id: String, cursor: NSPoint, at timestamp: Double) {
        guard physicsEnabled, !physicsTrackpadDrag.receivedMouseUp(at: timestamp), pigletGrab?.id == id else { return }
        let point = PhysicsVector(cursor.x, cursor.y)
        if var grab = pigletGrab {
            let offset = point - grab.start
            grab.dragged = grab.dragged || max(abs(offset.x), abs(offset.y)) >= dragThreshold
            pigletGrab = grab
        }
        physicsPointerMotion.record(point, at: timestamp)
        finishPigletDrag(timestamp: timestamp, source: .mouseUp)
    }

    private func finishPigletDrag(timestamp: Double, source: PetTrackpadDrag.ReleaseSource) {
        guard let grab = pigletGrab else { return }
        if let piglet = physicsPiglets.first(where: { $0.id == grab.id }), let shape = physicsShapes["upright"] {
            let scale = appearance.petScale * PetFamilyGravity.pigletScale
            if grab.dragged {
                piglet.body.release(at: physicsPointerMotion.velocity(at: timestamp), shape: shape, scale: scale)
                physicsTrackpadDrag.released(source)
            } else {
                piglet.body.grab = nil
                if grab.clickCount == 2, grab.canHop {
                    beginPigletUprightHop(piglet, shape: shape, scale: scale)
                }
            }
        }
        stopTrackpadObservation()
        physicsTarget = nil
        physicsPointerMotion = PetPointerMotion()
        pigletGrab = nil
        refreshFamilyState(force: true)
    }

    private func beginPigletUprightHop(_ piglet: PhysicsPiglet, shape: PetCollisionShape, scale: Double) {
        piglet.impact = nil
        piglet.autoRightingClock = PetAutoRightingClock()
        piglet.body.startUprightHop(shape: shape, scale: scale, arena: physicsBounds(of: piglet.screen),
                                   gravity: physicsSettings.parameters.gravity)
    }

    private func advancePhysics() {
        guard physicsEnabled, edgePlacement == nil, edgeTransition == nil, let window, window.isVisible else {
            if physicsSettings.autoRighting.enabled { resetAutoRightingClocks() }
            physicsPiglets.filter { $0.panel.isVisible }.forEach { $0.panel.orderOut(nil) }
            return
        }
        guard !physicsMenuOpen else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(0.05, now - physicsTime)
        physicsTime = now
        let scale = Double(appearance.petScale)
        let poseChanged = updatePhysicsShape(scale: scale)
        guard var body = physicsBody, let shape = physicsShape else { return }
        let parentTarget = pigletGrab == nil ? physicsTarget : nil
        if let target = parentTarget, let underCursor = NSScreen.screens.first(where: {
            $0.frame.contains(NSPoint(x: target.x, y: target.y))
        }) {
            physicsScreen = underCursor
        } else if !NSScreen.screens.contains(where: { $0 === physicsScreen }) {
            // The panel itself has transparent margins, so choose from the pig's center first.
            physicsScreen = NSScreen.screens.first(where: {
                $0.frame.contains(NSPoint(x: body.center.x, y: body.center.y))
            }) ?? window.screen ?? NSScreen.main
        }
        guard let screen = physicsScreen else { return }
        let arena = physicsBounds(of: screen)
        if arena != physicsArena {
            physicsArena = arena
            body.cancelEdgeCompression()
            body.cancelUprightHop()
            body.wake()
        }
        let parentCollider = PetBodyCollider(shape: shape, scale: scale, mass: 1)
        let childShape = physicsShapes["upright"] ?? shape
        let childCollider = PetBodyCollider(shape: childShape, scale: scale * PetFamilyGravity.pigletScale,
                                           mass: PetFamilyGravity.pigletMass)
        let nodes = displayedFamilyChildren.prefix(3)
        syncPhysicsPiglets(nodes: nodes, parent: body, parentCollider: parentCollider, collider: childCollider,
                           screen: screen, window: window)
        let dialogVisible = permissionRequest != nil || visibleUpdateNotice != nil
        let autoRighting = physicsSettings.autoRighting
        let canStartAutomaticHop = !dialogVisible && !isHoldingPet && pendingPetClick == nil
        if autoRighting.enabled {
            let usingStandingPose = physicsPose == "upright" && currentKey != "sleep_entry"
            if autoRightingClock.update(at: now, settings: autoRighting, settled: body.canAutoRight && usingStandingPose,
                                       canStart: canStartAutomaticHop && !physicsSuspendedForDialog) {
                beginPetUprightHop(&body, shape: shape)
            }
        }
        if dialogVisible, physicsTarget == nil, !body.isHoppingUpright {
            // Actionable bubbles stay within reach while the pointer targets their buttons.
            if let center = physicsScreenPoint(shape.pivot) {
                body.cancelEdgeCompression(at: center)
                body.center = center
            }
            physicsBody = body
            physicsSuspendedForDialog = true
            physicsAccumulator = 0
            drawPhysicsPiglets(nodes: nodes, collider: childCollider, now: now, dialogVisible: true)
            return
        }
        if physicsSuspendedForDialog {
            physicsSuspendedForDialog = false
            body.wake()
        }
        guard !body.asleep || poseChanged || !physicsPiglets.isEmpty || physicsImpact != nil else { return }
        let screens = NSScreen.screens
        for piglet in physicsPiglets {
            if pigletGrab?.id == piglet.id, let target = physicsTarget,
               let underCursor = screens.first(where: { $0.frame.contains(NSPoint(x: target.x, y: target.y)) }) {
                piglet.screen = underCursor
            } else if !screens.contains(where: { $0 === piglet.screen }) {
                piglet.screen = screen
                piglet.body.cancelEdgeCompression()
                piglet.body.wake()
            }
            if autoRighting.enabled,
               piglet.autoRightingClock.update(at: now, settings: autoRighting, settled: piglet.body.canAutoRight,
                                              canStart: canStartAutomaticHop) {
                beginPigletUprightHop(piglet, shape: childShape, scale: childCollider.scale)
            }
            if let impact = piglet.impact, impact.hit.compression(at: now - impact.started) == 0 {
                piglet.impact = nil
            }
        }
        let childArenas = physicsPiglets.map { physicsBounds(of: $0.screen) }
        let parameters = physicsSettings.parameters
        let previousAngle = body.angle
        physicsAccumulator += elapsed
        let targetVelocity = physicsPointerMotion.velocity(at: now)
        var strongestImpact: PetPhysicsImpact?
        while physicsAccumulator >= PetRigidBody.timeStep {
            let attractions = physicsPiglets.map {
                PetFamilyGravity.acceleration(toward: body.center - $0.body.center,
                                              screenHeight: screen.frame.height, gravity: parameters.gravity)
            }
            let reaction = attractions.reduce(.zero, +) * -childCollider.mass
            body.step(shape: shape, scale: scale, arena: arena,
                      parameters: parameters, target: parentTarget, targetVelocity: targetVelocity,
                      attraction: reaction)
            for (index, piglet) in physicsPiglets.enumerated() {
                let target = pigletGrab?.id == piglet.id ? physicsTarget : nil
                piglet.body.step(shape: childShape, scale: childCollider.scale, arena: childArenas[index],
                                 parameters: parameters, target: target, targetVelocity: targetVelocity,
                                 attraction: attractions[index])
            }
            var parentContact = false
            var childContacts = Set<Int>()
            for (index, piglet) in physicsPiglets.enumerated() {
                if piglet.screen === screen, body.collide(with: &piglet.body, collider: parentCollider,
                        otherCollider: childCollider, parameters: parameters) {
                    parentContact = true
                    childContacts.insert(index)
                }
                for otherIndex in (index + 1)..<physicsPiglets.count {
                    let other = physicsPiglets[otherIndex]
                    if piglet.screen === other.screen, piglet.body.collide(with: &other.body, collider: childCollider,
                            otherCollider: childCollider, parameters: parameters) {
                        childContacts.insert(index)
                        childContacts.insert(otherIndex)
                    }
                }
            }
            if parentContact { body.confine(collider: parentCollider, to: arena) }
            for index in childContacts {
                physicsPiglets[index].body.confine(collider: childCollider, to: childArenas[index])
            }
            if let impact = body.impact, impact.speed > (strongestImpact?.speed ?? 0) {
                strongestImpact = impact
            }
            for piglet in physicsPiglets {
                if let impact = piglet.body.impact, piglet.impact.map({ $0.started != now || $0.hit.speed < impact.speed }) ?? true {
                    piglet.impact = (impact, now)
                }
            }
            physicsAccumulator -= PetRigidBody.timeStep
        }
        let hadSquash = physicsImpact != nil
        if let impact = strongestImpact {
            physicsImpact = (impact, now)
        } else if let impact = physicsImpact, impact.hit.compression(at: now - impact.started) == 0 {
            physicsImpact = nil
        }
        physicsBody = body
        if let drawnCenter = physicsScreenPoint(shape.pivot) {
            let delta = body.displayedCenter(collider: parentCollider, in: arena) - drawnCenter
            if abs(delta.x) > 0.05 || abs(delta.y) > 0.05 {
                window.setFrameOrigin(NSPoint(x: window.frame.minX + delta.x, y: window.frame.minY + delta.y))
            }
        }
        if previousAngle != body.angle || hadSquash || physicsImpact != nil { petView?.needsDisplay = true }
        drawPhysicsPiglets(nodes: nodes, collider: childCollider, now: now, dialogVisible: dialogVisible)
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let selected = sender.representedObject as? String else {
            return
        }
        if selected == "rest" { startRest(); return }
        restartLeisureClock()
        mode = selected
        if selected == "sleep_entry" { sleepPreviewEpoch = leisureNow }
        if selected == "packing_random" { selectPackingAnimation() }
        transientKey = nil
        transientOnce = false
        successEffectStarted = nil
        frameIndex = 0
        _ = pollBridge(force: true)
        _ = beginEdgeReveal(playRevealAnimation: false)
        renderCurrent()
        scheduleCurrent()
    }

    @objc private func toggleAutostart(_ sender: NSMenuItem) {
        do {
            try setAutostart(!isAutostartEnabled())
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法修改开机自启动"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func showCodexHookHelp(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Codex Hook 首次需要手动信任"
        alert.informativeText = """
        打开“终端”，运行 codex；进入后输入 /hooks，选择 “Trust all and continue”。
        完成后退出终端版 Codex，并重启 Codex 桌面版。只重启而不信任，Hook 不会运行。
        """
        alert.runModal()
    }

    @objc private func quitApplication(_ sender: NSMenuItem) {
        isQuitting = true
        NSApp.terminate(nil)
    }
}

func runManifestSelfTest() throws {
    guard
        edgeMotionEasedProgress(0) == 0,
        abs(edgeMotionEasedProgress(0.5) - 0.5) < 0.0001,
        edgeMotionEasedProgress(1) == 1
    else {
        throw NSError(
            domain: appBundleIdentifier,
            code: 29,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Edge motion easing test failed."
            ]
        )
    }

    let desktopFixture = NSRect(x: 0, y: 0, width: 1000, height: 800)
    let safeFixture = NSRect(x: 0, y: 80, width: 1000, height: 680)
    guard
        touchedDesktopEdge(
            petFrame: NSRect(x: 300, y: 300, width: 150, height: 120),
            desktopFrame: desktopFixture
        ) == nil,
        canEnterEdgeHide(
            mode: "responsive",
            bridgeStatus: "idle",
            hasPermissionRequest: false,
            hasTransientAnimation: false
        ),
        canEnterEdgeHide(
            mode: "responsive",
            bridgeStatus: "thinking",
            hasPermissionRequest: false,
            hasTransientAnimation: false
        ),
        canEnterEdgeHide(
            mode: "responsive",
            bridgeStatus: "idle",
            hasPermissionRequest: true,
            hasTransientAnimation: false
        )
    else {
        throw NSError(
            domain: appBundleIdentifier,
            code: 25,
            userInfo: [
                NSLocalizedDescriptionKey: "Desktop edge contact test failed."
            ]
        )
    }

    let edgeFixtures: [(DesktopEdge, NSRect)] = [
        (.left, NSRect(x: -2, y: 300, width: 150, height: 120)),
        (.right, NSRect(x: 852, y: 300, width: 150, height: 120)),
        (.bottom, NSRect(x: 400, y: -2, width: 150, height: 120)),
        (.top, NSRect(x: 400, y: 682, width: 150, height: 120)),
    ]
    for (edge, contactFrame) in edgeFixtures {
        let hideDelta = offscreenDelta(
            edge: edge,
            petFrame: contactFrame,
            desktopFrame: desktopFixture
        )
        let hiddenFrame = contactFrame.offsetBy(
            dx: hideDelta.x,
            dy: hideDelta.y
        )
        let bottomDrop = edge == .bottom
            ? contactFrame.height
                * EdgeHidePolicy.bottomRevealDropHeightMultiplier
            : 0
        let revealDelta = revealedDelta(
            edge: edge,
            contentFrame: hiddenFrame,
            desktopFrame: safeFixture,
            bottomDrop: bottomDrop
        )
        let revealedFrame = hiddenFrame.offsetBy(
            dx: revealDelta.x,
            dy: revealDelta.y
        )
        let tailFixture = tailWindowFrame(
            edge: edge,
            petFrame: contactFrame,
            desktopFrame: desktopFixture
        )
        let hiddenCorrectly: Bool
        let revealedCorrectly: Bool
        let revealedContainmentCorrectly: Bool
        let tailAnchored: Bool
        switch edge {
        case .left:
            hiddenCorrectly = hiddenFrame.maxX
                <= desktopFixture.minX - EdgeHidePolicy.offscreenPadding
            revealedCorrectly = abs(
                revealedFrame.minX
                    - safeFixture.minX
                    - EdgeHidePolicy.revealClearance
            ) < 0.01
            revealedContainmentCorrectly = safeFixture.insetBy(
                dx: EdgeHidePolicy.revealClearance,
                dy: EdgeHidePolicy.revealClearance
            ).contains(revealedFrame)
            tailAnchored = tailFixture.minX
                == desktopFixture.minX - EdgeHidePolicy.tailScreenOverlap
        case .right:
            hiddenCorrectly = hiddenFrame.minX
                >= desktopFixture.maxX + EdgeHidePolicy.offscreenPadding
            revealedCorrectly = abs(
                safeFixture.maxX
                    - revealedFrame.maxX
                    - EdgeHidePolicy.revealClearance
            ) < 0.01
            revealedContainmentCorrectly = safeFixture.insetBy(
                dx: EdgeHidePolicy.revealClearance,
                dy: EdgeHidePolicy.revealClearance
            ).contains(revealedFrame)
            tailAnchored = tailFixture.maxX
                == desktopFixture.maxX + EdgeHidePolicy.tailScreenOverlap
        case .bottom:
            hiddenCorrectly = hiddenFrame.maxY
                <= desktopFixture.minY - EdgeHidePolicy.offscreenPadding
            revealedCorrectly = abs(
                revealedFrame.maxY
                    - safeFixture.minY
                    - EdgeHidePolicy.revealClearance
            ) < 0.01
            revealedContainmentCorrectly = desktopFixture.intersects(
                revealedFrame
            )
            tailAnchored = tailFixture.minY
                == desktopFixture.minY - EdgeHidePolicy.tailScreenOverlap
        case .top:
            hiddenCorrectly = hiddenFrame.minY
                >= desktopFixture.maxY + EdgeHidePolicy.offscreenPadding
            revealedCorrectly = abs(
                safeFixture.maxY
                    - revealedFrame.maxY
                    - EdgeHidePolicy.revealClearance
            ) < 0.01
            revealedContainmentCorrectly = safeFixture.insetBy(
                dx: EdgeHidePolicy.revealClearance,
                dy: EdgeHidePolicy.revealClearance
            ).contains(revealedFrame)
            tailAnchored = tailFixture.maxY
                == desktopFixture.maxY + EdgeHidePolicy.tailScreenOverlap
        }
        guard
            touchedDesktopEdge(
                petFrame: contactFrame,
                desktopFrame: desktopFixture
            ) == edge,
            hiddenCorrectly,
            revealedCorrectly,
            revealedContainmentCorrectly,
            tailAnchored,
            desktopFixture.intersects(tailFixture)
        else {
            throw NSError(
                domain: appBundleIdentifier,
                code: 26,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Desktop edge placement test failed: \(edge.rawValue)"
                ]
            )
        }
    }

    let permissionFixture = """
    Codex 准备在“/Users/示例用户/Documents/桌宠猪 Window→Mac”中：修改“README-MAC.md”；修改“README.md”；修改“MACOS-PORTING.md”；修改“RELEASE-NOTES-v0.2.3.md”；修改“RELEASE-CHECKLIST.md”；修改“RELEASE-CHECKLIST-MAC.md”，是否允许？
    """
    let permissionHeight = permissionBodyMeasuredHeight(permissionFixture)
    guard permissionHeight >= 18, permissionHeight <= permissionBodyHeight else {
        throw NSError(
            domain: appBundleIdentifier,
            code: 24,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Permission text did not wrap into the available bubble height."
            ]
        )
    }

    guard let resources = Bundle.main.resourceURL else {
        throw NSError(domain: appBundleIdentifier, code: 20)
    }
    let data = try Data(
        contentsOf: resources.appendingPathComponent(
            "animation-manifest.json"
        )
    )
    let manifest = try JSONDecoder().decode(AnimationManifest.self, from: data)
    let expected: Set<String> = [
        "idle", "left", "carrot", "jump", "flat", "question",
        "edge_reveal",
    ]
    guard
        manifest.format_version == 1,
        manifest.window_size == 640,
        Set(manifest.animations.keys).filter({ !$0.hasPrefix("packing_") }).subtracting(["reading", "sleep_entry", "sleep_body", "sleep_z", "sleep_tail", "snack"]) == expected,
        manifest.animations["idle"]?.frames.count == 49,
        [8, 15, 30, 37, 47].contains(manifest.animations["left"]?.frames.count ?? 0),
        manifest.animations["carrot"]?.frames.count == 19,
        manifest.animations["jump"]?.frames.count == 61,
        manifest.animations["flat"]?.frames.count == 96,
        manifest.animations["question"]?.frames.count == 25,
        manifest.animations["edge_reveal"]?.frames.count == 19
    else {
        throw NSError(
            domain: appBundleIdentifier,
            code: 21,
            userInfo: [NSLocalizedDescriptionKey: "Animation parity test failed."]
        )
    }
    for animation in manifest.animations.values {
        for frame in animation.frames {
            let url = resources.appendingPathComponent(frame.file)
            guard
                frame.duration_ms >= 20,
                frame.visible_bounds?.count == 4,
                (frame.visible_bounds?[0] ?? -1) >= 0,
                (frame.visible_bounds?[1] ?? -1) >= 0,
                (frame.visible_bounds?[2] ?? 641) <= 640,
                (frame.visible_bounds?[3] ?? 641) <= 640,
                FileManager.default.fileExists(atPath: url.path),
                NSImage(contentsOf: url) != nil
            else {
                throw NSError(
                    domain: appBundleIdentifier,
                    code: 22,
                    userInfo: [
                        NSLocalizedDescriptionKey: "Frame validation failed: \(frame.file)"
                    ]
                )
            }
        }
    }
    let edgeRevealGIF = resources.appendingPathComponent(
        "animations/edge-reveal.gif"
    )
    let edgeRevealHeader = (try? Data(contentsOf: edgeRevealGIF).prefix(6))
        .flatMap { String(data: $0, encoding: .ascii) }
    guard edgeRevealHeader?.hasPrefix("GIF") == true else {
        throw NSError(
            domain: appBundleIdentifier,
            code: 28,
            userInfo: [
                NSLocalizedDescriptionKey: "Edge reveal GIF is missing."
            ]
        )
    }
    guard
        FileManager.default.fileExists(
            atPath: resources.appendingPathComponent(
                "effects/sparkle.png"
            ).path
        ),
        FileManager.default.fileExists(
            atPath: resources.appendingPathComponent(
                "effects/firework.png"
            ).path
        )
    else {
        throw NSError(
            domain: appBundleIdentifier,
            code: 23,
            userInfo: [NSLocalizedDescriptionKey: "Celebration effects are missing."]
        )
    }
    for edge in DesktopEdge.allCases {
        let tailURL = resources.appendingPathComponent(
            "edge-tail/\(edge.rawValue).png"
        )
        guard
            FileManager.default.fileExists(atPath: tailURL.path),
            let image = NSImage(contentsOf: tailURL),
            image.size == NSSize(
                width: EdgeHidePolicy.tailWindowSize,
                height: EdgeHidePolicy.tailWindowSize
            )
        else {
            throw NSError(
                domain: appBundleIdentifier,
                code: 27,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Edge tail validation failed: \(edge.rawValue)"
                ]
            )
        }
    }
    print("macos_manifest_test=ok")
}

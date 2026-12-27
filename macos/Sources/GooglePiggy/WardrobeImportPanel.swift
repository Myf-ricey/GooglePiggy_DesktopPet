import AppKit
import UniformTypeIdentifiers

private final class WardrobeDropWell: NSView {
    var onDrop: ((URL) -> Void)?
    private var highlighted = false {
        didSet { if oldValue != highlighted { needsDisplay = true } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let tint = NSColor(srgbRed: 0.29, green: 0.39, blue: 0.31, alpha: 1)
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12)
        tint.withAlphaComponent(highlighted ? 0.15 : 0.055).setFill()
        border.fill()
        tint.withAlphaComponent(highlighted ? 1 : 0.52).setStroke()
        border.lineWidth = highlighted ? 1.5 : 1
        border.setLineDash([5, 5], count: 2, phase: 0)
        border.stroke()
    }

    private func file(from pasteboard: NSPasteboard) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              urls.count == 1 else { return nil }
        return urls.first
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlighted = file(from: sender.draggingPasteboard) != nil && sender.draggingSourceOperationMask.contains(.copy)
        return highlighted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { highlighted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlighted = false
        guard let url = file(from: sender.draggingPasteboard) else { return false }
        onDrop?(url)
        return true
    }
}

final class WardrobeImportPanel: NSObject {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 506, height: 315),
                        styleMask: [.titled], backing: .buffered, defer: false)
    var onFile: ((URL) throws -> Void)?
    private lazy var well = WardrobeDropWell(frame: NSRect(x: 24, y: 102, width: 458, height: 148))
    private var picker: NSOpenPanel?

    override init() {
        super.init()
        panel.title = "导入装扮"
        panel.isReleasedWhenClosed = false
        guard let root = panel.contentView else { return }
        let title = NSTextField(labelWithString: "拖入文件以导入装扮")
        title.alignment = .center
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 24, y: 266, width: 458, height: 21)
        root.addSubview(title)

        let browse = NSButton(title: "", target: self, action: #selector(browse))
        browse.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .regular))
        browse.imagePosition = .imageOnly
        browse.bezelStyle = .circular
        browse.setAccessibilityLabel("选择文件")
        browse.toolTip = "选择文件"
        browse.frame = NSRect(x: 204, y: 48, width: 50, height: 50)
        well.addSubview(browse)
        well.onDrop = { [weak self] url in self?.accept(url) }
        root.addSubview(well)

        let formats = NSTextField(wrappingLabelWithString: "单帧 PNG ≤ 5 MB · 静态 SVG ≤ 1 MB · 长边 ≤ 2048\nSVG 限路径和形状，无外链、脚本或样式表")
        formats.alignment = .center
        formats.font = .systemFont(ofSize: 11)
        formats.textColor = .secondaryLabelColor
        formats.frame = NSRect(x: 24, y: 54, width: 458, height: 34)
        root.addSubview(formats)

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 403, y: 15, width: 79, height: 29)
        root.addSubview(cancel)
    }

    func show(for parent: NSWindow, onClose: @escaping () -> Void) {
        parent.beginSheet(panel) { _ in onClose() }
    }

    @objc private func browse() {
        guard picker == nil else { return }
        let next = NSOpenPanel()
        next.title = "选择装扮文件"
        next.prompt = "导入"
        next.allowedContentTypes = [.png, .svg]
        next.canChooseDirectories = false
        next.allowsMultipleSelection = false
        picker = next
        next.beginSheetModal(for: panel) { [weak self] response in
            guard let self else { return }
            let url = self.picker?.url
            self.picker = nil
            if response == .OK, let url { self.accept(url) }
        }
    }

    private func accept(_ url: URL) {
        do {
            try onFile?(url)
            panel.sheetParent?.endSheet(panel, returnCode: .OK)
        } catch {
            NSAlert(error: error).beginSheetModal(for: panel)
        }
    }

    @objc private func cancel() { panel.sheetParent?.endSheet(panel, returnCode: .cancel) }
}

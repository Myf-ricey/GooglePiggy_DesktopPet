import AppKit
import ImageIO
import UniformTypeIdentifiers

enum WardrobeSlot: String, CaseIterable, Codable {
    case head, face, back

    var label: String {
        switch self {
        case .head: return "头部"
        case .face: return "脸部"
        case .back: return "背部"
        }
    }

    var size: NSSize {
        switch self {
        case .head: return NSSize(width: 88, height: 64)
        case .face: return NSSize(width: 92, height: 50)
        case .back: return NSSize(width: 102, height: 204)
        }
    }
}

struct WardrobePlacement: Codable, Equatable {
    var x = 0.0
    var y = 0.0
    var scale = 1.0
    var angle = 0.0

    var bounded: Self {
        let limits = [(-100.0)...100, (-100.0)...100, 0.35...2.20, (-180.0)...180]
        let safe = zip([x, y, scale, angle], limits).enumerated().map { index, pair in
            pair.0.isFinite ? min(pair.1.upperBound, max(pair.1.lowerBound, pair.0)) : (index == 2 ? 1 : 0)
        }
        return Self(x: safe[0], y: safe[1], scale: safe[2], angle: safe[3])
    }
}

struct WardrobeOutfit: Codable, Equatable {
    var worn: [WardrobeSlot: String] = [:]
    var placement: [String: WardrobePlacement] = [:]

    // Private preview builds allowed these accessories. Leave all other IDs
    // (including user imports and temporarily unavailable items) untouched.
    func removingRetiredItems() -> Self {
        let retired: Set<String> = ["pine-pack", "cloud-wing"]
        return Self(worn: worn.filter { !retired.contains($0.value) },
                    placement: placement.filter { !retired.contains($0.key) })
    }
}

/// Item-specific neutral fit in the same local coordinates as the user's adjustments.
struct WardrobeFit: Codable, Equatable {
    let width: Double
    let x: Double
    let y: Double
    let angle: Double
}

struct WardrobeItem: Codable, Equatable {
    let id: String
    let slot: WardrobeSlot
    let name: String
    let file: String
    var fit: WardrobeFit? = nil
    var baseAngle: Double { fit?.angle ?? (id == "back-longsword" ? -42 : 0) }
}

enum WardrobeImportError: LocalizedError {
    case format, dimensions, size, invalidSVG

    var errorDescription: String? {
        switch self {
        case .format: return "请选择单帧 PNG 或静态 SVG。"
        case .dimensions: return "配件的宽和高须在 1–2048 之间。"
        case .size: return "PNG 上限为 5 MB，SVG 上限为 1 MB。"
        case .invalidSVG: return "SVG 须为静态路径图，且不含外部资源、脚本或样式表。"
        }
    }
}

private final class WardrobeSVGValidator: NSObject, XMLParserDelegate {
    private let elements: Set<String> = [
        "svg", "g", "defs", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon",
        "linearGradient", "radialGradient", "stop", "clipPath", "title", "desc"
    ]
    private let attributes: Set<String> = [
        "xmlns", "version", "id", "viewBox", "width", "height", "preserveAspectRatio",
        "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "dx", "dy", "d", "points",
        "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap",
        "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "opacity",
        "transform", "gradientTransform", "gradientUnits", "spreadMethod", "fx", "fy", "fr",
        "offset", "stop-color", "stop-opacity", "clip-path", "clip-rule", "clipPathUnits", "role", "aria-labelledby"
    ]
    private var count = 0
    private var depth = 0

    static func accepts(_ data: Data) -> Bool {
        guard let string = String(data: data, encoding: .utf8),
              !string.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !string.localizedCaseInsensitiveContains("<!ENTITY"),
              !string.localizedCaseInsensitiveContains("<?xml-stylesheet") else { return false }
        let validator = WardrobeSVGValidator()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = validator
        return parser.parse() && validator.count > 0
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes values: [String: String]) {
        count += 1
        depth += 1
        guard (count != 1 || name == "svg"), elements.contains(name), count <= 2400, depth <= 48 else {
            parser.abortParsing()
            return
        }
        for (key, value) in values {
            let lower = value.lowercased()
            guard attributes.contains(key),
                  !lower.contains("javascript:"),
                  !lower.contains("data:"),
                  !lower.contains("var("),
                  (!lower.contains("url(") || value.range(of: #"^url\(#[A-Za-z_][A-Za-z0-9_.:-]*\)$"#,
                                                          options: .regularExpression) != nil),
                  (key != "xmlns" || value == "http://www.w3.org/2000/svg") else {
                parser.abortParsing()
                return
            }
        }
    }

    func parser(_ parser: XMLParser, didEndElement: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
    }
}

final class WardrobeOriginalPreview {
    private struct Frame: Decodable {
        let file: String
        let target: NSRect

        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            file = try values.decode(String.self)
            let x = try values.decode(Double.self)
            let y = try values.decode(Double.self)
            let width = try values.decode(Double.self)
            let height = try values.decode(Double.self)
            target = NSRect(x: x, y: y, width: width, height: height)
        }
    }

    private let source: CGImageSource?
    private let crops: [[Int]]
    private let directory: URL
    private let frames: [String: Frame]
    private let cache = NSCache<NSString, NSImage>()

    init(resource: URL) {
        let wardrobe = resource.appendingPathComponent("wardrobe", isDirectory: true)
        source = CGImageSourceCreateWithURL(wardrobe.appendingPathComponent("flat-source.gif") as CFURL, nil)
        let data = try? Data(contentsOf: wardrobe.appendingPathComponent("flat-source-crops.json"))
        crops = data.flatMap { try? JSONDecoder().decode([[Int]].self, from: $0) } ?? []
        directory = wardrobe.appendingPathComponent("preview", isDirectory: true)
        let listing = try? Data(contentsOf: directory.appendingPathComponent("frames.json"))
        frames = listing.flatMap { try? JSONDecoder().decode([String: Frame].self, from: $0) } ?? [:]
        cache.countLimit = 70
        cache.totalCostLimit = 34 * 1024 * 1024
    }

    func layer(file: String) -> WardrobePreviewLayer? {
        guard let frame = frames[file] else { return nil }
        let key = frame.file as NSString
        if let image = cache.object(forKey: key) { return WardrobePreviewLayer(file: file, image: image, target: frame.target) }
        guard let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(frame.file) as CFURL, nil),
              let pixels = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let image = NSImage(cgImage: pixels, size: NSSize(width: pixels.width, height: pixels.height))
        cache.setObject(image, forKey: key, cost: pixels.bytesPerRow * pixels.height)
        return WardrobePreviewLayer(file: file, image: image, target: frame.target)
    }

    func flatImage(index: Int) -> NSImage? {
        let key = "flat-\(index)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let source, crops.indices.contains(index), crops[index].count == 4,
              let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
        let crop = crops[index]
        let target = CGRect(x: crop[0], y: crop[1], width: crop[2] - crop[0], height: crop[3] - crop[1])
        guard let cropped = image.cropping(to: target) else { return nil }
        let result = NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
        cache.setObject(result, forKey: key, cost: cropped.bytesPerRow * cropped.height)
        return result
    }
}

struct WardrobeRig {
    private struct Manifest: Decodable {
        let frames: [String: [Double]]
        let foreground: [String: [[Int]]]
    }
    struct Attachment {
        let center: NSPoint
        let scale: Double
        let angle: Double
        let reflected: Bool
    }

    private static let fallback = [379.0, 441, 383, 494, 466, 474, 1, 0, 0]
    private let records: [String: [Double]]
    private let foreground: [String: NSBezierPath]

    init(resource: URL) {
        let data = try? Data(contentsOf: resource.appendingPathComponent("wardrobe/anchors.json"))
        let manifest = data.flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }
        records = manifest?.frames ?? [:]
        foreground = (manifest?.foreground ?? [:]).mapValues { spans in
            let path = NSBezierPath()
            for span in spans where span.count == 3 {
                path.appendRect(NSRect(x: span[0], y: span[1], width: span[2], height: 1))
            }
            return path
        }
    }

    var frameFiles: Dictionary<String, [Double]>.Keys { records.keys }

    func attachment(for slot: WardrobeSlot, frame: String) -> Attachment {
        let values = records[frame] ?? Self.fallback
        let v = values.count == 9 ? values : Self.fallback
        let index: Int
        switch slot {
        case .head: index = 0
        case .face: index = 2
        case .back: index = 4
        }
        return Attachment(center: NSPoint(x: v[index], y: v[index + 1]), scale: v[6], angle: v[7], reflected: v[8] != 0)
    }

    func path(over frame: String) -> NSBezierPath? { foreground[frame] }
}

struct WardrobePiece {
    let item: WardrobeItem
    let image: NSImage
    let center: NSPoint
    let size: NSSize
    let angle: Double
    let reflected: Bool

    var transform: NSAffineTransform {
        let t = NSAffineTransform()
        t.translateX(by: center.x, yBy: center.y)
        t.rotate(byDegrees: angle)
        if reflected { t.scaleX(by: -1, yBy: 1) }
        return t
    }
    var rect: NSRect { NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height) }

    func draw() {
        NSGraphicsContext.saveGraphicsState()
        transform.concat()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high])
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class WardrobeStore {
    private struct Library: Codable {
        var outfit = WardrobeOutfit()
        var imported: [WardrobeItem] = []
    }
    static let builtIn = [
        WardrobeItem(id: "cream-beanie", slot: .head, name: "奶油毛绒帽", file: "cream-beanie.svg"),
        WardrobeItem(id: "indigo-cap", slot: .head, name: "靛蓝鸭舌帽", file: "indigo-cap.svg"),
        WardrobeItem(id: "black-frames", slot: .face, name: "墨黑方框眼镜", file: "black-frames.svg"),
        WardrobeItem(id: "back-longsword", slot: .back, name: "松绿鞘长剑", file: "back-longsword.svg"),
    ]

    let rig: WardrobeRig
    private let catalogue: [WardrobeItem]
    private var library: Library
    private let resources: URL
    private let directory: URL
    private var images: [String: NSImage] = [:]
    var outfit: WardrobeOutfit { library.outfit }
    var isWearingAccessories: Bool { !outfit.worn.isEmpty }

    init(resource: URL, state: URL) {
        resources = resource.appendingPathComponent("wardrobe", isDirectory: true)
        let data = try? Data(contentsOf: resources.appendingPathComponent("collection/index.json"))
        let extras = data.flatMap { try? JSONDecoder().decode([WardrobeItem].self, from: $0) } ?? []
        var ids = Set(Self.builtIn.map(\.id))
        catalogue = Self.builtIn + extras.filter {
            !$0.id.isEmpty && !$0.id.contains("/") && $0.file == "collection/\($0.id).png"
                && ($0.fit?.width ?? 0) > 0 && ids.insert($0.id).inserted
        }
        directory = state.appendingPathComponent("wardrobe", isDirectory: true)
        rig = WardrobeRig(resource: resource)
        library = (try? Data(contentsOf: directory.appendingPathComponent("library.json")))
            .flatMap { try? JSONDecoder().decode(Library.self, from: $0) } ?? Library()
        library.imported = library.imported.filter {
            UUID(uuidString: $0.id) != nil && ["\($0.id).png", "\($0.id).svg"].contains($0.file)
        }
        let current = library.outfit.removingRetiredItems()
        if current != library.outfit {
            library.outfit = current
            // If the folder is read-only, still render the corrected outfit.
            // The next successful save will persist the cleanup.
            try? update(library)
        }
    }

    func items(in slot: WardrobeSlot) -> [WardrobeItem] {
        (catalogue + library.imported).filter { $0.slot == slot }
    }

    func image(for item: WardrobeItem) -> NSImage? {
        if let image = images[item.id] { return image }
        let base = catalogue.contains(where: { $0.id == item.id }) ? resources : directory
        let image = NSImage(contentsOf: base.appendingPathComponent(item.file))
        images[item.id] = image
        return image
    }

    private func update(_ next: Library) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: directory.appendingPathComponent("library.json"), options: .atomic)
        library = next
    }

    func apply(_ draft: WardrobeOutfit) throws {
        var next = library
        next.outfit = draft.removingRetiredItems()
        try update(next)
    }

    @discardableResult
    func importItem(from url: URL, slot: WardrobeSlot) throws -> WardrobeItem {
        let ext = url.pathExtension.lowercased()
        guard ext == "png" || ext == "svg" else { throw WardrobeImportError.format }
        let maxBytes = (ext == "svg" ? 1 : 5) * 1_000_000
        let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard fileSize > 0, fileSize <= maxBytes else { throw WardrobeImportError.size }
        let data = try Data(contentsOf: url)
        guard data.count <= maxBytes else { throw WardrobeImportError.size }
        if ext == "png" {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  CGImageSourceGetCount(source) == 1,
                  let dimensions = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = dimensions[kCGImagePropertyPixelWidth] as? Int,
                  let height = dimensions[kCGImagePropertyPixelHeight] as? Int else {
                throw WardrobeImportError.format
            }
            guard (1...2048).contains(width), (1...2048).contains(height) else { throw WardrobeImportError.dimensions }
        } else if !WardrobeSVGValidator.accepts(data) {
            throw WardrobeImportError.invalidSVG
        }
        guard let image = NSImage(data: data), image.isValid else { throw WardrobeImportError.format }
        guard ext == "png" || ((1...2048).contains(image.size.width) && (1...2048).contains(image.size.height)) else {
            throw WardrobeImportError.dimensions
        }
        let id = UUID().uuidString
        let name = String(url.deletingPathExtension().lastPathComponent.prefix(42))
        let item = WardrobeItem(id: id, slot: slot, name: name, file: "\(id).\(ext)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(item.file)
        try data.write(to: destination, options: .atomic)
        var next = library
        next.imported.append(item)
        do {
            try update(next)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        images[id] = image
        return item
    }

    func piece(in slot: WardrobeSlot, frame: String, outfit: WardrobeOutfit) -> WardrobePiece? {
        guard let id = outfit.worn[slot], let item = items(in: slot).first(where: { $0.id == id }),
              let image = image(for: item), image.size.width > 0, image.size.height > 0 else { return nil }
        let placement = (outfit.placement[id] ?? WardrobePlacement()).bounded
        let attachment = rig.attachment(for: slot, frame: frame)
        let limit = slot.size
        let fit = item.fit.map { $0.width / image.size.width }
            ?? min(limit.width / image.size.width, limit.height / image.size.height)
        let scale = fit * attachment.scale * placement.scale
        let direction = attachment.reflected ? -1.0 : 1.0
        let localX = placement.x + (item.fit?.x ?? 0)
        let localY = placement.y + (item.fit?.y ?? 0)
        let offset = physicsRotated(PhysicsVector(localX * attachment.scale * direction, localY * attachment.scale),
                                    by: attachment.angle * .pi / 180)
        return WardrobePiece(item: item, image: image,
                             center: NSPoint(x: attachment.center.x + offset.x, y: attachment.center.y + offset.y),
                             size: NSSize(width: image.size.width * scale, height: image.size.height * scale),
                             angle: attachment.angle + direction * (item.baseAngle + placement.angle),
                             reflected: attachment.reflected)
    }

    func outfitBounds() -> NSRect? { outfitBounds(for: outfit) }

    func outfitBounds(for selected: WardrobeOutfit, clip: String? = nil, includeMirror: Bool = true) -> NSRect? {
        guard !selected.worn.isEmpty else { return nil }
        let prefix = clip.map { "animations/\($0)/" }
        var bounds = NSRect.null
        for file in rig.frameFiles {
            if let prefix, !file.hasPrefix(prefix) { continue }
            for slot in selected.worn.keys {
                guard let piece = piece(in: slot, frame: file, outfit: selected) else { continue }
                let transform = piece.transform
                let rect = piece.rect
                let points = [NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY),
                              NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.maxX, y: rect.maxY)]
                    .map { transform.transform($0) }
                for point in points {
                    bounds = bounds.union(NSRect(x: point.x, y: point.y, width: 1, height: 1))
                }
            }
        }
        guard !bounds.isNull else { return nil }
        let mirrored = NSRect(x: 820 - bounds.maxX, y: bounds.minY, width: bounds.width, height: bounds.height)
        return (includeMirror ? bounds.union(mirrored) : bounds).insetBy(dx: -4, dy: -4)
    }

    func drawBehind(frame: String, outfit: WardrobeOutfit) {
        piece(in: .back, frame: frame, outfit: outfit)?.draw()
    }

    func drawInFront(frame: String, body: NSImage, outfit: WardrobeOutfit,
                     target: NSRect = NSRect(x: 0, y: 0, width: 640, height: 640),
                     interpolation: NSImageInterpolation = .none) {
        guard outfit.worn[.head] != nil || outfit.worn[.face] != nil else { return }
        piece(in: .head, frame: frame, outfit: outfit)?.draw()
        piece(in: .face, frame: frame, outfit: outfit)?.draw()
        if let path = rig.path(over: frame) {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            body.draw(in: target, from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true,
                      hints: [.interpolation: interpolation])
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

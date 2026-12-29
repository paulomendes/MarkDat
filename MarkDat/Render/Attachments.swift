import AppKit
import ImageIO

/// Loads images scaled down to display size and keeps a bounded number of them.
final class ImageStore {
    static let shared = ImageStore()
    static let didLoad = Notification.Name("ImageStoreDidLoad")

    private let cache = NSCache<NSURL, NSImage>()
    private var sizes: [URL: NSSize] = [:]
    private var loading: Set<URL> = [], failed: Set<URL> = []
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 100 << 20)
        return URLSession(configuration: c)
    }()

    private init() { cache.totalCostLimit = 48 << 20 }

    /// Natural size in points, once known.
    func size(_ url: URL) -> NSSize? { sizes[url] }
    func hasFailed(_ url: URL) -> Bool { failed.contains(url) }

    /// The image if it is in memory; otherwise starts loading it and posts `didLoad` with the URL.
    func image(_ url: URL) -> NSImage? {
        if let i = cache.object(forKey: url as NSURL) { return i }
        guard !loading.contains(url), !failed.contains(url) else { return nil }
        loading.insert(url)
        if url.isFileURL {
            DispatchQueue.global(qos: .userInitiated).async { self.finish(url, Self.decode(try? Data(contentsOf: url, options: .mappedIfSafe))) }
        } else {
            session.dataTask(with: url) { data, _, _ in self.finish(url, Self.decode(data)) }.resume()
        }
        return nil
    }

    /// Forgets failures so that images added since are found.
    func retry() { failed.removeAll() }

    private func finish(_ url: URL, _ result: (image: NSImage, natural: NSSize, bytes: Int)?) {
        DispatchQueue.main.async {
            self.loading.remove(url)
            if let result {
                self.sizes[url] = result.natural
                self.cache.setObject(result.image, forKey: url as NSURL, cost: result.bytes)
            } else { self.failed.insert(url) }
            NotificationCenter.default.post(name: Self.didLoad, object: url)
        }
    }

    private static func decode(_ data: Data?) -> (image: NSImage, natural: NSSize, bytes: Int)? {
        guard let data else { return nil }
        if let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? CGFloat, let h = props[kCGImagePropertyPixelHeight] as? CGFloat,
           let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(1600, max(w, h))] as CFDictionary) {
            let turned = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            let size = turned ? NSSize(width: h, height: w) : NSSize(width: w, height: h)
            return (NSImage(cgImage: cg, size: size), size, cg.bytesPerRow * cg.height)
        }
        // SVG and other formats that AppKit draws itself.
        guard let image = NSImage(data: data), image.size.width > 0 else { return nil }
        return (image, image.size, data.count)
    }
}

/// Draws an image, or its alternative text while it is missing.
final class ImageCell: NSTextAttachmentCell {
    let url: URL?, alt: String, width: CGFloat?
    init(url: URL?, alt: String, width: CGFloat?) {
        self.url = url; self.alt = alt; self.width = width
        super.init(textCell: "")
    }
    required init(coder: NSCoder) { fatalError("not archived") }

    private var label: NSAttributedString {
        NSAttributedString(string: "🖼 " + (alt.isEmpty ? url?.lastPathComponent ?? "image" : alt),
                           attributes: [.font: Theme.font(.init(size: 13, italic: true)), .foregroundColor: Theme.muted])
    }

    override func cellFrame(for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        if let url, let natural = ImageStore.shared.size(url) {
            let target = min(width ?? natural.width, max(40, line.width - 12))
            return NSRect(x: 0, y: 0, width: target, height: (target * natural.height / natural.width).rounded())
        }
        if let url, !ImageStore.shared.hasFailed(url) { _ = ImageStore.shared.image(url) }
        let s = label.size()
        return NSRect(x: 0, y: -5, width: min(s.width + 20, max(40, line.width - 12)), height: s.height + 8)
    }

    override func draw(withFrame frame: NSRect, in view: NSView?) {
        if let url, let image = ImageStore.shared.image(url) {
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            let box = frame.insetBy(dx: 1, dy: 1)
            Theme.darker.setFill()
            NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
            label.draw(in: box.insetBy(dx: 9, dy: 3))
        }
    }
    override func draw(withFrame frame: NSRect, in view: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) { draw(withFrame: frame, in: view) }
    override func wantsToTrackMouse() -> Bool { false }
}

/// A thematic break.
final class RuleCell: NSTextAttachmentCell {
    override func cellFrame(for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        NSRect(x: 0, y: 0, width: max(20, line.width - glyphPosition.x - 12), height: 12)
    }
    override func draw(withFrame f: NSRect, in view: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {
        Theme.selection.setFill()
        NSRect(x: f.minX, y: f.midY.rounded() - 1, width: f.width, height: 2).fill()
    }
    override func wantsToTrackMouse() -> Bool { false }
}

final class TaskCell: NSTextAttachmentCell {
    let checked: Bool
    init(checked: Bool) { self.checked = checked; super.init(textCell: "") }
    required init(coder: NSCoder) { fatalError("not archived") }
    private var side: CGFloat { (14 * Theme.zoom).rounded() }
    override func cellFrame(for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        NSRect(x: 0, y: -2, width: side, height: side)
    }
    override func draw(withFrame f: NSRect, in view: NSView?, characterIndex: Int, layoutManager: NSLayoutManager) {
        let box = NSBezierPath(roundedRect: f.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
        if checked {
            Theme.purple.setFill(); box.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: f.minX + f.width * 0.27, y: f.minY + f.height * 0.52))
            tick.line(to: NSPoint(x: f.minX + f.width * 0.43, y: f.minY + f.height * 0.68))
            tick.line(to: NSPoint(x: f.minX + f.width * 0.74, y: f.minY + f.height * 0.33))
            tick.lineWidth = 2; tick.lineCapStyle = .round
            Theme.background.setStroke(); tick.stroke()
        } else {
            Theme.comment.setStroke(); box.lineWidth = 1.5; box.stroke()
        }
    }
    override func wantsToTrackMouse() -> Bool { false }
}

extension NSAttributedString {
    static func attachment(_ cell: NSTextAttachmentCell) -> NSTextAttachment {
        let a = CellAttachment()
        a.attachmentCell = cell
        return a
    }
}

/// Equal when it shows the same thing, so re-rendering a block leaves its unchanged images alone.
private final class CellAttachment: NSTextAttachment {
    override func isEqual(_ other: Any?) -> Bool {
        guard let o = (other as? NSTextAttachment)?.attachmentCell else { return false }
        if let a = attachmentCell as? ImageCell, let b = o as? ImageCell { return a.url == b.url && a.alt == b.alt && a.width == b.width }
        if let a = attachmentCell as? TaskCell, let b = o as? TaskCell { return a.checked == b.checked }
        return attachmentCell is RuleCell && o is RuleCell
    }
    override var hash: Int { (attachmentCell as? ImageCell)?.url?.hashValue ?? 1 }
}

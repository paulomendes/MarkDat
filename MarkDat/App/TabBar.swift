import AppKit

protocol TabBarDelegate: AnyObject {
    func tabBarSelect(_ i: Int)
    func tabBarClose(_ i: Int)
    func tabBarMove(_ from: Int, to: Int)
    func tabBarNew()
    func tabBarMenu(_ i: Int) -> NSMenu?
}

/// Tabs in the style of Sublime Text 3: slanted, overlapping, with a dot in place of the
/// close button while a file has unsaved changes.
final class TabBar: NSView {
    static let height: CGFloat = 34
    struct Item: Equatable { var title: String, tooltip: String, isDirty: Bool }

    weak var delegate: TabBarDelegate?
    private(set) var items: [Item] = []
    private(set) var selected = 0

    private static let slant: CGFloat = 11, top: CGFloat = 5
    private var offset: CGFloat = 0
    private var hover: Int?, hoverClose = false
    private var drag: (index: Int, grab: CGFloat, x: CGFloat, moved: Bool)?
    private var pressedClose: Int?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func update(_ items: [Item], selected: Int) {
        let reveal = selected != self.selected || items.count != self.items.count
        guard items != self.items || selected != self.selected else { return }
        self.items = items
        self.selected = selected
        if reveal { scrollToSelected() }
        updateToolTips()
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    // MARK: Geometry

    private var tabWidth: CGFloat {
        guard !items.isEmpty else { return 0 }
        return min(200, max(96, (bounds.width - Self.slant - 24) / CGFloat(items.count)))
    }
    private func frame(_ i: Int) -> NSRect { NSRect(x: CGFloat(i) * tabWidth - offset, y: Self.top, width: tabWidth + Self.slant, height: bounds.height - Self.top) }
    private func closeRect(_ i: Int) -> NSRect { let f = frame(i); return NSRect(x: f.maxX - Self.slant - 24, y: f.midY - 8, width: 16, height: 16) }
    private func tab(at p: NSPoint) -> Int? {
        guard tabWidth > 0, p.y >= Self.top else { return nil }
        let i = Int(((p.x - Self.slant / 2 + offset) / tabWidth).rounded(.down))
        return items.indices.contains(i) ? i : nil
    }
    private var maxOffset: CGFloat { max(0, CGFloat(items.count) * tabWidth + Self.slant - bounds.width) }
    private func scrollToSelected() {
        let x = CGFloat(selected) * tabWidth
        offset = min(max(offset, x + tabWidth + Self.slant - bounds.width), x)
        offset = min(max(0, offset), maxOffset)
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); scrollToSelected(); updateToolTips(); needsDisplay = true }

    // MARK: Drawing

    private func path(_ f: NSRect) -> NSBezierPath {
        let s = Self.slant, b = NSBezierPath()
        b.move(to: NSPoint(x: f.minX, y: f.maxY))
        b.curve(to: NSPoint(x: f.minX + s, y: f.minY), controlPoint1: NSPoint(x: f.minX + s * 0.55, y: f.maxY), controlPoint2: NSPoint(x: f.minX + s * 0.45, y: f.minY))
        b.line(to: NSPoint(x: f.maxX - s, y: f.minY))
        b.curve(to: NSPoint(x: f.maxX, y: f.maxY), controlPoint1: NSPoint(x: f.maxX - s * 0.45, y: f.minY), controlPoint2: NSPoint(x: f.maxX - s * 0.55, y: f.maxY))
        return b
    }

    override func draw(_ dirty: NSRect) {
        Theme.chrome.setFill()
        bounds.fill()
        // Later tabs sit under earlier ones; the selected tab is on top.
        for i in items.indices.reversed() where i != selected && drag?.index != i { drawTab(i) }
        if items.indices.contains(selected), drag?.index != selected { drawTab(selected) }
        if let d = drag, items.indices.contains(d.index) { drawTab(d.index) }
    }

    private func drawTab(_ i: Int) {
        var f = frame(i)
        if let d = drag, d.index == i, d.moved { f.origin.x = min(max(d.x - d.grab, -offset), CGFloat(items.count - 1) * tabWidth - offset) }
        guard f.intersects(bounds) else { return }
        let on = i == selected
        let p = path(f)
        (on ? Theme.background : hover == i ? Theme.selection.withAlphaComponent(1) : Theme.darker).setFill()
        p.fill()
        (on ? Theme.selection : Theme.chrome).setStroke()
        p.lineWidth = 1
        p.stroke()

        let c = NSRect(x: f.maxX - Self.slant - 24, y: f.midY - 8, width: 16, height: 16)
        let overClose = hover == i && hoverClose
        if items[i].isDirty && !overClose {
            (on ? Theme.foreground : Theme.muted).setFill()
            NSBezierPath(ovalIn: c.insetBy(dx: 4, dy: 4)).fill()
        } else if on || hover == i {
            if overClose { Theme.comment.setFill(); NSBezierPath(roundedRect: c, xRadius: 3, yRadius: 3).fill() }
            let x = NSBezierPath(), r = c.insetBy(dx: 4.5, dy: 4.5)
            x.move(to: r.origin); x.line(to: NSPoint(x: r.maxX, y: r.maxY))
            x.move(to: NSPoint(x: r.maxX, y: r.minY)); x.line(to: NSPoint(x: r.minX, y: r.maxY))
            x.lineWidth = 1.3
            (overClose ? Theme.foreground : Theme.muted).setStroke()
            x.stroke()
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let title = NSAttributedString(string: items[i].title, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: on ? Theme.foreground : Theme.muted, .paragraphStyle: style])
        let x = f.minX + Self.slant + 7
        title.draw(with: NSRect(x: x, y: f.midY - 8, width: max(0, c.minX - 5 - x), height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    private func track(_ p: NSPoint?) {
        let h = p.flatMap(tab(at:)), c = h.map { closeRect($0).insetBy(dx: -2, dy: -2).contains(p!) } ?? false
        if h != hover || c != hoverClose { hover = h; hoverClose = c; needsDisplay = true }
    }
    override func mouseMoved(with e: NSEvent) { track(convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { track(nil) }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let i = tab(at: p) else {
            if e.clickCount == 2 { delegate?.tabBarNew() }
            return
        }
        if closeRect(i).insetBy(dx: -2, dy: -2).contains(p) { pressedClose = i; return }
        if i != selected { delegate?.tabBarSelect(i) }
        drag = (i, p.x - frame(i).minX, p.x, false)
    }
    override func mouseDragged(with e: NSEvent) {
        guard var d = drag else { return }
        let x = convert(e.locationInWindow, from: nil).x
        if !d.moved, abs(x - d.x) < 4 { return }
        d.moved = true
        d.x = x
        let to = min(max(0, Int(((x - d.grab + offset) / tabWidth).rounded())), items.count - 1)
        if to != d.index { let from = d.index; d.index = to; drag = d; delegate?.tabBarMove(from, to: to) }
        drag = d
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let i = pressedClose, items.indices.contains(i), closeRect(i).insetBy(dx: -2, dy: -2).contains(p) { delegate?.tabBarClose(i) }
        pressedClose = nil
        drag = nil
        track(p)
        needsDisplay = true
    }
    override func otherMouseUp(with e: NSEvent) {
        if e.buttonNumber == 2, let i = tab(at: convert(e.locationInWindow, from: nil)) { delegate?.tabBarClose(i) }
    }
    override func menu(for e: NSEvent) -> NSMenu? { tab(at: convert(e.locationInWindow, from: nil)).flatMap { delegate?.tabBarMenu($0) } }
    override func scrollWheel(with e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        offset = min(max(0, offset - d), maxOffset)
        updateToolTips()
        needsDisplay = true
    }

    private func updateToolTips() {
        removeAllToolTips()
        for i in items.indices where frame(i).intersects(bounds) { addToolTip(frame(i), owner: self, userData: nil) }
    }
    @objc func view(_ v: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String {
        tab(at: point).map { items[$0].tooltip } ?? ""
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
    override func accessibilityLabel() -> String? { "Open files" }
    override func accessibilityChildren() -> [Any]? {
        items.enumerated().map { i, item in
            let e = TabElement()
            e.press = { [weak self] in self?.delegate?.tabBarSelect(i) }
            e.setAccessibilityRole(.radioButton)
            e.setAccessibilitySubrole(.tabButtonSubrole)
            e.setAccessibilityLabel(item.title + (item.isDirty ? ", unsaved" : ""))
            e.setAccessibilityValue(i == selected ? 1 : 0)
            e.setAccessibilityParent(self)
            let f = frame(i)
            e.setAccessibilityFrameInParentSpace(NSRect(x: f.minX, y: 0, width: f.width, height: f.height))
            return e
        }
    }
    private final class TabElement: NSAccessibilityElement {
        var press: (() -> Void)?
        override func accessibilityPerformPress() -> Bool { press?(); return true }
    }
}

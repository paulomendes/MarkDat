import AppKit

/// Formatting buttons above the formatted pane.
final class FormatBar: NSView {
    static let height: CGFloat = 36
    var onCommand: ((RichEditor.Command) -> Void)?
    var onLink: ((NSView) -> Void)?
    var onImage: ((NSView) -> Void)?

    private let styles = NSPopUpButton(frame: .zero, pullsDown: false)
    private var toggles: [(button: BarButton, isOn: (State) -> Bool)] = []
    private let stack = NSStackView()

    struct State: Equatable {
        var bold = false, italic = false, strike = false, code = false, link = false
        var heading = 0, bullets = false, numbers = false, tasks = false, quote = false, codeBlock = false
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        styles.isBordered = false
        styles.font = .systemFont(ofSize: 12, weight: .medium)
        styles.addItems(withTitles: ["Paragraph", "Heading 1", "Heading 2", "Heading 3", "Heading 4", "Heading 5", "Heading 6"])
        styles.target = self
        styles.action = #selector(pickStyle)
        styles.refusesFirstResponder = true
        styles.setAccessibilityLabel("Text style")
        styles.widthAnchor.constraint(equalToConstant: 104).isActive = true
        let views: [NSView] = [
            styles, gap(),
            button("bold", "Bold (⌘B)", .bold) { $0.bold }, button("italic", "Italic (⌘I)", .italic) { $0.italic },
            button("strikethrough", "Strikethrough (⇧⌘X)", .strike) { $0.strike }, button("chevron.left.forwardslash.chevron.right", "Inline code (⌘E)", .code) { $0.code }, gap(),
            button("list.bullet", "Bulleted list (⇧⌘8)", .bullets) { $0.bullets }, button("list.number", "Numbered list (⇧⌘7)", .numbers) { $0.numbers },
            button("checklist", "Task list (⇧⌘9)", .tasks) { $0.tasks }, gap(),
            button("text.quote", "Quote (⇧⌘.)", .quote) { $0.quote }, button("curlybraces", "Code block (⇧⌘C)", .codeBlock) { $0.codeBlock }, gap(),
            button("link", "Link (⌘K)", { [weak self] b in self?.onLink?(b) }) { $0.link },
            button("photo", "Image (⇧⌘I)", { [weak self] b in self?.onImage?(b) }) { _ in false },
            button("tablecells", "Table", .table) { _ in false }, button("minus", "Horizontal line", .rule) { _ in false },
        ]
        views.forEach(stack.addArrangedSubview)
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        stack.setHuggingPriority(.required, for: .horizontal)
        // In a narrow pane the last buttons go first; every one has a menu item too.
        for (i, v) in views.enumerated() { stack.setVisibilityPriority(NSStackView.VisibilityPriority(Float(900 - i)), for: v) }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Formatting")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Full strength while the formatted pane has the caret, dimmed otherwise.
    var isActive = false { didSet { if isActive != oldValue { NSAnimationContext.runAnimationGroup { $0.duration = 0.12; stack.animator().alphaValue = isActive ? 1 : 0.4 } } } }

    var state = State() {
        didSet {
            guard state != oldValue else { return }
            for t in toggles { t.button.isOn = t.isOn(state) }
            styles.selectItem(at: state.heading)
        }
    }

    @objc private func pickStyle() {
        let n = styles.indexOfSelectedItem
        guard n != state.heading else { return }
        onCommand?(n == 0 ? .paragraph : .heading(n))
    }

    private func gap() -> NSView {
        let v = NSBox()
        v.boxType = .custom
        v.borderWidth = 0
        v.fillColor = Theme.selection
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return v
    }
    private func button(_ symbol: String, _ help: String, _ c: RichEditor.Command, _ isOn: @escaping (State) -> Bool) -> NSView {
        button(symbol, help, { [weak self] _ in self?.onCommand?(c) }, isOn)
    }
    private func button(_ symbol: String, _ help: String, _ action: @escaping (NSView) -> Void, _ isOn: @escaping (State) -> Bool) -> NSView {
        let b = BarButton(symbol: symbol, help: help, action: action)
        toggles.append((b, isOn))
        return b
    }

    override func draw(_ dirty: NSRect) {
        Theme.darker.setFill()
        bounds.fill()
    }
}

private final class BarButton: NSButton {
    private let handler: (NSView) -> Void
    private var hover = false { didSet { needsDisplay = true } }
    var isOn = false { didSet { contentTintColor = isOn ? Theme.purple : Theme.foreground; setAccessibilityValue(isOn ? 1 : 0); needsDisplay = true } }

    init(symbol: String, help: String, action handler: @escaping (NSView) -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = Theme.foreground
        toolTip = help
        setAccessibilityLabel(help.components(separatedBy: " (")[0])
        refusesFirstResponder = true
        target = self
        self.action = #selector(press)
        widthAnchor.constraint(equalToConstant: 28).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    @objc private func press() { handler(self) }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    override func draw(_ dirty: NSRect) {
        if isOn || hover {
            Theme.selection.withAlphaComponent(isOn ? 1 : 0.6).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
        super.draw(dirty)
    }
}

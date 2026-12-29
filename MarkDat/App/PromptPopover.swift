import AppKit

/// A small popover that asks for an address and, optionally, a second line of text.
final class PromptPopover: NSPopover, NSPopoverDelegate {
    var onDone: ((String, String) -> Void)?
    /// The extra button; gets the second field's text.
    var onButton: ((String) -> Void)?
    var onClose: (() -> Void)?
    private let first = NSTextField(), second = NSTextField()
    private var finish: (() -> Void)?
    private var retained: PromptPopover?

    init(title: String, placeholder: String, value: String, extra: String?, button: String?) {
        super.init()
        behavior = .transient
        appearance = NSAppearance(named: .darkAqua)
        delegate = self
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        first.placeholderString = placeholder
        first.stringValue = value
        first.setAccessibilityLabel(title + " address")
        second.placeholderString = extra
        second.setAccessibilityLabel(extra)
        let done = NSButton(title: "Done", target: self, action: #selector(accept))
        done.keyEquivalent = "\r"
        var buttons: [NSView] = [NSView(), done]
        if let button { buttons.insert(NSButton(title: button, target: self, action: #selector(other)), at: 0) }
        let row = NSStackView(views: buttons)
        let stack = NSStackView(views: [label, first] + (extra != nil ? [second] : []) + [row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        for v in [first, second, row] where v.superview != nil { v.widthAnchor.constraint(equalToConstant: 280).isActive = true }
        contentViewController = NSViewController()
        contentViewController!.view = stack
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func show(relativeTo r: NSRect, of v: NSView, preferredEdge e: NSRectEdge) {
        retained = self
        super.show(relativeTo: r, of: v, preferredEdge: e)
        contentViewController?.view.window?.makeFirstResponder(first)
    }

    @objc private func accept() {
        let a = first.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), b = second.stringValue
        finish = { [onDone] in onDone?(a, b) }
        close()
    }
    @objc private func other() {
        let b = second.stringValue
        finish = { [onButton] in onButton?(b) }
        close()
    }
    func popoverWillClose(_ n: Notification) {
        // The caret goes back to the text before the text changes, and neither waits for the fade.
        onClose?()
        finish?()
        finish = nil
    }
    func popoverDidClose(_ n: Notification) { retained = nil }
}

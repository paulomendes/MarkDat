import AppKit

extension NSPasteboard.PasteboardType {
    /// Markdown copied from the formatted pane, so pasting it back keeps the formatting.
    static let markdownSource = NSPasteboard.PasteboardType("com.paulomendes.markdat.markdown")
}

/// What both text panes share: Dracula colors, TextKit 1 with layout on demand, and no text substitutions.
class PaneTextView: NSTextView {
    /// Called with files dropped on the pane.
    var onDropFiles: (([URL], Int) -> Void)?

    override required init(frame: NSRect, textContainer: NSTextContainer?) { super.init(frame: frame, textContainer: textContainer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    static func make<T: PaneTextView>(_ type: T.Type, inset: NSSize) -> (scroll: NSScrollView, text: T) {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.widthTracksTextView = true
        let t = T(frame: NSRect(x: 0, y: 0, width: 400, height: 400), textContainer: container)
        t.isVerticallyResizable = true
        t.autoresizingMask = [.width]
        t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        t.textContainerInset = inset
        t.backgroundColor = Theme.background
        t.insertionPointColor = Theme.foreground
        t.selectedTextAttributes = [.backgroundColor: Theme.selection]
        t.allowsUndo = false
        t.usesFindBar = true
        t.isIncrementalSearchingEnabled = true
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        t.isAutomaticTextReplacementEnabled = false
        t.isAutomaticSpellingCorrectionEnabled = false
        t.isAutomaticLinkDetectionEnabled = false
        t.isAutomaticDataDetectionEnabled = false
        t.isContinuousSpellCheckingEnabled = false
        t.smartInsertDeleteEnabled = false
        t.importsGraphics = false
        let s = NSScrollView()
        s.documentView = t
        s.hasVerticalScroller = true
        s.drawsBackground = true
        s.backgroundColor = Theme.background
        s.scrollerKnobStyle = .light
        return (s, t)
    }

    /// Keeps only the visible text drawn, rather than a tall area above and below it.
    override func prepareContent(in rect: NSRect) { super.prepareContent(in: visibleRect) }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.fileURL, .string, .markdownSource] }
    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { files(info).isEmpty ? super.draggingEntered(info) : .copy }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation { files(info).isEmpty ? super.draggingUpdated(info) : .copy }
    override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool { !files(info).isEmpty || super.prepareForDragOperation(info) }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let urls = files(info)
        guard !urls.isEmpty else { return super.performDragOperation(info) }
        onDropFiles?(urls, characterIndexForInsertion(at: convert(info.draggingLocation, from: nil)))
        return true
    }
}

/// The Markdown source, on the left.
final class SourceTextView: PaneTextView {
    var onTab: ((_ inward: Bool) -> Bool)?

    /// Whether the text holds an accent or input method text still being put together.
    private(set) var isComposing = false
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        isComposing = hasMarkedText()
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        isComposing = hasMarkedText()
    }
    override func unmarkText() { super.unmarkText(); isComposing = hasMarkedText() }

    override func insertTab(_ sender: Any?) { if onTab?(true) != true { insertText("    ", replacementRange: selectedRange()) } }
    override func insertBacktab(_ sender: Any?) { _ = onTab?(false) }

    /// Return continues a list or quote; on an item with no text it ends it.
    override func insertNewline(_ sender: Any?) {
        let ns = string as NSString, sel = selectedRange()
        let line = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: sel.location - line.location))
        guard sel.length == 0, let m = Self.marker.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) else { return super.insertNewline(sender) }
        let b = before as NSString
        let rest = ns.substring(with: NSRange(location: sel.location, length: line.upperBound - sel.location)).trimmingCharacters(in: .whitespacesAndNewlines)
        if m.range.length == b.length, rest.isEmpty {
            insertText("", replacementRange: NSRange(location: line.location, length: b.length))
            return
        }
        var next = b.substring(with: m.range)
        if m.range(at: 1).location != NSNotFound, let n = Int(b.substring(with: m.range(at: 1))) {
            next = (next as NSString).replacingCharacters(in: m.range(at: 1), with: String(n + 1))
        }
        next = next.replacingOccurrences(of: "[x]", with: "[ ]").replacingOccurrences(of: "[X]", with: "[ ]")
        insertText("\n" + next, replacementRange: sel)
    }
    private static let marker = try! NSRegularExpression(pattern: "^\\s*(?:(?:[-*+]|(\\d{1,9})[.)])\\s+(?:\\[[ xX]\\]\\s+)?|(?:>\\s?)+)")
}

/// What the formatted pane asks for. It never changes its own text: each action becomes an edit of the source.
protocol FormattedTextViewOwner: AnyObject {
    func formattedReplace(_ range: NSRange, with string: String)
    func formattedNewline(soft: Bool)
    func formattedDelete(forward: Bool)
    func formattedTab(forward: Bool)
    func formattedMarkdown(_ range: NSRange) -> String?
    func formattedToggleTask(at index: Int)
    func formattedOpen(link: String)
    func formattedWillCompose()
}

final class FormattedTextView: PaneTextView {
    weak var owner: FormattedTextViewOwner?
    private var composing = false

    // MARK: Text input

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if hasMarkedText() {
            finishComposing(with: s)
            return
        }
        owner?.formattedReplace(replacementRange.location == NSNotFound ? selectedRange() : replacementRange, with: s)
    }

    /// Accents and input methods show their provisional text here; only the result reaches the source.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if !hasMarkedText() {
            if replacementRange.location != NSNotFound, replacementRange.length > 0 { owner?.formattedReplace(replacementRange, with: "") }
            else if self.selectedRange().length > 0 { owner?.formattedReplace(self.selectedRange(), with: "") }
            owner?.formattedWillCompose()
        }
        composing = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: NSRange(location: NSNotFound, length: 0))
        composing = hasMarkedText()
    }

    override func unmarkText() {
        guard hasMarkedText(), let s = textStorage?.attributedSubstring(from: markedRange()).string else { return super.unmarkText() }
        finishComposing(with: s)
    }

    private func finishComposing(with s: String) {
        let at = markedRange().location
        composing = true
        super.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
        composing = false
        if !s.isEmpty { owner?.formattedReplace(NSRange(location: at, length: 0), with: s) }
    }

    var isComposing: Bool { composing }

    /// Every other change AppKit wants to make: word deletion, cut, find and replace, dragged text.
    override func shouldChangeText(inRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
        if composing { return true }
        guard let replacementStrings else { return false }
        for (r, s) in zip(ranges, replacementStrings).reversed() { owner?.formattedReplace(r.rangeValue, with: s) }
        return false
    }

    override func insertNewline(_ sender: Any?) { owner?.formattedNewline(soft: false) }
    override func insertLineBreak(_ sender: Any?) { owner?.formattedNewline(soft: true) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { owner?.formattedNewline(soft: true) }
    override func insertTab(_ sender: Any?) { owner?.formattedTab(forward: true) }
    override func insertBacktab(_ sender: Any?) { owner?.formattedTab(forward: false) }
    override func deleteBackward(_ sender: Any?) { owner?.formattedDelete(forward: false) }
    override func deleteForward(_ sender: Any?) { owner?.formattedDelete(forward: true) }
    override func keyDown(with e: NSEvent) {
        // Shift-Return arrives as a plain newline command.
        if e.keyCode == 36, e.modifierFlags.contains(.shift), !hasMarkedText() { owner?.formattedNewline(soft: true) } else { super.keyDown(with: e) }
    }

    // MARK: Pasteboard

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.markdownSource, .rtf, .string] }
    override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .markdownSource else { return super.writeSelection(to: board, type: type) }
        return owner?.formattedMarkdown(selectedRange()).map { board.setString($0, forType: type) } ?? false
    }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.markdownSource, .string] }
    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let s = board.string(forType: .markdownSource) ?? board.string(forType: .string) else { return false }
        owner?.formattedReplace(selectedRange(), with: s)
        return true
    }
    override func paste(_ sender: Any?) { _ = readSelection(from: .general, type: .string) }
    override func pasteAsPlainText(_ sender: Any?) {
        if let s = NSPasteboard.general.string(forType: .string) { owner?.formattedReplace(selectedRange(), with: s) }
    }
    override func cut(_ sender: Any?) {
        guard selectedRange().length > 0 else { return }
        copy(sender)
        owner?.formattedReplace(selectedRange(), with: "")
    }

    // MARK: Mouse

    private func index(at e: NSEvent) -> Int? {
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        var p = convert(e.locationInWindow, from: nil)
        p.x -= textContainerOrigin.x; p.y -= textContainerOrigin.y
        let g = layoutManager.glyphIndex(for: p, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: textContainer).insetBy(dx: -3, dy: -3).contains(p) else { return nil }
        return layoutManager.characterIndexForGlyph(at: g)
    }

    override func mouseDown(with e: NSEvent) {
        if let i = index(at: e), let storage = textStorage {
            if storage.attribute(.markdownTask, at: i, effectiveRange: nil) != nil { owner?.formattedToggleTask(at: i); return }
            if e.modifierFlags.contains(.command), let link = storage.attribute(.markdownLink, at: i, effectiveRange: nil) as? String { owner?.formattedOpen(link: link); return }
        }
        super.mouseDown(with: e)
    }
}

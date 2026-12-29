import AppKit

/// Shows one document in the two panes and keeps them in step.
final class EditorController: NSViewController {
    let source: SourceTextView, formatted: FormattedTextView
    let bar = FormatBar(frame: .zero)
    private let sourceScroll: NSScrollView, formattedScroll: NSScrollView
    private let split = NSSplitView()
    private let pathLabel = NSTextField(labelWithString: ""), statusLabel = NSTextField(labelWithString: ""), countLabel = NSTextField(labelWithString: "")

    private(set) var tab: Tab?
    /// Called after every change to the text.
    var onEdit: (() -> Void)?
    var onOpen: ((URL) -> Void)?

    /// Set while this class changes a pane itself, so the change is not taken for typing.
    private var isApplying = false
    /// The exact place in the source the formatted caret stands for, while it stays put. Two source
    /// positions can look the same, for example just inside and just outside bold text.
    private var exact: (rendered: Int, source: Int, typing: [InlineRuns.Style]?)?
    private var composingFrom: (rendered: Int, source: Int, typing: [InlineRuns.Style]?)?

    private var doc: MarkdownDocument? { tab?.document }
    private var editor: RichEditor? { doc.map(RichEditor.init) }

    init() {
        (sourceScroll, source) = PaneTextView.make(SourceTextView.self, inset: NSSize(width: 14, height: 14))
        (formattedScroll, formatted) = PaneTextView.make(FormattedTextView.self, inset: NSSize(width: 22, height: 18))
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Views

    override func loadView() {
        source.isRichText = false
        source.setAccessibilityLabel("Markdown source")
        formatted.isRichText = true
        formatted.setAccessibilityLabel("Formatted text")
        formatted.owner = self
        source.delegate = self
        formatted.delegate = self
        source.textStorage?.delegate = self
        source.onTab = { [weak self] in self?.tabInSource(inward: $0) ?? false }
        source.onDropFiles = { [weak self] in self?.drop($0, at: $1, formatted: false) }
        formatted.onDropFiles = { [weak self] in self?.drop($0, at: $1, formatted: true) }

        let header = Strip(height: FormatBar.height)
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = Theme.muted
        pathLabel.lineBreakMode = .byTruncatingHead
        header.add(pathLabel, leading: 16, trailing: 10)
        bar.heightAnchor.constraint(equalToConstant: FormatBar.height).isActive = true
        bar.onCommand = { [weak self] in self?.perform($0) }

        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.autosaveName = "EditorSplit"
        split.addArrangedSubview(column(header, sourceScroll))
        split.addArrangedSubview(column(bar, formattedScroll))

        let status = Strip(height: 22)
        for l in [statusLabel, countLabel] { l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); l.textColor = Theme.muted }
        status.add(statusLabel, leading: 14, trailing: nil)
        status.add(countLabel, leading: nil, trailing: 14)

        let root = NSStackView(views: [split, status])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        for v in [split, status] { v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        view = root

        let center = NotificationCenter.default
        for s in [sourceScroll, formattedScroll] {
            s.contentView.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: s.contentView)
        }
        center.addObserver(self, selector: #selector(imageLoaded), name: ImageStore.didLoad, object: nil)
    }

    private func column(_ top: NSView, _ scroll: NSView) -> NSView {
        let s = NSStackView(views: [top, scroll])
        s.orientation = .vertical
        s.spacing = 0
        s.alignment = .leading
        for v in [top, scroll] { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        return s
    }

    /// A solid strip of window chrome.
    private final class Strip: NSView {
        init(height: CGFloat) { super.init(frame: .zero); heightAnchor.constraint(equalToConstant: height).isActive = true }
        required init?(coder: NSCoder) { fatalError("not used") }
        override func draw(_ r: NSRect) { Theme.darker.setFill(); bounds.fill() }
        func add(_ v: NSView, leading: CGFloat?, trailing: CGFloat?) {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
            if let leading { v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading).isActive = true }
            if let trailing {
                (leading == nil ? v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailing) : v.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -trailing)).isActive = true
            }
        }
    }

    // MARK: Documents

    /// Copies the caret and scroll position to the current tab.
    func rememberPosition() {
        guard let tab else { return }
        tab.selection = source.selectedRange()
        tab.scroll = sourceScroll.contentView.bounds.minY
    }

    func show(_ new: Tab) {
        if tab !== new { rememberPosition(); tab?.document.releaseMemory() }
        tab = new
        reload(selection: new.selection, scroll: new.scroll)
    }

    /// Fills both panes from the document.
    func reload(selection: NSRange, scroll: CGFloat?) {
        guard let doc, let sourceText = source.textStorage, let formattedText = formatted.textStorage else { return }
        isApplying = true
        doc.resetColors()
        exact = nil
        source.font = Theme.source
        source.textColor = Theme.foreground
        source.typingAttributes = Self.sourceAttributes
        sourceText.setAttributedString(NSAttributedString(string: doc.text as String, attributes: Self.sourceAttributes))
        formattedText.setAttributedString(doc.renderAll())
        let length = doc.text.length
        let caret = NSRange(location: min(selection.location, length), length: min(selection.length, max(0, length - selection.location)))
        source.setSelectedRange(caret)
        formatted.setSelectedRange(NSRange(location: editor?.rendered(caret.location) ?? 0, length: 0))
        isApplying = false
        if let scroll {
            source.layoutManager?.ensureLayout(forBoundingRect: NSRect(x: 0, y: scroll, width: 10, height: sourceScroll.bounds.height), in: source.textContainer!)
            sourceScroll.contentView.scroll(to: NSPoint(x: 0, y: scroll))
            sourceScroll.reflectScrolledClipView(sourceScroll.contentView)
            follow(sourceScroll)
        } else { source.scrollRangeToVisible(caret); follow(sourceScroll) }
        colorVisibleSource()
        refresh()
    }

    static var sourceAttributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.2
        return [.font: Theme.source, .foregroundColor: Theme.foreground, .paragraphStyle: p]
    }

    func updatePath() {
        pathLabel.stringValue = tab?.url.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Not saved yet"
    }

    // MARK: Changing text

    /// Changes the source and shows the result in both panes.
    private func change(_ range: NSRange, _ string: String, record: Bool = true) {
        guard let doc else { return }
        if record { doc.undo.record(range, old: doc.text.substring(with: range), new: string) }
        let was = isApplying
        isApplying = true
        source.textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: string, attributes: Self.sourceAttributes))
        for p in doc.edit(range, with: string) { formatted.textStorage?.apply(p) }
        isApplying = was
    }

    private func apply(_ o: RichEditor.Outcome?, inFormatted: Bool = true) {
        guard let o, let doc else { return }
        if o.edits.count > 1 { doc.undo.grouped { for e in o.edits { change(e.range, e.text) } } }
        else { for e in o.edits { change(e.range, e.text) } }
        select(o.selection, typing: o.typing, inFormatted: inFormatted)
        if !o.edits.isEmpty { edited() } else { refresh() }
    }

    /// Selects a source range in both panes.
    private func select(_ s: Range<Int>, typing: [InlineRuns.Style]? = nil, inFormatted: Bool) {
        guard let editor else { return }
        isApplying = true
        let a = editor.rendered(s.lowerBound), b = s.isEmpty ? a : editor.rendered(s.upperBound)
        formatted.setSelectedRange(NSRange(location: a, length: max(0, b - a)))
        exact = s.isEmpty ? (a, s.lowerBound, typing) : nil
        source.setSelectedRange(NSRange(s))
        isApplying = false
        reveal()
    }

    /// Brings the caret into view in both panes, without either one pulling the other along.
    private func reveal() {
        let was = isFollowing
        isFollowing = true
        source.scrollRangeToVisible(source.selectedRange())
        formatted.scrollRangeToVisible(formatted.selectedRange())
        isFollowing = was
    }

    private func edited() {
        colorVisibleSource()
        refresh()
        onEdit?()
    }

    func undo() { replay(doc?.undo.undo()) }
    func redo() { replay(doc?.undo.redo()) }
    private func replay(_ entries: [EditHistory.Entry]?) {
        guard let entries, let last = entries.last else { return NSSound.beep() }
        for e in entries { change(e.range, e.new, record: false) }
        let end = last.range.location + (last.new as NSString).length
        select(end..<end, inFormatted: isFormattedFocused)
        edited()
    }

    // MARK: Commands

    var isFormattedFocused: Bool { formatted.window?.firstResponder === formatted }

    private var formattedSelection: RichEditor.Selection? {
        let r = formatted.selectedRange()
        if r.length == 0, let e = exact, e.rendered == r.location { return editor?.select(rendered: r, caret: e.source, typing: e.typing) }
        return editor?.select(rendered: r)
    }
    private var currentSelection: RichEditor.Selection? { source.window?.firstResponder === source ? editor?.select(source: source.selectedRange()) : formattedSelection }

    func perform(_ command: RichEditor.Command) {
        guard let editor, let sel = currentSelection else { return }
        doc?.undo.breakTyping()
        let inSource = source.window?.firstResponder === source
        guard let o = editor.perform(command, at: sel) else { return NSSound.beep() }
        if inSource, o.edits.isEmpty, let style = o.typing?.last {
            // Nothing selected in the source: write the delimiters and put the caret between them.
            let here = editor.styles(at: sel.a, in: sel.first)
            guard (o.typing?.count ?? 0) > here.count else { return }
            let at = source.selectedRange().location + style.open.utf16.count
            change(source.selectedRange(), style.open + style.close)
            isApplying = true
            source.setSelectedRange(NSRange(location: at, length: 0))
            isApplying = false
            edited()
            return
        }
        apply(o, inFormatted: !inSource)
        if !inSource { formatted.window?.makeFirstResponder(formatted) }
    }

    var currentLink: String? { currentSelection.flatMap { editor?.link(at: $0) } }
    var selectedText: String { let r = formatted.selectedRange(); return isFormattedFocused ? (formatted.string as NSString).substring(with: r) : (source.string as NSString).substring(with: source.selectedRange()) }

    private func tabInSource(inward: Bool) -> Bool {
        guard let editor, let l = editor.leaf(source: source.selectedRange().location),
              l.info.containers.contains(where: { if case .item = $0.kind { true } else { false } }) else { return false }
        apply(editor.shiftItem(l, inward: inward, caret: source.selectedRange().location), inFormatted: false)
        return true
    }

    private func drop(_ urls: [URL], at index: Int, formatted isFormatted: Bool) {
        let images = urls.filter { ["png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "tiff", "bmp"].contains($0.pathExtension.lowercased()) }
        urls.filter { !images.contains($0) }.forEach { onOpen?($0) }
        guard !images.isEmpty, let editor else { return }
        let sel = isFormatted ? editor.select(rendered: NSRange(location: index, length: 0)) : editor.select(source: NSRange(location: index, length: 0))
        guard let sel else { return }
        let text = images.map { "![\(RichEditor.label($0.deletingPathExtension().lastPathComponent))](\(path(to: $0)))" }.joined(separator: " ")
        doc?.undo.breakTyping()
        apply(editor.insert(text, at: sel), inFormatted: isFormatted)
    }

    /// Path to write for a file: relative when it is in or near the document's folder.
    func path(to url: URL) -> String {
        var path = url.path
        if let base = doc?.base?.standardizedFileURL.pathComponents {
            let target = url.standardizedFileURL.pathComponents
            var k = 0
            while k < base.count, k < target.count, base[k] == target[k] { k += 1 }
            if base.count - k <= 3, k > 1 { path = (Array(repeating: "..", count: base.count - k) + target[k...]).joined(separator: "/") }
        }
        // Accents as single characters, the way Git and most web servers store names.
        path = path.precomposedStringWithCanonicalMapping
        return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "()"))) ?? path
    }

    // MARK: Following along

    private func refresh() {
        updateBar()
        updateStatus()
    }

    private func updateBar() {
        guard let editor, let sel = currentSelection else { return }
        var s = FormatBar.State()
        s.bold = editor.isActive(.strong, sel)
        s.italic = editor.isActive(.emphasis, sel)
        s.strike = editor.isActive(.strike, sel)
        s.code = editor.isActive(.code, sel)
        s.link = editor.link(at: sel) != nil
        if case .heading(let n) = sel.first.info.kind { s.heading = n }
        if case .code = sel.first.info.kind { s.codeBlock = true }
        for c in sel.first.info.containers {
            switch c.kind {
            case .quote: s.quote = true
            case .item(let i, _, _): s.bullets = !i.ordered && i.task == nil; s.numbers = i.ordered; s.tasks = i.task != nil
            case .footnote: break
            }
        }
        bar.state = s
    }

    private var countPending = false
    private func updateStatus() {
        guard !countPending else { return }
        countPending = true
        // Counting reads the whole text, so do it once typing pauses.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            countPending = false
            guard let text = doc?.text else { return }
            let at = min(source.selectedRange().location, text.length)
            var line = 1, start = 0
            var words = 0, inWord = false
            var buffer = [UInt16](repeating: 0, count: 4096)
            var p = 0
            while p < text.length {
                let n = min(buffer.count, text.length - p)
                text.getCharacters(&buffer, range: NSRange(location: p, length: n))
                for k in 0..<n {
                    let c = buffer[k]
                    if c == Ch.lf, p + k < at { line += 1; start = p + k + 1 }
                    let isLetter = Ch.isAlnum(c) || c > 0xBF
                    if isLetter, !inWord { words += 1 }
                    inWord = isLetter || (inWord && (c == Ch.apos || c == Ch.minus))
                }
                p += n
            }
            statusLabel.stringValue = "Line \(line), Column \(at - start + 1)"
            countLabel.stringValue = "\(words.formatted()) words   Markdown"
        }
    }

    func focusChanged() {
        bar.isActive = isFormattedFocused
        refresh()
    }

    /// Colors the Markdown source, one visible block at a time.
    private func colorVisibleSource() {
        guard let doc, let layout = source.layoutManager, let container = source.textContainer, doc.chunkCount > 0, !source.hasMarkedText() else { return }
        let glyphs = layout.glyphRange(forBoundingRect: source.visibleRect.offsetBy(dx: 0, dy: -source.textContainerOrigin.y), in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for i in doc.chunkIndex(source: chars.location)...max(doc.chunkIndex(source: chars.location), doc.chunkIndex(source: chars.upperBound)) {
            guard let c = doc.takeColors(chunk: i) else { continue }
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: c.range)
            for (r, color) in c.colors { layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: r) }
        }
    }

    @objc private func imageLoaded(_ n: Notification) {
        guard let url = n.object as? URL, let storage = formatted.textStorage else { return }
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard ((value as? NSTextAttachment)?.attachmentCell as? ImageCell)?.url == url else { return }
            formatted.layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            formatted.layoutManager?.invalidateDisplay(forCharacterRange: range)
        }
    }

    // MARK: Scrolling together

    private var isFollowing = false
    @objc private func scrolled(_ n: Notification) {
        guard let clip = n.object as? NSClipView else { return }
        if clip === sourceScroll.contentView { colorVisibleSource() }
        guard !isFollowing, !isApplying else { return }
        // Typing brings the caret into view by itself; following that would make the other pane jump.
        if let e = NSApp.currentEvent, e.type == .keyDown, ![.pageUp, .pageDown, .home, .end].contains(e.specialKey) { return }
        let lead: NSScrollView = clip === sourceScroll.contentView ? sourceScroll : formattedScroll
        follow(lead)
    }

    /// Scrolls the other pane so the same block is at the top.
    private func follow(_ lead: NSScrollView) {
        guard let doc, doc.chunkCount > 0 else { return }
        let fromSource = lead === sourceScroll
        let a: NSTextView = fromSource ? source : formatted, b: NSTextView = fromSource ? formatted : source
        let other = fromSource ? formattedScroll : sourceScroll
        guard let la = a.layoutManager, let ca = a.textContainer, a.textStorage!.length > 0 else { return }
        let y = lead.contentView.bounds.minY
        var target: CGFloat = 0
        if y > 1 {
            let g = la.glyphIndex(for: NSPoint(x: 0, y: max(0, y - a.textContainerOrigin.y)), in: ca)
            let c = la.characterIndexForGlyph(at: g)
            let i = fromSource ? doc.chunkIndex(source: c) : doc.chunkIndex(rendered: c)
            let ra = extent(i, in: a, isSource: fromSource), rb = extent(i, in: b, isSource: !fromSource)
            let part = ra.height > 0 ? min(1, max(0, (y - ra.minY) / ra.height)) : 0
            target = rb.minY + part * rb.height
            if y + lead.contentView.bounds.height >= a.frame.height - 2 { target = b.frame.height }
        }
        target = max(0, min(target, b.frame.height - other.contentView.bounds.height))
        isFollowing = true
        other.contentView.scroll(to: NSPoint(x: 0, y: target))
        other.reflectScrolledClipView(other.contentView)
        isFollowing = false
        if !fromSource { colorVisibleSource() }
    }

    private func extent(_ i: Int, in v: NSTextView, isSource: Bool) -> NSRect {
        guard let doc, let layout = v.layoutManager, let container = v.textContainer else { return .zero }
        let start = isSource ? doc.sourceOffset(chunk: i) : doc.renderedOffset(chunk: i)
        let end = i + 1 < doc.chunkCount ? (isSource ? doc.sourceOffset(chunk: i + 1) : doc.renderedOffset(chunk: i + 1)) : v.textStorage!.length
        let g = layout.glyphRange(forCharacterRange: NSRange(location: start, length: max(0, end - start)), actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: g, in: container).offsetBy(dx: 0, dy: v.textContainerOrigin.y)
    }
}

// MARK: - Typing in the source

extension EditorController: NSTextStorageDelegate, NSTextViewDelegate {
    func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard !isApplying, mask.contains(.editedCharacters), let doc else { return }
        let old = NSRange(location: range.location, length: range.length - delta)
        let new = storage.mutableString.substring(with: range)
        doc.undo.record(old, old: doc.text.substring(with: old), new: new, composing: source.isComposing)
        isApplying = true
        for p in doc.edit(old, with: new) { formatted.textStorage?.apply(p) }
        isApplying = false
        exact = nil
    }

    func textDidChange(_ n: Notification) {
        guard n.object as? NSTextView === source, !isApplying, let editor else { return }
        // Show the place being edited in the other pane.
        isApplying = true
        formatted.setSelectedRange(NSRange(location: editor.rendered(source.selectedRange().location), length: 0))
        isApplying = false
        reveal()
        edited()
    }

    func textViewDidChangeSelection(_ n: Notification) {
        guard !isApplying, let v = n.object as? NSTextView else { return }
        if v === formatted {
            if formatted.isComposing { return }
            if let e = exact, e.rendered == formatted.selectedRange().location, formatted.selectedRange().length == 0 { return }
            exact = nil
            if isFormattedFocused, let sel = formattedSelection, sel.b <= doc?.text.length ?? 0 {
                isApplying = true
                source.setSelectedRange(NSRange(min(sel.a, sel.b)..<max(sel.a, sel.b)))
                isApplying = false
            }
        }
        if NSApp.currentEvent?.type != .keyDown || NSApp.currentEvent?.specialKey != nil { doc?.undo.breakTyping() }
        refresh()
    }

    /// Keeps the caret out of bullets, numbers and checkboxes, which are not text.
    func textView(_ v: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard v === formatted, !isApplying, !formatted.isComposing, new.length == 0, let doc, let editor, doc.chunkCount > 0 else { return new }
        let c = doc.chunkIndex(rendered: new.location)
        let here = editor.leaves(chunk: c)
        guard let l = here.first(where: { new.location <= $0.r.upperBound }) else { return here.last.map { NSRange(location: $0.r.upperBound, length: 0) } ?? new }
        guard new.location < l.r.lowerBound else { return new }
        // Moving left from the start of an item goes to the line above.
        if old.length == 0, old.location == l.r.lowerBound, new.location == old.location - 1 {
            let start = here.first!.index == l.index ? doc.renderedOffset(chunk: c) : here[l.index - 1].r.upperBound + 1
            if start > 0 { return NSRange(location: start - 1, length: 0) }
        }
        return NSRange(location: l.r.lowerBound, length: 0)
    }
}

// MARK: - Typing in the formatted text

extension EditorController: FormattedTextViewOwner {
    func formattedWillCompose() { composingFrom = exact ?? formattedSelection.map { (formatted.selectedRange().location, $0.a, nil) } }

    func formattedReplace(_ range: NSRange, with string: String) {
        guard let editor, !isApplying else { return }
        // Dictation and accessibility tools send Return as text.
        if string == "\n" || string == "\r", range == formatted.selectedRange() { return formattedNewline(soft: false) }
        if range.length == 0 {
            if string.isEmpty { return }
            let from = composingFrom ?? exact
            composingFrom = nil
            let sel = from?.rendered == range.location ? editor.select(rendered: range, caret: from!.source, typing: from!.typing) : editor.select(rendered: range)
            return apply(sel.flatMap { editor.insert(string, at: $0) })
        }
        if string.isEmpty, let l = editor.leaf(rendered: range.upperBound), range.upperBound == l.r.lowerBound, range.length <= 8 || range.location >= (doc?.renderedOffset(chunk: l.chunk) ?? 0) {
            // Deleting a word or line back from the start of a block.
            return apply(editor.deleteAtStart(of: l))
        }
        apply(editor.select(rendered: range).flatMap { editor.insert(string, at: $0) })
    }

    func formattedNewline(soft: Bool) {
        guard let editor, let doc else { return }
        doc.undo.grouped {
            if formatted.selectedRange().length > 0 { formattedReplace(formatted.selectedRange(), with: "") }
            guard let sel = formattedSelection else { return }
            apply(soft ? editor.lineBreak(at: sel) : editor.newline(at: sel))
        }
    }

    func formattedDelete(forward: Bool) {
        guard let editor else { return }
        let r = formatted.selectedRange()
        if r.length > 0 { return apply(editor.select(rendered: r).flatMap { editor.insert("", at: $0) }) }
        guard let sel = formattedSelection else { return }
        let l = sel.first, text = formatted.string as NSString
        if forward {
            if r.location >= l.r.upperBound { return apply(editor.deleteAtEnd(of: l)) }
            apply(editor.select(rendered: text.rangeOfComposedCharacterSequence(at: r.location)).flatMap { editor.insert("", at: $0) })
        } else {
            if r.location <= l.r.lowerBound { return apply(editor.deleteAtStart(of: l)) }
            apply(editor.select(rendered: text.rangeOfComposedCharacterSequence(at: r.location - 1)).flatMap { editor.insert("", at: $0) })
        }
    }

    func formattedTab(forward: Bool) {
        guard let editor, let sel = formattedSelection else { return }
        if case .cell = sel.first.info.kind { return apply(editor.moveCell(sel.first, forward: forward)) }
        if sel.first.info.isInline, let o = editor.shiftItem(sel.first, inward: forward, caret: sel.a) { return apply(o) }
        if case .code = sel.first.info.kind, forward { return apply(editor.insert("    ", at: sel)) }
    }

    func formattedMarkdown(_ range: NSRange) -> String? { editor.flatMap { e in e.select(rendered: range).map(e.markdown) } }

    func formattedToggleTask(at index: Int) {
        // The checkbox comes before the leaf it belongs to.
        guard let editor, let doc else { return }
        guard let l = editor.leaves(chunk: doc.chunkIndex(rendered: index)).first(where: { $0.r.lowerBound > index }), let o = editor.toggleTask(l) else { return }
        for e in o.edits { change(e.range, e.text) }
        edited()
    }

    func formattedOpen(link: String) {
        if link.hasPrefix("#") { return jump(to: String(link.dropFirst())) }
        guard let url = Renderer.url(link.components(separatedBy: "#")[0], base: doc?.base) else { return NSSound.beep() }
        if url.isFileURL {
            if ["md", "markdown", "mdown", "mkd", "txt"].contains(url.pathExtension.lowercased()) { onOpen?(url) } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) }
    }

    /// Scrolls to the heading a link such as `#getting-started` names.
    private func jump(to anchor: String) {
        guard let doc, let editor else { return }
        for i in 0..<doc.chunkCount {
            for l in editor.leaves(chunk: i) {
                guard case .heading = l.info.kind else { continue }
                let slug = (formatted.string as NSString).substring(with: NSRange(l.r)).lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }.replacingOccurrences(of: " ", with: "-")
                guard slug == anchor.lowercased() else { continue }
                let y = extent(i, in: formatted, isSource: false).minY
                formattedScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(y - 10, formatted.frame.height - formattedScroll.contentView.bounds.height))))
                formattedScroll.reflectScrolledClipView(formattedScroll.contentView)
                return follow(formattedScroll)
            }
        }
        NSSound.beep()
    }
}

extension EditorController: NSSplitViewDelegate {
    func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { 220 }
    func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat { s.bounds.width - 260 }
    func splitView(_ s: NSSplitView, canCollapseSubview v: NSView) -> Bool { true }
}

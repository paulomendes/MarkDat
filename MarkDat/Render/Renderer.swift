import AppKit

/// The formatted form of one top-level block, with everything needed to map it back to its source.
/// Source and rendered offsets are relative to the start of the block.
struct Rendered {
    /// A run of rendered text and the source it came from. `verbatim` runs match unit for unit;
    /// others map as a whole.
    struct Segment { var r: Range<Int>, s: Range<Int>, verbatim: Bool }

    struct Container {
        enum Kind { case quote, item(Block.ListItem, siblingIndex: Int, loose: Bool), footnote }
        var kind: Kind
        /// Source of the whole container.
        var range: Range<Int>
        /// What a new line needs in front of it to stay inside this container.
        var prefix: String
        /// The leaf is the first one in this container.
        var isFirst: Bool
    }

    /// A paragraph-like unit of text: what one press of Return makes.
    struct Leaf {
        enum Kind: Equatable { case paragraph, heading(Int), code(fenced: Bool), html, rule, cell(row: Int, column: Int), empty, frontMatter }
        var kind: Kind
        /// Rendered text without the newline that ends it.
        var r: Range<Int>
        /// Editable source, and the source of the whole block including fences and heading marks.
        var s: Range<Int>, block: Range<Int>
        var lines: [Range<Int>]
        var containers: [Container]
        var marks: [Inline.Mark]
        var atoms: [Inline.Atom]
        var segments: Range<Int>
        var prefix: String { containers.last?.prefix ?? "" }
        /// Text here is Markdown, as opposed to code or raw HTML.
        var isInline: Bool { switch kind { case .paragraph, .heading, .cell, .empty: true; default: false } }
    }

    var string = NSMutableAttributedString()
    var segments: [Segment] = []
    var leaves: [Leaf] = []
}

/// Turns blocks into styled text.
struct Renderer {
    private let u: [UInt16]
    private let base: URL?
    private let resolve: (String) -> LinkTarget?

    private var chars: [UInt16] = []
    private var runs: [(Range<Int>, [NSAttributedString.Key: Any])] = []
    private var paragraphs: [(Range<Int>, NSParagraphStyle)] = []
    private var out = Rendered()

    private struct Context {
        var containers: [Rendered.Container] = []
        var indent: CGFloat = 0
        var blocks: [NSTextBlock] = []
        var color = Theme.foreground
        var spacing: CGFloat = 10
        /// Bullet or number waiting for the first line of a list item.
        var marker: (text: [UInt16], source: Range<Int>, attributes: [NSAttributedString.Key: Any])?
    }

    static func render(_ u: [UInt16], _ blocks: [Block], base: URL?, resolve: @escaping (String) -> LinkTarget?) -> Rendered {
        var r = Renderer(u: u, base: base, resolve: resolve)
        for b in blocks { r.block(b, Context()) }
        return r.finish()
    }

    private init(u: [UInt16], base: URL?, resolve: @escaping (String) -> LinkTarget?) { self.u = u; self.base = base; self.resolve = resolve }

    private mutating func finish() -> Rendered {
        let s = NSMutableAttributedString(string: String(decoding: chars, as: UTF16.self))
        s.beginEditing()
        for (r, a) in runs { s.setAttributes(a, range: NSRange(r)) }
        for (r, p) in paragraphs { s.addAttribute(.paragraphStyle, value: p, range: NSRange(r)) }
        s.endEditing()
        out.string = s
        return out
    }

    // MARK: Output

    private mutating func put(_ text: [UInt16], _ source: Range<Int>, verbatim: Bool, _ a: [NSAttributedString.Key: Any]) {
        let r = chars.count..<chars.count + text.count
        chars += text
        if !r.isEmpty { runs.append((r, a)) }
        if verbatim, let last = out.segments.last, last.verbatim, last.r.upperBound == r.lowerBound, last.s.upperBound == source.lowerBound, !last.r.isEmpty {
            out.segments[out.segments.count - 1].r = last.r.lowerBound..<r.upperBound
            out.segments[out.segments.count - 1].s = last.s.lowerBound..<source.upperBound
        } else {
            out.segments.append(.init(r: r, s: source, verbatim: verbatim))
        }
    }

    private func attributes(_ f: Theme.FontKey, _ color: NSColor) -> [NSAttributedString.Key: Any] { [.font: Theme.font(f), .foregroundColor: color] }

    private func paragraphStyle(_ c: Context, hanging: Bool, before: CGFloat = 0, after: CGFloat? = nil, align: NSTextAlignment = .natural) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = hanging ? c.indent - 26 : c.indent
        p.headIndent = c.indent
        p.tabStops = [NSTextTab(textAlignment: .left, location: c.indent)]
        p.defaultTabInterval = 28
        p.lineHeightMultiple = 1.15
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after ?? c.spacing
        p.alignment = align
        p.textBlocks = c.blocks
        return p
    }

    /// Writes one leaf: marker, body, final newline and paragraph style.
    private mutating func leaf(_ kind: Rendered.Leaf.Kind, _ block: Range<Int>, _ lines: [Range<Int>], _ c: Context, before: CGFloat = 0, after: CGFloat? = nil,
                               align: NSTextAlignment = .natural, end: Theme.FontKey = .init(size: Theme.bodySize), body: (inout Renderer) -> Inline?) {
        let start = chars.count
        if let m = c.marker {
            chars += m.text
            runs.append((start..<chars.count, m.attributes))
        }
        let textStart = chars.count
        let segStart = out.segments.count
        let source = lines.isEmpty ? block.upperBound..<block.upperBound : lines[0].lowerBound..<lines.last!.upperBound
        let inline = body(&self)
        if out.segments.count == segStart { out.segments.append(.init(r: textStart..<textStart, s: source.lowerBound..<source.lowerBound, verbatim: true)) }
        out.leaves.append(.init(kind: kind, r: textStart..<chars.count, s: source, block: block, lines: lines, containers: c.containers,
                                marks: inline?.marks ?? [], atoms: inline?.atoms ?? [], segments: segStart..<out.segments.count))
        let nl = chars.count
        chars.append(Ch.lf)
        runs.append((nl..<nl + 1, attributes(end, c.color)))
        paragraphs.append((start..<chars.count, paragraphStyle(c, hanging: c.marker != nil, before: before, after: after, align: align)))
    }

    // MARK: Blocks

    private mutating func block(_ b: Block, _ c: Context) {
        switch b.kind {
        case .paragraph:
            leaf(.paragraph, b.range, b.lines, c) { $0.inline(b.lines, .init(size: Theme.bodySize), c.color) }
        case .empty:
            leaf(.empty, b.range, b.lines, c) { r in
                let l = b.lines[0]
                r.put(Array(r.u[l]), l, verbatim: true, r.attributes(.init(size: Theme.bodySize), c.color))
                return nil
            }
        case .heading(let n):
            let f = Theme.FontKey(size: Theme.headingSize(n), bold: true)
            leaf(.heading(n), b.range, b.lines, c, before: c.marker != nil ? 0 : n <= 2 ? 14 : 8, after: n <= 2 ? 10 : 6, end: f) { $0.inline(b.lines, f, n <= 2 ? Theme.purple : Theme.pink) }
        case .code(let info, let fenced):
            let lang = info.map { string(u, $0).prefix { !$0.isWhitespace && $0 != "{" }.lowercased() } ?? ""
            code(b, language: lang, kind: .code(fenced: fenced), c)
        case .frontMatter: code(b, language: "yaml", kind: .frontMatter, c)
        case .html: html(b, c)
        case .rule:
            leaf(.rule, b.range, b.lines, c, before: 4) { r in
                var a = r.attributes(.init(size: Theme.bodySize), c.color)
                a[.attachment] = NSAttributedString.attachment(RuleCell(textCell: ""))
                r.put([0xFFFC], b.range, verbatim: false, a)
                return nil
            }
        case .table(let align): table(b, align, c)
        case .quote:
            var k = c
            k.blocks.append(Self.quoteBlock(indent: c.indent))
            k.indent = 0
            k.color = Theme.muted
            k.marker = nil
            if c.marker != nil { orphanMarker(b, c) }
            contain(b, .quote, prefix: "> ", k)
        case .list(let ordered, let start, let loose):
            var i = -1
            for item in b.children {
                guard case .item(let info) = item.kind else { block(item, c); continue }
                i += 1
                var k = c
                if c.marker != nil, i == 0 { orphanMarker(item, c) }
                if i > 0 { for j in k.containers.indices { k.containers[j].isFirst = false } }
                k.indent += 26
                k.spacing = loose ? 8 : 3
                if item.range == b.children.last!.range { k.spacing = c.containers.contains { if case .item = $0.kind { true } else { false } } ? k.spacing : 10 }
                var a = attributes(.init(size: Theme.bodySize), Theme.purple)
                if info.task != nil {
                    a[.attachment] = NSAttributedString.attachment(TaskCell(checked: info.checked))
                    a[.markdownTask] = true
                    k.marker = ([0xFFFC, Ch.tab], info.marker, a)
                    if info.checked { k.color = Theme.muted }
                } else {
                    let depth = c.containers.filter { if case .item = $0.kind { true } else { false } }.count
                    let text = ordered ? "\(start + i)." : ["•", "◦", "▪"][min(depth, 2)]
                    k.marker = (Array((text + "\t").utf16), info.marker, a)
                }
                contain(item, .item(info, siblingIndex: i, loose: loose), prefix: String(repeating: " ", count: info.width), k)
            }
        case .item: break
        case .footnote(let label):
            var k = c
            k.indent += 26
            k.color = Theme.muted
            k.marker = (Array((string(u, label) + ".\t").utf16), b.range.lowerBound..<b.range.lowerBound, attributes(.init(size: 12), Theme.cyan))
            contain(b, .footnote, prefix: "    ", k)
        case .definition: break
        }
    }

    private mutating func contain(_ b: Block, _ kind: Rendered.Container.Kind, prefix: String, _ c: Context) {
        var c = c
        c.containers.append(.init(kind: kind, range: b.range, prefix: (c.containers.last?.prefix ?? "") + prefix, isFirst: true))
        for child in b.children {
            block(child, c)
            c.marker = nil
            for i in c.containers.indices { c.containers[i].isFirst = false }
        }
    }

    /// A list item that starts with something that cannot share the bullet's line.
    private mutating func orphanMarker(_ b: Block, _ c: Context) {
        let start = chars.count
        chars += c.marker!.text + [Ch.lf]
        runs.append((start..<chars.count, c.marker!.attributes))
        paragraphs.append((start..<chars.count, paragraphStyle(c, hanging: true)))
    }

    private static func quoteBlock(indent: CGFloat) -> NSTextBlock {
        let t = NSTextBlock()
        t.setContentWidth(100, type: .percentageValueType)
        t.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
        t.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
        t.setBorderColor(Theme.comment)
        t.setWidth(14, type: .absoluteValueType, for: .padding, edge: .minX)
        t.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
        return t
    }

    private mutating func code(_ b: Block, language: String, kind: Rendered.Leaf.Kind, _ c: Context) {
        var k = c
        if c.marker != nil { orphanMarker(b, c); k.marker = nil }
        let box = NSTextBlock()
        box.setContentWidth(100, type: .percentageValueType)
        box.backgroundColor = Theme.darker
        box.setWidth(10, type: .absoluteValueType, for: .padding)
        box.setWidth(c.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        box.setWidth(12, type: .absoluteValueType, for: .margin, edge: .maxY)
        k.blocks.append(box)
        k.indent = 0
        let f = Theme.FontKey(size: Theme.codeSize, mono: true)
        leaf(kind, b.range, b.lines, k, after: 0, end: f) { r in
            let a = r.attributes(f, Theme.foreground)
            let start = r.chars.count
            for (i, l) in b.lines.enumerated() {
                if i > 0 { r.put([Ch.lf], b.lines[i - 1].upperBound..<l.lowerBound, verbatim: false, a) }
                r.put(Array(r.u[l]), l, verbatim: true, a)
            }
            CodeHighlighter.scan(r.chars[start...], language: language) { range, color in r.runs.append((range, r.attributes(f, color))) }
            return nil
        }
    }

    private mutating func html(_ b: Block, _ c: Context) {
        let inline = InlineParser.parse(u, lines: b.lines, htmlOnly: true, resolve: resolve)
        let raw = string(u, b.range).lowercased()
        let centered = raw.contains("align=\"center\"") || raw.contains("<center")
        // Drop line breaks that would show as empty lines; markup alone shows nothing.
        var shown = inline
        var visible = false, pending: Int?
        var pieces: [(range: Range<Int>, atom: Int?)] = inline.atoms.enumerated().map { ($0.element.range, $0.offset) }
        for m in inline.marks { pieces += [(m.open, nil), (m.close, nil)] }
        pieces.sort { $0.range.lowerBound < $1.range.lowerBound }
        var at = b.range.lowerBound
        func see(to end: Int) {
            if end > at, u[at..<end].contains(where: { !Ch.isSpace($0) && $0 != Ch.lf }) { visible = true; pending = nil }
        }
        for (range, atom) in pieces {
            see(to: range.lowerBound)
            at = max(at, range.upperBound)
            guard let atom else { continue }
            switch inline.atoms[atom].kind {
            case .softBreak, .hardBreak: if visible, pending == nil { pending = atom } else { shown.atoms[atom].kind = .hidden }
            case .hidden: break
            default: visible = true; pending = nil
            }
        }
        see(to: b.range.upperBound)
        if let pending { shown.atoms[pending].kind = .hidden }
        guard visible, !raw.hasPrefix("<!--"), !raw.hasPrefix("<script"), !raw.hasPrefix("<style") else { return }
        leaf(.html, b.range, b.lines, c, align: centered ? .center : .natural) { r in
            r.inline(b.lines, .init(size: Theme.bodySize), c.color, parsed: shown)
        }
    }

    private mutating func table(_ b: Block, _ align: [Block.Alignment], _ c: Context) {
        var c = c
        if c.marker != nil { orphanMarker(b, c); c.marker = nil }
        let t = NSTextTable()
        t.numberOfColumns = align.count
        t.layoutAlgorithm = .automaticLayoutAlgorithm
        t.collapsesBorders = true
        t.setWidth(c.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        for (row, cells) in b.rows.enumerated() {
            for (col, r) in cells.enumerated() {
                let cell = NSTextTableBlock(table: t, startingRow: row, rowSpan: 1, startingColumn: col, columnSpan: 1)
                cell.setWidth(1, type: .absoluteValueType, for: .border)
                cell.setBorderColor(Theme.selection)
                cell.setWidth(6, type: .absoluteValueType, for: .padding)
                if row == 0 { cell.backgroundColor = Theme.selection.withAlphaComponent(0.55) }
                else if row % 2 == 0 { cell.backgroundColor = Theme.darker }
                var k = c
                k.blocks.append(cell)
                k.indent = 0
                let f = Theme.FontKey(size: 14, bold: row == 0)
                leaf(.cell(row: row, column: col), b.range, [r], k, after: 0, align: [.left: .left, .center: .center, .right: .right][align[col]]!, end: f) {
                    $0.inline([r], f, c.color)
                }
            }
        }
        // Space below the table.
        if let last = paragraphs.last {
            let p = last.1.mutableCopy() as! NSMutableParagraphStyle
            p.paragraphSpacing = 0
            paragraphs[paragraphs.count - 1].1 = p
        }
    }

    // MARK: Inline

    private struct Style { var strong = 0, emphasis = 0, strike = 0, code = 0, underline = 0, keyboard = 0, sub = 0, sup = 0, highlight = 0; var link: String? }

    @discardableResult
    private mutating func inline(_ lines: [Range<Int>], _ font: Theme.FontKey, _ color: NSColor, parsed: Inline? = nil) -> Inline {
        let result = parsed ?? InlineParser.parse(u, lines: lines, resolve: resolve)
        guard let first = lines.first, let last = lines.last else { return result }
        enum Event { case open(Int), close(Int), atom(Int) }
        var events: [(at: Range<Int>, order: Int, e: Event)] = []
        for (i, m) in result.marks.enumerated() {
            events.append((m.open, 1, .open(i)))
            events.append((m.close, 0, .close(i)))
        }
        for (i, a) in result.atoms.enumerated() { events.append((a.range, 2, .atom(i))) }
        events.sort { ($0.at.lowerBound, $0.order) < ($1.at.lowerBound, $1.order) }

        var style = Style(), links: [String] = []
        var pos = first.lowerBound
        func text(_ r: inout Renderer, to end: Int) {
            guard end > pos else { return }
            r.put(Array(r.u[pos..<end]), pos..<end, verbatim: true, r.look(style, font, color))
        }
        for (range, _, e) in events {
            guard range.lowerBound >= pos else { continue }
            text(&self, to: range.lowerBound)
            pos = max(pos, range.upperBound)
            func apply(_ k: Inline.MarkKind, _ d: Int) {
                switch k {
                case .strong: style.strong += d
                case .emphasis: style.emphasis += d
                case .strike: style.strike += d
                case .code: style.code += d
                case .underline: style.underline += d
                case .keyboard: style.keyboard += d
                case .sub: style.sub += d
                case .sup: style.sup += d
                case .highlight: style.highlight += d
                case .link(let url): if d > 0 { links.append(url) } else { _ = links.popLast() }; style.link = links.last
                }
            }
            switch e {
            case .open(let i): apply(result.marks[i].kind, 1)
            case .close(let i): apply(result.marks[i].kind, -1)
            case .atom(let i): atom(result.atoms[i], look(style, font, color), style, font, color)
            }
        }
        text(&self, to: last.upperBound)
        return result
    }

    private mutating func atom(_ a: Inline.Atom, _ look: [NSAttributedString.Key: Any], _ style: Style, _ font: Theme.FontKey, _ color: NSColor) {
        switch a.kind {
        case .softBreak: put([Ch.space], a.range, verbatim: false, look)
        case .hardBreak: put([0x2028], a.range, verbatim: false, look)
        case .replaced(let s): put(Array(s.utf16), a.range, verbatim: false, look)
        case .autolink(let url, let text):
            var s = style
            s.link = url
            put(Array(u[text]), text, verbatim: true, self.look(s, font, color))
        case .image(let alt, let url, let width):
            var l = look
            l[.attachment] = NSAttributedString.attachment(ImageCell(url: Self.url(url, base: base), alt: alt, width: width.map { CGFloat($0) }))
            l[.toolTip] = alt.isEmpty ? url : alt
            put([0xFFFC], a.range, verbatim: false, l)
        case .footnote(let label):
            var l = look
            l[.font] = Theme.font(.init(size: font.size * 0.75))
            l[.baselineOffset] = font.size * 0.35
            l[.foregroundColor] = Theme.cyan
            put(Array(label.utf16), a.range, verbatim: false, l)
        case .hidden: break
        }
    }

    static func url(_ s: String, base: URL?) -> URL? {
        if let u = URL(string: s), u.scheme != nil { return u }
        let path = s.removingPercentEncoding ?? s
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return base.map { URL(fileURLWithPath: path, relativeTo: $0).absoluteURL.standardizedFileURL }
    }

    private func look(_ s: Style, _ font: Theme.FontKey, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        var f = font
        var a: [NSAttributedString.Key: Any] = [.foregroundColor: color]
        if s.strong > 0 { f.bold = true; if !font.bold { a[.foregroundColor] = Theme.orange } }
        if s.emphasis > 0 { f.italic = true; if s.strong == 0, !font.bold { a[.foregroundColor] = Theme.yellow } }
        if s.code > 0 || s.keyboard > 0 {
            f.mono = true
            f.size *= 0.88
            a[.foregroundColor] = s.code > 0 ? Theme.green : Theme.foreground
            a[.backgroundColor] = s.code > 0 ? Theme.darker : Theme.selection
        }
        if s.strike > 0 { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue; a[.foregroundColor] = Theme.muted }
        if s.underline > 0 { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if s.highlight > 0 { a[.backgroundColor] = Theme.yellow.withAlphaComponent(0.3) }
        if s.sub > 0 || s.sup > 0 { f.size *= 0.75; a[.baselineOffset] = font.size * (s.sup > 0 ? 0.35 : -0.15) }
        if let link = s.link {
            a[.foregroundColor] = Theme.cyan
            a[.underlineStyle] = NSUnderlineStyle.single.rawValue
            a[.markdownLink] = link
            a[.toolTip] = link + "  (⌘-click to open)"
        }
        a[.font] = Theme.font(f)
        return a
    }
}

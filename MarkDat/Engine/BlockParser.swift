import Foundation

/// Parses CommonMark plus GitHub extensions (tables, task lists, footnotes) into blocks,
/// keeping the exact source position of everything it finds.
struct BlockParser {
    /// A block at document level together with the blank lines that follow it.
    struct Top {
        var start: Int
        var blocks: [Block]
    }

    /// A source line as seen from inside its containers.
    struct Line {
        var pos: Int, end: Int
        /// Column of `pos`, for tab stops, and columns left over from a partly consumed tab.
        var col = 0, pad = 0
    }

    let u: [UInt16]
    /// Where typing ended. A space at the end of a table cell is padding, except up to one of these.
    let typedTo: Set<Int>
    init(_ u: [UInt16], typedTo: Set<Int> = []) { self.u = u; self.typedTo = typedTo }

    // MARK: Document level

    /// - Parameters:
    ///   - atStart: the buffer begins at the start of the document, so front matter is allowed.
    ///   - atEnd: the buffer ends at the end of the document.
    func parseTop(atStart: Bool, atEnd: Bool) -> [Top] {
        let lines = splitLines(atEnd: atEnd)
        var tops: [Top] = []
        var i = 0
        if atStart, let (block, next) = frontMatter(lines) {
            i = next
            tops.append(Top(start: 0, blocks: [block] + empties(lines, blanks(lines, &i), atStart: false, atEnd: atEnd && i == lines.count)))
        }
        while i < lines.count {
            let start = lines[i].pos
            if isBlank(lines[i]) {
                let run = blanks(lines, &i)
                tops.append(Top(start: start, blocks: empties(lines, run, atStart: true, atEnd: atEnd && i == lines.count)))
                continue
            }
            let block = parseOne(lines, &i)
            let run = blanks(lines, &i)
            tops.append(Top(start: start, blocks: [block] + empties(lines, run, atStart: false, atEnd: atEnd && i == lines.count)))
        }
        return tops
    }

    private func splitLines(atEnd: Bool) -> [Line] {
        var out: [Line] = []
        var s = 0
        for (i, c) in u.enumerated() where c == Ch.lf {
            out.append(Line(pos: s, end: i))
            s = i + 1
        }
        if s < u.count || atEnd { out.append(Line(pos: s, end: u.count)) }
        return out
    }

    private func blanks(_ lines: [Line], _ i: inout Int) -> Range<Int> {
        let s = i
        while i < lines.count, isBlank(lines[i]) { i += 1 }
        return s..<i
    }

    /// One blank line separates paragraphs; every two lines beyond that make a visible empty paragraph.
    private func empties(_ lines: [Line], _ run: Range<Int>, atStart: Bool, atEnd: Bool) -> [Block] {
        var out: [Block] = []
        var i = run.lowerBound + (atStart ? 0 : 1)
        let last = atEnd ? run.upperBound - 1 : run.upperBound - 2
        while i <= last {
            let r = lines[i].pos..<lines[i].end
            out.append(Block(kind: .empty, range: r, lines: [r]))
            i += 2
        }
        return out
    }

    private func frontMatter(_ lines: [Line]) -> (Block, Int)? {
        func isFence(_ l: Line) -> Bool { trimmedEnd(l.pos..<l.end).count == 3 && (l.pos..<l.pos + 3).allSatisfy { u[$0] == Ch.minus } }
        guard lines.count > 2, isFence(lines[0]), !isBlank(lines[1]) else { return nil }
        guard let close = lines.indices.dropFirst().first(where: { isFence(lines[$0]) }) else { return nil }
        let body = lines[1..<close].map { $0.pos..<$0.end }
        return (Block(kind: .frontMatter, range: 0..<lines[close].end, lines: body), close + 1)
    }

    // MARK: Lines

    func isBlank(_ l: Line) -> Bool {
        var p = l.pos
        while p < l.end { if !Ch.isSpace(u[p]) { return false }; p += 1 }
        return true
    }

    func indent(_ l: Line) -> (n: Int, p: Int) {
        var n = l.pad, p = l.pos, col = l.col
        while p < l.end {
            if u[p] == Ch.space { n += 1; col += 1 }
            else if u[p] == Ch.tab { let w = 4 - col % 4; n += w; col += w }
            else { break }
            p += 1
        }
        return (n, p)
    }

    /// Removes `k` columns of leading whitespace.
    func strip(_ l: Line, _ k: Int) -> Line {
        var l = l, k = k
        let fromPad = min(k, l.pad)
        l.pad -= fromPad; k -= fromPad
        while k > 0, l.pos < l.end {
            if u[l.pos] == Ch.space { l.col += 1; k -= 1 }
            else if u[l.pos] == Ch.tab {
                let w = 4 - l.col % 4
                l.col += w
                if w > k { l.pad = w - k; k = 0 } else { k -= w }
            } else { break }
            l.pos += 1
        }
        return l
    }

    func trimmedEnd(_ r: Range<Int>) -> Range<Int> {
        var e = r.upperBound
        while e > r.lowerBound, Ch.isSpace(u[e - 1]) { e -= 1 }
        return r.lowerBound..<e
    }

    func trimmed(_ r: Range<Int>) -> Range<Int> {
        let r = trimmedEnd(r)
        var s = r.lowerBound
        while s < r.upperBound, Ch.isSpace(u[s]) { s += 1 }
        return s..<r.upperBound
    }

    // MARK: Blocks

    /// Parses the lines inside a container. `gap` tells whether blank lines separate its children.
    func parseBlocks(_ lines: [Line], empties wantsEmpties: Bool) -> (blocks: [Block], gap: Bool) {
        var out: [Block] = []
        var gap = false
        var i = 0
        while i < lines.count {
            if isBlank(lines[i]) {
                let run = blanks(lines, &i)
                if !out.isEmpty, i < lines.count { gap = true }
                if wantsEmpties { out += empties(lines, run, atStart: run.lowerBound == 0, atEnd: i == lines.count) }
                continue
            }
            out.append(parseOne(lines, &i))
        }
        return (out, gap)
    }

    /// Parses the block that starts at the non-blank line `i` and moves `i` past it.
    private func parseOne(_ lines: [Line], _ i: inout Int) -> Block {
        let line = lines[i]
        let (n, p) = indent(line)
        if n >= 4 { return indentedCode(lines, &i) }
        if let f = fence(line) { return fencedCode(lines, &i, f) }
        if let h = heading(line) { i += 1; return h }
        if u[p] == Ch.gt { return quote(lines, &i) }
        if isRule(line) { i += 1; return Block(kind: .rule, range: p..<line.end, lines: [p..<line.end]) }
        if marker(line) != nil { return list(lines, &i) }
        if let end = htmlEnd(line, interrupting: false) { return html(lines, &i, end) }
        if let f = footnote(lines, &i) { return f }
        if definition(line) != nil { i += 1; return Block(kind: .definition, range: p..<line.end, lines: [p..<line.end]) }
        if let t = table(lines, &i) { return t }
        return paragraph(lines, &i)
    }

    private func indentedCode(_ lines: [Line], _ i: inout Int) -> Block {
        var body: [Range<Int>] = []
        let start = lines[i].pos
        var j = i, end = i
        while j < lines.count {
            if isBlank(lines[j]) { let l = strip(lines[j], 4); body.append(l.pos..<l.end); j += 1; continue }
            guard indent(lines[j]).n >= 4 else { break }
            let l = strip(lines[j], 4)
            body.append(l.pos..<l.end)
            j += 1
            end = j
        }
        body.removeLast(j - end)
        i = end
        return Block(kind: .code(info: nil, fenced: false), range: start..<body.last!.upperBound, lines: body)
    }

    private struct Fence { var ch: UInt16, count: Int, indent: Int, info: Range<Int>, start: Int }

    private func fence(_ l: Line) -> Fence? {
        let (n, p) = indent(l)
        guard n < 4, p < l.end, u[p] == Ch.backtick || u[p] == Ch.tilde else { return nil }
        var e = p
        while e < l.end, u[e] == u[p] { e += 1 }
        guard e - p >= 3 else { return nil }
        if u[p] == Ch.backtick, u[e..<l.end].contains(Ch.backtick) { return nil }
        return Fence(ch: u[p], count: e - p, indent: n, info: trimmed(e..<l.end), start: p)
    }

    private func fencedCode(_ lines: [Line], _ i: inout Int, _ f: Fence) -> Block {
        var body: [Range<Int>] = []
        var end = lines[i].end
        i += 1
        while i < lines.count {
            if let c = fence(lines[i]), c.ch == f.ch, c.count >= f.count, c.info.isEmpty {
                end = lines[i].end
                i += 1
                break
            }
            let l = strip(lines[i], min(f.indent, indent(lines[i]).n))
            body.append(l.pos..<l.end)
            end = l.end
            i += 1
        }
        return Block(kind: .code(info: f.info, fenced: true), range: f.start..<end, lines: body)
    }

    private func heading(_ l: Line) -> Block? {
        let (n, p) = indent(l)
        guard n < 4, p < l.end, u[p] == Ch.hash else { return nil }
        var e = p
        while e < l.end, u[e] == Ch.hash { e += 1 }
        guard e - p <= 6, e == l.end || Ch.isSpace(u[e]) else { return nil }
        var s = e
        while s < l.end, Ch.isSpace(u[s]) { s += 1 }
        if s > e + 1, s == l.end { s = e + 1 }
        var c = trimmedEnd(s..<l.end)
        // An optional closing run of # is not content.
        var h = c.upperBound
        while h > c.lowerBound, u[h - 1] == Ch.hash { h -= 1 }
        if h < c.upperBound, h == c.lowerBound || Ch.isSpace(u[h - 1]) { c = trimmedEnd(c.lowerBound..<h) }
        else { c = s..<l.end }
        return Block(kind: .heading(e - p), range: p..<l.end, lines: [c])
    }

    private func isRule(_ l: Line) -> Bool {
        let (n, p) = indent(l)
        guard n < 4, p < l.end, [Ch.star, Ch.minus, Ch.underscore].contains(u[p]) else { return false }
        var count = 0
        for q in p..<l.end {
            if u[q] == u[p] { count += 1 } else if !Ch.isSpace(u[q]) { return false }
        }
        return count >= 3
    }

    private func quote(_ lines: [Line], _ i: inout Int) -> Block {
        var inner: [Line] = []
        let start = indent(lines[i]).p
        var lazy = false
        while i < lines.count {
            let l = lines[i]
            let (n, p) = indent(l)
            if n < 4, p < l.end, u[p] == Ch.gt {
                var s = Line(pos: p + 1, end: l.end, col: l.col + n - l.pad + 1, pad: 0)
                if s.pos < s.end, Ch.isSpace(u[s.pos]) { s = strip(s, 1) }
                inner.append(s)
                lazy = false
            } else if p < l.end, !interrupts(l), lazy || endsInParagraph(inner) {
                inner.append(l)
                lazy = true
            } else { break }
            i += 1
        }
        var kids = parseBlocks(inner, empties: true).blocks
        if kids.isEmpty, let l = inner.last { kids = [Block(kind: .empty, range: l.pos..<l.end, lines: [l.pos..<l.end])] }
        return Block(kind: .quote, range: start..<inner.last!.end, children: kids)
    }

    /// Whether an unprefixed line after `lines` would continue a paragraph inside the container.
    private func endsInParagraph(_ lines: [Line]) -> Bool {
        guard let last = lines.last, !isBlank(last) else { return false }
        var b = parseBlocks(lines, empties: false).blocks.last
        while let c = b?.children.last { b = c }
        if case .paragraph? = b?.kind { return true }
        return false
    }

    private struct Marker { var item: Block.ListItem, content: Line, isEmpty: Bool }

    private func marker(_ l: Line) -> Marker? {
        let (n, p) = indent(l)
        guard n < 4, p < l.end else { return nil }
        var e = p, number = 0
        var ordered = false
        if [Ch.minus, Ch.plus, Ch.star].contains(u[p]) { e = p + 1 }
        else if Ch.isDigit(u[p]) {
            while e < l.end, Ch.isDigit(u[e]), e - p < 9 { number = number * 10 + Int(u[e] - 48); e += 1 }
            guard e < l.end, u[e] == Ch.dot || u[e] == Ch.rparen else { return nil }
            e += 1
            ordered = true
        } else { return nil }
        guard e == l.end || Ch.isSpace(u[e]), !isRule(l) else { return nil }
        let afterCol = l.col + n - l.pad + (e - p)
        let after = Line(pos: e, end: l.end, col: afterCol)
        let blank = isBlank(after)
        let gap = indent(after).n
        let sp = blank || gap > 4 ? 1 : gap
        var item = Block.ListItem(marker: p..<e, ordered: ordered, number: number, delimiter: u[e - 1], width: n + (e - p) + sp)
        var content = strip(after, sp)
        if !blank {
            // [ ] or [x] followed by a space, or alone while the task is still being written.
            let q = content.pos
            if content.pad == 0, q + 2 < l.end, u[q] == Ch.lbracket, u[q + 2] == Ch.rbracket,
               [Ch.space, 120, 88].contains(u[q + 1]), q + 3 == l.end || Ch.isSpace(u[q + 3]) {
                item.task = q..<q + 3
                item.checked = u[q + 1] != Ch.space
                content.pos = min(q + 4, l.end)
                content.col += content.pos - q
            }
        }
        return Marker(item: item, content: content, isEmpty: blank)
    }

    private func list(_ lines: [Line], _ i: inout Int) -> Block {
        let first = marker(lines[i])!.item
        var items: [Block] = []
        var loose = false
        let start = first.marker.lowerBound
        while i < lines.count, let m = marker(lines[i]), m.item.delimiter == first.delimiter, m.item.ordered == first.ordered {
            var inner = [m.content]
            var lazy = false, trailing = 0
            i += 1
            while i < lines.count {
                let l = lines[i]
                if isBlank(l) {
                    if inner.count == 1, m.isEmpty { break }
                    inner.append(strip(l, m.item.width)); trailing += 1
                } else if indent(l).n >= m.item.width {
                    inner.append(strip(l, m.item.width)); trailing = 0; lazy = false
                } else if trailing == 0, !interrupts(l), marker(l) == nil, lazy || endsInParagraph(inner) {
                    inner.append(l); lazy = true
                } else { break }
                i += 1
            }
            inner.removeLast(trailing)
            i -= trailing
            var (kids, gap) = parseBlocks(inner, empties: false)
            if m.item.task != nil, isBlank(m.content), !kids.isEmpty {
                kids.insert(Block(kind: .empty, range: m.content.pos..<m.content.end, lines: [m.content.pos..<m.content.end]), at: 0)
            }
            if kids.isEmpty { kids = [Block(kind: .empty, range: m.content.pos..<m.content.end, lines: [m.content.pos..<m.content.end])] }
            if gap { loose = true }
            items.append(Block(kind: .item(m.item), range: m.item.marker.lowerBound..<inner.last!.end, children: kids))
            // Blank lines between items make the list loose.
            var j = i
            while j < lines.count, isBlank(lines[j]) { j += 1 }
            guard j > i else { continue }
            guard j < lines.count, let next = marker(lines[j]), next.item.delimiter == first.delimiter, next.item.ordered == first.ordered else { break }
            loose = true
            // Extra blank lines do not end a list, but they still show as empty paragraphs to write in.
            items += empties(lines, i..<j, atStart: false, atEnd: false)
            i = j
        }
        return Block(kind: .list(ordered: first.ordered, start: first.number, loose: loose), range: start..<items.last!.range.upperBound, children: items)
    }

    private func footnote(_ lines: [Line], _ i: inout Int) -> Block? {
        let l = lines[i]
        let p = indent(l).p
        guard p + 3 < l.end, u[p] == Ch.lbracket, u[p + 1] == Ch.caret else { return nil }
        var e = p + 2
        while e < l.end, u[e] != Ch.rbracket, !Ch.isSpace(u[e]) { e += 1 }
        guard e > p + 2, e + 1 < l.end, u[e] == Ch.rbracket, u[e + 1] == Ch.colon else { return nil }
        var s = e + 2
        while s < l.end, Ch.isSpace(u[s]) { s += 1 }
        var inner = [Line(pos: s, end: l.end)]
        var trailing = 0, lazy = false
        i += 1
        while i < lines.count {
            let l = lines[i]
            if isBlank(l) { inner.append(strip(l, 4)); trailing += 1 }
            else if indent(l).n >= 4 { inner.append(strip(l, 4)); trailing = 0; lazy = false }
            else if trailing == 0, !interrupts(l), footnoteLabel(l) == nil, lazy || endsInParagraph(inner) { inner.append(l); lazy = true }
            else { break }
            i += 1
        }
        inner.removeLast(trailing)
        i -= trailing
        var kids = parseBlocks(inner, empties: false).blocks
        if kids.isEmpty { kids = [Block(kind: .empty, range: s..<l.end, lines: [s..<l.end])] }
        return Block(kind: .footnote(label: p + 2..<e), range: p..<inner.last!.end, children: kids)
    }

    private func footnoteLabel(_ l: Line) -> Bool? {
        let p = indent(l).p
        guard p + 3 < l.end, u[p] == Ch.lbracket, u[p + 1] == Ch.caret, let e = u[p..<l.end].firstIndex(of: Ch.rbracket) else { return nil }
        return e + 1 < l.end && u[e + 1] == Ch.colon ? true : nil
    }

    struct Definition { var label: String, destination: String, title: String? }

    /// `[label]: destination "title"` on one line.
    func definition(_ l: Line) -> Definition? {
        let (n, p) = indent(l)
        guard n < 4, p < l.end, u[p] == Ch.lbracket else { return nil }
        var e = p + 1
        while e < l.end, u[e] != Ch.rbracket { if u[e] == Ch.backslash { e += 1 }; if u[e < l.end ? e : p] == Ch.lbracket { return nil }; e += 1 }
        guard e + 1 < l.end, u[e + 1] == Ch.colon, !trimmed(p + 1..<e).isEmpty else { return nil }
        let rest = trimmed(e + 2..<l.end)
        guard !rest.isEmpty, let (dest, after) = InlineParser.destination(u, rest.lowerBound, rest.upperBound) else { return nil }
        var title: String?
        let t = trimmed(after..<rest.upperBound)
        if !t.isEmpty {
            guard t.lowerBound > after, let (parsed, end) = InlineParser.title(u, t.lowerBound, t.upperBound), end == t.upperBound else { return nil }
            title = parsed
        }
        return Definition(label: InlineParser.normalize(string(u, p + 1..<e)), destination: dest, title: title)
    }

    // MARK: Tables

    /// Cell ranges of a row, trimmed, split at pipes that are not escaped.
    func cells(_ l: Line) -> [Range<Int>] {
        let r = trimmed(l.pos..<l.end)
        var out: [Range<Int>] = []
        var s = r.lowerBound, p = s
        if p < r.upperBound, u[p] == Ch.pipe { p += 1; s = p }
        while p < r.upperBound {
            if u[p] == Ch.backslash { p += 2; continue }
            if u[p] == Ch.pipe { out.append(cell(s..<p)); s = p + 1 }
            p += 1
        }
        if s < r.upperBound { out.append(cell(s..<r.upperBound)) }
        return out
    }

    /// Trims padding but keeps the spaces just typed at the end, so that they show and the caret can
    /// stand after them.
    private func cell(_ r: Range<Int>) -> Range<Int> {
        let t = trimmed(r)
        let start = t.isEmpty ? min(r.lowerBound + 1, r.upperBound) : t.lowerBound
        let end = t.isEmpty ? start : t.upperBound
        return start..<(typedTo.filter { $0 > end && $0 <= r.upperBound }.max() ?? end)
    }

    private func alignments(_ l: Line) -> [Block.Alignment]? {
        guard indent(l).n < 4, u[l.pos..<l.end].contains(where: { $0 == Ch.pipe || $0 == Ch.colon }) else { return nil }
        var out: [Block.Alignment] = []
        for c in cells(l) {
            let c = trimmed(c)
            guard !c.isEmpty else { return nil }
            let left = u[c.lowerBound] == Ch.colon, right = c.count > 1 && u[c.upperBound - 1] == Ch.colon
            let dashes = c.lowerBound + (left ? 1 : 0)..<max(c.lowerBound + (left ? 1 : 0), c.upperBound - (right ? 1 : 0))
            guard !dashes.isEmpty, u[dashes].allSatisfy({ $0 == Ch.minus }) else { return nil }
            out.append(left && right ? .center : right ? .right : .left)
        }
        return out.isEmpty ? nil : out
    }

    private func startsTable(_ lines: [Line], _ i: Int) -> [Block.Alignment]? {
        guard i + 1 < lines.count, indent(lines[i]).n < 4, u[lines[i].pos..<lines[i].end].contains(Ch.pipe), let a = alignments(lines[i + 1]),
              cells(lines[i]).count == a.count else { return nil }
        return a
    }

    private func table(_ lines: [Line], _ i: inout Int) -> Block? {
        guard let align = startsTable(lines, i) else { return nil }
        let start = indent(lines[i]).p
        var block = Block(kind: .table(align), range: start..<lines[i + 1].end)
        func row(_ l: Line) {
            var c = Array(cells(l).prefix(align.count))
            while c.count < align.count { let e = trimmedEnd(l.pos..<l.end).upperBound; c.append(e..<e) }
            block.rows.append(c)
            block.lines.append(l.pos..<l.end)
        }
        row(lines[i])
        i += 2
        while i < lines.count, !isBlank(lines[i]), !interrupts(lines[i]) {
            row(lines[i])
            block.range = start..<lines[i].end
            i += 1
        }
        return block
    }

    // MARK: Paragraphs

    private func interrupts(_ l: Line) -> Bool {
        let (n, p) = indent(l)
        guard n < 4, p < l.end else { return false }
        let c = u[p]
        if Ch.isAlpha(c) { return false }
        if c == Ch.gt || heading(l) != nil || fence(l) != nil || isRule(l) || htmlEnd(l, interrupting: true) != nil { return true }
        if let m = marker(l), !m.isEmpty, !m.item.ordered || m.item.number == 1 { return true }
        return false
    }

    private func paragraph(_ lines: [Line], _ i: inout Int) -> Block {
        var body: [Range<Int>] = []
        let start = indent(lines[i]).p
        while i < lines.count, !isBlank(lines[i]) {
            let l = lines[i]
            let (n, p) = indent(l)
            if !body.isEmpty {
                let t = trimmedEnd(p..<l.end)
                if n < 4, !t.isEmpty, u[p] == Ch.eq || u[p] == Ch.minus, u[t].allSatisfy({ $0 == u[p] }) {
                    i += 1
                    body[body.count - 1] = trimmedEnd(body.last!)
                    return Block(kind: .heading(u[p] == Ch.eq ? 1 : 2), range: start..<l.end, lines: body)
                }
                if interrupts(l) || startsTable(lines, i) != nil { break }
            }
            body.append(p..<l.end)
            i += 1
        }
        return Block(kind: .paragraph, range: start..<body.last!.upperBound, lines: body)
    }

    // MARK: HTML blocks

    private enum HTMLEnd { case blankLine, text(String) }

    static let blockTags: Set<String> = ["address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul"]

    private func htmlEnd(_ l: Line, interrupting: Bool) -> HTMLEnd? {
        let (n, p) = indent(l)
        guard n < 4, p + 1 < l.end, u[p] == Ch.lt else { return nil }
        let s = string(u, p..<l.end).lowercased()
        if s.hasPrefix("<!--") { return .text("-->") }
        if s.hasPrefix("<?") { return .text("?>") }
        if s.hasPrefix("<![cdata[") { return .text("]]>") }
        if s.hasPrefix("<!") { return .text(">") }
        let name = String(s.dropFirst().drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber })
        let next = s.dropFirst((s.hasPrefix("</") ? 2 : 1) + name.count).first
        let ends = next == nil || next == " " || next == ">" || next == "\t" || next == "/"
        if ["script", "pre", "style", "textarea"].contains(name), ends, !s.hasPrefix("</") { return .text("</\(name)>") }
        if Self.blockTags.contains(name), ends { return .blankLine }
        // Any other single tag that fills the line starts a block, unless it would split a paragraph.
        if !interrupting, let e = InlineParser.htmlTag(u, p, l.end), trimmed(e..<l.end).isEmpty { return .blankLine }
        return nil
    }

    private func html(_ lines: [Line], _ i: inout Int, _ end: HTMLEnd) -> Block {
        var body: [Range<Int>] = []
        let start = indent(lines[i]).p
        while i < lines.count {
            let l = lines[i]
            if case .blankLine = end, isBlank(l) { break }
            body.append(l.pos..<l.end)
            i += 1
            if case .text(let t) = end, string(u, l.pos..<l.end).lowercased().contains(t) { break }
        }
        return Block(kind: .html, range: start..<body.last!.upperBound, lines: body)
    }
}

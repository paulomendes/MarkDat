import Foundation

/// Turns what someone does in the formatted pane, or with a toolbar button in either pane,
/// into edits of the Markdown text.
struct RichEditor {
    /// Edits to apply in order, then the selection to show, as source offsets.
    struct Outcome {
        var edits: [(range: NSRange, text: String)]
        var selection: Range<Int>
        /// Formatting for the next character typed, if it differs from what the caret position says.
        var typing: [InlineRuns.Style]?
    }

    enum Command: Equatable {
        case bold, italic, strike, code
        case heading(Int), paragraph
        case bullets, numbers, tasks, quote, codeBlock
        case table, rule
        case link(url: String, text: String?), unlink
        case image(url: String, alt: String)
    }

    /// A leaf with absolute offsets.
    struct Leaf {
        var chunk: Int, index: Int
        var info: Rendered.Leaf
        var segments: [Rendered.Segment]
        var s: Range<Int> { info.s }
        var r: Range<Int> { info.r }
        var block: Range<Int> { info.block }
        var prefix: String { info.prefix }
    }

    /// A selection resolved to leaves and source offsets inside the first and last of them.
    struct Selection {
        var leaves: [Leaf]
        var a: Int, b: Int
        var typing: [InlineRuns.Style]?
        var isEmpty: Bool { leaves.count == 1 && a == b }
        var first: Leaf { leaves[0] }
        var last: Leaf { leaves[leaves.count - 1] }
    }

    let doc: MarkdownDocument
    private var text: NSMutableString { doc.text }

    // MARK: Mapping

    func leaves(chunk i: Int) -> [Leaf] {
        let l = doc.layout(i), s = doc.sourceOffset(chunk: i), r = doc.renderedOffset(chunk: i)
        func shift(_ x: Range<Int>, _ d: Int) -> Range<Int> { x.lowerBound + d..<x.upperBound + d }
        return l.leaves.enumerated().map { k, leaf in
            var f = leaf
            f.r = shift(f.r, r); f.s = shift(f.s, s); f.block = shift(f.block, s)
            f.lines = f.lines.map { shift($0, s) }
            f.marks = f.marks.map { .init(kind: $0.kind, open: shift($0.open, s), close: shift($0.close, s)) }
            f.atoms = f.atoms.map { .init(kind: $0.kind, range: shift($0.range, s)) }
            f.containers = f.containers.map { c in
                var c = c
                c.range = shift(c.range, s)
                if case .item(var item, let n, let loose) = c.kind {
                    item.marker = shift(item.marker, s)
                    item.task = item.task.map { shift($0, s) }
                    c.kind = .item(item, siblingIndex: n, loose: loose)
                }
                return c
            }
            return Leaf(chunk: i, index: k, info: f, segments: l.segments[leaf.segments].map { .init(r: shift($0.r, r), s: shift($0.s, s), verbatim: $0.verbatim) })
        }
    }

    /// The leaf that holds rendered offset `r`, or the nearest one.
    func leaf(rendered r: Int) -> Leaf? {
        guard doc.chunkCount > 0 else { return nil }
        let c = doc.chunkIndex(rendered: r)
        let here = leaves(chunk: c)
        return here.last { $0.r.lowerBound <= r } ?? here.first
    }

    func leaf(source s: Int) -> Leaf? {
        guard doc.chunkCount > 0 else { return nil }
        let c = doc.chunkIndex(source: s)
        let here = leaves(chunk: c)
        if let l = here.first(where: { $0.s.lowerBound <= s && s <= $0.s.upperBound }) ?? here.last(where: { if case .cell = $0.info.kind { $0.s.lowerBound <= s } else { $0.block.lowerBound <= s } }) ?? here.first { return l }
        // A chunk with no visible text: the closest one before or after it.
        for i in stride(from: c - 1, through: 0, by: -1) { if let l = leaves(chunk: i).last { return l } }
        for i in c + 1..<max(c + 1, doc.chunkCount) { if let l = leaves(chunk: i).first { return l } }
        return nil
    }

    /// Source offset of rendered offset `r`. At the edge of formatted text, `forward` picks the side after it.
    func source(_ r: Int, in l: Leaf, forward: Bool) -> Int {
        let r = min(max(r, l.r.lowerBound), l.r.upperBound)
        let before = l.segments.last { $0.r.lowerBound < r && r <= $0.r.upperBound }
        let after = l.segments.first { $0.r.lowerBound <= r && r < $0.r.upperBound }
        guard let g = forward ? after ?? before : before ?? after else { return l.segments.first?.s.lowerBound ?? l.s.lowerBound }
        if g.verbatim { return g.s.lowerBound + r - g.r.lowerBound }
        return r == g.r.lowerBound ? g.s.lowerBound : g.s.upperBound
    }

    /// Where a caret placed by hand types: inside bold or italic text it follows, but outside links and code.
    func caretSource(_ r: Int, in l: Leaf) -> Int {
        var s = source(r, in: l, forward: false)
        while let m = l.info.marks.first(where: { m in
            guard m.close.lowerBound == s, m.close.count > 0 else { return false }
            switch m.kind { case .link, .code, .keyboard: return true; default: return false }
        }) { s = m.close.upperBound }
        return s
    }

    func rendered(_ s: Int) -> Int {
        guard let l = leaf(source: s) else { return 0 }
        var best = l.r.lowerBound
        for g in l.segments {
            if s < g.s.lowerBound { break }
            if g.verbatim, s <= g.s.upperBound { best = g.r.lowerBound + s - g.s.lowerBound; if s < g.s.upperBound { break } }
            else { best = s > g.s.lowerBound || g.r.isEmpty ? g.r.upperBound : g.r.lowerBound }
        }
        return best
    }

    func select(rendered range: NSRange, caret: Int? = nil, typing: [InlineRuns.Style]? = nil) -> Selection? {
        guard let first = leaf(rendered: range.location) else { return nil }
        if range.length == 0 {
            let l = caret.flatMap { leaf(source: $0) } ?? first
            let s = caret.map { min(max($0, l.s.lowerBound), l.s.upperBound) } ?? caretSource(range.location, in: first)
            return Selection(leaves: [l], a: s, b: s, typing: typing)
        }
        var all: [Leaf] = []
        for c in doc.chunkIndex(rendered: range.location)...max(doc.chunkIndex(rendered: range.location), doc.chunkIndex(rendered: range.upperBound)) {
            all += leaves(chunk: c).filter { $0.r.upperBound >= range.location && $0.r.lowerBound <= range.upperBound }
        }
        guard let f = all.first, let l = all.last else { return nil }
        let a = source(range.location, in: f, forward: true), b = source(range.upperBound, in: l, forward: false)
        return Selection(leaves: all, a: a, b: all.count == 1 ? max(a, b) : b, typing: nil)
    }

    func select(source range: NSRange) -> Selection? {
        guard let f = leaf(source: range.location) else { return nil }
        func clamp(_ s: Int, _ l: Leaf) -> Int { min(max(s, l.s.lowerBound), l.s.upperBound) }
        if range.length == 0 { return Selection(leaves: [f], a: clamp(range.location, f), b: clamp(range.location, f)) }
        var all: [Leaf] = []
        for c in f.chunk...max(f.chunk, doc.chunkIndex(source: range.upperBound)) {
            all += leaves(chunk: c).filter { $0.block.upperBound > range.location && $0.s.lowerBound < range.upperBound || ($0.chunk == f.chunk && $0.index == f.index) }
        }
        let l = all.last ?? f
        if all.isEmpty { all = [f] }
        return Selection(leaves: all, a: clamp(range.location, all[0]), b: clamp(range.upperBound, l))
    }

    /// The Markdown for a selection, for copying.
    func markdown(_ sel: Selection) -> String {
        if sel.leaves.count == 1, sel.first.info.isInline {
            var r = runs(sel.first)
            let i = r.split(at: sel.a), j = r.split(at: sel.b)
            return InlineRuns(runs: Array(r.runs[i..<max(i, j)])).write(selecting: 0..<0).text
        }
        if sel.leaves.count == 1 { return raw(sel.a..<max(sel.a, sel.b)) }
        let start = sel.a == sel.first.s.lowerBound ? lineStart(sel.first.block.lowerBound) : sel.a
        let end = sel.b == sel.last.s.upperBound ? max(sel.b, sel.last.block.upperBound) : sel.b
        return raw(start..<max(start, end))
    }

    // MARK: Text helpers

    private func raw(_ r: Range<Int>) -> String { text.substring(with: NSRange(r)) }
    private func unit(_ i: Int) -> UInt16? { i >= 0 && i < text.length ? text.character(at: i) : nil }
    private func lineStart(_ s: Int) -> Int { var s = s; while let c = unit(s - 1), c != Ch.lf { s -= 1 }; return s }
    private func lineEnd(_ s: Int) -> Int { var s = s; while let c = unit(s), c != Ch.lf { s += 1 }; return s }
    /// Whether another block follows directly on the line after `s`.
    private func isFollowed(_ s: Int) -> Bool {
        let e = lineEnd(s)
        guard e < text.length, e + 1 < text.length else { return false }
        return !raw(e + 1..<lineEnd(e + 1)).allSatisfy { $0.isWhitespace || $0 == ">" }
    }
    private func trimmedPrefix(_ p: String) -> String { String(p.reversed().drop { $0 == " " }.reversed()) }

    private func runs(_ l: Leaf) -> InlineRuns {
        InlineRuns(content: l.s, marks: l.info.marks, atoms: l.info.atoms, text: raw)
    }

    /// The smallest edit that turns `range` into `new`.
    private func minimal(_ range: Range<Int>, _ new: String) -> (range: NSRange, text: String) {
        let old = Array(raw(range).utf16), n = Array(new.utf16)
        var p = 0
        while p < old.count, p < n.count, old[p] == n[p] { p += 1 }
        var q = 0
        while q < old.count - p, q < n.count - p, old[old.count - 1 - q] == n[n.count - 1 - q] { q += 1 }
        // Never cut a surrogate pair.
        if p > 0, p < n.count, UTF16.isTrailSurrogate(n[p]) || (p < old.count && UTF16.isTrailSurrogate(old[p])) { p -= 1 }
        if q > 0, UTF16.isTrailSurrogate(n[n.count - q]) { q -= 1 }
        return (NSRange(location: range.lowerBound + p, length: old.count - p - q), String(decoding: n[p..<n.count - q], as: UTF16.self))
    }

    private func replaceInline(_ l: Leaf, _ range: Range<Int>, _ runs: InlineRuns, _ sel: Range<Int>, typing: [InlineRuns.Style]? = nil, lead: String = "") -> Outcome {
        let w = runs.write(selecting: sel)
        let base = range.lowerBound + lead.utf16.count
        return Outcome(edits: [minimal(range, lead + w.text)], selection: base + w.selection.lowerBound..<base + w.selection.upperBound, typing: typing)
    }

    private func plain(_ at: Int, _ t: String) -> Outcome {
        let e = at + t.utf16.count
        return Outcome(edits: [(NSRange(location: at, length: 0), t)], selection: e..<e)
    }

    /// Formatting in effect at source offset `s`.
    func styles(at s: Int, in l: Leaf) -> [InlineRuns.Style] {
        l.info.marks.enumerated()
            .filter { $0.element.open.upperBound <= s && s <= $0.element.close.lowerBound }
            .sorted { $0.element.open.lowerBound < $1.element.open.lowerBound }
            .map { .init(kind: $0.element.kind, open: raw($0.element.open), close: raw($0.element.close), id: $0.offset) }
    }

    // MARK: Typing

    /// Replaces the selection with `string`, which may contain Markdown.
    func insert(_ string: String, at sel: Selection) -> Outcome? {
        guard sel.isEmpty else { return replace(sel, with: string) }
        let l = sel.first, s = sel.a
        let string = string.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        switch l.info.kind {
        case .rule:
            return plain(l.block.upperBound, "\n" + trimmedPrefix(l.prefix) + "\n" + l.prefix + string)
        case .code, .html, .frontMatter:
            let body = string.replacingOccurrences(of: "\n", with: "\n" + l.prefix)
            if l.info.lines.isEmpty {
                let open = lineEnd(l.block.lowerBound)
                let isClosed = open < l.block.upperBound
                return plain(open, "\n" + l.prefix + body + (isClosed ? "" : ""))
            }
            return plain(s, body)
        case .cell:
            let body = string.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\\|", with: "|").replacingOccurrences(of: "|", with: "\\|")
            if l.s.isEmpty, s >= lineEnd(s) || raw(s..<lineEnd(s)).allSatisfy(\.isWhitespace) {
                // The row has no such cell yet.
                let lead = unit(s - 1) == Ch.pipe ? " " : " | "
                var o = plain(s, lead + body + " |")
                o.selection = o.selection.lowerBound - 2..<o.selection.lowerBound - 2
                return o
            }
            return typed(body, at: s, in: l, sel.typing)
        case .paragraph, .heading, .empty:
            // The third backtick opens a code block; close it so it does not swallow the rest.
            if string == "`", raw(l.s) == "``", s == l.s.upperBound {
                let p = "\n" + l.prefix
                var o = Outcome(edits: [(NSRange(l.s), "```" + p + p + "```")], selection: 0..<0)
                let at = l.s.lowerBound + 3 + p.utf16.count
                o.selection = at..<at
                if isFollowed(l.s.upperBound) { o.edits[0].text += "\n" }
                return o
            }
            return typed(string.replacingOccurrences(of: "\n", with: "\n" + l.prefix), at: s, in: l, sel.typing)
        }
    }

    private func typed(_ string: String, at s: Int, in l: Leaf, _ typing: [InlineRuns.Style]?) -> Outcome {
        let here = styles(at: s, in: l)
        let wanted = typing ?? here
        let same = wanted.count == here.count && zip(wanted, here).allSatisfy { $0.matches($1) }
        let atEdge = l.info.marks.contains { InlineRuns.isEmphasis($0.kind) && ($0.open.upperBound == s && string.first?.isWhitespace == true || $0.close.lowerBound == s && string.last?.isWhitespace == true) }
        if same, !atEdge { return plain(s, string) }
        var r = runs(l)
        let i = r.split(at: s)
        r.runs.insert(.init(raw: string, styles: wanted, source: s..<s, isNew: true), at: i)
        return replaceInline(l, l.s, r, i + 1..<i + 1, typing: wanted)
    }

    private func replace(_ sel: Selection, with string: String) -> Outcome? {
        let f = sel.first, l = sel.last
        if sel.leaves.count == 1 {
            guard f.info.isInline else {
                if f.info.kind == .rule { return removeRule(f, string) }
                // Keep hidden markup between the pieces that are removed.
                var kept = "", p = sel.a
                for g in f.segments where g.s.upperBound > sel.a && g.s.lowerBound < sel.b {
                    if g.s.lowerBound > p { kept += raw(p..<g.s.lowerBound) }
                    p = max(p, min(g.s.upperBound, sel.b))
                }
                let body = string.replacingOccurrences(of: "\n", with: "\n" + f.prefix)
                let e = sel.a + body.utf16.count
                return Outcome(edits: [minimal(sel.a..<sel.b, body + kept)], selection: e..<e)
            }
            let inCell: Bool = if case .cell = f.info.kind { true } else { false }
            let body = inCell ? string.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "\\|") : string.replacingOccurrences(of: "\n", with: "\n" + f.prefix)
            var r = runs(f)
            let i = r.split(at: sel.a), j = r.split(at: sel.b)
            let styles = i < j ? r.runs[i].styles : self.styles(at: sel.a, in: f)
            r.runs.replaceSubrange(i..<max(i, j), with: [.init(raw: body, styles: styles, source: sel.a..<sel.a, isNew: true)])
            return replaceInline(f, f.s, r, i + 1..<i + 1, typing: body.isEmpty ? nil : styles)
        }
        // Everything selected: start afresh.
        if f.chunk == 0, f.index == 0, sel.a == f.s.lowerBound, l.chunk == doc.chunkCount - 1, sel.b == l.s.upperBound, l.index == leaves(chunk: l.chunk).count - 1 {
            let e = string.utf16.count
            return Outcome(edits: [(NSRange(location: 0, length: text.length), string)], selection: e..<e)
        }
        guard f.info.isInline, l.info.isInline, !Self.isCell(f), !Self.isCell(l) else { return clear(sel, string) }
        var head = runs(f), tail = runs(l)
        let i = head.split(at: sel.a), j = tail.split(at: sel.b)
        var joined = Array(head.runs[..<i])
        let styles = i > 0 ? head.runs[i - 1].styles : []
        joined.append(.init(raw: string.replacingOccurrences(of: "\n", with: "\n" + f.prefix), styles: string.isEmpty ? [] : styles, source: sel.a..<sel.a, isNew: true))
        joined += tail.runs[j...].map { run in
            var run = run
            run.source = sel.a..<sel.a
            run.styles = run.styles.map { var s = $0; if !InlineRuns.isEmphasis(s.kind) { s.id += 10_000 }; return s }
            if run.content == .lineBreak { run.raw = run.raw.prefix { $0 != "\n" } + "\n" + f.prefix }
            return run
        }
        var end = l.s.upperBound
        if case .heading = l.info.kind { end = l.block.upperBound }
        // A heading underlined with === loses the line below it, so it needs a # instead.
        var start = f.s.lowerBound, lead = ""
        if case .heading(let n) = f.info.kind, unit(f.block.lowerBound) != Ch.hash { start = f.block.lowerBound; lead = String(repeating: "#", count: n) + " " }
        return replaceInline(f, start..<end, InlineRuns(runs: joined), i + 1..<i + 1, lead: lead)
    }

    /// Deletes across tables, code and rules, which cannot be merged with text: each one is emptied in place.
    private func clear(_ sel: Selection, _ string: String) -> Outcome? {
        var edits: [(range: NSRange, text: String)] = []
        var caret = sel.a
        for (k, l) in sel.leaves.enumerated().reversed() {
            let a = k == 0 ? sel.a : l.s.lowerBound, b = k == sel.leaves.count - 1 ? sel.b : l.s.upperBound
            if l.info.kind == .rule {
                let new = k == 0 ? string : ""
                edits.append((NSRange(l.block), new))
                if k == 0 { caret = l.block.lowerBound + new.utf16.count }
                continue
            }
            var part = Selection(leaves: [l], a: a, b: max(a, b))
            part.typing = nil
            if part.isEmpty, k > 0 || string.isEmpty { continue }
            guard let o = part.isEmpty ? insert(string, at: part) : replace(part, with: k == 0 ? string : "") else { continue }
            edits += o.edits
            if k == 0 { caret = o.selection.lowerBound }
        }
        return Outcome(edits: edits, selection: caret..<caret)
    }

    private static func isCell(_ l: Leaf) -> Bool { if case .cell = l.info.kind { true } else { false } }

    private func removeRule(_ l: Leaf, _ string: String) -> Outcome {
        let e = l.block.lowerBound + string.utf16.count
        return Outcome(edits: [(NSRange(l.block), string)], selection: e..<e)
    }

    // MARK: Return

    func newline(at sel: Selection) -> Outcome? {
        guard sel.isEmpty else { return nil }
        let l = sel.first, s = sel.a, p = l.prefix, blank = "\n" + trimmedPrefix(p)
        switch l.info.kind {
        case .rule: return plain(l.block.upperBound, blank + "\n" + p + (isFollowed(l.block.upperBound) ? "\n" : "")).caretBack(isFollowed(l.block.upperBound) ? 1 : 0)
        case .code(let fenced):
            // Return on an empty last line leaves the block.
            if fenced, let last = l.info.lines.last, last.isEmpty, s == last.lowerBound, l.info.lines.count > 1 {
                let close = l.block.upperBound
                let cut = NSRange(location: l.info.lines[l.info.lines.count - 2].upperBound, length: last.upperBound - l.info.lines[l.info.lines.count - 2].upperBound)
                let tail = blank + "\n" + p
                let at = close - cut.length + tail.utf16.count
                return Outcome(edits: [(NSRange(location: close, length: 0), tail + (isFollowed(close) ? "\n" : "")), (cut, "")], selection: at..<at)
            }
            return insert("\n", at: sel)
        case .html, .frontMatter: return insert("\n", at: sel)
        case .cell(let row, let column): return cellBelow(l, row, column)
        case .paragraph, .heading, .empty: break
        }
        var r = runs(l)
        let i = r.split(at: s)
        let left = InlineRuns(runs: Array(r.runs[..<i])), right = InlineRuns(runs: Array(r.runs[i...]))
        let leftText = left.write(selecting: 0..<0).text.trimmingTrailingSpaces()
        let rightRaw = right.write(selecting: 0..<right.runs.count)
        let rightText = rightRaw.text.trimmingLeadingSpaces()
        // The caret goes inside formatting that the new line starts with.
        let inset = max(0, rightRaw.selection.lowerBound - (rightRaw.text.utf16.count - rightText.utf16.count))
        let end: Int = if case .heading = l.info.kind { l.block.upperBound } else { l.s.upperBound }

        if let c = l.info.containers.last, case .item(let item, _, let loose) = c.kind, c.isFirst {
            if leftText.isEmpty, rightText.isEmpty { return unwrap(l) }
            let outer = l.info.containers.dropLast().last?.prefix ?? ""
            var marker = raw(item.marker)
            if item.ordered { marker = "\(item.number + 1)" + String(marker.last!) }
            let indent = String(repeating: " ", count: max(0, item.width - raw(item.marker).count - 1))
            let gap = loose ? "\n" + trimmedPrefix(outer) : ""
            let lead = gap + "\n" + outer + indent + marker + " " + (item.task != nil ? "[ ] " : "")
            let at = l.s.lowerBound + leftText.utf16.count + lead.utf16.count + inset
            return Outcome(edits: [minimal(l.s.lowerBound..<end, leftText + lead + rightText)], selection: at..<at)
        }
        if l.info.kind == .empty, !l.info.containers.isEmpty { return unwrap(l) }
        if leftText.isEmpty, l.info.kind != .empty {
            // An empty paragraph above; the caret stays with the text.
            let lead = "\n" + trimmedPrefix(p) + "\n" + p
            return Outcome(edits: [(NSRange(location: l.block.lowerBound, length: 0), String(lead))], selection: s + lead.utf16.count..<s + lead.utf16.count)
        }
        let lead = blank + "\n" + p
        let extra = rightText.isEmpty && isFollowed(end) ? "\n" : ""
        let start = l.s.lowerBound
        let at = start + leftText.utf16.count + lead.utf16.count + inset
        // Keep the underline of an underlined heading above the new paragraph.
        if case .heading = l.info.kind, l.block.upperBound > l.s.upperBound, unit(l.block.lowerBound) != Ch.hash {
            guard rightText.isEmpty else {
                guard case .heading(let n) = l.info.kind else { return nil }
                let mark = String(repeating: "#", count: n) + " "
                return Outcome(edits: [minimal(l.block, mark + leftText + lead + rightText)], selection: at + mark.count..<at + mark.count)
            }
            return Outcome(edits: [(NSRange(location: end, length: 0), lead + extra)], selection: end + lead.utf16.count..<end + lead.utf16.count)
        }
        return Outcome(edits: [minimal(start..<end, leftText + lead + rightText + extra)], selection: at..<at)
    }

    /// A line break inside the paragraph.
    func lineBreak(at sel: Selection) -> Outcome? {
        guard sel.isEmpty else { return nil }
        if Self.isCell(sel.first) { return insert("<br>", at: sel) }
        guard sel.first.info.isInline, sel.first.info.kind != .empty else { return newline(at: sel) }
        return plain(sel.a, "\\\n" + sel.first.prefix)
    }

    // MARK: Backspace

    /// Backspace with the caret at the start of a leaf: undo its block formatting, or join it to the one before.
    func deleteAtStart(of l: Leaf) -> Outcome? {
        if Self.isCell(l) { return nil }
        if case .heading = l.info.kind { return setHeading([l], 0, caret: l.s.lowerBound) }
        if case .code = l.info.kind, raw(l.s).isEmpty { return Outcome(edits: [(NSRange(l.block), "")], selection: l.block.lowerBound..<l.block.lowerBound) }
        if let c = l.info.containers.last, c.isFirst, l.info.isInline { return unwrap(l) }
        guard let before = previous(l) else {
            guard l.info.kind == .empty, l.s.lowerBound > 0 || unit(l.s.upperBound) == Ch.lf else { return nil }
            let e = min(text.length, l.s.upperBound + 2)
            return raw(l.s.lowerBound..<e).allSatisfy(\.isWhitespace) ? Outcome(edits: [(NSRange(l.s.lowerBound..<e), "")], selection: l.s.lowerBound..<l.s.lowerBound) : nil
        }
        let to = before.s.upperBound
        if l.info.kind == .empty {
            let end = before.block.upperBound
            return Outcome(edits: [(NSRange(end..<max(end, l.s.upperBound)), "")], selection: to..<to)
        }
        if before.info.kind == .empty {
            // Remove the empty paragraph and the blank line after it.
            let cut = before.s.lowerBound..<l.block.lowerBound
            return Outcome(edits: [(NSRange(cut), l.prefix == before.prefix ? "" : "\n")], selection: l.s.lowerBound - cut.count..<l.s.lowerBound - cut.count)
        }
        if before.info.kind == .rule {
            let cut = before.block.lowerBound..<l.block.lowerBound
            return Outcome(edits: [(NSRange(cut), "")], selection: l.s.lowerBound - cut.count..<l.s.lowerBound - cut.count)
        }
        guard before.info.isInline, l.info.isInline, !Self.isCell(before), !hidesDefinition(before.block.upperBound..<l.block.lowerBound) else {
            return Outcome(edits: [], selection: to..<to)
        }
        return replace(Selection(leaves: [before, l], a: to, b: l.s.lowerBound), with: "")
    }

    /// Forward delete with the caret at the end of a leaf.
    func deleteAtEnd(of l: Leaf) -> Outcome? {
        guard let after = next(l), !Self.isCell(l), !Self.isCell(after) else { return nil }
        if l.info.kind == .empty || after.info.kind == .empty || l.info.kind == .rule {
            var o = deleteAtStart(of: after)
            if after.info.kind == .empty, o != nil { o!.selection = l.s.upperBound..<l.s.upperBound }
            return o
        }
        if after.info.kind == .rule { return Outcome(edits: [(NSRange(after.block), "")], selection: l.s.upperBound..<l.s.upperBound) }
        guard l.info.isInline, after.info.isInline else { return nil }
        return replace(Selection(leaves: [l, after], a: l.s.upperBound, b: after.s.lowerBound), with: "")
    }

    private func hidesDefinition(_ r: Range<Int>) -> Bool { !r.isEmpty && raw(r).contains("]:") }

    private func previous(_ l: Leaf) -> Leaf? {
        if l.index > 0 { return leaves(chunk: l.chunk)[l.index - 1] }
        for c in stride(from: l.chunk - 1, through: 0, by: -1) { if let p = leaves(chunk: c).last { return p } }
        return nil
    }
    private func next(_ l: Leaf) -> Leaf? {
        let here = leaves(chunk: l.chunk)
        if l.index + 1 < here.count { return here[l.index + 1] }
        for c in l.chunk + 1..<max(l.chunk + 1, doc.chunkCount) { if let n = leaves(chunk: c).first { return n } }
        return nil
    }

    // MARK: Containers

    /// Takes a leaf out of its innermost list item or quote.
    private func unwrap(_ l: Leaf) -> Outcome? {
        guard let c = l.info.containers.last else { return nil }
        let outer = l.info.containers.dropLast().last?.prefix ?? ""
        switch c.kind {
        case .item(let item, let n, _):
            if l.info.containers.count > 1, case .item = l.info.containers[l.info.containers.count - 2].kind, let o = shiftItem(l, inward: false) { return o }
            let start = item.marker.lowerBound
            let body = dedent(raw(l.block.lowerBound..<c.range.upperBound), prefix: outer, columns: item.width)
            let content = body.trimmingCharacters(in: .whitespaces).isEmpty ? "" : body
            var lead = "", tail = ""
            let line = lineStart(start)
            let joins = n > 0 || (line > 0 && !raw(lineStart(line - 1)..<line - 1).allSatisfy { $0.isWhitespace || $0 == ">" })
            if joins { lead = trimmedPrefix(outer) + "\n" + outer }
            if isFollowed(c.range.upperBound) { tail = "\n" + trimmedPrefix(outer) }
            // The first line starts at the marker's line, so the blank line goes above it.
            let from = joins ? lineStart(start) : start
            let at = from + lead.utf16.count + (l.info.kind == .empty ? 0 : l.s.lowerBound - l.block.lowerBound)
            return Outcome(edits: [(NSRange(from..<max(c.range.upperBound, l.s.upperBound)), lead + content + tail)], selection: at..<at)
        case .quote:
            if l.info.kind == .empty, !c.isFirst, let p = previous(l) {
                // An empty last line leaves the quote.
                let end = p.block.upperBound
                let text = "\n" + trimmedPrefix(outer) + "\n" + outer
                let at = end + text.utf16.count
                return Outcome(edits: [(NSRange(end..<l.s.upperBound), text + (isFollowed(l.s.upperBound) ? "\n" : ""))], selection: at..<at)
            }
            return removeQuote(c, outer, caret: l.s.lowerBound)
        case .footnote: return nil
        }
    }

    /// Removes `columns` spaces after `prefix` at the start of every line but the first.
    private func dedent(_ s: String, prefix: String, columns: Int) -> String {
        let lines = s.components(separatedBy: "\n")
        return lines.enumerated().map { i, line in
            guard i > 0 else { return line }
            let keep = line.hasPrefix(prefix) ? prefix : ""
            var rest = line.dropFirst(keep.count), n = columns
            while n > 0, rest.first == " " { rest = rest.dropFirst(); n -= 1 }
            return keep + rest
        }.joined(separator: "\n")
    }

    private func removeQuote(_ c: Rendered.Container, _ outer: String, caret: Int) -> Outcome {
        var out = "", shift = 0, p = c.range.lowerBound
        for (i, line) in raw(c.range).components(separatedBy: "\n").enumerated() {
            let keep = i > 0 && line.hasPrefix(outer) ? outer : ""
            var rest = line.dropFirst(keep.count)
            if rest.first == ">" { rest = rest.dropFirst(); if rest.first == " " { rest = rest.dropFirst() } }
            let new = keep + rest
            if p < caret { shift += line.utf16.count - new.utf16.count }
            out += (i > 0 ? "\n" : "") + new
            p += line.utf16.count + 1
        }
        return Outcome(edits: [minimal(c.range, out)], selection: caret - shift..<caret - shift)
    }

    /// Tab and Shift-Tab in a list: moves the item, with what it contains, one level.
    func shiftItem(_ l: Leaf, inward: Bool, caret: Int? = nil) -> Outcome? {
        guard let k = l.info.containers.lastIndex(where: { if case .item = $0.kind { true } else { false } }),
              case .item(let item, let n, _) = l.info.containers[k].kind else { return nil }
        let c = l.info.containers[k]
        let outer = k > 0 ? l.info.containers[k - 1].prefix : ""
        let start = lineStart(item.marker.lowerBound)
        let body = raw(start..<c.range.upperBound).components(separatedBy: "\n")
        if inward {
            guard n > 0 else { return nil }
            // Under the item before it, whose marker may be wider.
            let width = item.ordered ? max(3, item.width) : 2
            let pad = String(repeating: " ", count: width)
            let out = body.map { line in line.allSatisfy(\.isWhitespace) ? line : line.hasPrefix(outer) ? outer + pad + line.dropFirst(outer.count) : pad + line }
            return reindent(start..<c.range.upperBound, body, out, caret ?? l.s.lowerBound)
        }
        guard k > 0, case .item(let parent, _, _) = l.info.containers[k - 1].kind, start > lineStart(parent.marker.lowerBound) else { return nil }
        let base = k > 1 ? l.info.containers[k - 2].prefix : ""
        let columns = item.marker.lowerBound - start - base.count
        let cut = min(parent.width, max(0, columns))
        let out = dedent("\n" + body.joined(separator: "\n"), prefix: base, columns: cut).dropFirst().components(separatedBy: "\n")
        return reindent(start..<c.range.upperBound, body, out, caret ?? l.s.lowerBound)
    }

    /// Replaces lines that only changed their indentation, keeping the caret on the same character.
    private func reindent(_ range: Range<Int>, _ old: [String], _ new: [String], _ caret: Int) -> Outcome {
        var p = range.lowerBound, at = caret
        for (o, n) in zip(old, new) where p <= caret {
            at += n.utf16.count - o.utf16.count
            p += o.utf16.count + 1
        }
        return Outcome(edits: [(NSRange(range), new.joined(separator: "\n"))], selection: at..<at)
    }

    // MARK: Tables

    /// Moves to the next or previous cell; past the last one it adds a row.
    func moveCell(_ l: Leaf, forward: Bool) -> Outcome? {
        let cells = leaves(chunk: l.chunk).filter { $0.block == l.block }
        guard let i = cells.firstIndex(where: { $0.index == l.index }) else { return nil }
        let j = forward ? i + 1 : i - 1
        if cells.indices.contains(j) { return Outcome(edits: [], selection: cells[j].s) }
        return forward ? addRow(cells, column: 0) : Outcome(edits: [], selection: l.s)
    }

    private func cellBelow(_ l: Leaf, _ row: Int, _ column: Int) -> Outcome? {
        let cells = leaves(chunk: l.chunk).filter { $0.block == l.block }
        if let c = cells.first(where: { $0.info.kind == .cell(row: row + 1, column: column) }) { return Outcome(edits: [], selection: c.s.upperBound..<c.s.upperBound) }
        return addRow(cells, column: column)
    }

    private func addRow(_ cells: [Leaf], column: Int) -> Outcome? {
        guard let l = cells.last, case .cell(_, let last) = l.info.kind else { return nil }
        let row = "\n" + l.prefix + "|" + String(repeating: "  |", count: last + 1)
        let at = l.block.upperBound + 1 + l.prefix.utf16.count + 2 + column * 3
        return Outcome(edits: [(NSRange(location: l.block.upperBound, length: 0), row)], selection: at..<at)
    }

    func toggleTask(_ l: Leaf) -> Outcome? {
        for c in l.info.containers.reversed() {
            if case .item(let item, _, _) = c.kind, let t = item.task {
                return Outcome(edits: [(NSRange(location: t.lowerBound + 1, length: 1), item.checked ? " " : "x")], selection: l.s.lowerBound..<l.s.lowerBound)
            }
        }
        return nil
    }

    // MARK: Commands

    func perform(_ command: Command, at sel: Selection) -> Outcome? {
        guard var o = outcome(of: command, at: sel) else { return nil }
        // Spaces around the caret can go with the markup that is removed, so stay inside what is left.
        let end = text.length + o.edits.reduce(0) { $0 + $1.text.utf16.count - $1.range.length }
        o.selection = min(o.selection.lowerBound, end)..<min(o.selection.upperBound, end)
        return o
    }

    private func outcome(of command: Command, at sel: Selection) -> Outcome? {
        switch command {
        case .bold: return toggle(.strong, sel)
        case .italic: return toggle(.emphasis, sel)
        case .strike: return toggle(.strike, sel)
        case .code: return toggle(.code, sel)
        case .heading(let n):
            let all = sel.leaves.allSatisfy { $0.info.kind == .heading(n) }
            return setHeading(sel.leaves, all ? 0 : n, caret: sel.a)
        case .paragraph:
            if case .code = sel.first.info.kind { return codeBlock(sel) }
            return setHeading(sel.leaves, 0, caret: sel.a)
        case .bullets: return list(sel) { _ in "- " }
        case .numbers: return list(sel) { "\($0 + 1). " }
        case .tasks: return list(sel) { _ in "- [ ] " }
        case .quote: return quote(sel)
        case .codeBlock: return codeBlock(sel)
        case .rule: return addBlock("---", after: sel.last, caret: nil)
        case .table: return addBlock("| Column 1 | Column 2 | Column 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |", after: sel.last, caret: 2..<10)
        case .link(let url, let title): return link(sel, url, title)
        case .unlink: return unlink(sel)
        case .image(let url, let alt):
            let target = InlineRuns.style(.link(url)).close
            return insert("![" + Self.label(alt) + target, at: Selection(leaves: [sel.last], a: sel.b, b: sel.b))
        }
    }

    /// Whether every selected character, or the caret, has this formatting.
    func isActive(_ kind: Inline.MarkKind, _ sel: Selection) -> Bool {
        if sel.isEmpty { return (sel.typing ?? styles(at: sel.a, in: sel.first)).contains { $0.kind == kind } }
        var any = false
        for (l, a, b) in parts(sel) {
            var r = runs(l)
            let i = r.split(at: a), j = r.split(at: b)
            for run in r.runs[i..<max(i, j)] where !run.raw.allSatisfy(\.isWhitespace) {
                any = true
                if !run.styles.contains(where: { $0.kind == kind }) { return false }
            }
        }
        return any
    }

    func link(at sel: Selection) -> String? {
        for s in styles(at: sel.a, in: sel.first) { if case .link(let url) = s.kind { return url } }
        return address(at: sel)?.url
    }

    /// The plain or bracketed web address the caret is inside, which is a link without any brackets of its own.
    private func address(at sel: Selection) -> (range: Range<Int>, text: Range<Int>, url: String)? {
        guard sel.isEmpty else { return nil }
        for a in sel.first.info.atoms where a.range.lowerBound < sel.a && sel.a < a.range.upperBound {
            if case .autolink(let url, let text) = a.kind {
                // `text` is still relative to its block; with angle brackets it is one character in from each end.
                let shift = a.range.count == text.count ? 0 : 1
                return (a.range, a.range.lowerBound + shift..<a.range.upperBound - shift, url)
            }
        }
        return nil
    }

    private func parts(_ sel: Selection) -> [(Leaf, Int, Int)] {
        sel.leaves.enumerated().compactMap { k, l in
            guard l.info.isInline else { return nil }
            let a = k == 0 ? sel.a : l.s.lowerBound, b = k == sel.leaves.count - 1 ? sel.b : l.s.upperBound
            return a < b ? (l, a, b) : nil
        }
    }

    private func toggle(_ kind: Inline.MarkKind, _ sel: Selection) -> Outcome? {
        let on = isActive(kind, sel)
        if sel.isEmpty {
            guard sel.first.info.isInline else { return nil }
            var typing = sel.typing ?? styles(at: sel.a, in: sel.first)
            if on { typing.removeAll { $0.kind == kind } } else { typing.append(InlineRuns.style(kind)) }
            return Outcome(edits: [], selection: sel.a..<sel.a, typing: typing)
        }
        return restyle(sel) { run, _ in
            if on { run.styles.removeAll { $0.kind == kind } }
            else if !run.styles.contains(where: { $0.kind == kind }) { run.styles.append(InlineRuns.style(kind)) }
        }
    }

    /// Changes the formatting of the selected runs in every leaf.
    private func restyle(_ sel: Selection, _ change: (inout InlineRuns.Run, Leaf) -> Void) -> Outcome? {
        var out = Outcome(edits: [], selection: sel.a..<sel.b)
        for (l, a, b) in parts(sel).reversed() {
            var r = runs(l)
            let i = r.split(at: a), j = r.split(at: b)
            guard i < j else { continue }
            for k in i..<j { change(&r.runs[k], l); r.runs[k].isNew = true }
            let o = replaceInline(l, l.s, r, i..<j)
            // Edits run from the end, so earlier offsets stay valid and later ones move.
            let moved = o.edits[0].text.utf16.count - o.edits[0].range.length
            out.selection = out.edits.isEmpty ? o.selection : o.selection.lowerBound..<out.selection.upperBound + moved
            out.edits += o.edits
        }
        return out.edits.isEmpty ? nil : out
    }

    /// Removes the links in the selection, or the one the caret is in, and keeps their text.
    private func unlink(_ sel: Selection) -> Outcome? {
        guard sel.isEmpty else { return restyle(sel) { run, _ in run.styles.removeAll { if case .link = $0.kind { true } else { false } } } }
        if let old = styles(at: sel.a, in: sel.first).last(where: { if case .link = $0.kind { true } else { false } }) {
            let m = sel.first.info.marks[old.id], at = sel.a - m.open.count
            return Outcome(edits: [(NSRange(m.close), ""), (NSRange(m.open), "")], selection: at..<at)
        }
        guard let old = address(at: sel) else { return nil }
        // An address links itself, unless a backslash breaks it up.
        let text = raw(old.text) as NSString
        let mark = ["://", "@", "."].lazy.map { text.range(of: $0) }.first { $0.location != NSNotFound }?.location ?? 0
        let new = text.replacingCharacters(in: NSRange(location: mark, length: 0), with: "\\"), e = old.range.lowerBound + new.utf16.count
        return Outcome(edits: [(NSRange(old.range), new)], selection: e..<e)
    }

    /// Text for between the brackets of a link or image. A bracket inside it would end it early.
    static func label(_ s: String) -> String { s.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]") }

    private func link(_ sel: Selection, _ url: String, _ title: String?) -> Outcome? {
        if sel.isEmpty {
            if let old = styles(at: sel.a, in: sel.first).last(where: { if case .link = $0.kind { true } else { false } }) {
                // Give the link under the caret a new destination.
                let m = sel.first.info.marks[old.id]
                guard m.open.count == 1 else { return nil }
                return Outcome(edits: [(NSRange(m.close), InlineRuns.style(.link(url)).close)], selection: sel.a..<sel.a)
            }
            if let old = address(at: sel) {
                let new = url.hasPrefix("http") ? "<\(url)>" : "[" + Self.label(url) + InlineRuns.style(.link(url)).close
                let e = old.range.lowerBound + new.utf16.count
                return Outcome(edits: [(NSRange(old.range), new)], selection: e..<e)
            }
            let shown = (title?.isEmpty == false ? title! : url)
            guard shown != url || !url.hasPrefix("http") else { return insert("<\(url)>", at: sel) }
            return insert("[" + Self.label(shown) + InlineRuns.style(.link(url)).close, at: sel)
        }
        return restyle(sel) { run, l in
            run.styles.removeAll { if case .link = $0.kind { true } else { false } }
            run.styles.insert(InlineRuns.style(.link(url), id: 50_000 + l.index), at: 0)
        }
    }

    private func setHeading(_ leaves: [Leaf], _ level: Int, caret: Int) -> Outcome? {
        var o = Outcome(edits: [], selection: caret..<caret)
        for l in leaves.reversed() where l.info.isInline && !Self.isCell(l) {
            let was: Int = if case .heading(let n) = l.info.kind { n } else { 0 }
            guard was != level else { continue }
            var r = runs(l)
            // A heading is one line.
            if level > 0 { for i in r.runs.indices where r.runs[i].content == .lineBreak { r.runs[i].raw = " " } }
            let mark = level > 0 ? String(repeating: "#", count: level) + " " : ""
            let body = r.runs.contains { $0.content == .lineBreak } || level > 0 ? r.write(selecting: 0..<0).text : raw(l.s)
            o.edits.append(minimal(l.block, mark + body))
            if l.s.lowerBound <= caret, caret <= l.s.upperBound {
                let at = min(caret - l.s.lowerBound, body.utf16.count) + l.block.lowerBound + mark.count
                o.selection = at..<at
            }
        }
        return o.edits.isEmpty ? nil : o
    }

    private func list(_ sel: Selection, _ marker: (Int) -> String) -> Outcome? {
        let leaves = sel.leaves.filter { $0.info.isInline && !Self.isCell($0) && ($0.info.containers.last?.isFirst ?? true || { if case .item = $0 { false } else { true } }($0.info.containers.last!.kind)) }
        guard let f = leaves.first, let l = leaves.last else { return nil }
        func item(_ l: Leaf) -> Block.ListItem? { if let c = l.info.containers.last, c.isFirst, case .item(let i, _, _) = c.kind { i } else { nil } }
        let sample = marker(0)
        func same(_ i: Block.ListItem) -> Bool { i.ordered == (sample.first == "1") && (i.task != nil) == sample.contains("[") }
        let items = leaves.compactMap(item)
        if items.count == leaves.count {
            if items.allSatisfy(same) {
                // Already this kind of list: back to paragraphs, one item at a time.
                if leaves.count == 1 {
                    var o = unwrap(f)
                    if let c = o?.selection { let at = c.lowerBound + sel.a - f.s.lowerBound; o!.selection = at..<at }
                    return o
                }
                var o = Outcome(edits: [], selection: 0..<0)
                for (k, leaf) in leaves.enumerated().reversed() {
                    let i = item(leaf)!
                    o.edits.append((NSRange(i.marker.lowerBound..<leaf.s.lowerBound), k > 0 && !raw(max(0, lineStart(i.marker.lowerBound) - 2)..<lineStart(i.marker.lowerBound)).hasPrefix("\n") ? "\n" : ""))
                }
                let at = f.s.lowerBound - (f.s.lowerBound - items[0].marker.lowerBound)
                o.selection = at..<at
                return o
            }
            var o = Outcome(edits: [], selection: 0..<0)
            for (k, leaf) in leaves.enumerated().reversed() {
                let new = marker(k)
                o.edits.append((NSRange(items[k].marker.lowerBound..<leaf.s.lowerBound), new))
            }
            let at = items[0].marker.lowerBound + marker(0).utf16.count + sel.a - f.s.lowerBound
            o.selection = at..<at
            return o
        }
        var out = "", caret = 0, n = 0
        for (k, leaf) in leaves.enumerated() {
            if k > 0 {
                let between = raw(leaves[k - 1].block.upperBound..<(item(leaf)?.marker.lowerBound ?? leaf.block.lowerBound))
                out += between.allSatisfy({ $0.isWhitespace || $0 == ">" }) ? "\n" + leaf.prefix : between
            }
            let m = marker(n)
            n += 1
            let pad = String(repeating: " ", count: m.hasPrefix("- ") ? 2 : m.utf16.count)
            var body = raw(leaf.s)
            if leaf.info.lines.count > 1 {
                body = leaf.info.lines.enumerated().map { i, r in raw(r.lowerBound..<(i + 1 < leaf.info.lines.count ? r.upperBound : r.upperBound)) }.joined(separator: "\n" + leaf.prefix + pad)
            }
            if k == 0 { caret = m.utf16.count + max(0, min(sel.a, leaf.s.upperBound) - leaf.s.lowerBound) }
            out += m + body
        }
        let start = item(f)?.marker.lowerBound ?? f.block.lowerBound
        return Outcome(edits: [(NSRange(start..<max(l.block.upperBound, l.s.upperBound)), out)], selection: start + caret..<start + caret)
    }

    private func quote(_ sel: Selection) -> Outcome? {
        let f = sel.first, l = sel.last
        if let k = f.info.containers.lastIndex(where: { if case .quote = $0.kind { true } else { false } }) {
            return removeQuote(f.info.containers[k], k > 0 ? f.info.containers[k - 1].prefix : "", caret: sel.a)
        }
        guard !Self.isCell(f) else { return nil }
        let start = sel.leaves.count > 1 ? f.info.containers.first?.range.lowerBound ?? f.block.lowerBound : f.block.lowerBound
        let end = sel.leaves.count > 1 ? max(l.info.containers.first?.range.upperBound ?? l.block.upperBound, l.block.upperBound) : max(l.block.upperBound, l.s.upperBound)
        let prefix = sel.leaves.count > 1 ? "" : f.prefix
        let out = "> " + raw(start..<end).components(separatedBy: "\n").enumerated().map { i, line in
            i == 0 ? line : line.hasPrefix(prefix) ? prefix + (line.count == prefix.count ? ">" : "> ") + line.dropFirst(prefix.count) : line.isEmpty ? prefix + ">" : prefix + "> " + line
        }.joined(separator: "\n")
        let before = raw(start..<max(start, sel.a)).filter { $0 == "\n" }.count + 1
        return Outcome(edits: [(NSRange(start..<end), out)], selection: sel.a + before * 2..<sel.a + before * 2)
    }

    private func codeBlock(_ sel: Selection) -> Outcome? {
        let f = sel.first, l = sel.last, p = "\n" + f.prefix
        if case .code(let fenced) = f.info.kind {
            let body = f.info.lines.map(raw).joined(separator: p)
            let start = fenced ? f.block.lowerBound : f.info.lines[0].lowerBound - 4
            return Outcome(edits: [(NSRange(start..<f.block.upperBound), body)], selection: start..<start)
        }
        guard !Self.isCell(f), !Self.isCell(l) else { return nil }
        let start = f.info.containers.last == nil || sel.leaves.count == 1 ? f.block.lowerBound : f.info.containers.first!.range.lowerBound
        let end = max(l.block.upperBound, l.s.upperBound)
        let lead = "```" + p
        let at = start + lead.utf16.count + max(0, sel.a - start)
        return Outcome(edits: [(NSRange(start..<end), lead + raw(start..<end) + p + "```")], selection: at..<at)
    }

    /// Adds a block below `l`, or in its place when it is empty.
    private func addBlock(_ block: String, after l: Leaf, caret: Range<Int>?) -> Outcome {
        let top = Self.isCell(l) ? l.block : l.info.kind == .empty ? l.s : l.block
        let p = l.prefix, blank = "\n" + trimmedPrefix(p)
        let lead = l.info.kind == .empty ? "" : blank + "\n" + p
        let start = l.info.kind == .empty ? top.lowerBound : top.upperBound
        let body = block.replacingOccurrences(of: "\n", with: "\n" + p)
        let tail = blank + "\n" + p
        let at = start + lead.utf16.count
        let end = at + body.utf16.count + tail.utf16.count
        return Outcome(edits: [(NSRange(start..<top.upperBound), lead + body + tail + (isFollowed(top.upperBound) ? "\n" : ""))],
                       selection: caret.map { at + $0.lowerBound..<at + $0.upperBound } ?? end..<end)
    }
}

private extension RichEditor.Outcome {
    func caretBack(_ n: Int) -> Self { var o = self; o.selection = selection.lowerBound - n..<selection.lowerBound - n; return o }
}

private extension String {
    func trimmingTrailingSpaces() -> String { var s = self; while s.last == " " || s.last == "\t" { s.removeLast() }; return s }
    func trimmingLeadingSpaces() -> String { String(drop { $0 == " " || $0 == "\t" }) }
}

extension NSRange { init(_ r: Range<Int>) { self.init(location: r.lowerBound, length: r.count) } }

import AppKit

/// The Markdown text and its formatted form. The text is the only source of truth: every change,
/// from either pane, is an edit of the text, and only the blocks it touches are parsed again.
final class MarkdownDocument {
    /// A change to the formatted text: replace `range` with `string`. Apply patches in order.
    struct Patch { var range: NSRange, string: NSAttributedString }

    /// One top-level block with the blank lines after it. Chunks cover the whole text.
    private struct Chunk {
        var id: Int
        var length: Int, rendered: Int
        /// Reference labels this block looked up, and the ones it defines.
        var labels: Set<String>
        var definitions: [(String, LinkTarget)]
        var colored = false
        /// Where the last edit in this block ended, from its start. See `BlockParser.typedTo`.
        var typedTo: Int?
    }

    let text: NSMutableString
    /// Folder that relative links and images start from.
    var base: URL?
    let undo = EditHistory()

    private var chunks: [Chunk] = []
    private var references: [String: LinkTarget] = [:]
    private var nextID = 0
    /// Layouts of recently used blocks; the rest are rebuilt when asked for.
    private var cache: [Int: Rendered] = [:]

    init(_ string: String, base: URL? = nil, typedTo: Set<Int> = []) {
        text = NSMutableString(string: string)
        self.base = base
        _ = rebuild(rendering: false, typedTo: typedTo)
    }

    private func units(_ r: NSRange) -> [UInt16] {
        guard r.length > 0 else { return [] }
        return [UInt16](unsafeUninitializedCapacity: r.length) { buffer, count in
            text.getCharacters(buffer.baseAddress!, range: r)
            count = r.length
        }
    }

    // MARK: Whole document

    /// The complete formatted text.
    func renderAll() -> NSAttributedString { rebuild(rendering: true, typedTo: typedTo) }

    private func rebuild(rendering: Bool, typedTo: Set<Int>) -> NSAttributedString {
        let u = units(NSRange(location: 0, length: text.length))
        let tops = BlockParser(u, typedTo: typedTo).parseTop(atStart: true, atEnd: true)
        cache.removeAll()
        chunks = tops.enumerated().map { i, t in
            makeChunk(u, t, end: i + 1 < tops.count ? tops[i + 1].start : u.count, typedTo)
        }
        collectReferences()
        let out = NSMutableAttributedString()
        guard rendering else { return out }
        for (i, t) in tops.enumerated() {
            autoreleasepool {
                let s = render(u, t.blocks, chunk: i).string
                chunks[i].rendered = s.length
                out.append(s)
            }
        }
        return out
    }

    private func makeChunk(_ u: [UInt16], _ t: BlockParser.Top, end: Int, _ typedTo: Set<Int>) -> Chunk {
        nextID += 1
        let parser = BlockParser(u)
        var definitions: [(String, LinkTarget)] = []
        func walk(_ blocks: [Block]) {
            for b in blocks {
                switch b.kind {
                case .definition:
                    if let d = parser.definition(.init(pos: b.range.lowerBound, end: b.range.upperBound)) { definitions.append((d.label, LinkTarget(url: d.destination, title: d.title))) }
                case .footnote(let l): definitions.append(("^" + InlineParser.normalize(string(u, l)), LinkTarget(url: "")))
                default: break
                }
                walk(b.children)
            }
        }
        walk(t.blocks)
        return Chunk(id: nextID, length: end - t.start, rendered: 0, labels: [], definitions: definitions, typedTo: typedTo.filter { $0 > t.start && $0 <= end }.max().map { $0 - t.start })
    }

    private func collectReferences() {
        references.removeAll()
        for c in chunks { for (label, target) in c.definitions where references[label] == nil { references[label] = target } }
    }

    private func render(_ u: [UInt16], _ blocks: [Block], chunk i: Int) -> Rendered {
        var labels = Set<String>()
        let r = Renderer.render(u, blocks, base: base) { [references] label in
            labels.insert(label)
            return references[label]
        }
        chunks[i].labels = labels
        return r
    }

    // MARK: Editing

    /// Replaces `range` of the text and returns what changed in the formatted text.
    func edit(_ range: NSRange, with replacement: String) -> [Patch] {
        let first = chunkIndex(source: range.location), last = chunkIndex(source: range.upperBound)
        // The block before may absorb the edited one. An opening --- can become front matter from afar.
        let from = text.hasPrefix("---\n") && last > 0 && !isFrontMatter ? 0 : max(0, first - 1)
        let start = sourceOffset(chunk: from)
        text.replaceCharacters(in: range, with: replacement)
        let delta = (replacement as NSString).length - range.length
        let editEnd = range.upperBound + delta

        var reach = 2
        while true {
            let limit = min(chunks.count, last + 1 + reach)
            let atEnd = limit == chunks.count
            var boundary = sourceOffset(chunk: last) + chunks[last].length
            // Old block starts after the edit, by their new position.
            var starts: [Int: Int] = [:]
            for j in last + 1..<max(last + 1, limit) { starts[boundary + delta] = j; boundary += chunks[j].length }
            let u = units(NSRange(location: start, length: boundary + delta - start))
            let typedTo: Set = [editEnd - start]
            let tops = BlockParser(u, typedTo: typedTo).parseTop(atStart: start == 0, atEnd: atEnd)
            var keep = tops.count, resume = chunks.count
            if let k = tops.indices.first(where: { start + tops[$0].start >= editEnd && starts[start + tops[$0].start] != nil }) {
                keep = k
                resume = starts[start + tops[k].start]!
            } else if !atEnd {
                reach *= 4
                continue
            }
            return replaceChunks(from..<resume, with: Array(tops[..<keep]), u, end: keep < tops.count ? tops[keep].start : u.count, typedTo)
        }
    }

    private func replaceChunks(_ old: Range<Int>, with tops: [BlockParser.Top], _ u: [UInt16], end: Int, _ typedTo: Set<Int>) -> [Patch] {
        let at = renderedOffset(chunk: old.lowerBound)
        let oldLength = chunks[old].reduce(0) { $0 + $1.rendered }
        let before = chunks[old].flatMap(\.definitions)
        for c in chunks[old] { cache[c.id] = nil }
        let new = tops.enumerated().map { i, t in makeChunk(u, t, end: i + 1 < tops.count ? tops[i + 1].start : end, typedTo) }
        chunks.replaceSubrange(old, with: new)
        let after = new.flatMap(\.definitions)
        var changed = Set<String>()
        if !before.elementsEqual(after, by: { $0.0 == $1.0 && $0.1 == $1.1 }) {
            let was = references
            collectReferences()
            changed = Set(was.keys).union(references.keys).filter { was[$0] != references[$0] }
        }
        let out = NSMutableAttributedString()
        for (k, t) in tops.enumerated() {
            let s = render(u, t.blocks, chunk: old.lowerBound + k).string
            chunks[old.lowerBound + k].rendered = s.length
            out.append(s)
        }
        var patches = [Patch(range: NSRange(location: at, length: oldLength), string: out)]
        // Links elsewhere that use a definition that changed.
        if !changed.isEmpty {
            for i in chunks.indices where !(old.lowerBound..<old.lowerBound + tops.count).contains(i) && !chunks[i].labels.isDisjoint(with: changed) {
                cache[chunks[i].id] = nil
                let was = chunks[i].rendered
                let s = layout(i).string
                chunks[i].rendered = s.length
                patches.append(Patch(range: NSRange(location: renderedOffset(chunk: i), length: was), string: s))
            }
        }
        return patches
    }

    private var isFrontMatter: Bool {
        guard case .frontMatter? = layout(0).leaves.first?.kind else { return false }
        return true
    }

    // MARK: Positions

    var chunkCount: Int { chunks.count }
    /// Where typing ended, in every block that remembers it.
    var typedTo: Set<Int> {
        var out: Set<Int> = [], at = 0
        for c in chunks { if let t = c.typedTo { out.insert(at + t) }; at += c.length }
        return out
    }
    var renderedLength: Int { chunks.reduce(0) { $0 + $1.rendered } }

    func sourceOffset(chunk i: Int) -> Int { var o = 0; for k in 0..<i { o += chunks[k].length }; return o }
    func renderedOffset(chunk i: Int) -> Int { var o = 0; for k in 0..<i { o += chunks[k].rendered }; return o }

    func chunkIndex(source offset: Int) -> Int {
        var o = 0
        for i in chunks.indices { o += chunks[i].length; if offset < o { return i } }
        return max(0, chunks.count - 1)
    }
    func chunkIndex(rendered offset: Int) -> Int {
        var o = 0
        for i in chunks.indices { o += chunks[i].rendered; if offset < o { return i } }
        return chunks.lastIndex { $0.rendered > 0 } ?? max(0, chunks.count - 1)
    }

    /// The formatted form of one chunk, with its map to the source.
    func layout(_ i: Int) -> Rendered {
        if let r = cache[chunks[i].id] { return r }
        let u = units(NSRange(location: sourceOffset(chunk: i), length: chunks[i].length))
        let blocks = BlockParser(u, typedTo: Set([chunks[i].typedTo].compactMap { $0 })).parseTop(atStart: i == 0, atEnd: i == chunks.count - 1).flatMap(\.blocks)
        let r = render(u, blocks, chunk: i)
        if cache.count > 24 { cache.removeAll() }
        cache[chunks[i].id] = r
        return r
    }

    /// Drops everything that can be rebuilt.
    func releaseMemory() { cache.removeAll() }

    // MARK: Source colors

    func resetColors() { for i in chunks.indices { chunks[i].colored = false } }

    /// Colors for the source of a chunk the first time it is asked for, then nil.
    func takeColors(chunk i: Int) -> (range: NSRange, colors: [(NSRange, NSColor)])? {
        guard !chunks[i].colored else { return nil }
        chunks[i].colored = true
        let base = sourceOffset(chunk: i)
        let r = layout(i)
        var out: [(NSRange, NSColor)] = []
        func add(_ r: Range<Int>, _ c: NSColor) { if !r.isEmpty { out.append((NSRange(location: base + r.lowerBound, length: r.count), c)) } }
        for l in r.leaves {
            for c in l.containers where c.isFirst {
                switch c.kind {
                case .item(let item, _, _): add(item.marker, Theme.pink); if let t = item.task { add(t, Theme.purple) }
                case .quote: add(c.range, Theme.yellow)
                case .footnote: add(c.range.lowerBound..<l.s.lowerBound, Theme.cyan)
                }
            }
            switch l.kind {
            case .heading: add(l.block, Theme.purple)
            case .code(let fenced): if fenced { add(l.block, Theme.comment) }; add(l.s, Theme.green)
            case .frontMatter: add(l.block, Theme.comment)
            case .html: add(l.block, Theme.muted)
            case .rule: add(l.block, Theme.comment)
            case .cell(let row, _): if row == 0, l.r.lowerBound == r.leaves.first(where: { $0.block == l.block })?.r.lowerBound { add(l.block, Theme.comment) }; add(l.s, row == 0 ? Theme.purple : Theme.foreground)
            case .paragraph, .empty: break
            }
            for m in l.marks {
                let all = m.open.lowerBound..<m.close.upperBound, inner = m.open.upperBound..<m.close.lowerBound
                switch m.kind {
                case .strong: add(all, Theme.orange)
                case .emphasis: add(all, Theme.yellow)
                case .code, .keyboard: add(all, Theme.green)
                case .link: add(m.open, Theme.comment); add(inner, Theme.cyan); add(m.close, Theme.comment)
                case .strike: add(all, Theme.muted)
                default: add(m.open, Theme.comment); add(m.close, Theme.comment)
                }
            }
            for a in l.atoms {
                switch a.kind {
                case .autolink: add(a.range, Theme.cyan)
                case .image, .footnote: add(a.range, Theme.cyan)
                case .hidden, .replaced: add(a.range, Theme.comment)
                default: break
                }
            }
        }
        return (NSRange(location: base, length: chunks[i].length), out)
    }
}

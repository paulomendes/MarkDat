import Foundation

/// The text of one leaf as runs of raw source, each with the formatting around it.
/// Editing runs and writing them back keeps delimiters balanced whatever the edit was.
struct InlineRuns {
    struct Style {
        var kind: Inline.MarkKind
        var open: String, close: String
        /// Tells one link from the next. Emphasis of the same kind is interchangeable.
        var id: Int
        func matches(_ o: Style) -> Bool { kind == o.kind && (id == o.id || InlineRuns.isEmphasis(kind) && !open.hasPrefix("<") && !o.open.hasPrefix("<")) }
    }
    enum Content { case text, atom, lineBreak }
    struct Run {
        var raw: String
        var content: Content = .text
        var styles: [Style]
        /// Source this run was read from, empty for new text.
        var source: Range<Int>
        var isNew = false
    }

    var runs: [Run] = []

    static func isEmphasis(_ k: Inline.MarkKind) -> Bool { k == .strong || k == .emphasis || k == .strike }

    static func style(_ kind: Inline.MarkKind, id: Int = -1) -> Style {
        switch kind {
        case .strong: Style(kind: kind, open: "**", close: "**", id: id)
        case .emphasis: Style(kind: kind, open: "*", close: "*", id: id)
        case .strike: Style(kind: kind, open: "~~", close: "~~", id: id)
        case .code: Style(kind: kind, open: "`", close: "`", id: id)
        case .link(let url):
            Style(kind: kind, open: "[", close: "](" + (url.contains(where: { $0.isWhitespace || $0 == "(" || $0 == ")" }) ? "<\(url)>" : url) + ")", id: id)
        case .underline: Style(kind: kind, open: "<u>", close: "</u>", id: id)
        case .keyboard: Style(kind: kind, open: "<kbd>", close: "</kbd>", id: id)
        case .sub: Style(kind: kind, open: "<sub>", close: "</sub>", id: id)
        case .sup: Style(kind: kind, open: "<sup>", close: "</sup>", id: id)
        case .highlight: Style(kind: kind, open: "<mark>", close: "</mark>", id: id)
        }
    }

    /// - Parameter text: returns the source in a range. Marks and atoms use the same offsets.
    init(content: Range<Int>, marks: [Inline.Mark], atoms: [Inline.Atom], text: (Range<Int>) -> String) {
        var events: [(Range<Int>, Int, Int)] = []
        for (i, m) in marks.enumerated() { events.append((m.open, 1, i)); events.append((m.close, 0, i)) }
        for (i, a) in atoms.enumerated() { events.append((a.range, 2, i)) }
        events.sort { ($0.0.lowerBound, $0.1) < ($1.0.lowerBound, $1.1) }
        var stack: [Style] = []
        var pos = content.lowerBound
        for (r, order, i) in events where r.lowerBound >= pos {
            if r.lowerBound > pos { runs.append(Run(raw: text(pos..<r.lowerBound), styles: stack, source: pos..<r.lowerBound)) }
            pos = max(pos, r.upperBound)
            switch order {
            case 1: stack.append(Style(kind: marks[i].kind, open: text(marks[i].open), close: text(marks[i].close), id: i))
            case 0: stack.removeAll { $0.id == i }
            default:
                var content = Content.atom
                switch atoms[i].kind { case .softBreak, .hardBreak: if text(r).contains("\n") { content = .lineBreak }; default: break }
                runs.append(Run(raw: text(r), content: content, styles: stack, source: r))
            }
        }
        if pos < content.upperBound { runs.append(Run(raw: text(pos..<content.upperBound), styles: stack, source: pos..<content.upperBound)) }
    }

    init(runs: [Run]) { self.runs = runs }

    /// Index of the run that starts at source offset `s`, splitting a run if needed.
    mutating func split(at s: Int) -> Int {
        for i in runs.indices where runs[i].source.lowerBound < s && s < runs[i].source.upperBound {
            guard runs[i].content == .text else { return i + 1 }
            let k = s - runs[i].source.lowerBound
            var tail = runs[i]
            let raw = runs[i].raw as NSString
            tail.raw = raw.substring(from: k)
            tail.source = s..<runs[i].source.upperBound
            runs[i].raw = raw.substring(to: k)
            runs[i].source = runs[i].source.lowerBound..<s
            runs.insert(tail, at: i + 1)
            return i + 1
        }
        return runs.firstIndex { $0.source.lowerBound >= s } ?? runs.count
    }

    // MARK: Writing

    /// Writes the runs as Markdown. `selection` holds run indices; the result gives their offsets.
    func write(selecting selection: Range<Int>) -> (text: String, selection: Range<Int>) {
        // A caret belongs to the text before it, so it stays inside the formatting it follows.
        let before = selection.isEmpty ? runs[..<min(selection.lowerBound, runs.count)].lastIndex { !$0.raw.isEmpty } : nil
        let tagged = runs.enumerated().map { (run: $0.element, inSelection: selection.contains($0.offset) || $0.offset == before) }.filter { !$0.run.raw.isEmpty }
        var r = tagged.map(\.run), sel = tagged.map(\.inSelection)
        let isEdited = runs.contains(where: \.isNew)
        if isEdited { Self.tidy(&r, &sel) }
        var pieces = Self.join(r, html: false, asWritten: !isEdited)
        if isEdited, !Self.reads(pieces.text, like: r) {
            let html = Self.join(r, html: true)
            if Self.reads(html.text, like: r) { pieces = html }
        }
        let units = pieces.starts
        if selection.isEmpty {
            if let i = sel.lastIndex(of: true) { return (pieces.text, units[i].upperBound..<units[i].upperBound) }
            let at = units.first?.lowerBound ?? 0
            return (pieces.text, at..<at)
        }
        guard let a = sel.firstIndex(of: true), let b = sel.lastIndex(of: true) else { return (pieces.text, 0..<0) }
        return (pieces.text, units[a].lowerBound..<units[b].upperBound)
    }

    private static func isBlank(_ r: Run) -> Bool { r.content == .lineBreak || r.content == .text && r.raw.allSatisfy(\.isWhitespace) }

    /// Moves spaces out of emphasis edges, where Markdown does not allow them, joins formatted
    /// words that new text connects, and nests longer formatting outside shorter.
    private static func tidy(_ r: inout [Run], _ sel: inout [Bool]) {
        for kind in [Inline.MarkKind.strong, .emphasis, .strike] {
            func has(_ i: Int) -> Bool { r.indices.contains(i) && r[i].styles.contains { $0.kind == kind } }
            for i in r.indices where !has(i) && isBlank(r[i]) && has(i - 1) && has(i + 1) && (r[i].isNew || r[i - 1].isNew || r[i + 1].isNew) {
                r[i].styles = r[i - 1].styles.filter { s in r[i + 1].styles.contains { $0.matches(s) } }
            }
            var i = 0
            while i < r.count {
                guard has(i) else { i += 1; continue }
                var e = i
                while has(e + 1) { e += 1 }
                func clear(_ k: Int) { r[k].styles.removeAll { $0.kind == kind } }
                // Leading edge
                while i <= e {
                    if isBlank(r[i]) { clear(i); i += 1; continue }
                    let lead = r[i].content == .text ? r[i].raw.prefix(while: \.isWhitespace) : ""
                    if !lead.isEmpty {
                        var head = r[i]
                        head.raw = String(lead)
                        r[i].raw.removeFirst(lead.count)
                        r.insert(head, at: i); sel.insert(sel[i], at: i)
                        clear(i)
                        i += 1; e += 1
                    }
                    break
                }
                // Trailing edge
                var t = e
                while t >= i {
                    if isBlank(r[t]) { clear(t); t -= 1; continue }
                    let tail = r[t].content == .text ? String(r[t].raw.reversed().prefix(while: \.isWhitespace).reversed()) : ""
                    if !tail.isEmpty {
                        var end = r[t]
                        end.raw = tail
                        r[t].raw.removeLast(tail.count)
                        r.insert(end, at: t + 1); sel.insert(sel[t], at: t + 1)
                        clear(t + 1)
                        e += 1
                    }
                    break
                }
                i = e + 1
            }
        }
        // Longest extent outermost; code always innermost.
        func extent(_ i: Int, _ s: Style) -> Int {
            var a = i, b = i
            while a > 0, r[a - 1].styles.contains(where: { $0.matches(s) }) { a -= 1 }
            while b + 1 < r.count, r[b + 1].styles.contains(where: { $0.matches(s) }) { b += 1 }
            return b - a
        }
        for i in r.indices where r[i].styles.count > 1 {
            let ranked = r[i].styles.enumerated().map { (k, s) in (s, s.kind == .code ? -1 : extent(i, s), k) }
            r[i].styles = ranked.sorted { ($1.1, $0.2) < ($0.1, $1.2) }.map(\.0)
        }
    }

    /// - Parameter asWritten: keeps every delimiter exactly as it was read.
    private static func join(_ r: [Run], html: Bool, asWritten: Bool = false) -> (text: String, starts: [Range<Int>]) {
        var out = ""
        var length = 0
        var starts: [Range<Int>] = []
        var stack: [Style] = []
        func add(_ s: String) { out += s; length += s.utf16.count }
        func tag(_ s: Style, open: Bool) -> String {
            if html, s.kind == .strong { return open ? "<strong>" : "</strong>" }
            if html, s.kind == .emphasis { return open ? "<em>" : "</em>" }
            return open ? s.open : s.close
        }
        for (i, run) in r.enumerated() {
            var keep = 0
            while keep < stack.count, keep < run.styles.count, asWritten ? stack[keep].id == run.styles[keep].id : stack[keep].matches(run.styles[keep]) { keep += 1 }
            while stack.count > keep { add(tag(stack.removeLast(), open: false)) }
            for var s in run.styles[keep...] {
                // Underscores do not work inside a word.
                if !asWritten, s.open.hasPrefix("_"), out.last?.isLetter == true || out.last?.isNumber == true || endsInsideWord(r, from: i, s) {
                    s.open = String(repeating: "*", count: s.open.count); s.close = s.open
                }
                if !asWritten, s.kind == .code, s.open.allSatisfy({ $0 == "`" }) { s = codeStyle(s, r, i) }
                add(tag(s, open: true))
                stack.append(s)
            }
            starts.append(length..<length + run.raw.utf16.count)
            add(run.raw)
        }
        while let s = stack.popLast() { add(tag(s, open: false)) }
        return (out, starts)
    }

    private static func endsInsideWord(_ r: [Run], from i: Int, _ s: Style) -> Bool {
        var e = i
        while e + 1 < r.count, r[e + 1].styles.contains(where: { $0.matches(s) }) { e += 1 }
        guard e + 1 < r.count, let c = r[e + 1].raw.first else { return false }
        return c.isLetter || c.isNumber
    }

    /// A code fence longer than any run of backticks inside.
    private static func codeStyle(_ s: Style, _ r: [Run], _ i: Int) -> Style {
        var body = "", e = i
        while e < r.count, r[e].styles.contains(where: { $0.matches(s) }) { body += r[e].raw; e += 1 }
        var longest = 0, n = 0
        for c in body { n = c == "`" ? n + 1 : 0; longest = max(longest, n) }
        guard longest >= s.open.filter({ $0 == "`" }).count else { return s }
        var s = s
        let fence = String(repeating: "`", count: longest + 1)
        s.open = fence + " "; s.close = " " + fence
        return s
    }

    /// Whether `text` parses back to the formatting that `r` asks for.
    static func reads(_ text: String, like r: [Run]) -> Bool {
        // Line breaks carry container prefixes, which the inline parser never sees.
        guard !r.contains(where: { $0.content == .lineBreak }) else {
            let flat = r.map { run -> Run in var run = run; if run.content == .lineBreak { run.raw = " "; run.content = .text }; return run }
            return reads(join(flat, html: text.contains("<strong>") || text.contains("<em>")).text, like: flat)
        }
        let u = Array(text.utf16)
        let parsed = InlineParser.parse(u, lines: [0..<u.count]) { _ in LinkTarget(url: "") }
        let back = InlineRuns(content: 0..<u.count, marks: parsed.marks, atoms: parsed.atoms) { String(decoding: u[$0], as: UTF16.self) }
        func flat(_ r: [Run]) -> [String] {
            r.flatMap { run in
                let k = run.styles.map { s -> String in
                    switch s.kind { case .strong: "b"; case .emphasis: "i"; case .strike: "s"; case .code: "c"; default: "" }
                }
                let key = Set(k).sorted().joined()
                return run.raw.map { key + "|" + String($0) }
            }
        }
        return flat(back.runs) == flat(r)
    }
}

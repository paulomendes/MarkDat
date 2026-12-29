import Foundation

/// The result of parsing the text of one block. Ranges are source offsets.
struct Inline {
    enum MarkKind: Equatable {
        case strong, emphasis, strike, code, link(String), underline, keyboard, sub, sup, highlight
    }
    /// A formatted stretch of text: the hidden characters that open it and close it.
    struct Mark { var kind: MarkKind; var open: Range<Int>; var close: Range<Int> }

    enum AtomKind {
        case softBreak, hardBreak
        /// Source that shows as other text, such as `\*` or `&amp;`.
        case replaced(String)
        /// A bare or bracketed URL. `text` is the visible part.
        case autolink(url: String, text: Range<Int>)
        case image(alt: String, url: String, width: Double?)
        case footnote(String)
        case hidden
    }
    /// Source that is shown as a unit.
    struct Atom { var kind: AtomKind; var range: Range<Int> }

    var marks: [Mark] = []
    var atoms: [Atom] = []
}

struct LinkTarget: Equatable { var url: String; var title: String? }

/// The CommonMark inline algorithm, with GitHub strikethrough, autolinks and footnotes.
struct InlineParser {
    private let u: [UInt16]
    /// Text of the block with container prefixes removed, and the source offset of each unit.
    private var b: [UInt16] = [], map: [Int] = []
    private let resolve: (String) -> LinkTarget?
    private let htmlOnly: Bool
    private var out = Inline()

    private struct Delimiter { var ch: UInt16, start: Int, end: Int, canOpen: Bool, canClose: Bool, original: Int, alive = true }
    private struct Bracket { var pos: Int, image: Bool, delimiters: Int, active = true }
    private var delimiters: [Delimiter] = []
    private var brackets: [Bracket] = []
    private var tags: [(name: String, range: Range<Int>, atom: Int)] = []

    /// - Parameter resolve: looks up a normalized reference label; footnotes are asked for as `^label`.
    static func parse(_ u: [UInt16], lines: [Range<Int>], htmlOnly: Bool = false, resolve: @escaping (String) -> LinkTarget?) -> Inline {
        var p = InlineParser(u: u, htmlOnly: htmlOnly, resolve: resolve)
        for (i, l) in lines.enumerated() {
            if i > 0 { p.b.append(Ch.lf); p.map.append(lines[i - 1].upperBound) }
            p.b.append(contentsOf: u[l])
            p.map.append(contentsOf: l)
        }
        p.map.append(lines.last?.upperBound ?? 0)
        p.run()
        return p.out
    }

    private init(u: [UInt16], htmlOnly: Bool, resolve: @escaping (String) -> LinkTarget?) { self.u = u; self.htmlOnly = htmlOnly; self.resolve = resolve }

    /// Source range of buffer range `r`. The end follows the last unit, not the start of the next line.
    private func src(_ r: Range<Int>) -> Range<Int> {
        r.isEmpty ? map[r.lowerBound]..<map[r.lowerBound] : map[r.lowerBound]..<map[r.upperBound - 1] + 1
    }
    private mutating func atom(_ k: Inline.AtomKind, _ r: Range<Int>) { out.atoms.append(.init(kind: k, range: src(r))) }

    private mutating func run() {
        var i = 0
        let n = b.count
        while i < n {
            let c = b[i]
            if htmlOnly, c != Ch.lt, c != Ch.amp, c != Ch.lf { i += 1; continue }
            switch c {
            case Ch.backslash:
                if i + 1 < n, b[i + 1] == Ch.lf { lineBreak(i, hard: true, next: i + 2); i += 2 }
                else if i + 1 < n, Ch.isPunct(b[i + 1]) { atom(.replaced(string(b, i + 1..<i + 2)), i..<i + 2); i += 2 }
                else { i += 1 }
            case Ch.lf:
                var s = i
                while s > 0, Ch.isSpace(b[s - 1]) { s -= 1 }
                lineBreak(s, hard: i - s >= 2 && b[i - 1] == Ch.space, next: i + 1)
                i += 1
            case Ch.backtick: i = codeSpan(i)
            case Ch.lt: i = angle(i)
            case Ch.amp: i = entity(i)
            case Ch.star, Ch.underscore, Ch.tilde: i = delimiterRun(i)
            case Ch.bang where i + 1 < n && b[i + 1] == Ch.lbracket:
                brackets.append(Bracket(pos: i, image: true, delimiters: delimiters.count)); i += 2
            case Ch.lbracket: i = openBracket(i)
            case Ch.rbracket: i = closeBracket(i)
            case 104, 119, 72, 87: i = bareLink(i) // h, w
            default: i += 1
            }
        }
        processEmphasis(from: 0)
    }

    private mutating func lineBreak(_ s: Int, hard: Bool, next: Int) {
        // Up to the first character of the next line, so container prefixes belong to the break.
        out.atoms.append(.init(kind: hard ? .hardBreak : .softBreak, range: map[s]..<map[min(next, map.count - 1)]))
    }

    // MARK: Code, HTML, entities, links

    private mutating func codeSpan(_ i: Int) -> Int {
        var e = i
        while e < b.count, b[e] == Ch.backtick { e += 1 }
        let count = e - i
        var p = e
        while p < b.count {
            guard b[p] == Ch.backtick else { p += 1; continue }
            var q = p
            while q < b.count, b[q] == Ch.backtick { q += 1 }
            if q - p == count {
                var s = e, t = p
                if t - s > 2, b[s] == Ch.space, b[t - 1] == Ch.space, b[s..<t].contains(where: { $0 != Ch.space }) { s += 1; t -= 1 }
                for k in s..<t where b[k] == Ch.lf { lineBreak(k, hard: false, next: k + 1) }
                out.marks.append(.init(kind: .code, open: src(i..<s), close: src(t..<q)))
                return q
            }
            p = q
        }
        return e
    }

    private static let styleTags: [String: Inline.MarkKind] = ["b": .strong, "strong": .strong, "i": .emphasis, "em": .emphasis, "u": .underline, "ins": .underline, "s": .strike, "del": .strike, "strike": .strike, "code": .code, "tt": .code, "samp": .code, "kbd": .keyboard, "sub": .sub, "sup": .sup, "mark": .highlight, "a": .link("")]

    private mutating func angle(_ i: Int) -> Int {
        // <https://…> and <name@host>
        if !htmlOnly, let e = b[i...].firstIndex(of: Ch.gt), e > i + 1, !b[i + 1..<e].contains(where: { Ch.isSpace($0) || $0 == Ch.lf || $0 == Ch.lt }) {
            let text = string(b, i + 1..<e)
            let scheme = text.prefix { $0 != ":" }
            if scheme.count < text.count, scheme.count >= 2, scheme.first!.isLetter, scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }) {
                atom(.autolink(url: text, text: src(i + 1..<e)), i..<e + 1); return e + 1
            }
            if text.contains("@"), !text.contains("/"), !text.hasPrefix("@"), text.contains(".") {
                atom(.autolink(url: "mailto:" + text, text: src(i + 1..<e)), i..<e + 1); return e + 1
            }
        }
        guard let e = Self.htmlTag(b, i, b.count) else { return i + 1 }
        let raw = string(b, i..<e)
        let closing = raw.hasPrefix("</")
        let name = raw.dropFirst(closing ? 2 : 1).prefix { $0.isLetter || $0.isNumber }.lowercased()
        let r = i..<e
        if name == "br" { atom(.hardBreak, r); return e }
        if name == "img", let url = Self.attribute("src", raw) {
            atom(.image(alt: Self.attribute("alt", raw) ?? "", url: url, width: Self.attribute("width", raw).flatMap { Double($0.replacingOccurrences(of: "px", with: "")) }), r)
            return e
        }
        if closing, let k = tags.lastIndex(where: { $0.name == name }) {
            var kind = Self.styleTags[name]!
            if name == "a" { kind = .link(Self.attribute("href", string(b, tags[k].range)) ?? "") }
            out.atoms.remove(at: tags[k].atom)
            for j in k + 1..<max(k + 1, tags.count) { tags[j].atom -= 1 }
            out.marks.append(.init(kind: kind, open: src(tags[k].range), close: src(r)))
            tags.remove(at: k)
            return e
        }
        if !closing, Self.styleTags[name] != nil { tags.append((name, r, out.atoms.count)) }
        // In an HTML block, block-level tags start a new line.
        let breaks = htmlOnly && BlockParser.blockTags.contains(name) && (closing || name == "li" || name == "tr")
        atom(breaks ? .hardBreak : .hidden, r)
        return e
    }

    /// End of the tag, comment or declaration that starts at `i`.
    static func htmlTag(_ b: [UInt16], _ i: Int, _ n: Int) -> Int? {
        guard i + 1 < n, b[i] == Ch.lt else { return nil }
        var p = i + 1
        if b[p] == Ch.bang {
            if p + 2 < n, b[p + 1] == Ch.minus, b[p + 2] == Ch.minus {
                p += 3
                while p + 2 < n { if b[p] == Ch.minus, b[p + 1] == Ch.minus, b[p + 2] == Ch.gt { return p + 3 }; p += 1 }
                return nil
            }
            guard p + 1 < n, Ch.isAlpha(b[p + 1]) else { return nil }
            return b[p..<n].firstIndex(of: Ch.gt).map { $0 + 1 }
        }
        let closing = b[p] == Ch.slash
        if closing { p += 1 }
        guard p < n, Ch.isAlpha(b[p]) else { return nil }
        while p < n, Ch.isAlnum(b[p]) || b[p] == Ch.minus { p += 1 }
        guard p < n, b[p] == Ch.gt || b[p] == Ch.slash || Ch.isSpace(b[p]) || b[p] == Ch.lf else { return nil }
        while p < n {
            let c = b[p]
            if c == Ch.gt { return p + 1 }
            if c == Ch.lt { return nil }
            if c == Ch.quote || c == Ch.apos {
                if closing { return nil }
                guard let q = b[(p + 1)..<n].firstIndex(of: c) else { return nil }
                p = q
            }
            p += 1
        }
        return nil
    }

    static func attribute(_ name: String, _ tag: String) -> String? {
        guard let r = tag.range(of: "(?i)\\s\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", options: .regularExpression) else { return nil }
        let value = tag[r].drop { $0 != "=" }.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
        return decode(value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
    }

    private static let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}", "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "bull": "•", "middot": "·", "times": "×", "divide": "÷", "plusmn": "±", "deg": "°", "para": "¶", "sect": "§", "larr": "←", "uarr": "↑", "rarr": "→", "darr": "↓", "harr": "↔", "rArr": "⇒", "lArr": "⇐", "hArr": "⇔", "ne": "≠", "le": "≤", "ge": "≥", "asymp": "≈", "infin": "∞", "sum": "∑", "prod": "∏", "radic": "√", "part": "∂", "int": "∫", "micro": "µ", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "frac12": "½", "frac14": "¼", "frac34": "¾", "sup1": "¹", "sup2": "²", "sup3": "³", "ordf": "ª", "ordm": "º", "iexcl": "¡", "iquest": "¿", "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "Delta": "Δ", "epsilon": "ε", "theta": "θ", "lambda": "λ", "mu": "μ", "pi": "π", "sigma": "σ", "Sigma": "Σ", "phi": "φ", "omega": "ω", "Omega": "Ω", "check": "✓", "hearts": "♥", "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwj": "\u{200d}", "zwnj": "\u{200c}", "shy": "\u{ad}", "aacute": "á", "Aacute": "Á", "agrave": "à", "acirc": "â", "atilde": "ã", "Atilde": "Ã", "auml": "ä", "aring": "å", "aelig": "æ", "ccedil": "ç", "Ccedil": "Ç", "eacute": "é", "Eacute": "É", "egrave": "è", "ecirc": "ê", "euml": "ë", "iacute": "í", "ntilde": "ñ", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø", "szlig": "ß", "uacute": "ú", "uuml": "ü"]

    static func entityValue(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let hex = name.dropFirst().first == "x" || name.dropFirst().first == "X"
            guard let v = hex ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst()) else { return nil }
            return String(UnicodeScalar(v == 0 ? 0xFFFD : v).map(Character.init) ?? "\u{FFFD}")
        }
        return entities[name]
    }

    private mutating func entity(_ i: Int) -> Int {
        guard let e = b[i..<min(b.count, i + 12)].firstIndex(of: Ch.semi), e > i + 1, let v = Self.entityValue(string(b, i + 1..<e)) else { return i + 1 }
        atom(.replaced(v), i..<e + 1)
        return e + 1
    }

    /// Resolves backslash escapes and entities in a URL or title.
    static func decode(_ s: String) -> String {
        guard s.contains("\\") || s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if s[i] == "\\", next < s.endIndex, let a = s[next].asciiValue, Ch.isPunct(UInt16(a)) {
                out.append(s[next]); i = s.index(after: next); continue
            }
            if s[i] == "&", let semi = s[i...].firstIndex(of: ";"), let v = entityValue(String(s[next..<semi])) {
                out += v; i = s.index(after: semi); continue
            }
            out.append(s[i]); i = next
        }
        return out
    }

    private mutating func bareLink(_ i: Int) -> Int {
        if i > 0, Ch.isAlnum(b[i - 1]) || b[i - 1] == Ch.slash || b[i - 1] == Ch.underscore { return i + 1 }
        let head = string(b, i..<min(b.count, i + 8)).lowercased()
        let prefix = head.hasPrefix("https://") ? 8 : head.hasPrefix("http://") ? 7 : head.hasPrefix("www.") ? 4 : 0
        guard prefix > 0 else { return i + 1 }
        var e = i + prefix
        while e < b.count, !Ch.isSpace(b[e]), b[e] != Ch.lf, b[e] != Ch.lt { e += 1 }
        // Trailing punctuation and an unmatched closing parenthesis are not part of the link.
        while e > i + prefix {
            let c = b[e - 1]
            if [Ch.dot, 44, Ch.colon, Ch.semi, Ch.bang, 63, Ch.quote, Ch.apos, Ch.star, Ch.underscore, Ch.tilde, Ch.rbracket].contains(c) { e -= 1; continue }
            if c == Ch.rparen, b[i..<e].filter({ $0 == Ch.rparen }).count > b[i..<e].filter({ $0 == Ch.lparen }).count { e -= 1; continue }
            break
        }
        guard e > i + prefix, Ch.isAlnum(b[i + prefix]) || b[i + prefix] > 127 || b[i + prefix] == Ch.lbracket else { return i + 1 }
        let text = string(b, i..<e)
        atom(.autolink(url: prefix == 4 ? "http://" + text : text, text: src(i..<e)), i..<e)
        return e
    }

    // MARK: Brackets

    static func normalize(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }

    private mutating func openBracket(_ i: Int) -> Int {
        if i + 2 < b.count, b[i + 1] == Ch.caret, let e = b[i...].firstIndex(of: Ch.rbracket), e > i + 2 {
            let label = string(b, i + 2..<e)
            if !label.contains(where: \.isWhitespace), resolve("^" + Self.normalize(label)) != nil {
                atom(.footnote(label), i..<e + 1)
                return e + 1
            }
        }
        brackets.append(Bracket(pos: i, image: false, delimiters: delimiters.count))
        return i + 1
    }

    static func destination(_ b: [UInt16], _ i: Int, _ n: Int) -> (String, Int)? {
        var p = i
        guard p < n else { return nil }
        if b[p] == Ch.lt {
            p += 1
            while p < n, b[p] != Ch.gt { if b[p] == Ch.lf || b[p] == Ch.lt { return nil }; p += b[p] == Ch.backslash ? 2 : 1 }
            guard p < n else { return nil }
            return (decode(string(b, i + 1..<p)), p + 1)
        }
        var depth = 0
        while p < n {
            let c = b[p]
            if c == Ch.backslash, p + 1 < n, Ch.isPunct(b[p + 1]) { p += 2; continue }
            if c <= 32 { break }
            if c == Ch.lparen { depth += 1 }
            if c == Ch.rparen { if depth == 0 { break }; depth -= 1 }
            p += 1
        }
        guard depth == 0, p > i else { return nil }
        return (decode(string(b, i..<p)), p)
    }

    static func title(_ b: [UInt16], _ i: Int, _ n: Int) -> (String, Int)? {
        guard i < n, [Ch.quote, Ch.apos, Ch.lparen].contains(b[i]) else { return nil }
        let close = b[i] == Ch.lparen ? Ch.rparen : b[i]
        var p = i + 1
        while p < n, b[p] != close { p += b[p] == Ch.backslash ? 2 : 1 }
        guard p < n else { return nil }
        return (decode(string(b, i + 1..<p)), p + 1)
    }

    private mutating func closeBracket(_ i: Int) -> Int {
        guard let open = brackets.popLast() else { return i + 1 }
        guard open.active else { return i + 1 }
        let textStart = open.pos + (open.image ? 2 : 1)
        var target: LinkTarget?, end = i + 1
        func skipSpace(_ p: Int) -> Int { var p = p; while p < b.count, Ch.isSpace(b[p]) || b[p] == Ch.lf { p += 1 }; return p }
        if end < b.count, b[end] == Ch.lparen {
            var p = skipSpace(end + 1)
            var url = "", title: String?
            if p < b.count, b[p] != Ch.rparen, let (d, q) = Self.destination(b, p, b.count) {
                url = d
                p = skipSpace(q)
                if p > q, let (t, r) = Self.title(b, p, b.count) { title = t; p = skipSpace(r) }
            }
            if p < b.count, b[p] == Ch.rparen { target = LinkTarget(url: url, title: title); end = p + 1 }
        }
        if target == nil {
            // [text][label], [text][] and [text]
            var label = string(b, textStart..<i), after = i + 1
            if i + 1 < b.count, b[i + 1] == Ch.lbracket, let e = b[(i + 1)...].firstIndex(of: Ch.rbracket) {
                if e > i + 2 { label = string(b, i + 2..<e) }
                after = e + 1
            }
            if label.count < 1000, let t = resolve(Self.normalize(label)) { target = t; end = after }
        }
        guard let target else { return i + 1 }
        if open.image {
            // Everything inside the brackets is alternative text.
            let whole = src(open.pos..<end)
            out.marks.removeAll { whole.contains($0.open.lowerBound) }
            out.atoms.removeAll { whole.contains($0.range.lowerBound) }
            tags.removeAll { whole.contains(map[$0.range.lowerBound]) }
            delimiters.removeSubrange(open.delimiters...)
            atom(.image(alt: string(b, textStart..<i), url: target.url, width: nil), open.pos..<end)
        } else {
            processEmphasis(from: open.delimiters)
            out.marks.append(.init(kind: .link(target.url), open: src(open.pos..<textStart), close: src(i..<end)))
            for k in brackets.indices where !brackets[k].image { brackets[k].active = false }
        }
        return end
    }

    // MARK: Emphasis

    private func scalarBefore(_ i: Int) -> UInt16 { i > 0 ? b[i - 1] : Ch.lf }
    private static func isWhite(_ c: UInt16) -> Bool { c <= 32 || c == 0xA0 || (c >= 0x2000 && c <= 0x200A) || c == 0x202F || c == 0x3000 }
    private static func isPunctuation(_ c: UInt16) -> Bool {
        if c < 128 { return Ch.isPunct(c) }
        guard let s = UnicodeScalar(c) else { return false }
        return CharacterSet.punctuationCharacters.contains(s) || CharacterSet.symbols.contains(s)
    }

    private mutating func delimiterRun(_ i: Int) -> Int {
        var e = i
        while e < b.count, b[e] == b[i] { e += 1 }
        let ch = b[i]
        if ch == Ch.tilde, e - i > 2 { return e }
        let before = scalarBefore(i), after = e < b.count ? b[e] : Ch.lf
        let left = !Self.isWhite(after) && (!Self.isPunctuation(after) || Self.isWhite(before) || Self.isPunctuation(before))
        let right = !Self.isWhite(before) && (!Self.isPunctuation(before) || Self.isWhite(after) || Self.isPunctuation(after))
        let open = ch == Ch.underscore ? left && (!right || Self.isPunctuation(before)) : left
        let close = ch == Ch.underscore ? right && (!left || Self.isPunctuation(after)) : right
        if open || close { delimiters.append(Delimiter(ch: ch, start: i, end: e, canOpen: open, canClose: close, original: e - i)) }
        return e
    }

    /// Pairs the delimiters above `bottom` and removes them from the stack.
    private mutating func processEmphasis(from bottom: Int) {
        var c = bottom
        // Lowest opener worth checking for each kind of closer, which keeps long runs linear.
        var floor: [Int: Int] = [:]
        while c < delimiters.count {
            guard delimiters[c].alive, delimiters[c].canClose else { c += 1; continue }
            let closer = delimiters[c]
            let key = Int(closer.ch) * 8 + (closer.canOpen ? 4 : 0) + closer.original % 3
            var o = c - 1
            var found = -1
            while o >= max(bottom, floor[key] ?? bottom) {
                let d = delimiters[o]
                if d.alive, d.ch == closer.ch, d.canOpen {
                    let sizes = closer.ch == Ch.tilde ? d.original == closer.original
                        : !((d.canClose || closer.canOpen) && (d.original + closer.original) % 3 == 0 && (d.original % 3 != 0 || closer.original % 3 != 0))
                    if sizes { found = o; break }
                }
                o -= 1
            }
            guard found >= 0 else {
                floor[key] = c
                if !closer.canOpen { delimiters[c].alive = false }
                c += 1
                continue
            }
            let d = delimiters[found]
            let n = closer.ch == Ch.tilde ? closer.end - closer.start : min(2, d.end - d.start, closer.end - closer.start)
            let kind: Inline.MarkKind = closer.ch == Ch.tilde ? .strike : n == 2 ? .strong : .emphasis
            out.marks.append(.init(kind: kind, open: src(d.end - n..<d.end), close: src(closer.start..<closer.start + n)))
            for k in found + 1..<max(found + 1, c) { delimiters[k].alive = false }
            delimiters[found].end -= n
            delimiters[c].start += n
            if delimiters[found].end == delimiters[found].start { delimiters[found].alive = false }
            if delimiters[c].end == delimiters[c].start { delimiters[c].alive = false; c += 1 }
        }
        delimiters.removeSubrange(bottom...)
    }
}

import XCTest
@testable import MarkDat

/// A document with a caret, driven the way the formatted pane drives it.
final class Harness {
    let doc: MarkdownDocument
    /// What the formatted pane would hold after the same patches.
    let screen = NSTextStorage()
    var shown: NSString { screen.string as NSString }
    var caret: Range<Int> = 0..<0
    var typing: [InlineRuns.Style]?
    var editor: RichEditor { RichEditor(doc: doc) }

    /// `|` marks the caret; two of them mark a selection, both as source positions.
    init(_ marked: String) {
        let parts = marked.components(separatedBy: "¦")
        doc = MarkdownDocument(parts.joined())
        screen.setAttributedString(doc.renderAll())
        let a = parts[0].utf16.count
        caret = a..<(parts.count > 2 ? a + parts[1].utf16.count : a)
    }

    var selection: RichEditor.Selection? {
        caret.isEmpty ? editor.select(rendered: NSRange(location: editor.rendered(caret.lowerBound), length: 0), caret: caret.lowerBound, typing: typing)
            : editor.select(rendered: NSRange(location: editor.rendered(caret.lowerBound), length: editor.rendered(caret.upperBound) - editor.rendered(caret.lowerBound)))
    }
    func edit(_ r: NSRange, _ s: String) { for p in doc.edit(r, with: s) { screen.apply(p) } }
    func apply(_ o: RichEditor.Outcome?) {
        guard let o else { return }
        for e in o.edits { edit(e.range, e.text) }
        caret = o.selection
        typing = o.typing
    }
    @discardableResult func type(_ s: String) -> Self { for c in s { c == "\n" ? apply(editor.newline(at: selection!)) : apply(editor.insert(String(c), at: selection!)) }; return self }
    @discardableResult func backspace(_ n: Int = 1) -> Self {
        for _ in 0..<n {
            let sel = selection!, r = editor.rendered(caret.lowerBound)
            if !sel.isEmpty { apply(editor.insert("", at: sel)); continue }
            if r <= sel.first.r.lowerBound { apply(editor.deleteAtStart(of: sel.first)) }
            else { apply(editor.insert("", at: editor.select(rendered: NSRange(location: r - 1, length: 1))!)) }
        }
        return self
    }
    @discardableResult func run(_ c: RichEditor.Command) -> Self { apply(editor.perform(c, at: selection!)); return self }
    @discardableResult func tab(_ inward: Bool = true) -> Self { apply(editor.shiftItem(selection!.first, inward: inward, caret: caret.lowerBound)); return self }
    var text: String { doc.text as String }
    var marked: String {
        let t = NSMutableString(string: text)
        t.insert("¦", at: caret.upperBound)
        if !caret.isEmpty { t.insert("¦", at: caret.lowerBound) }
        return t as String
    }
}

extension Int {
    /// A random caret position in `r`, both ends included.
    static func random<G: RandomNumberGenerator>(in r: Range<Int>, or single: Int, using g: inout G) -> Int { r.isEmpty ? single : random(in: r.lowerBound...r.upperBound, using: &g) }
}

/// Which paragraphs share which boxes and tables, and how the text looks. AppKit compares boxes by
/// identity, so two renderings are the same when their boxes group the paragraphs the same way.
func structure(_ s: NSTextStorage) -> [String] {
    var ids: [ObjectIdentifier: Int] = [:], out: [String] = []
    func id(_ o: AnyObject) -> Int { let k = ObjectIdentifier(o); if ids[k] == nil { ids[k] = ids.count }; return ids[k]! }
    let text = s.string as NSString
    var at = 0
    while at < text.length {
        let r = text.paragraphRange(for: NSRange(location: at, length: 0))
        var line = text.substring(with: r).debugDescription
        for b in (s.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? [] {
            line += " box\(id(b))"
            if let c = b as? NSTextTableBlock { line += "[table\(id(c.table)) \(c.startingRow),\(c.startingColumn)/\(c.table.numberOfColumns)]" }
        }
        s.enumerateAttribute(.font, in: r) { f, range, _ in line += " \((f as? NSFont)?.fontName ?? "-")@\(range.location - r.location)" }
        out.append(line)
        at = r.upperBound
    }
    return out
}

func fresh(_ d: MarkdownDocument) -> NSTextStorage { NSTextStorage(attributedString: MarkdownDocument(d.text as String, typedTo: d.typedTo).renderAll()) }

final class RenderTests: XCTestCase {
    func shown(_ s: String) -> String { MarkdownDocument(s).renderAll().string }
    func check(_ s: String, _ expected: String, line: UInt = #line) { XCTAssertEqual(shown(s), expected + "\n", line: line) }

    func testInline() {
        check("a **b** *c* ***d*** ~~e~~ `f`", "a b c d e f")
        check("snake_case_name and 2 * 3 * 4", "snake_case_name and 2 * 3 * 4")
        check("**foo*bar*baz**", "foobarbaz")
        check("*foo**bar***", "foobar")
        check("\\*no\\* &amp; &copy; &#65;", "*no* & © A")
        check("[a](http://x.y \"t\") <https://z.w> www.k.com.", "a https://z.w www.k.com.")
        check("[a][r] [r] [no]\n\n[r]: /u", "a r [no]")
        check("a\nb  \nc\\\nd", "a b\u{2028}c\u{2028}d")
        check("``a ` b``", "a ` b")
        check("H<sub>2</sub>O <kbd>Esc</kbd><br>x", "H2O Esc\u{2028}x")
        check("![alt](i.png)", "\u{FFFC}")
        check("**bold (x)** y", "bold (x) y")
        check("[a *b](c)*", "a *b*")
    }

    func testBlocks() {
        check("# A #\n## B\nC\n===\nD\n---", "A\nB\nC\nD")
        check("- a\n- b\n  - c\n\n1. x\n2. y", "•\ta\n•\tb\n◦\tc\n1.\tx\n2.\ty")
        check("3) x\n3) y", "3.\tx\n4.\ty")
        check("- [ ] a\n- [x] b", "\u{FFFC}\ta\n\u{FFFC}\tb")
        check("> a\nlazy\n> - b", "a lazy\n•\tb")
        check("```swift\nlet a = 1\n\nb\n```\nx", "let a = 1\n\nb\nx")
        check("    code\n\n    more\n\nx", "code\n\nmore\nx")
        check("|a|b|\n|-|:-:|\n|1|2 \\| 3|\n|4|", "a\nb\n1\n2 | 3\n4\n")
        check("---\ntitle: x\n---\n\ntext", "title: x\ntext")
        check("a\n***\nb", "a\n\u{FFFC}\nb")
        check("A\n\n\n\nB", "A\n\nB")
        check("A\n\n", "A\n")
        check("", "")
        check("x[^1]\n\n[^1]: note", "x1\n1.\tnote")
        check("<div align=\"center\">\n  <b>Hi</b> there\n</div>\n\nx", "  Hi there\nx")
        check("<!-- c -->\nx", "x")
        check("- a\n\n  b\n- c", "•\ta\nb\n•\tc")
        check("> - a\n>   b\n>\n> c", "•\ta b\nc")
    }

    /// Editing a piece at a time must show the same as rendering the result from scratch.
    func testIncrementalMatchesFull() {
        var rng = SystemRandomNumberGenerator()
        let bits = ["a", " ", "\n", "\n\n", "**", "*", "_", "`", "```\n", "- ", "1. ", "> ", "# ", "|", "|a|b|\n|-|-|\n", "[x]", "[x]: /u\n", "---\n", "<div>", "    ", "\t", "~~", "word", "é😀", "![i](j)", "[^1]", "[^1]: n\n", "\\", "&amp;", "<b>", "</b>", "===\n", "<!--", "-->"]
        for round in 0..<250 {
            let h = Harness((0..<Int.random(in: 0..<40, using: &rng)).map { _ in bits.randomElement(using: &rng)! }.joined())
            for _ in 0..<12 {
                let n = h.doc.text.length
                var r = NSRange(location: Int.random(in: 0...n, using: &rng), length: 0)
                if Bool.random(using: &rng) { r.length = Int.random(in: 0...min(12, n - r.location), using: &rng) }
                r = (h.doc.text as NSString).rangeOfComposedCharacterSequences(for: r)
                let before = h.text, put = bits.randomElement(using: &rng)!
                h.edit(r, put)
                let full = MarkdownDocument(h.text, typedTo: h.doc.typedTo).renderAll().string
                guard full == h.shown as String else { return XCTFail("round \(round): \(before.debugDescription) \(r) + \(put.debugDescription)\n\(full.debugDescription)\n\((h.shown as String).debugDescription)") }
                XCTAssertEqual(h.doc.renderedLength, h.shown.length)
                // Every rendered position maps to the source and back.
                for c in 0..<h.doc.chunkCount {
                    for l in h.editor.leaves(chunk: c) {
                        for g in l.segments where g.verbatim {
                            let a = h.shown.substring(with: NSRange(g.r)), b = h.doc.text.substring(with: NSRange(g.s))
                            guard a == b else { return XCTFail("segment \(a.debugDescription) != \(b.debugDescription) in \(h.text.debugDescription)") }
                        }
                    }
                }
            }
        }
    }

    /// Reading a leaf into runs and writing it back must not change what was written.
    func testRunsRoundTrip() {
        var rng = SystemRandomNumberGenerator()
        let bits = ["a", " ", "**", "*", "_", "`", "[x](y)", "~~", "word ", "b", "\\*", "<b>q</b>", "é", "![i](j)", "\n", "&lt;"]
        var bad: [String] = []
        for _ in 0..<3000 {
            let s = "s" + (0..<Int.random(in: 1..<14, using: &rng)).map { _ in bits.randomElement(using: &rng)! }.joined() + "e"
            let d = MarkdownDocument(s)
            guard d.chunkCount == 1 else { continue }
            let e = RichEditor(doc: d)
            let ls = e.leaves(chunk: 0)
            guard ls.count == 1, ls[0].info.kind == .paragraph else { continue }
            let runs = InlineRuns(content: ls[0].s, marks: ls[0].info.marks, atoms: ls[0].info.atoms) { d.text.substring(with: NSRange($0)) }
            let w = runs.write(selecting: 0..<0).text
            if w != d.text.substring(with: NSRange(ls[0].s)) { bad.append(s.debugDescription + " -> " + w.debugDescription) }
        }
        XCTAssertLessThan(bad.count, 1, bad.prefix(8).joined(separator: "\n"))
    }
}

final class EditingTests: XCTestCase {
    func check(_ start: String, _ expected: String, line: UInt = #line, _ body: (Harness) -> Void) {
        let h = Harness(start)
        body(h)
        XCTAssertEqual(h.marked, expected, line: line)
        XCTAssertEqual(h.shown as String, MarkdownDocument(h.text, typedTo: h.doc.typedTo).renderAll().string, "stale view", line: line)
    }

    func testLinks() {
        let b = RichEditor.Command.link(url: "https://b.com", text: nil)
        func after(_ c: RichEditor.Command, _ marked: String) -> String { Harness(marked).run(c).marked }
        XCTAssertEqual(after(b, "one [tw¦o](https://a.com) three"), "one [tw¦o](https://b.com) three")
        XCTAssertEqual(after(b, "one <https://a¦.com> three"), "one <https://b.com>¦ three")
        XCTAssertEqual(after(b, "one https://a¦.com three"), "one <https://b.com>¦ three")
        XCTAssertEqual(after(.unlink, "one [**tw¦o**](https://a.com) three"), "one **tw¦o** three")
        XCTAssertEqual(after(.unlink, "one ¦[two](https://a.com)¦ three"), "one ¦two¦ three")
        XCTAssertEqual(after(.unlink, "one https://a¦.com three"), "one https\\://a.com¦ three")
        XCTAssertEqual(after(.unlink, "one <me@a¦.com> three"), "one me\\@a.com¦ three")
        XCTAssertEqual(after(.link(url: "https://a.com", text: "a [b"), "¦"), "[a \\[b](https://a.com)¦")
        XCTAssertEqual(after(.image(url: "a.png", alt: "a [b"), "¦"), "![a \\[b](a.png)¦")
    }

    func testReplacingFromRule() {
        XCTAssertEqual(Harness("a\n\n¦---\n\nb¦").backspace().marked, "a\n\n¦\n\n")
        XCTAssertEqual(Harness("a\n\n¦---\n\nb¦").type("x").marked, "a\n\nx¦\n\n")
    }

    func testLeavingEmptyList() { XCTAssertEqual(Harness("-  ¦").run(.bullets).marked, "¦") }

    func testUndoOfAccents() {
        let h = EditHistory()
        h.record(NSRange(location: 2, length: 0), old: "", new: "´")
        h.breakTyping()
        h.record(NSRange(location: 2, length: 1), old: "´", new: "á", composing: true)
        XCTAssertEqual(h.undo().map(\.new), [""])
        XCTAssertFalse(h.canUndo)
        h.record(NSRange(location: 0, length: 0), old: "", new: "´")
        h.record(NSRange(location: 0, length: 1), old: "´", new: "", composing: true)
        XCTAssertFalse(h.canUndo)
    }

    func testToggle() {
        check("one ¦two¦ three", "one **¦two¦** three") { $0.run(.bold) }
        check("one **¦two¦** three", "one ¦two¦ three") { $0.run(.bold) }
        check("one¦ two ¦three", "one¦ **two** ¦three") { $0.run(.bold) }
        check("**one ¦two¦ three**", "**one** ¦two¦ **three**") { $0.run(.bold) }
        check("a *¦b* c¦ d", "a ***¦b* c¦** d") { $0.run(.bold) }
        check("¦a **b** c¦", "**¦a b c¦**") { $0.run(.bold) }
        check("w¦or¦d", "w**¦or¦**d") { $0.run(.bold) }
        check("say ¦x¦", "say `¦x¦`") { $0.run(.code) }
        check("say ¦x¦", "say [¦x¦](http://u)") { $0.run(.link(url: "http://u", text: nil)) }
        check("say [¦x¦](u)", "say ¦x¦") { $0.run(.unlink) }
        check("¦a\n\nb¦", "**¦a**\n\n**b¦**") { $0.run(.bold) }
        check("_¦a¦_b", "_¦a¦_b") { _ in }
    }

    func testTypingWithFormatting() {
        check("a ¦", "a **bold text¦**") { $0.run(.bold).type("bold text") }
        check("a ¦", "a **bold** x¦") { $0.run(.bold).type("bold"); $0.run(.bold).type(" x") }
        check("**bold¦**", "**bold** ¦") { $0.type(" ") }
        check("**bold¦**", "**bold x¦**") { $0.type(" x") }
        check("**b¦**", "¦") { $0.backspace() }
        check("**a b¦**", "**a** ¦") { $0.backspace() }
        check("x ¦", "x *a **b¦***") { $0.run(.italic).type("a ").run(.bold).type("b") }
        check("a **¦b¦** c", "a **z¦** c") { $0.type("z") }
        check("a¦a **bb¦ cc** d", "az¦ **cc** d") { $0.type("z") }
    }

    func testReturn() {
        check("ab¦cd", "ab\n\n¦cd") { $0.type("\n") }
        check("ab¦", "ab\n\nx¦") { $0.type("\nx") }
        check("ab¦\n\ncd", "ab\n\nx¦\n\ncd") { $0.type("\nx") }
        check("ab¦\n# cd", "ab\n\nx¦\n\n# cd") { $0.type("\nx") }
        check("**a¦b**", "**a**\n\n**¦b**") { $0.type("\n") }
        check("# T¦", "# T\n\nx¦") { $0.type("\nx") }
        check("- a¦", "- a\n- b¦") { $0.type("\nb") }
        check("1. a¦\n", "1. a\n2. b¦\n") { $0.type("\nb") }
        check("- [x] a¦", "- [x] a\n- [ ] b¦") { $0.type("\nb") }
        check("- a¦", "- a\n\nx¦") { $0.type("\n\nx") }
        check("- a¦\n- c", "- a\n\nx¦\n\n- c") { $0.type("\n\nx") }
        check("- a\n  - b¦", "- a\n  - b\n- x¦") { $0.type("\n\nx") }
        check("> a¦", "> a\n>\n> b¦") { $0.type("\nb") }
        check("> a¦", "> a\n\nb¦") { $0.type("\n\nb") }
        check("```\na¦\n```", "```\na\nb¦\n```") { $0.type("\nb") }
        check("```\na¦\n```", "```\na\n```\n\nx¦") { $0.type("\n\nx") }
        check("a\n¦", "a\n\nx¦\n") { $0.caret = 1..<1; $0.type("\nx") }
        check("|a|b|\n|-|-|\n|c¦|d|", "|a|b|\n|-|-|\n|c|d|\n| x¦ |  |") { $0.type("\nx") }
    }

    func testBackspace() {
        check("a\n\n¦b", "a¦b") { $0.backspace() }
        check("a\n\n**¦b**", "a¦**b**") { $0.backspace() }
        check("# ¦a", "¦a") { $0.backspace() }
        check("- ¦a", "¦a") { $0.backspace() }
        check("- a\n- ¦b\n- c", "- a\n\n¦b\n\n- c") { $0.backspace() }
        check("- a\n  - ¦b", "- a\n- ¦b") { $0.backspace() }
        check("> ¦a\n> b", "¦a\nb") { $0.backspace() }
        check("a\n\n---\n\n¦b", "a\n\n¦b") { $0.backspace() }
        check("a¦", "a¦") { $0.type("\n").backspace() }
        check("a\n\n¦\n\nb", "a¦\n\nb") { $0.backspace() }
        check("a¦a\n\n# b\n\n- c¦c", "a¦c") { $0.backspace() }
        check("¦a\n\n- b¦", "¦") { $0.backspace() }
        check("é😀¦", "é¦") { h in h.apply(h.editor.insert("", at: h.editor.select(rendered: NSRange(location: 1, length: 2))!)) }
    }

    func testBlocks() {
        check("a¦b", "## a¦b") { $0.run(.heading(2)) }
        check("## a¦b", "a¦b") { $0.run(.heading(2)) }
        check("# a¦b", "### a¦b") { $0.run(.heading(3)) }
        check("a¦b\n===", "## a¦b") { $0.run(.heading(2)) }
        check("a¦b", "- a¦b") { $0.run(.bullets) }
        check("- a¦b", "a¦b") { $0.run(.bullets) }
        check("- a¦b", "1. a¦b") { $0.run(.numbers) }
        check("- a¦b", "- [ ] a¦b") { $0.run(.tasks) }
        check("¦a\n\nb\n\nc¦", "1. ¦a\n2. b\n3. c") { $0.run(.numbers) }
        check("a¦\nb", "> a¦\n> b") { $0.run(.quote) }
        check("> a¦\n> b", "a¦\nb") { $0.run(.quote) }
        check("a¦", "```\na¦\n```") { $0.run(.codeBlock) }
        check("```\n¦a\nb\n```", "¦a\nb") { $0.run(.codeBlock) }
        check("a¦\n\nb", "a\n\n---\n\n¦\n\nb") { $0.run(.rule) }
        check("¦", "```\nx¦\n```") { $0.type("```x") }
        check("¦", "- x¦") { $0.run(.bullets).type("x") }
        check("¦", "# x¦") { $0.type("# x") }
        check("- a\n- b¦", "- a\n  - b¦") { $0.tab() }
        check("- a\n  - b¦", "- a\n- b¦") { $0.tab(false) }
        check("a¦", "a![z](p%20q.png)¦") { $0.run(.image(url: "p%20q.png", alt: "z")) }
    }

    func testTableTyping() {
        let h = Harness("a¦")
        h.run(.table)
        XCTAssertEqual(h.marked, "a\n\n| ¦Column 1¦ | Column 2 | Column 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n\n")
        h.type("x y")
        XCTAssertTrue(h.text.contains("| x y | Column 2 |"), h.text)
        h.apply(h.editor.moveCell(h.selection!.first, forward: true))
        XCTAssertTrue(h.marked.contains("| x y | ¦Column 2¦ |"), h.marked)
    }

    /// A space at the end of a cell shows, and the caret stays after it, in the same cell.
    func testSpacesInCells() {
        func check(_ marked: String, _ keys: String, _ want: String, shows: String, line: UInt = #line) {
            let h = Harness(marked)
            for k in keys {
                h.type(String(k))
                let at = h.editor.rendered(h.caret.lowerBound), l = h.editor.leaf(rendered: at)!
                XCTAssertTrue(l.s.contains(h.caret.lowerBound) || l.s.upperBound == h.caret.lowerBound, "caret left the cell: \(h.marked)", line: line)
                XCTAssertEqual(structure(h.screen), structure(fresh(h.doc)), line: line)
            }
            XCTAssertEqual(h.marked, want, line: line)
            let l = h.editor.leaf(source: h.caret.lowerBound)!
            XCTAssertEqual(h.shown.substring(with: NSRange(l.r)), shows, line: line)
            XCTAssertEqual(h.editor.rendered(h.caret.lowerBound), l.r.upperBound, line: line)
        }
        let head = "|Header 1|Header 2|\n|-|-|\n"
        check(head + "|A¦|B|\n|C|D|", " ", head + "|A ¦|B|\n|C|D|", shows: "A ")
        check(head + "|A¦|B|\n|C|D|", "  x y", head + "|A  x y¦|B|\n|C|D|", shows: "A  x y")
        check(head + "|A|B|\n|C|D¦|", " ", head + "|A|B|\n|C|D ¦|", shows: "D ")
        check("|Header 1¦|b|\n|-|-|", " ", "|Header 1 ¦|b|\n|-|-|", shows: "Header 1 ")
        check("| a |\n|---|\n| A¦ |", "   ", "| a |\n|---|\n| A   ¦ |", shows: "A   ")
        check("| a   |\n|-----|\n| **A¦**   |", " b", "| a   |\n|-----|\n| **A b¦**   |", shows: "A b")
        check("| a | b |\n|---|---|\n| ¦ | x |", " y", "| a | b |\n|---|---|\n|  y¦ | x |", shows: "y")
        // Padding that was not typed stays hidden, so a click lands right after the text.
        let h = Harness("| a    |\n|------|\n| A¦    |")
        XCTAssertEqual(h.editor.leaf(source: h.caret.lowerBound)!.r.count, 1)
        // The space goes again with Backspace.
        XCTAssertEqual(Harness("|a|b|\n|-|-|\n|A¦|B|").type(" ").backspace().marked, "|a|b|\n|-|-|\n|A¦|B|")
    }

    /// A space typed at the end shows at once everywhere, and the next word goes after it.
    func testSpaceAtEnd() {
        for before in ["# Title", "para", "- item", "- [ ] task", "> quote", "> # deep", "- # deep\n- next", "- one\n- two", "**bold**", "para\n\nnext", "# Title\n\nnext"] {
            let line = before.components(separatedBy: "\n")[0]
            let h = Harness(line + "¦" + before.dropFirst(line.count))
            let l = h.editor.leaf(source: h.caret.lowerBound)!
            h.type(" ")
            let m = h.editor.leaf(source: h.caret.lowerBound)!
            XCTAssertEqual([m.chunk, m.index], [l.chunk, l.index], "\(before.debugDescription) left its block")
            XCTAssertEqual(m.r.count, l.r.count + 1, "\(before.debugDescription): the space does not show")
            XCTAssertEqual(h.editor.rendered(h.caret.lowerBound), m.r.upperBound, before.debugDescription)
            h.type("x")
            XCTAssertTrue(h.shown.substring(with: NSRange(h.editor.leaf(source: h.caret.lowerBound)!.r)).hasSuffix(" x"), h.marked)
        }
    }

    /// Typing in one cell must not tear the table apart.
    func testTableStaysWhole() {
        for marked in ["|¦a¦|b|c|\n|-|-|-|\n|1|2|3|\n| | | |", "- x\n\n  |¦Column 1¦|b|\n  |-|-|\n  | | |", "> |a|b|\n> |-|-|\n> |1¦|2|"] {
            let h = Harness(marked)
            for s in ["Name", " x", "y"] { h.type(s); XCTAssertEqual(structure(h.screen), structure(fresh(h.doc)), marked) }
        }
    }

    /// Random use must never break the link between the two sides or crash.
    func testRandomUse() {
        var rng = SystemRandomNumberGenerator()
        let starts = ["|a|b|\n|-|:-:|\n|1|2|\n|3||", "# Title\n\nSome **bold *mix* text** and `code`.\n\n- one\n- two\n  1. deep\n\n> quote\n> - q\n\n|a|b|\n|-|-|\n|1|2|\n\n```\nx\n```\n\n---\n\nend\n", "", "- a\n\n  para\n- [ ] t", "> a\n>\n> > b"]
        let commands: [RichEditor.Command] = [.bold, .italic, .strike, .code, .heading(1), .paragraph, .bullets, .numbers, .tasks, .quote, .codeBlock, .table, .rule, .link(url: "u", text: nil), .unlink, .image(url: "i.png", alt: "")]
        for round in 0..<250 {
            let h = Harness(starts.randomElement(using: &rng)!)
            for _ in 0..<25 {
                let before = h.marked
                if Int.random(in: 0..<3, using: &rng) == 0 {
                    let n = h.shown.length
                    let r = NSRange(location: Int.random(in: 0...n, using: &rng), length: 0)
                    let e = Int.random(in: r.location...min(n, r.location + 30), using: &rng)
                    if let s = h.editor.select(rendered: NSRange(location: r.location, length: Bool.random(using: &rng) ? 0 : e - r.location)) { h.caret = min(s.a, s.b)..<max(s.a, s.b); h.typing = nil }
                }
                let what = Int.random(in: 0..<6, using: &rng)
                switch what {
                case 0: h.run(commands.randomElement(using: &rng)!)
                case 1: h.type("\n")
                case 2: h.backspace()
                case 3: h.tab(Bool.random(using: &rng))
                default: h.type(["x", " ", "word", "é"].randomElement(using: &rng)!)
                }
                guard h.shown as String == MarkdownDocument(h.text, typedTo: h.doc.typedTo).renderAll().string else { return XCTFail("round \(round) step \(what): \(before.debugDescription) -> \(h.marked.debugDescription)") }
                let want = structure(fresh(h.doc)), got = structure(h.screen)
                if let k = zip(want, got).enumerated().first(where: { $1.0 != $1.1 })?.offset { return XCTFail("boxes, step \(what): \(before.debugDescription) -> \(h.marked.debugDescription)\nwant \(want[k])\ngot  \(got[k])") }
                // Typing in any table cell leaves the caret in that cell.
                let probe = Harness(h.text)
                for cell in (0..<probe.doc.chunkCount).flatMap(probe.editor.leaves(chunk:)) {
                    guard case .cell = cell.info.kind else { continue }
                    let h = Harness(probe.text), at = Int.random(in: cell.r, or: cell.r.lowerBound, using: &rng)
                    let start = h.editor.select(rendered: NSRange(location: at, length: 0))!
                    h.caret = start.a..<start.a
                    for key in [" ", " ", "x"] {
                        let sel = h.selection!
                        h.apply(h.editor.insert(key, at: sel))
                        let l = h.editor.leaf(rendered: h.editor.rendered(h.caret.lowerBound))!
                        guard l.info.kind == cell.info.kind else { return XCTFail("\(key.debugDescription) left cell \(cell.info.kind) for \(l.info.kind): \(probe.text.debugDescription) at \(at) -> \(h.marked.debugDescription)") }
                    }
                }
                guard h.caret.lowerBound >= 0, h.caret.upperBound <= h.doc.text.length else { return XCTFail("caret \(h.caret) step \(what) from \(before.debugDescription) -> \(h.text.debugDescription)") }
            }
        }
    }
}

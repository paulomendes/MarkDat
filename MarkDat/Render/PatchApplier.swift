import AppKit

extension NSTextStorage {
    /// Applies a patch by touching only the characters that differ, so that layout is kept for the rest.
    func apply(_ patch: MarkdownDocument.Patch) {
        let old = patch.range, new = patch.string
        var match = BlockMatcher()
        let limit = min(old.length, new.length)
        var head = 0
        while head < limit {
            var a = NSRange(), b = NSRange()
            guard match.equal(attributes(at: old.location + head, effectiveRange: &a), new.attributes(at: head, effectiveRange: &b)) else { break }
            let n = min(a.upperBound - old.location, b.upperBound, limit) - head
            let same = Self.commonPrefix(mutableString, old.location + head, new.string as NSString, head, n)
            head += same
            if same < n { break }
        }
        var tail = 0
        while tail < limit - head {
            var a = NSRange(), b = NSRange()
            guard match.equal(attributes(at: old.upperBound - tail - 1, effectiveRange: &a), new.attributes(at: new.length - tail - 1, effectiveRange: &b)) else { break }
            let n = min(old.upperBound - tail - a.location, new.length - tail - b.location, limit - head - tail)
            var same = 0
            while same < n, mutableString.character(at: old.upperBound - tail - 1 - same) == (new.string as NSString).character(at: new.length - tail - 1 - same) { same += 1 }
            tail += same
            if same < n { break }
        }
        if head == old.length, head == new.length { return }
        let middle = NSMutableAttributedString(attributedString: new.attributedSubstring(from: NSRange(location: head, length: new.length - head - tail)))
        match.reuse(in: middle)
        beginEditing()
        replaceCharacters(in: NSRange(location: old.location + head, length: old.length - head - tail), with: middle)
        endEditing()
    }

    private static func commonPrefix(_ a: NSString, _ i: Int, _ b: NSString, _ j: Int, _ n: Int) -> Int {
        var k = 0
        while k < n, a.character(at: i + k) == b.character(at: j + k) { k += 1 }
        return k
    }
}

/// Text blocks (quotes, code boxes, table cells) are compared by identity in AppKit. This pairs the
/// blocks of a new rendering with the equivalent ones already on screen, so that a box stays one box.
private struct BlockMatcher {
    private var newToOld: [ObjectIdentifier: NSTextBlock] = [:]
    private var oldToNew: [ObjectIdentifier: ObjectIdentifier] = [:]
    private var tables: [ObjectIdentifier: NSTextTable] = [:]
    private var usedTables: Set<ObjectIdentifier> = []

    mutating func equal(_ a: [NSAttributedString.Key: Any], _ b: [NSAttributedString.Key: Any]) -> Bool {
        guard a.count == b.count else { return false }
        for (k, v) in a where k != .paragraphStyle {
            guard let w = b[k], (v as AnyObject).isEqual(w) else { return false }
        }
        guard let p = a[.paragraphStyle] as? NSParagraphStyle, let q = b[.paragraphStyle] as? NSParagraphStyle else { return a[.paragraphStyle] == nil && b[.paragraphStyle] == nil }
        if p === q { return true }
        guard p.textBlocks.count == q.textBlocks.count else { return false }
        if p.textBlocks.isEmpty { return p.isEqual(q) }
        guard p.headIndent == q.headIndent, p.firstLineHeadIndent == q.firstLineHeadIndent, p.paragraphSpacing == q.paragraphSpacing,
              p.paragraphSpacingBefore == q.paragraphSpacingBefore, p.alignment == q.alignment, p.lineHeightMultiple == q.lineHeightMultiple, p.tabStops == q.tabStops else { return false }
        for (x, y) in zip(p.textBlocks, q.textBlocks) { if !pair(x, y) { return false } }
        return true
    }

    private mutating func pair(_ old: NSTextBlock, _ new: NSTextBlock) -> Bool {
        if let known = newToOld[ObjectIdentifier(new)] { return known === old }
        guard oldToNew[ObjectIdentifier(old)] == nil, old.backgroundColor == new.backgroundColor,
              old.width(for: .margin, edge: .minX) == new.width(for: .margin, edge: .minX), old.width(for: .border, edge: .minX) == new.width(for: .border, edge: .minX) else { return false }
        switch (old as? NSTextTableBlock, new as? NSTextTableBlock) {
        case (nil, nil): break
        case (let a?, let b?):
            guard a.startingRow == b.startingRow, a.startingColumn == b.startingColumn, a.table.numberOfColumns == b.table.numberOfColumns else { return false }
            if let known = tables[ObjectIdentifier(b.table)] { guard known === a.table else { return false } }
            else {
                guard usedTables.insert(ObjectIdentifier(a.table)).inserted else { return false }
                tables[ObjectIdentifier(b.table)] = a.table
            }
        default: return false
        }
        newToOld[ObjectIdentifier(new)] = old
        oldToNew[ObjectIdentifier(old)] = ObjectIdentifier(new)
        return true
    }

    /// The block to show for a new one: the equivalent on screen, or for a new cell of a table
    /// already on screen, the same cell as part of that table.
    private mutating func shown(_ new: NSTextBlock) -> NSTextBlock {
        if let known = newToOld[ObjectIdentifier(new)] { return known }
        guard let c = new as? NSTextTableBlock, let table = tables[ObjectIdentifier(c.table)] else { return new }
        let copy = NSTextTableBlock(table: table, startingRow: c.startingRow, rowSpan: c.rowSpan, startingColumn: c.startingColumn, columnSpan: c.columnSpan)
        copy.backgroundColor = c.backgroundColor
        copy.verticalAlignment = c.verticalAlignment
        for edge in [NSRectEdge.minX, .minY, .maxX, .maxY] {
            for layer in [NSTextBlock.Layer.padding, .border, .margin] { copy.setWidth(c.width(for: layer, edge: edge), type: c.widthValueType(for: layer, edge: edge), for: layer, edge: edge) }
            copy.setBorderColor(c.borderColor(for: edge), for: edge)
        }
        newToOld[ObjectIdentifier(new)] = copy
        return copy
    }

    mutating func reuse(in s: NSMutableAttributedString) {
        guard !newToOld.isEmpty else { return }
        s.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: s.length)) { value, range, _ in
            guard let p = value as? NSParagraphStyle, !p.textBlocks.isEmpty else { return }
            let m = p.mutableCopy() as! NSMutableParagraphStyle
            m.textBlocks = p.textBlocks.map { shown($0) }
            s.addAttribute(.paragraphStyle, value: m, range: range)
        }
    }
}

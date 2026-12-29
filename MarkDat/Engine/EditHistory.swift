import Foundation

/// Undo history of source edits, shared by both panes.
final class EditHistory {
    struct Entry { var range: NSRange, old: String, new: String, group: Int }

    private var done: [Entry] = [], undone: [Entry] = []
    private var last = Date.distantPast
    private var group = 0, depth = 0
    private var open = false
    private static let limit = 2000

    var canUndo: Bool { !done.isEmpty }
    var canRedo: Bool { !undone.isEmpty }

    /// Edits made inside `body` are undone together.
    func grouped(_ body: () -> Void) {
        if depth == 0 { group += 1; open = false }
        depth += 1
        body()
        depth -= 1
        if depth == 0 { open = false }
    }

    /// Ends the current run of typing, so the next edit is undone separately.
    func breakTyping() { open = false }

    /// - Parameter composing: the edit replaces an accent or input method text still being put together,
    ///   which is never a step of its own however long it takes.
    func record(_ range: NSRange, old: String, new: String, composing: Bool = false) {
        undone.removeAll()
        let now = Date()
        defer { last = now }
        // Consecutive typing, including text still being composed, is one step per word.
        if depth == 0, composing || (open && now.timeIntervalSince(last) < 1.5), var e = done.last {
            let length = (e.new as NSString).length
            if range.location >= e.range.location, range.upperBound <= e.range.location + length {
                e.new = (e.new as NSString).replacingCharacters(in: NSRange(location: range.location - e.range.location, length: range.length), with: new)
                done[done.count - 1] = e
                if e.new == e.old { done.removeLast(); open = false; return }
                open = !new.contains(where: \.isWhitespace)
                return
            }
        }
        if depth == 0 { group += 1 }
        done.append(Entry(range: range, old: old, new: new, group: group))
        if done.count > Self.limit { done.removeFirst(done.count - Self.limit) }
        open = depth == 0 && !new.contains("\n")
    }

    /// The edits that reverse the last step, in the order to apply them.
    func undo() -> [Entry] { move(from: &done, to: &undone, reverse: true) }
    func redo() -> [Entry] { move(from: &undone, to: &done, reverse: false) }

    private func move(from: inout [Entry], to: inout [Entry], reverse: Bool) -> [Entry] {
        open = false
        guard let g = from.last?.group else { return [] }
        var out: [Entry] = []
        while let e = from.last, e.group == g {
            from.removeLast()
            to.append(e)
            out.append(reverse ? Entry(range: NSRange(location: e.range.location, length: (e.new as NSString).length), old: e.new, new: e.old, group: g) : e)
        }
        return out
    }
}

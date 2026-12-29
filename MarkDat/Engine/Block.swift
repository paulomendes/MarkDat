import Foundation

/// One node of the block tree. All ranges are UTF-16 offsets into the buffer the parser was given.
struct Block {
    enum Kind {
        case paragraph
        case heading(Int)
        case code(info: Range<Int>?, fenced: Bool)
        case html
        case rule
        case table([Alignment])
        case quote
        case list(ordered: Bool, start: Int, loose: Bool)
        case item(ListItem)
        case footnote(label: Range<Int>)
        /// A link reference definition, which has no visible output.
        case definition
        case frontMatter
        /// A blank line that stands for an empty paragraph, so the caret has somewhere to go.
        case empty
    }
    enum Alignment { case left, center, right }

    struct ListItem {
        var marker: Range<Int>
        var ordered: Bool
        var number: Int
        var delimiter: UInt16
        /// Columns from the item's left edge to its content.
        var width: Int
        /// The `[ ]` or `[x]` of a task, without the space after it.
        var task: Range<Int>?
        var checked = false
    }

    var kind: Kind
    /// Whole block, from the first line's content to the last line's end.
    var range: Range<Int>
    /// Content of each line, with container prefixes and indentation removed.
    var lines: [Range<Int>] = []
    var children: [Block] = []
    /// Table cells by row; the header is row 0. A missing trailing cell is an empty range at the row end.
    var rows: [[Range<Int>]] = []
}

enum Ch {
    static let tab: UInt16 = 9, lf: UInt16 = 10, space: UInt16 = 32, bang: UInt16 = 33, quote: UInt16 = 34, hash: UInt16 = 35
    static let amp: UInt16 = 38, apos: UInt16 = 39, lparen: UInt16 = 40, rparen: UInt16 = 41, star: UInt16 = 42, plus: UInt16 = 43
    static let minus: UInt16 = 45, dot: UInt16 = 46, slash: UInt16 = 47, colon: UInt16 = 58, semi: UInt16 = 59, lt: UInt16 = 60
    static let eq: UInt16 = 61, gt: UInt16 = 62, lbracket: UInt16 = 91, backslash: UInt16 = 92, rbracket: UInt16 = 93
    static let caret: UInt16 = 94, underscore: UInt16 = 95, backtick: UInt16 = 96, pipe: UInt16 = 124, tilde: UInt16 = 126

    static func isSpace(_ c: UInt16) -> Bool { c == space || c == tab }
    static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    static func isAlpha(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
    static func isAlnum(_ c: UInt16) -> Bool { isAlpha(c) || isDigit(c) }
    static func isPunct(_ c: UInt16) -> Bool { (c >= 33 && c <= 47) || (c >= 58 && c <= 64) || (c >= 91 && c <= 96) || (c >= 123 && c <= 126) }
}

func string(_ u: [UInt16], _ r: Range<Int>) -> String { String(decoding: u[r], as: UTF16.self) }

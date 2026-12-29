import AppKit

/// Colors comments, strings, numbers, keywords and types. One scanner covers the common languages.
enum CodeHighlighter {
    private static let common = "if else for while do switch case default break continue return in is as try catch throw throws finally new null nil true false import from"
    private static let words: [String: Set<String>] = {
        func set(_ s: String) -> Set<String> { Set((common + " " + s).split(separator: " ").map(String.init)) }
        let js = set("var let const function class extends async await export typeof instanceof this super static get set of void delete yield undefined interface type enum implements private public protected readonly namespace declare")
        let c = set("auto char const double enum extern float goto int long register short signed sizeof static struct typedef union unsigned void volatile bool class namespace template typename public private protected virtual override using constexpr nullptr this operator include define ifdef ifndef endif")
        let java = set("abstract assert boolean byte char class const double enum extends final float implements instanceof int interface long native package private protected public short static super synchronized this void volatile var val fun object when override companion data sealed suspend")
        return [
            "swift": set("var let func class struct enum protocol extension init deinit self Self super guard defer where associatedtype typealias static private public internal fileprivate open final override mutating async await actor some any inout lazy weak unowned rethrows repeat"),
            "python": set("def class lambda pass raise except with and or not None True False global nonlocal yield async await elif del assert self print match"),
            "ruby": set("def end class module begin rescue ensure unless until then elsif self and or not require attr_accessor puts yield"),
            "javascript": js, "typescript": js, "js": js, "ts": js, "jsx": js, "tsx": js,
            "c": c, "cpp": c, "c++": c, "objc": c, "h": c, "csharp": java, "cs": java, "java": java, "kotlin": java, "kt": java,
            "go": set("func var const type struct interface map chan go defer select package range fallthrough goto int string bool byte error make"),
            "rust": set("fn let mut struct enum impl trait pub use mod crate self Self super match loop move ref where unsafe async await dyn const static type"),
            "bash": set("then fi done esac function local export echo exit set unset source read elif until"),
            "sql": set("select insert update delete where and or not into values create table drop alter join left right inner outer on group by order having limit as distinct union index primary key foreign references SELECT INSERT UPDATE DELETE FROM WHERE AND OR NOT INTO VALUES CREATE TABLE DROP ALTER JOIN LEFT RIGHT INNER OUTER ON GROUP BY ORDER HAVING LIMIT AS DISTINCT UNION INDEX PRIMARY KEY FOREIGN REFERENCES NULL"),
            "php": set("function class echo public private protected static foreach extends implements namespace use var const array isset"),
            "json": ["true", "false", "null"], "yaml": ["true", "false", "null"], "": set("var let const function func def class struct static public private void int"),
        ]
    }()
    private static let alias = ["py": "python", "rb": "ruby", "sh": "bash", "zsh": "bash", "shell": "bash", "console": "bash", "rs": "rust", "golang": "go", "yml": "yaml"]
    private static let plain: Set<String> = ["text", "txt", "plain", "md", "markdown", "diff"]

    /// Calls `paint` for each colored range of `u`.
    static func scan(_ u: ArraySlice<UInt16>, language: String, paint: (Range<Int>, NSColor) -> Void) {
        let lang = alias[language] ?? language
        guard !plain.contains(lang) else { return }
        let keywords = words[lang] ?? words[""]!
        let hash = ["python", "ruby", "bash", "yaml", "php", "toml", "dockerfile", "makefile", "r", "perl"].contains(lang)
        let slash = !["python", "ruby", "bash", "yaml", "json", "html", "xml", "sql", "lua", "toml"].contains(lang)
        let dash = ["sql", "lua", "haskell"].contains(lang)
        var i = u.startIndex
        let n = u.endIndex
        func lineEnd(_ p: Int) -> Int { u[p..<n].firstIndex(of: Ch.lf) ?? n }
        while i < n {
            let c = u[i], next = i + 1 < n ? u[i + 1] : 0
            if (hash && c == Ch.hash) || (slash && c == Ch.slash && next == Ch.slash) || (dash && c == Ch.minus && next == Ch.minus) {
                let e = lineEnd(i); paint(i..<e, Theme.comment); i = e
            } else if slash, c == Ch.slash, next == Ch.star {
                var e = i + 2
                while e < n, !(u[e] == Ch.slash && u[e - 1] == Ch.star && e > i + 2) { e += 1 }
                e = min(n, e + 1); paint(i..<e, Theme.comment); i = e
            } else if c == Ch.quote || c == Ch.apos || c == Ch.backtick {
                var e = i + 1
                while e < n, u[e] != c, u[e] != Ch.lf || c == Ch.backtick { e += u[e] == Ch.backslash ? 2 : 1 }
                e = min(n, e + 1)
                if u[e - 1] == Ch.lf { e -= 1 }
                paint(i..<e, Theme.yellow); i = e
            } else if Ch.isDigit(c) {
                var e = i
                while e < n, Ch.isAlnum(u[e]) || u[e] == Ch.dot { e += 1 }
                paint(i..<e, Theme.purple); i = e
            } else if Ch.isAlpha(c) || c == Ch.underscore || c == 64 {
                var e = i + 1
                while e < n, Ch.isAlnum(u[e]) || u[e] == Ch.underscore { e += 1 }
                let word = String(decoding: u[i..<e], as: UTF16.self)
                if keywords.contains(word) { paint(i..<e, ["true", "false", "null", "nil", "None", "True", "False"].contains(word) ? Theme.purple : Theme.pink) }
                else if e < n, u[e] == Ch.lparen { paint(i..<e, Theme.green) }
                else if c >= 65 && c <= 90 { paint(i..<e, Theme.cyan) }
                i = e
            } else { i += 1 }
        }
    }
}

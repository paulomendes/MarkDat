import AppKit

/// The Dracula palette and the fonts and paragraph metrics built on it.
enum Theme {
    static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    static let background = rgb(0x282A36), darker = rgb(0x21222C), chrome = rgb(0x191A21)
    static let selection = rgb(0x44475A), foreground = rgb(0xF8F8F2), comment = rgb(0x6272A4)
    /// Dracula's comment color lightened to stay readable as body text.
    static let muted = rgb(0xA4AFD6)
    static let cyan = rgb(0x8BE9FD), green = rgb(0x50FA7B), orange = rgb(0xFFB86C), pink = rgb(0xFF79C6)
    static let purple = rgb(0xBD93F9), red = rgb(0xFF5555), yellow = rgb(0xF1FA8C)

    /// Text zoom. Changing it empties the font cache; the panes must render again.
    static var zoom: CGFloat = 1 { didSet { fonts.removeAll() } }

    struct FontKey: Hashable { var size: CGFloat, bold = false, italic = false, mono = false }
    private static var fonts: [FontKey: NSFont] = [:]
    static func font(_ k: FontKey) -> NSFont {
        if let f = fonts[k] { return f }
        let size = k.size * zoom
        var f = k.mono ? NSFont.monospacedSystemFont(ofSize: size, weight: k.bold ? .bold : .regular)
                       : NSFont.systemFont(ofSize: size, weight: k.bold ? .semibold : .regular)
        if k.italic { f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.italic)), size: size) ?? f }
        fonts[k] = f
        return f
    }
    static let bodySize: CGFloat = 15, codeSize: CGFloat = 13
    static func headingSize(_ level: Int) -> CGFloat { [28, 23, 19, 17, 15, 14][max(1, min(6, level)) - 1] }
    static var source: NSFont { font(FontKey(size: codeSize, mono: true)) }
}

extension NSAttributedString.Key {
    /// Destination of a link, opened with ⌘-click so a plain click can place the caret.
    static let markdownLink = NSAttributedString.Key("MarkDatLink")
    /// Marks a task checkbox.
    static let markdownTask = NSAttributedString.Key("MarkDatTask")
}

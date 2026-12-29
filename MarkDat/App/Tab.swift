import AppKit

/// An open file: its text, where it lives on disk, and where the reader was in it.
final class Tab {
    let document: MarkdownDocument
    private(set) var url: URL?
    var isDirty = false
    var selection = NSRange(location: 0, length: 0)
    var scroll: CGFloat = 0
    let untitledName: String

    private var encoding = String.Encoding.utf8
    private var usesCRLF = false, hasBOM = false
    private var modified: Date?
    /// Hash of the text on disk, to notice when undo returns to it.
    private var savedHash = 0

    init(untitled name: String, text: String = "") {
        document = MarkdownDocument(text)
        untitledName = name
        isDirty = !text.isEmpty
    }

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        let d = Self.decode(data)
        document = MarkdownDocument(d.text, base: url.deletingLastPathComponent())
        untitledName = ""
        self.url = url
        encoding = d.encoding; usesCRLF = d.crlf; hasBOM = d.bom
        modified = Self.date(url)
        savedHash = document.text.hash(full: true)
    }

    /// Restores unsaved changes to a file.
    init(url: URL, unsaved text: String) {
        document = MarkdownDocument(text, base: url.deletingLastPathComponent())
        untitledName = ""
        self.url = url
        if let data = try? Data(contentsOf: url) { let d = Self.decode(data); encoding = d.encoding; usesCRLF = d.crlf; hasBOM = d.bom }
        modified = Self.date(url)
        isDirty = true
    }

    var title: String {
        if let url { return url.lastPathComponent }
        // Like Sublime, an unsaved tab is named after its first line.
        let text = document.text
        let line = text.substring(to: min(60, text.length)).split(separator: "\n").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*_>- \t")) } ?? ""
        return line.isEmpty ? untitledName : String(line.prefix(40))
    }

    private static func decode(_ data: Data) -> (text: String, encoding: String.Encoding, crlf: Bool, bom: Bool) {
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF])
        var encoding = String.Encoding.utf8
        var text = String(data: bom ? data.dropFirst(3) : data, encoding: .utf8)
        if text == nil, data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { text = String(data: data, encoding: .utf16); encoding = .utf16 }
        if text == nil { text = String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self); encoding = .windowsCP1252 }
        let crlf = text!.contains("\r\n")
        if text!.utf8.contains(13) { text = text!.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }
        return (text!, encoding, crlf, bom)
    }
    private static func date(_ url: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    /// Whether another program changed the file since it was read or saved here.
    var changedOnDisk: Bool { guard let url, let now = Self.date(url) else { return false }; return now != modified }

    func write(to target: URL) throws {
        var text = document.text as String
        if usesCRLF { text = text.replacingOccurrences(of: "\n", with: "\r\n") }
        var data = text.data(using: encoding) ?? Data(text.utf8)
        if hasBOM { data = Data([0xEF, 0xBB, 0xBF]) + data }
        try data.write(to: target, options: .atomic)
        url = target
        document.base = target.deletingLastPathComponent()
        modified = Self.date(target)
        savedHash = document.text.hash(full: true)
        isDirty = false
    }

    func updateDirty() { isDirty = url == nil ? document.text.length > 0 : document.text.hash(full: true) != savedHash }
}

private extension NSString {
    /// `NSString.hash` only samples long strings.
    func hash(full: Bool) -> Int {
        var h: UInt64 = 14_695_981_039_346_656_037
        var buffer = [UInt16](repeating: 0, count: 4096), p = 0
        while p < length {
            let n = min(buffer.count, length - p)
            getCharacters(&buffer, range: NSRange(location: p, length: n))
            for k in 0..<n { h = (h ^ UInt64(buffer[k])) &* 1_099_511_628_211 }
            p += n
        }
        return Int(truncatingIfNeeded: h)
    }
}

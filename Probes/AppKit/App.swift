import AppKit

/// Draws only what is visible instead of a tall over-scroll area kept in memory.
final class PaneTextView: NSTextView {
    override func prepareContent(in rect: NSRect) { super.prepareContent(in: visibleRect) }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, @preconcurrency NSTextStorageDelegate {
    var window: NSWindow!
    var left: NSTextView!, right: NSTextView!
    var runner: BenchRunner!

    func pane() -> (NSScrollView, NSTextView) {
        let tv = PaneTextView(usingTextLayoutManager: !Workload.useTextKit1)
        tv.isRichText = true
        tv.isContinuousSpellCheckingEnabled = false // off in the Catalyst variant too
        tv.backgroundColor = Workload.bg
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        tv.maxSize = NSSize(width: 1e7, height: 1e7)
        tv.textContainer!.widthTracksTextView = true
        // Touching layoutManager on a TextKit 2 view silently downgrades it to TextKit 1.
        if Workload.useTextKit1 { tv.layoutManager?.allowsNonContiguousLayout = true }
        // Redraw only invalidated text, not the whole pane each time its height changes.
        tv.wantsLayer = true
        tv.layerContentsRedrawPolicy = .onSetNeedsDisplay
        let sv = NSScrollView()
        sv.documentView = tv
        sv.hasVerticalScroller = true
        return (sv, tv)
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1200, height: 800), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        let split = NSSplitView()
        split.isVertical = true
        let (ls, l) = pane(), (rs, r) = pane()
        left = l; right = r
        split.addArrangedSubview(ls); split.addArrangedSubview(rs)
        window.contentView = split
        split.setPosition(600, ofDividerAt: 0)
        left.textStorage!.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        window.makeFirstResponder(left)
        runner = BenchRunner(left.textLayoutManager == nil ? "AppKit TextKit1" : "AppKit TextKit2", ProbeHooks(
            load: { [self] in
                loading = true
                left.textStorage!.setAttributedString(NSAttributedString(string: Workload.markdown, attributes: [.font: Workload.mono, .foregroundColor: Workload.fg]))
                right.textStorage!.setAttributedString(Workload.styleAll(Workload.markdown))
                loading = false
                let mid = NSRange(location: (left.string as NSString).length / 2, length: 0)
                left.setSelectedRange(mid)
                left.scrollRangeToVisible(mid)
                right.scrollRangeToVisible(mid)
            },
            type: { [self] in left.insertText("x", replacementRange: left.selectedRange()) },
            scroll: { [self] i in
                let clip = right.enclosingScrollView!.contentView
                clip.scroll(to: NSPoint(x: 0, y: CGFloat(i) * 120))
                right.enclosingScrollView!.reflectScrolledClipView(clip)
            }))
        Task { await runner.run() }
    }
    var loading = false
    func textStorage(_ s: NSTextStorage, didProcessEditing m: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard !loading, m.contains(.editedCharacters) else { return }
        let ns = s.string as NSString
        let line = ns.lineRange(for: range)
        let old = NSRange(location: line.location, length: line.length - delta)
        timed { right.textStorage!.replaceCharacters(in: old, with: Workload.style(ns.substring(with: line))) }
    }
}

@main struct Main {
    @MainActor static let delegate = Delegate()
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApp.delegate = delegate
        NSApp.run()
    }
}

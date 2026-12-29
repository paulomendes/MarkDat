#if BENCH
import AppKit
import Carbon.HIToolbox

/// Drives the real window with keyboard, mouse and drop events and prints PASS or FAIL for each result.
/// Built only by the "Bench" configuration; run the "MarkDat Check" scheme.
///
/// Real key presses need the app in front. With CHECK=keys it waits until nobody has touched the Mac for
/// a minute, then takes the front for the accent checks. Otherwise it stands in for the input method.
@MainActor
enum Check {
    private static var window: WindowController!, editor: EditorController!
    private static var failures = 0, passes = 0

    static func run(_ w: WindowController, _ e: EditorController) async {
        window = w; editor = e
        await pause(500)
        if usesKeys {
            await accents()
            print("CHECK done: \(passes) passed, \(failures) failed")
            fflush(stdout)
            exit(failures == 0 ? 0 : 1)
        }
        await closing()
        await accents()
        await tables()
        await tabs()
        await drops()
        await popovers()
        print("CHECK done: \(passes) passed, \(failures) failed")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }

    private static func expect(_ name: String, _ got: String, _ want: String) {
        let ok = got == want
        if ok { passes += 1 } else { failures += 1 }
        print("CHECK \(ok ? "PASS" : "FAIL") \(name)" + (ok ? "" : ": got \(got.debugDescription), want \(want.debugDescription)"))
    }
    private static var text: String { editor.source.string }

    /// Both panes and the document agree.
    private static func expectInSync(_ name: String) {
        let doc = editor.tab!.document
        expect(name + ", source in sync", editor.source.string, doc.text as String)
        expect(name + ", formatted in sync", editor.formatted.string, MarkdownDocument(doc.text as String).renderAll().string)
    }
    /// Waits for something to happen and returns how many milliseconds it took.
    @discardableResult private static func wait(_ limit: Double = 2000, until done: () -> Bool) async -> Double {
        let start = Date()
        while !done(), -start.timeIntervalSinceNow * 1000 < limit { await pause(5) }
        return -start.timeIntervalSinceNow * 1000
    }
    private static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    // MARK: Keyboard

    private typealias Key = (code: UInt16, flags: CGEventFlags)
    private static let layout: Data = {
        let s = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        return Unmanaged<CFData>.fromOpaque(TISGetInputSourceProperty(s, kTISPropertyUnicodeKeyLayoutData)!).takeUnretainedValue() as Data
    }()
    private static func translate(_ k: Key, _ dead: inout UInt32) -> String {
        var m: UInt32 = 0
        if k.flags.contains(.maskShift) { m |= UInt32(shiftKey) }
        if k.flags.contains(.maskAlternate) { m |= UInt32(optionKey) }
        var out = [UniChar](repeating: 0, count: 8), n = 0
        _ = layout.withUnsafeBytes { UCKeyTranslate($0.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), k.code, UInt16(kUCKeyActionDown), m >> 8, UInt32(LMGetKbdType()), 0, &dead, 8, &n, &out) }
        return String(decoding: out[..<n], as: UTF16.self)
    }
    private static let keys: [Key] = [CGEventFlags(), .maskShift, .maskAlternate, [.maskAlternate, .maskShift]].flatMap { f in (0..<51).map { (UInt16($0), f) } }
    private static func key(typing c: String) -> Key { keys.first { var d: UInt32 = 0; return translate($0, &d) == c && d == 0 }! }
    /// The dead key that turns `base` into `result` on the current keyboard layout.
    private static func dead(_ base: String, _ result: String) -> Key? {
        let b = key(typing: base)
        return keys.first { var d: UInt32 = 0; return translate($0, &d).isEmpty && d != 0 && translate(b, &d) == result }
    }
    private static let usesKeys = ProcessInfo.processInfo.environment["CHECK"] == "keys"
    private static var pending: UInt32 = 0
    /// Does what AppKit's input context does for a key, as far as accents need it.
    private static func simulate(_ k: Key, in v: NSTextView) {
        let none = NSRange(location: NSNotFound, length: 0)
        if !v.hasMarkedText() { pending = 0 }
        if k.code == 51 || k.code == 53, k.flags.isEmpty {
            if v.hasMarkedText() { v.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: none); v.unmarkText() } else if k.code == 51 { v.deleteBackward(nil) }
            pending = 0
            return
        }
        let s = translate(k, &pending)
        if s.isEmpty { v.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: none) } else { pending = 0; v.insertText(s, replacementRange: none) }
    }
    private static func press(_ k: Key, in v: NSTextView) async {
        guard usesKeys else { simulate(k, in: v); return await pause(3) }
        let c = CGEvent(keyboardEventSource: nil, virtualKey: k.code, keyDown: true)!
        c.flags = k.flags
        guard NSApp.isActive, window.window!.isKeyWindow else { lost = true; return }
        // Through the event queue, like a real key press.
        NSApp.postEvent(NSEvent(cgEvent: c)!, atStart: false)
        // The input method answers in its own time, now and then later than the next key would come.
        await pause(80)
    }
    /// Another app came to the front, so the keys had nowhere to go.
    private static var lost = false

    /// Key events reach the input method only while the app is in front.
    private static func bringToFront() async {
        guard usesKeys else { return }
        func idle() -> Double { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
        window.window?.orderOut(nil)
        while idle() < 60 { await pause(500) }
        previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        window.window?.makeKeyAndOrderFront(nil)
        await wait { NSApp.isActive && window.window!.isKeyWindow }
        await pause(200)
    }
    private static var previous: NSRunningApplication?

    private static func accents() async {
        await bringToFront()
        defer { expect("accents: the app stayed in front", String(!lost), "true"); previous?.activate() }
        for (pane, v) in [("source", editor.source as NSTextView), ("formatted", editor.formatted as NSTextView)] {
            func start(_ s: String, after mark: String, select: Bool = false) async {
                window.newTab(text: s)
                window.window?.makeFirstResponder(v)
                let r = (v.string as NSString).range(of: mark)
                v.setSelectedRange(select ? r : NSRange(location: r.upperBound, length: 0))
                await pause(30)
            }
            guard let acute = dead("a", "á"), let tilde = dead("a", "ã"), let hat = dead("e", "ê") else { expect("\(pane): dead keys on this layout", "none", "found"); return }
            let a = key(typing: "a"), e = key(typing: "e"), x = key(typing: "x"), space: Key = (49, []), del: Key = (51, []), esc: Key = (53, [])
            await start("Ol\n\nNext\n", after: "Ol")
            await press(acute, in: v)
            expect("\(pane): accent shows while waiting", String(v.hasMarkedText()), "true")
            await press(a, in: v)
            expect("\(pane): ´ a", text, "Olá\n\nNext\n")
            await press(x, in: v)
            expect("\(pane): typing after an accent", text, "Oláx\n\nNext\n")
            expectInSync("\(pane): ´ a")
            // Without real key events the source pane takes each letter as a step of its own.
            let steps = usesKeys || v !== editor.source ? 1 : 2
            for _ in 0..<steps { window.undoEdit(nil) }
            expect("\(pane): undo after an accent", text, "Ol\n\nNext\n")
            for _ in 0..<steps { window.redoEdit(nil) }
            expect("\(pane): redo after an accent", text, "Oláx\n\nNext\n")
            await start("Ol\n", after: "Ol")
            await press(acute, in: v); await pause(1700); await press(a, in: v)
            expect("\(pane): slow accent", text, "Olá\n")
            window.undoEdit(nil)
            expect("\(pane): undo a slow accent", text, "Ol\n")
            await start("n o\n", after: "n")
            await press(tilde, in: v); await press(a, in: v); await press(hat, in: v); await press(e, in: v)
            expect("\(pane): ~ a ^ e", text, "nãê o\n")
            await start("one two\n", after: "one")
            await press(acute, in: v); await press(space, in: v)
            expect("\(pane): accent then space", String(text.count) + String(text.hasSuffix(" two\n")), "9true")
            print("CHECK note \(pane): accent then space gives \(text.debugDescription)")
            await start("one two\n", after: "one")
            await press(acute, in: v); await press(x, in: v)
            print("CHECK note \(pane): accent then x gives \(text.debugDescription)")
            expectInSync("\(pane): accent then x")
            await start("one two\n", after: "one")
            await press(acute, in: v); await press(del, in: v)
            expect("\(pane): accent then delete", text, "one two\n")
            await press(x, in: v)
            expect("\(pane): typing after a cancelled accent", text, "onex two\n")
            expectInSync("\(pane): cancelled accent")
            await start("one two\n", after: "one")
            await press(acute, in: v); await press(esc, in: v); await press(x, in: v)
            print("CHECK note \(pane): accent, Escape, x gives \(text.debugDescription)")
            expectInSync("\(pane): accent then Escape")
            await start("one two\n", after: "two", select: true)
            await press(acute, in: v); await press(a, in: v)
            expect("\(pane): accent replaces a selection", text, "one á\n")
            window.undoEdit(nil)
            expect("\(pane): undo a replaced selection", text, "one two\n")
            await start("one two\n", after: "one")
            await press(acute, in: v)
            v.inputContext?.discardMarkedText(); v.unmarkText(); v.setSelectedRange(NSRange(location: 0, length: 0))
            await press(x, in: v)
            print("CHECK note \(pane): accent, click elsewhere, x gives \(text.debugDescription)")
            expectInSync("\(pane): accent then a click elsewhere")
            await start("one two\n", after: "one")
            await press(acute, in: v)
            window.newTab(text: "other\n")
            await pause(50)
            expectInSync("\(pane): accent then another tab")
            expect("\(pane): the other tab is untouched", text, "other\n")
            window.window?.makeFirstResponder(v)
            v.setSelectedRange(NSRange(location: 0, length: 0))
            await press(x, in: v)
            expect("\(pane): typing in the other tab", text, "xother\n")
            for (name, s, mark, want) in [
                ("bold", "a **bold** b\n", "bold", "a **boldá** b\n"), ("heading", "# Title\n\nText\n", "Title", "# Titleá\n\nText\n"),
                ("list", "- one\n- two\n", "two", "- one\n- twoá\n"), ("task", "- [ ] one\n", "one", "- [ ] oneá\n"), ("quote", "> one\n", "one", "> oneá\n"),
                ("code", "```\nlet x\n```\n", "let x", "```\nlet xá\n```\n"), ("table", "| H | I |\n| - | - |\n| c | d |\n", "c", "| H | I |\n| - | - |\n| cá | d |\n"),
            ] {
                await start(s, after: mark)
                await press(acute, in: v); await press(a, in: v)
                expect("\(pane): ´ a in \(name)", text, want)
                expectInSync("\(pane): \(name)")
            }
            await start("", after: "")
            await press(acute, in: v); await press(a, in: v)
            expect("\(pane): ´ a in an empty document", text, "á")
        }
    }

    /// Spaces typed at the edge of table cells stay where they were typed.
    private static func tables() async {
        window.newTab(text: "|Header 1|Header 2|\n|-|-|\n|A|B|\n|C|D|\n")
        let v = editor.formatted
        window.window?.makeFirstResponder(v)
        for (cell, keys) in [("A", " x  y"), ("D", " "), ("Header 1", "  z")] {
            let r = (v.string as NSString).range(of: cell)
            v.setSelectedRange(NSRange(location: r.upperBound, length: 0))
            for k in keys { v.insertText(String(k), replacementRange: NSRange(location: NSNotFound, length: 0)); await pause(15) }
            expect("table: typing in \(cell)", (v.string as NSString).substring(with: NSRange(location: r.location, length: cell.count + keys.count)).replacingOccurrences(of: "\u{a0}", with: " "), cell + keys)
        }
        expectInSync("table")
    }

    // MARK: Tabs

    private static var bar: TabBar { window.window!.contentView!.subviews.compactMap { $0 as? TabBar }.first! }
    private static var titles: String { bar.items.map(\.title).joined(separator: " ") }

    private static func mouse(_ t: NSEvent.EventType, _ p: NSPoint) async {
        let w = window.window!
        let e = NSEvent.mouseEvent(with: t, location: bar.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch t { case .leftMouseDown: bar.mouseDown(with: e); case .leftMouseDragged: bar.mouseDragged(with: e); default: bar.mouseUp(with: e) }
        await pause(3)
    }
    private static func drag(from: NSPoint, to: NSPoint, steps: Int = 12) async {
        await mouse(.leftMouseDown, from)
        for i in 1...steps { let k = CGFloat(i) / CGFloat(steps); await mouse(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k)) }
        await mouse(.leftMouseUp, to)
    }

    private static func tabs() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MarkDatCheck-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folder = dir
        // The tabs left by earlier checks are dirty; work to the right of them.
        let base = bar.items.count
        for n in ["A", "B", "C", "D"] { let u = dir.appendingPathComponent(n); try! "# \(n)\n".write(to: u, atomically: true, encoding: .utf8); window.open(u) }
        func last() -> String { bar.items.dropFirst(base).map(\.title).joined(separator: " ") }
        await pause(100)
        // Tab width while they overflow is the minimum, and the newest is at the right edge.
        func center(_ i: Int) -> NSPoint {
            let f = (bar.accessibilityChildren()![i] as! NSAccessibilityElement).accessibilityFrameInParentSpace()
            return NSPoint(x: f.midX - 8, y: bar.bounds.midY)
        }
        expect("tabs: opened in order", last(), "A B C D")
        await drag(from: center(base), to: center(base + 2))
        expect("tabs: drag right", last(), "B C A D")
        expect("tabs: dragged tab stays selected", bar.items[bar.selected].title, "A")
        expect("tabs: panes show the dragged tab", text, "# A\n")
        await drag(from: center(base + 3), to: center(base))
        expect("tabs: drag left", last(), "D B C A")
        await drag(from: center(base + 1), to: NSPoint(x: bar.bounds.maxX + 400, y: 200))
        expect("tabs: drag past the right edge", last(), "D C A B")
        let c = center(base + 1)
        await drag(from: c, to: NSPoint(x: c.x + 2, y: c.y), steps: 2)
        expect("tabs: a small slip does not move", last(), "D C A B")
        expect("tabs: a click selects", bar.items[bar.selected].title, "C")
        // From the far end to the start, scrolling through the hidden tabs.
        await mouse(.leftMouseDown, center(base + 3))
        for _ in 0..<(base + 8) { await mouse(.leftMouseDragged, NSPoint(x: -120, y: 20)) }
        await mouse(.leftMouseUp, NSPoint(x: -120, y: 20))
        expect("tabs: drag to the start past hidden tabs", bar.items[0].title, "B")
        expect("tabs: count is unchanged", String(bar.items.count), String(base + 4))
    }

    /// Presses a Command shortcut through the menu bar.
    private static func command(_ c: String) async {
        _ = NSApp.mainMenu!.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.window!.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: 0)!)
        await pause(30)
    }

    /// Closing the last tab closes the window, and everything that needs the window brings it back.
    private static func closing() async {
        let w = window.window!, file = FileManager.default.temporaryDirectory.appendingPathComponent("MarkDatCheck-\(UUID().uuidString).md")
        func state(_ name: String, _ want: String) { expect("closing: " + name, (w.isVisible ? "open: " : "closed: ") + bar.items.map(\.title).joined(separator: ", "), want) }
        /// Closes the last tab, which has unsaved text, and answers the question.
        func answer(_ button: String) async {
            await command("w")
            await wait { w.attachedSheet != nil }
            find(NSButton.self, in: w.attachedSheet?.contentView ?? NSView()).first { $0.title == button }?.performClick(nil)
            await wait { w.attachedSheet == nil }
            await pause(50)
        }
        await command("w")
        state("an empty tab", "closed: untitled")
        await command("w"); await command("s")
        state("more presses do nothing", "closed: untitled")
        await command("n")
        state("New Tab brings the window back", "open: untitled")
        await command("n"); await command("n")
        state("New Tab adds tabs", "open: untitled, untitled 2, untitled 3")
        await command("w"); await command("w"); await command("n")
        state("numbers are used again", "open: untitled, untitled 2")
        await command("w")
        editor.source.insertText("hello", replacementRange: editor.source.selectedRange())
        try! editor.tab!.write(to: file)
        await command("w")
        state("a saved file", "closed: untitled")
        await command("n")
        state("New Tab after a saved file", "open: untitled")
        expect("closing: the new tab is empty", text + editor.formatted.string.trimmingCharacters(in: .newlines), "")
        await command("w")
        window.open(file)
        state("a file brings the window back", "open: " + file.lastPathComponent)
        await command("w")
        window.reopenTab(nil)
        state("Reopen Closed Tab brings the window back", "open: " + file.lastPathComponent)
        editor.source.insertText("more ", replacementRange: NSRange(location: 0, length: 0))
        await answer("Cancel")
        state("Cancel keeps the tab", "open: " + file.lastPathComponent)
        await answer("Save")
        state("Save closes", "closed: untitled")
        expect("closing: Save wrote the file", (try? String(contentsOf: file, encoding: .utf8)) ?? "none", "more hello")
        _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
        state("the Dock brings the window back", "open: untitled")
        editor.source.insertText("words", replacementRange: editor.source.selectedRange())
        await answer("Don’t Save")
        state("Don’t Save closes", "closed: untitled")
        await command("n")
        expect("closing: no question is left behind", "\(w.attachedSheet == nil) " + text, "true ")
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: Dropped files

    private static var folder: URL!

    private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard.withUniqueName()
        let draggingLocation: NSPoint
        let draggingDestinationWindow: NSWindow?
        let draggingSource: Any?
        init(_ urls: [URL], at p: NSPoint, in w: NSWindow?) {
            draggingLocation = p; draggingDestinationWindow = w; draggingSource = nil
            super.init()
            draggingPasteboard.writeObjects(urls as [NSURL])
        }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic, .link] }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        let springLoadingHighlight = NSSpringLoadingHighlight.none
        func slideDraggedImage(to p: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for v: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }

    /// Drops files just after `mark`, going through the same calls AppKit makes.
    private static func drop(_ urls: [URL], after mark: String, in v: PaneTextView) async {
        let at = (v.string as NSString).range(of: mark).upperBound
        let screen = v.firstRect(forCharacterRange: NSRange(location: at, length: 0), actualRange: nil)
        let p = v.window!.convertPoint(fromScreen: NSPoint(x: screen.minX, y: screen.midY))
        let d = Drag(urls, at: p, in: v.window)
        let op = v.draggingEntered(d)
        expect("drop: accepted", "\(op == .copy) \(v.draggingUpdated(d) == .copy) \(v.prepareForDragOperation(d))", "true true true")
        if v.performDragOperation(d) { v.concludeDragOperation(d) }
        v.draggingEnded(d)
        d.draggingPasteboard.releaseGlobally()
        await pause(80)
    }

    private static func drops() async {
        func image(_ name: String) -> URL {
            let u = folder.appendingPathComponent(name), rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 30, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try! rep.representation(using: .png, properties: [:])!.write(to: u)
            return u
        }
        let plain = image("photo.png"), odd = image("férias (1) [x].png")
        var n = 0
        func file(_ s: String) async -> URL {
            n += 1
            let u = folder.appendingPathComponent("drop\(n).md")
            try! s.write(to: u, atomically: true, encoding: .utf8)
            window.open(u)
            await pause(60)
            return u
        }
        for (pane, v) in [("source", editor.source as PaneTextView), ("formatted", editor.formatted as PaneTextView)] {
            expect("drop \(pane): registered for files", String(v.registeredDraggedTypes.contains(.fileURL)), "true")
            _ = await file("one two\n\nthree\n")
            await drop([plain], after: "one", in: v)
            expect("drop \(pane): image", text, "one![photo](photo.png) two\n\nthree\n")
            expectInSync("drop \(pane)")
            window.undoEdit(nil)
            expect("drop \(pane): undo", text, "one two\n\nthree\n")
            await drop([odd], after: "three", in: v)
            print("CHECK note drop \(pane): odd name gives \(text.debugDescription)")
            var shown: URL?
            editor.formatted.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: editor.formatted.textStorage!.length)) { a, _, _ in if let c = (a as? NSTextAttachment)?.attachmentCell as? ImageCell { shown = c.url } }
            expect("drop \(pane): image with an odd name is shown", shown?.standardizedFileURL.path.precomposedStringWithCanonicalMapping ?? "none", odd.standardizedFileURL.path.precomposedStringWithCanonicalMapping)
            _ = await file("| H | I |\n| - | - |\n| c | d |\n")
            await drop([plain], after: "c", in: v)
            expect("drop \(pane): image in a table", text, "| H | I |\n| - | - |\n| c![photo](photo.png) | d |\n")
            let other = folder.appendingPathComponent("other \(pane).md")
            try! "# Other\n".write(to: other, atomically: true, encoding: .utf8)
            _ = await file("one\n")
            await drop([other], after: "one", in: v)
            expect("drop \(pane): Markdown file opens", bar.items[bar.selected].title + text, "other \(pane).md# Other\n")
            window.newTab(text: "loose\n")
            await pause(50)
            await drop([plain], after: "loose", in: v)
            expect("drop \(pane): image in an unsaved document", text, "loose![photo](\(plain.path))\n")
            _ = await file("one\n")
            await drop([plain, odd], after: "one", in: v)
            expect("drop \(pane): two images", String(text.components(separatedBy: "![").count - 1), "2")
        }
    }

    // MARK: Link and image pop-ups

    private static func find<T: NSView>(_ t: T.Type, in v: NSView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { find(t, in: $0) } }
    private static func popup() -> NSView? { NSApp.windows.first { $0.isVisible && $0 !== window.window && $0.className.contains("Popover") }?.contentView }
    private static var clicked = ""
    private static func click(_ title: String) async {
        if let b = find(NSButton.self, in: popup() ?? NSView()).first(where: { $0.title == title }) { b.performClick(nil) } else { expect("pop-up: \(title) button", "missing", "found") }
        // The text has to change at once, not after the pop-up has faded out.
        await pause(10)
        clicked = text
        if title == "Choose…" { await wait { window.window?.attachedSheet != nil } }
        await wait { popup() == nil }
    }
    /// Opens a pop-up from its toolbar button and returns its fields.
    private static func openPopup(_ label: String) async -> [NSTextField] {
        find(NSButton.self, in: editor.bar).first { $0.accessibilityLabel() == label }!.performClick(nil)
        await wait { popup() != nil }
        await pause(30)
        return find(NSTextField.self, in: popup() ?? NSView()).filter(\.isEditable)
    }

    private static func popovers() async {
        for (pane, v) in [("source", editor.source as NSTextView), ("formatted", editor.formatted as NSTextView)] {
            func start(_ s: String, _ mark: String, select: Bool) async {
                window.newTab(text: s)
                window.window?.makeFirstResponder(v)
                let r = (v.string as NSString).range(of: mark)
                v.setSelectedRange(select ? r : NSRange(location: r.upperBound, length: 0))
                await pause(50)
            }
            await start("one two\n", "one ", select: false)
            var f = await openPopup("Link")
            expect("link \(pane): fields without a selection", String(f.count), "2")
            if f.count == 2 {
                expect("link \(pane): the address has the caret", String(f[0].currentEditor() != nil), "true")
                f[0].stringValue = " https://example.com/a_(b) "; f[1].stringValue = "site"
                await click("Done")
                print("CHECK note link \(pane): \(text.debugDescription)")
                expect("link \(pane): inserted", String(text.hasPrefix("one [site](") && text.hasSuffix("two\n")), "true")
                expect("link \(pane): inserted at once", clicked, text)
                expect("link \(pane): address", MarkdownLink.first(in: editor.formatted) ?? "none", "https://example.com/a_(b)")
                expect("link \(pane): focus returns", String(window.window?.firstResponder === v), "true")
                expectInSync("link \(pane)")
                window.undoEdit(nil)
                expect("link \(pane): undo", text, "one two\n")
            }
            await start("one two\n", "two", select: true)
            f = await openPopup("Link")
            expect("link \(pane): fields with a selection", String(f.count), "1")
            if f.count == 1 {
                f[0].stringValue = "https://example.com"
                await click("Done")
                expect("link \(pane): wraps the selection", text, "one [two](https://example.com)\n")
            }
            await start("one [two](https://a.com) three\n", "tw", select: false)
            f = await openPopup("Link")
            expect("link \(pane): current address", f.first?.stringValue ?? "none", "https://a.com")
            if let first = f.first { first.stringValue = "https://b.com"; await click("Done") }
            expect("link \(pane): changed", text, "one [two](https://b.com) three\n")
            _ = await openPopup("Link")
            await click("Remove")
            expect("link \(pane): removed", text, "one two three\n")
            expectInSync("link \(pane): removed")
            for auto in ["<https://a.com>", "https://a.com"] {
                await start("one \(auto) two\n", "a.co", select: false)
                f = await openPopup("Link")
                expect("link \(pane): address of \(auto)", f.first?.stringValue ?? "none", "https://a.com")
                f.first?.stringValue = "https://b.com"
                await click("Done")
                print("CHECK note link \(pane): changing \(auto) gives \(text.debugDescription)")
                expect("link \(pane): \(auto) has the new address", MarkdownLink.first(in: editor.formatted) ?? "none", "https://b.com")
                await start("one \(auto) two\n", "a.co", select: false)
                _ = await openPopup("Link")
                await click("Remove")
                expect("link \(pane): \(auto) removed", (MarkdownLink.first(in: editor.formatted) ?? "none") + " " + editor.formatted.string.trimmingCharacters(in: .newlines), "none one https://a.com two")
            }
            await start("one two\n", "one", select: false)
            f = await openPopup("Link")
            f.first?.stringValue = "https://example.com"
            popup()?.window?.cancelOperation(nil)
            if let w = popup()?.window { w.firstResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil) }
            await wait { popup() == nil }
            expect("link \(pane): Escape closes", String(popup() == nil), "true")
            expect("link \(pane): Escape changes nothing", text, "one two\n")

            await start("one two\n", "one", select: false)
            f = await openPopup("Image")
            expect("image \(pane): fields", String(f.count), "2")
            if f.count == 2 {
                f[0].stringValue = "my photo.png"; f[1].stringValue = "A [nice] photo"
                await click("Done")
                print("CHECK note image \(pane): \(text.debugDescription)")
                var n = 0
                editor.formatted.textStorage!.enumerateAttribute(.attachment, in: NSRange(location: 0, length: editor.formatted.textStorage!.length)) { a, _, _ in if a != nil { n += 1 } }
                expect("image \(pane): shown as an image", String(n), "1")
                expectInSync("image \(pane)")
            }
            await start("one two\n", "one", select: false)
            f = await openPopup("Image")
            await click("Done")
            expect("image \(pane): no address changes nothing", text, "one two\n")
            _ = await openPopup("Image")
            await click("Choose…")
            expect("image \(pane): Choose opens the file panel", String(window.window?.attachedSheet is NSOpenPanel), "true")
            if let s = window.window?.attachedSheet { window.window?.endSheet(s, returnCode: .cancel) }
            await wait { window.window?.attachedSheet == nil }
            expect("image \(pane): cancelled panel changes nothing", text, "one two\n")
        }
    }
    private enum MarkdownLink {
        static func first(in v: NSTextView) -> String? {
            var out: String?
            v.textStorage!.enumerateAttribute(.markdownLink, in: NSRange(location: 0, length: v.textStorage!.length)) { a, _, stop in if let s = a as? String { out = s; stop.pointee = true } }
            return out
        }
    }
}
#endif

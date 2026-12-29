import AppKit

enum MainMenu {
    static func make(target w: WindowController) -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let i = NSMenuItem()
            i.submenu = m
            bar.addItem(i)
            return m
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, on target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            i.tag = tag
            return i
        }
        func format(_ title: String, _ c: RichEditor.Command, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = item(title, #selector(WindowController.format), key, mods, on: w)
            i.representedObject = c
            return i
        }
        let line = NSMenuItem.separator

        _ = menu("MarkDat", [
            item("About MarkDat", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), line(),
            item("Hide MarkDat", #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), line(), item("Quit MarkDat", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = RecentMenu(open: { [weak w] in w?.open($0) })
        _ = menu("File", [
            item("New Tab", #selector(WindowController.newDocument), "n", on: w), item("Open…", #selector(WindowController.openDocument), "o", on: w), recent,
            item("Reopen Closed Tab", #selector(WindowController.reopenTab), "t", [.command, .shift], on: w), line(),
            item("Save", #selector(WindowController.saveDocument), "s", on: w), item("Save As…", #selector(WindowController.saveDocumentAs), "s", [.command, .shift], on: w), line(),
            item("Close Tab", #selector(WindowController.closeTab), "w", on: w),
        ])
        let find = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        find.submenu = NSMenu(title: "Find")
        let finder = #selector(NSTextView.performTextFinderAction(_:))
        for i in [item("Find…", finder, "f", tag: NSTextFinder.Action.showFindInterface.rawValue), item("Find and Replace…", finder, "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue),
                  item("Find Next", finder, "g", tag: NSTextFinder.Action.nextMatch.rawValue), item("Find Previous", finder, "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue)] { find.submenu!.addItem(i) }
        _ = menu("Edit", [
            item("Undo", #selector(WindowController.undoEdit), "z", on: w), item("Redo", #selector(WindowController.redoEdit), "z", [.command, .shift], on: w), line(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Paste as Plain Text", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .shift]), item("Select All", #selector(NSText.selectAll(_:)), "a"), line(), find,
        ])
        _ = menu("Format", [
            format("Bold", .bold, "b"), format("Italic", .italic, "i"), format("Strikethrough", .strike, "x", [.command, .shift]), format("Inline Code", .code, "e"),
            item("Link…", #selector(WindowController.insertLink), "k", on: w), item("Image…", #selector(WindowController.insertImage), "i", [.command, .shift], on: w), line(),
            format("Paragraph", .paragraph, "0", [.command, .option]),
        ] + (1...6).map { format("Heading \($0)", .heading($0), "\($0)", [.command, .option]) } + [line(),
            format("Bulleted List", .bullets, "8", [.command, .shift]), format("Numbered List", .numbers, "7", [.command, .shift]), format("Task List", .tasks, "9", [.command, .shift]), line(),
            format("Quote", .quote, ".", [.command, .shift]), format("Code Block", .codeBlock, "c", [.command, .shift]), format("Table", .table), format("Horizontal Line", .rule),
        ])
        _ = menu("View", [
            item("Zoom In", #selector(WindowController.zoomIn), "=", on: w), item("Zoom Out", #selector(WindowController.zoomOut), "-", on: w), item("Actual Size", #selector(WindowController.zoomReset), "0", on: w), line(),
            item("Switch Panel", #selector(WindowController.switchPane), "\\", on: w), line(), item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        NSApp.windowsMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), line(),
            item("Next Tab", #selector(WindowController.nextTab), "]", [.command, .shift], on: w), item("Previous Tab", #selector(WindowController.previousTab), "[", [.command, .shift], on: w),
            item("Last Used Tab", #selector(WindowController.lastTab), "\t", .control, on: w), line(),
        ] + (1...9).map { item($0 == 9 ? "Last Tab" : "Tab \($0)", #selector(WindowController.selectTab(_:)), "\($0)", on: w, tag: $0) })
        return bar
    }
}

/// Recently opened files, read from the system list each time the menu opens.
private final class RecentMenu: NSMenu, NSMenuDelegate {
    private let open: (URL) -> Void
    init(open: @escaping (URL) -> Void) { self.open = open; super.init(title: "Open Recent"); delegate = self }
    required init(coder: NSCoder) { fatalError("not used") }
    func menuNeedsUpdate(_ m: NSMenu) {
        removeAllItems()
        for u in NSDocumentController.shared.recentDocumentURLs {
            let i = addItem(withTitle: u.lastPathComponent, action: #selector(pick), keyEquivalent: "")
            i.target = self
            i.representedObject = u
            i.toolTip = u.path
        }
        if items.isEmpty { addItem(withTitle: "No Recent Files", action: nil, keyEquivalent: "") }
    }
    @objc private func pick(_ i: NSMenuItem) { if let u = i.representedObject as? URL { open(u) } }
}

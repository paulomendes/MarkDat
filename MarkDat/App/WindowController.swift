import AppKit
import UniformTypeIdentifiers

/// The editor window: the tab bar, the open files, and the session kept between launches.
final class WindowController: NSWindowController, NSWindowDelegate {
    private let editor = EditorController()
    private let tabBar = TabBar(frame: .zero)
    private var tabs: [Tab] = []
    private var active = 0
    /// Tabs by last use, most recent first, for Control-Tab.
    private var recent: [Tab] = []
    private var closed: [URL] = []
    private var focus: NSKeyValueObservation?

    private var tab: Tab? { tabs.indices.contains(active) ? tabs[active] : nil }

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.minSize = NSSize(width: 620, height: 360)
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = Theme.chrome
        w.titlebarAppearsTransparent = true
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        let root = NSStackView(views: [tabBar, editor.view])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        for v in [tabBar, editor.view] { v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        tabBar.heightAnchor.constraint(equalToConstant: TabBar.height).isActive = true
        w.contentView = root
        w.center()
        w.setFrameAutosaveName("MainWindow")
        tabBar.delegate = self
        editor.onEdit = { [weak self] in self?.textChanged() }
        editor.onOpen = { [weak self] in self?.open($0) }
        editor.bar.onLink = { [weak self] in self?.askForLink($0) }
        editor.bar.onImage = { [weak self] in self?.askForImage($0) }
        focus = w.observe(\.firstResponder) { [weak self] _, _ in DispatchQueue.main.async { self?.editor.focusChanged() } }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Tabs

    func newTab(text: String = "") {
        let used = Set(tabs.map(\.untitledName))
        let name = (1...).lazy.map { $0 == 1 ? "untitled" : "untitled \($0)" }.first { !used.contains($0) }!
        add(Tab(untitled: name, text: text))
    }

    private func add(_ t: Tab) {
        // Replace the empty tab the app starts with.
        if let only = tab, tabs.count == 1, only.url == nil, only.document.text.length == 0, t.url != nil {
            tabs = []
            recent = []
        }
        let at = tabs.isEmpty ? 0 : active + 1
        tabs.insert(t, at: at)
        activate(at)
    }

    private func activate(_ i: Int) {
        guard tabs.indices.contains(i) else { return }
        active = i
        let t = tabs[i]
        recent.removeAll { $0 === t }
        recent.insert(t, at: 0)
        editor.show(t)
        updateChrome()
        let formatted = editor.isFormattedFocused
        window?.makeFirstResponder(formatted ? editor.formatted : editor.source)
        scheduleSession()
    }

    private func updateChrome() {
        tabBar.update(tabs.map { .init(title: $0.title, tooltip: $0.url?.path ?? "Not saved yet", isDirty: $0.isDirty) }, selected: active)
        window?.title = tab?.title ?? "MarkDat"
        window?.representedURL = tab?.url
        window?.isDocumentEdited = tab?.isDirty ?? false
        editor.updatePath()
    }

    private func textChanged() {
        if let t = tab, !t.isDirty { t.isDirty = true }
        if let t = tab, t.isDirty, !(t.document.undo.canUndo) { t.updateDirty() }
        updateChrome()
        scheduleSession()
    }

    private var isClosed: Bool { window.map { !$0.isVisible && !$0.isMiniaturized } ?? true }

    func open(_ url: URL) {
        defer { if isClosed { showWindow(nil) } }
        let url = url.standardizedFileURL
        if let i = tabs.firstIndex(where: { $0.url?.standardizedFileURL == url }) { return activate(i) }
        do {
            add(try Tab(url: url))
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch { show(error) }
    }

    /// Closes a tab, asking first about unsaved changes. `then` runs if it closed.
    private func close(_ i: Int, then: (() -> Void)? = nil) {
        guard tabs.indices.contains(i), let window else { return }
        let t = tabs[i]
        guard t.isDirty else { remove(t); then?(); return }
        if i != active { activate(i) }
        let a = NSAlert()
        a.messageText = "Save changes to “\(t.title)”?"
        a.informativeText = "Your changes will be lost if you don’t save them."
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
        a.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.save(t) { self?.remove(t); then?() } }
            if r == .alertThirdButtonReturn { self?.remove(t); then?() }
        }
    }

    private func remove(_ t: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        if let u = t.url { closed.append(u) }
        tabs.remove(at: i)
        recent.removeAll { $0 === t }
        if tabs.isEmpty {
            // The window goes with its last tab and the app stays. A new tab waits for the window to come back.
            newTab()
            window?.attachedSheet?.orderOut(nil)
            window?.close()
            return
        }
        if i == active || active >= tabs.count { activate(min(i, tabs.count - 1)) }
        else { if i < active { active -= 1 }; updateChrome(); scheduleSession() }
    }

    private func closeMany(_ all: [Tab]) {
        guard let t = all.first else { return }
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return closeMany(Array(all.dropFirst())) }
        close(i) { [weak self] in self?.closeMany(Array(all.dropFirst())) }
    }

    // MARK: Files

    private func save(_ t: Tab, then: (() -> Void)? = nil) {
        guard let url = t.url else { return saveAs(t, then: then) }
        if t.changedOnDisk {
            let a = NSAlert()
            a.messageText = "“\(t.title)” was changed by another program."
            a.informativeText = "Saving will replace those changes with yours."
            a.addButton(withTitle: "Save As…")
            a.addButton(withTitle: "Cancel")
            a.addButton(withTitle: "Replace").hasDestructiveAction = true
            a.beginSheetModal(for: window!) { [weak self] r in
                if r == .alertFirstButtonReturn { self?.saveAs(t, then: then) }
                if r == .alertThirdButtonReturn { self?.write(t, url, then) }
            }
            return
        }
        write(t, url, then)
    }

    private func saveAs(_ t: Tab, then: (() -> Void)? = nil) {
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        p.allowsOtherFileTypes = true
        p.nameFieldStringValue = t.url?.lastPathComponent ?? t.title.replacingOccurrences(of: "/", with: "-") + ".md"
        p.directoryURL = t.url?.deletingLastPathComponent()
        p.beginSheetModal(for: window!) { [weak self] r in
            if r == .OK, let u = p.url { self?.write(t, u, then) }
        }
    }

    private func write(_ t: Tab, _ url: URL, _ then: (() -> Void)?) {
        let moved = t.url != url
        do {
            try t.write(to: url)
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            // Relative images may resolve now.
            if moved, t === tab { ImageStore.shared.retry(); editor.reload(selection: editor.source.selectedRange(), scroll: nil) }
            updateChrome()
            scheduleSession()
            then?()
        } catch { show(error) }
    }

    /// Reloads files another program changed, unless they have unsaved changes here.
    func checkDisk() {
        for (i, t) in tabs.enumerated() where !t.isDirty && t.changedOnDisk {
            guard let url = t.url, let fresh = try? Tab(url: url) else { continue }
            fresh.selection = t === tab ? editor.source.selectedRange() : t.selection
            fresh.scroll = t.scroll
            tabs[i] = fresh
            if let r = recent.firstIndex(where: { $0 === t }) { recent[r] = fresh }
            if i == active { editor.show(fresh) }
        }
        updateChrome()
    }

    private func show(_ error: Error) {
        let a = NSAlert(error: error)
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
    }

    #if BENCH
    func benchmark() { Task { await Benchmark.run(self, editor) } }
    #endif

    // MARK: Session

    private struct Session: Codable {
        struct Item: Codable { var path: String?, unsaved: String?, name: String, caret: Int, scroll: Double }
        var items: [Item], active: Int
    }
    private static var sessionURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MarkDat")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Session.json")
    }
    private static let sessionQueue = DispatchQueue(label: "session", qos: .utility)
    private var sessionPending = false
    private func scheduleSession() {
        guard !sessionPending else { return }
        sessionPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.saveSession(inBackground: true) }
    }

    /// Open files and unsaved text survive quitting, so there is nothing to confirm on the way out.
    func saveSession(inBackground: Bool = false) {
        #if BENCH
        return
        #else
        sessionPending = false
        editor.rememberPosition()
        let s = Session(items: tabs.map { .init(path: $0.url?.path, unsaved: $0.isDirty ? $0.document.text as String : nil, name: $0.untitledName, caret: $0.selection.location, scroll: $0.scroll) }, active: active)
        // One serial queue, so the save made on quitting is always the last one written.
        let write = { do { try JSONEncoder().encode(s).write(to: Self.sessionURL, options: .atomic) } catch { NSLog("Could not save the session: \(error)") } }
        if inBackground { Self.sessionQueue.async(execute: write) } else { Self.sessionQueue.sync(execute: write) }
        #endif
    }

    func restoreSession() {
        if let data = try? Data(contentsOf: Self.sessionURL), let s = try? JSONDecoder().decode(Session.self, from: data) {
            for item in s.items {
                let t: Tab
                switch (item.path.map { URL(fileURLWithPath: $0) }, item.unsaved) {
                case (let url?, let text?): t = Tab(url: url, unsaved: text)
                case (let url?, nil): guard let opened = try? Tab(url: url) else { continue }; t = opened
                case (nil, let text): t = Tab(untitled: item.name.isEmpty ? "untitled" : item.name, text: text ?? "")
                }
                t.selection = NSRange(location: min(item.caret, t.document.text.length), length: 0)
                t.scroll = item.scroll
                tabs.append(t)
            }
            if !tabs.isEmpty { recent = tabs; activate(min(max(0, s.active), tabs.count - 1)) }
        }
        if tabs.isEmpty { newTab() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { NSApp.terminate(nil); return false }

    // MARK: Links and images

    private func askForLink(_ anchor: NSView) {
        let current = editor.currentLink, selected = editor.selectedText
        let clip = NSPasteboard.general.string(forType: .string).flatMap { $0.hasPrefix("http") && !$0.contains(where: \.isWhitespace) ? $0 : nil }
        let p = PromptPopover(title: "Link", placeholder: "https://example.com", value: current ?? clip ?? "", extra: selected.isEmpty && current == nil ? "Text to show" : nil, button: current != nil ? "Remove" : nil)
        p.onDone = { [weak self] url, text in self?.editor.perform(url.isEmpty ? .unlink : .link(url: url, text: text)) }
        p.onButton = { [weak self] _ in self?.editor.perform(.unlink) }
        ask(p, anchor)
    }

    private func askForImage(_ anchor: NSView) {
        let p = PromptPopover(title: "Image", placeholder: "Path or URL", value: "", extra: "Description", button: "Choose…")
        p.onDone = { [weak self] url, alt in if !url.isEmpty { self?.editor.perform(.image(url: url, alt: alt)) } }
        p.onButton = { [weak self] alt in
            guard let self, let window else { return }
            let o = NSOpenPanel()
            o.allowedContentTypes = [.image]
            o.directoryURL = tab?.url?.deletingLastPathComponent()
            o.beginSheetModal(for: window) { r in
                guard r == .OK, let u = o.url else { return }
                self.editor.perform(.image(url: self.editor.path(to: u), alt: alt.isEmpty ? u.deletingPathExtension().lastPathComponent : alt))
            }
        }
        ask(p, anchor)
    }

    private func ask(_ p: PromptPopover, _ anchor: NSView) {
        let back = window?.firstResponder
        p.onClose = { [weak self] in self?.window?.makeFirstResponder(back) }
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    // MARK: Menu actions

    @objc func newDocument(_ s: Any?) {
        // A closed window already has a new tab waiting.
        if isClosed { showWindow(nil) } else { newTab() }
    }
    @objc func openDocument(_ s: Any?) {
        if isClosed { showWindow(nil) }
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .plainText]
        p.allowsOtherFileTypes = true
        p.directoryURL = tab?.url?.deletingLastPathComponent()
        p.beginSheetModal(for: window!) { [weak self] r in if r == .OK { p.urls.forEach { self?.open($0) } } }
    }
    @objc func saveDocument(_ s: Any?) { if let tab { save(tab) } }
    @objc func saveDocumentAs(_ s: Any?) { if let tab { saveAs(tab) } }
    @objc func closeTab(_ s: Any?) { close(active) }
    @objc func reopenTab(_ s: Any?) { while let u = closed.popLast() { if FileManager.default.fileExists(atPath: u.path) { return open(u) } } ; NSSound.beep() }
    @objc func nextTab(_ s: Any?) { activate((active + 1) % tabs.count) }
    @objc func previousTab(_ s: Any?) { activate((active + tabs.count - 1) % tabs.count) }
    /// Control-Tab goes back to the tab used before this one.
    @objc func lastTab(_ s: Any?) { if recent.count > 1, let i = tabs.firstIndex(where: { $0 === recent[1] }) { activate(i) } }
    @objc func selectTab(_ s: NSMenuItem) { activate(s.tag == 9 ? tabs.count - 1 : s.tag - 1) }
    @objc func undoEdit(_ s: Any?) { editor.undo(); tab?.updateDirty(); updateChrome() }
    @objc func redoEdit(_ s: Any?) { editor.redo(); tab?.updateDirty(); updateChrome() }
    @objc func format(_ s: NSMenuItem) { if let c = s.representedObject as? RichEditor.Command { editor.perform(c) } }
    @objc func insertLink(_ s: Any?) { askForLink(editor.bar) }
    @objc func insertImage(_ s: Any?) { askForImage(editor.bar) }
    @objc func zoomIn(_ s: Any?) { zoom(Theme.zoom * 1.1) }
    @objc func zoomOut(_ s: Any?) { zoom(Theme.zoom / 1.1) }
    @objc func zoomReset(_ s: Any?) { zoom(1) }
    private func zoom(_ z: CGFloat) {
        Theme.zoom = min(3, max(0.5, z))
        UserDefaults.standard.set(Double(Theme.zoom), forKey: "Zoom")
        editor.reload(selection: editor.source.selectedRange(), scroll: nil)
    }
    @objc func switchPane(_ s: Any?) { window?.makeFirstResponder(editor.isFormattedFocused ? editor.source : editor.formatted) }
    @objc fileprivate func closeOthers(_ s: NSMenuItem) { closeMany(tabs.enumerated().filter { $0.offset != s.tag }.map(\.element)) }
    @objc fileprivate func closeRight(_ s: NSMenuItem) { closeMany(Array(tabs.dropFirst(s.tag + 1))) }
    @objc fileprivate func closeThis(_ s: NSMenuItem) { close(s.tag) }
    @objc fileprivate func reveal(_ s: NSMenuItem) { if let u = tabs[s.tag].url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
    @objc fileprivate func copyPath(_ s: NSMenuItem) { if let u = tabs[s.tag].url { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.path, forType: .string) } }
}

extension WindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if isClosed, ![#selector(newDocument), #selector(openDocument), #selector(reopenTab)].contains(item.action) { return false }
        return switch item.action {
        case #selector(undoEdit): tab?.document.undo.canUndo ?? false
        case #selector(redoEdit): tab?.document.undo.canRedo ?? false
        case #selector(reopenTab): !closed.isEmpty
        case #selector(lastTab), #selector(nextTab), #selector(previousTab), #selector(closeOthers): tabs.count > 1
        case #selector(selectTab): item.tag == 9 || item.tag <= tabs.count
        case #selector(closeRight): item.tag < tabs.count - 1
        case #selector(reveal), #selector(copyPath): tabs[item.tag].url != nil
        default: true
        }
    }
}

extension WindowController: TabBarDelegate {
    func tabBarSelect(_ i: Int) { activate(i) }
    func tabBarClose(_ i: Int) { close(i) }
    func tabBarNew() { newTab() }
    func tabBarMove(_ from: Int, to: Int) {
        let current = tab
        tabs.insert(tabs.remove(at: from), at: to)
        active = tabs.firstIndex { $0 === current } ?? 0
        updateChrome()
        scheduleSession()
    }
    func tabBarMenu(_ i: Int) -> NSMenu? {
        let m = NSMenu()
        for (title, action) in [("Close", #selector(closeThis)), ("Close Others", #selector(closeOthers)), ("Close Tabs to the Right", #selector(closeRight)), ("", nil), ("Reveal in Finder", #selector(reveal)), ("Copy File Path", #selector(copyPath))] as [(String, Selector?)] {
            guard let action else { m.addItem(.separator()); continue }
            let item = m.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = i
        }
        return m
    }
}

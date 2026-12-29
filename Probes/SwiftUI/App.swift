import SwiftUI

@Observable @MainActor
final class Model {
    var source = "" { didSet { if !loading { timed { sync(old: oldValue) } } } }
    var rich = AttributedString()
    @ObservationIgnored var loading = false

    /// Restyles only the line that changed, the best case for a SwiftUI binding.
    func sync(old: String) {
        let ns = source as NSString, delta = ns.length - (old as NSString).length
        guard delta != 0, let tv = Finder.editors().first else { return }
        let caret = tv.selectedRange().location
        let line = ns.lineRange(for: NSRange(location: max(0, caret - 1), length: 0))
        guard let r = Range(NSRange(location: line.location, length: line.length - delta), in: rich) else { return }
        rich.replaceSubrange(r, with: AttributedString(Workload.style(ns.substring(with: line))))
    }
}

/// SwiftUI has no scroll or key injection for TextEditor, so the probe drives its backing views.
@MainActor enum Finder {
    static func editors() -> [NSTextView] {
        var out: [NSTextView] = []
        func walk(_ v: NSView) { if let t = v as? NSTextView { out.append(t) }; v.subviews.forEach(walk) }
        NSApp.windows.compactMap(\.contentView).forEach(walk)
        return out.sorted { $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x }
    }
}

struct ContentView: View {
    @State var model = Model()
    var body: some View {
        HSplitView {
            TextEditor(text: $model.source).font(.system(size: 13, design: .monospaced))
            TextEditor(text: $model.rich)
        }
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: Workload.bg))
        .frame(minWidth: 1200, minHeight: 800)
        .task {
            NSApp.setActivationPolicy(.regular); NSApp.activate()
            await BenchRunner("SwiftUI", ProbeHooks(
                load: {
                    model.loading = true
                    model.source = Workload.markdown
                    model.rich = AttributedString(Workload.styleAll(Workload.markdown))
                    model.loading = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        for tv in Finder.editors() {
                            let mid = NSRange(location: (tv.string as NSString).length / 2, length: 0)
                            tv.setSelectedRange(mid); tv.scrollRangeToVisible(mid)
                        }
                        if let l = Finder.editors().first { l.window?.makeFirstResponder(l) }
                    }
                },
                type: { if let l = Finder.editors().first { l.insertText("x", replacementRange: l.selectedRange()) } },
                scroll: { i in
                    guard let sv = Finder.editors().last?.enclosingScrollView else { return }
                    sv.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(i) * 120)); sv.reflectScrolledClipView(sv.contentView)
                })).run()
        }
    }
}

@main struct ProbeApp: App { var body: some Scene { Window("Probe", id: "main") { ContentView() } } }

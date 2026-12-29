#if BENCH
import AppKit

/// Types, scrolls and switches tabs in the real window, and prints main-thread CPU time per step
/// and memory. Built only by the "Bench" configuration; run the "MarkDat Bench" schemes.
@MainActor
enum Benchmark {
    static func run(_ window: WindowController, _ editor: EditorController) async {
        let env = ProcessInfo.processInfo.environment
        if env["CHECK"] != nil { return await check(window, editor) }
        let kb = Int(env["BENCH_KB"] ?? "") ?? 50
        let launch = msSinceProcessStart()
        await pause(1500)
        let empty = footprint()
        let c0 = cpu()
        window.newTab(text: sample(kb))
        await pause(2000)
        let load = cpu() - c0, loaded = footprint()
        let mid = (editor.source.string as NSString).range(of: "enough", options: [], range: NSRange(location: editor.source.textStorage!.length / 2, length: editor.source.textStorage!.length / 2 - 1)).location

        window.window?.makeFirstResponder(editor.source)
        editor.source.setSelectedRange(NSRange(location: mid, length: 0))
        editor.source.scrollRangeToVisible(editor.source.selectedRange())
        await pause(500)
        let left = await series(100, 30) { _ in editor.source.insertText("x", replacementRange: editor.source.selectedRange()) }
        window.window?.makeFirstResponder(editor.formatted)
        await pause(500)
        let right = await series(100, 30) { _ in editor.formatted.insertText("y", replacementRange: editor.formatted.selectedRange()) }
        let typed = footprint()
        let inSync = editor.source.string == (editor.tab?.document.text as String?)
        func scroll(_ v: NSTextView) async -> [Double] {
            let s = v.enclosingScrollView!
            return await series(300, 12) { i in s.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(i) * 120)); s.reflectScrolledClipView(s.contentView) }
        }
        let scrollRight = await scroll(editor.formatted), scrollLeft = await scroll(editor.source)
        await pause(1500)
        let r: [String: Any] = ["kb": kb, "launch_ms": round(launch), "load_ms": round(load), "in_sync": inSync,
            "type_left": stats(left), "type_right": stats(right), "scroll_left": stats(scrollLeft), "scroll_right": stats(scrollRight),
            "mb": ["empty": round(empty), "loaded": round(loaded), "typed": round(typed), "end": round(footprint())]]
        print("BENCH " + String(data: try! JSONSerialization.data(withJSONObject: r, options: .sortedKeys), encoding: .utf8)!)
        fflush(stdout)
        await pause(Int(env["BENCH_HOLD_MS"] ?? "") ?? 0)
        exit(0)
    }

    /// Types into table cells through the real formatted pane and prints what both panes hold.
    private static func check(_ window: WindowController, _ editor: EditorController) async {
        window.newTab(text: "|Header 1|Header 2|\n|-|-|\n|A|B|\n|C|D|\n")
        let v = editor.formatted
        window.window?.makeFirstResponder(v)
        for (cell, keys) in [("A", " x  y"), ("D", " "), ("Header 1", "  z")] {
            v.setSelectedRange(NSRange(location: (v.string as NSString).range(of: cell).upperBound, length: 0))
            for k in keys {
                v.insertText(String(k), replacementRange: NSRange(location: NSNotFound, length: 0))
                await pause(30)
                let at = v.selectedRange().location
                print("CHECK \(cell) + \(String(k).debugDescription): before caret \((v.string as NSString).substring(with: NSRange(location: max(0, at - 4), length: min(4, at))).debugDescription), source line \((editor.source.string as NSString).substring(with: (editor.source.string as NSString).lineRange(for: editor.source.selectedRange())).debugDescription)")
            }
        }
        if let view = window.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("markdat-check.png"))
            print("CHECK image \(FileManager.default.temporaryDirectory.path)")
        }
        fflush(stdout)
        exit(0)
    }

    private static func sample(_ kb: Int) -> String {
        let chunk = """
        ## Section heading with some words

        Plain paragraph text with **bold words** and *italic words* and `inline code` in the middle of it, long enough to wrap over more than one line in a split view pane.

        - first list item with **bold**
        - second list item with a bit more text

        > a quoted line that also has *emphasis* inside


        """
        return String(repeating: chunk, count: kb * 1024 / chunk.utf8.count + 1)
    }

    private static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
    private static func series(_ n: Int, _ gap: Int, _ body: (Int) -> Void) async -> [Double] {
        var out: [Double] = []
        for i in 0..<n { let c = cpu(); body(i); await pause(gap); out.append(cpu() - c) }
        return out.sorted()
    }
    private static func stats(_ a: [Double]) -> [String: Double] { ["p50": round(a[a.count / 2]), "p95": round(a[a.count * 95 / 100]), "max": round(a.last!)] }
    private static func round(_ d: Double) -> Double { (d * 10).rounded() / 10 }

    private static func cpu() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(pthread_mach_thread_np(pthread_self()), thread_flavor_t(THREAD_BASIC_INFO), $0, &count) } }
        return Double(info.user_time.seconds + info.system_time.seconds) * 1000 + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
    }
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return Double(info.phys_footprint) / 1_048_576
    }
    private static func msSinceProcessStart() -> Double {
        var kp = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &kp, &size, nil, 0)
        let t = kp.kp_proc.p_starttime
        return (Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6) * 1000
    }
}
#endif

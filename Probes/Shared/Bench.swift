// Shared workload for the UI framework probe. Every variant runs the same document,
// the same keystrokes and the same scroll, and reports main-thread CPU time per step.
import Foundation
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
typealias PFont = NSFont
typealias PColor = NSColor
#else
import UIKit
typealias PFont = UIFont
typealias PColor = UIColor
#endif

enum Workload {
    static func value(_ key: String) -> String? { ProcessInfo.processInfo.environment[key] }
    static let kilobytes = Int(value("PROBE_KB") ?? "50") ?? 50
    static let useTextKit1 = value("PROBE_TK1") == "1"

    static let markdown: String = {
        let chunk = """
        ## Section heading with some words
        Plain paragraph text with **bold words** and *italic words* and `inline code` in the middle of it, long enough to wrap over more than one line in a split view pane.

        - first list item with **bold**
        - second list item with a bit more text

        > a quoted line that also has *emphasis* inside


        """
        var s = ""
        while s.utf8.count < kilobytes * 1024 { s += chunk }
        return s
    }()

    static let body = PFont.systemFont(ofSize: 14)
    static let bold = PFont.boldSystemFont(ofSize: 14)
    static let head = PFont.boldSystemFont(ofSize: 22)
    static let mono = PFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let fg = PColor(red: 0.97, green: 0.97, blue: 0.95, alpha: 1)
    static let bg = PColor(red: 0.16, green: 0.16, blue: 0.21, alpha: 1)
    static let accent = PColor(red: 1, green: 0.47, blue: 0.78, alpha: 1)

    static let tokens = try! NSRegularExpression(pattern: "\\*\\*[^*]+\\*\\*|\\*[^*]+\\*|`[^`]+`")

    /// Styles one line; text length is unchanged so both panes share offsets.
    static func style(_ line: String) -> NSMutableAttributedString {
        let out = NSMutableAttributedString(string: line, attributes: [.font: line.hasPrefix("#") ? head : body, .foregroundColor: fg])
        for m in tokens.matches(in: line, range: NSRange(location: 0, length: out.length)) {
            out.addAttributes([.font: bold, .foregroundColor: accent], range: m.range)
        }
        return out
    }
    static func styleAll(_ text: String) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        let ns = text as NSString
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, _, full, _ in
            out.append(style(ns.substring(with: full)))
        }
        return out
    }
}

func mainThreadCPU() -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
    let port = pthread_mach_thread_np(pthread_self())
    _ = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    return Double(info.user_time.seconds + info.system_time.seconds) * 1000
        + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
}

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Double(info.phys_footprint) / 1_048_576
}

func msSinceProcessStart() -> Double {
    var kp = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    sysctl(&mib, 4, &kp, &size, nil, 0)
    let tv = kp.kp_proc.p_starttime
    return (Date().timeIntervalSince1970 - Double(tv.tv_sec) - Double(tv.tv_usec) / 1e6) * 1000
}

/// Time spent in the probe's own restyle-and-replace code, to separate it from framework cost.
nonisolated(unsafe) var ownSync: [Double] = [0]
func timed(_ body: () -> Void) { let c = mainThreadCPU(); body(); ownSync.append(mainThreadCPU() - c) }

struct ProbeHooks {
    var load: () -> Void
    /// Types one character into the middle of the source pane, the way a key press does.
    var type: () -> Void
    var scroll: (_ step: Int) -> Void
}

@MainActor
final class BenchRunner {
    let name: String, hooks: ProbeHooks
    init(_ name: String, _ hooks: ProbeHooks) { self.name = name; self.hooks = hooks }

    func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    func series(_ n: Int, gap: Int, _ body: (Int) -> Void) async -> (cpu: [Double], wall: Double) {
        var cpu: [Double] = []
        let start = DispatchTime.now().uptimeNanoseconds
        for i in 0..<n {
            let c = mainThreadCPU()
            body(i)
            await pause(gap)
            cpu.append(mainThreadCPU() - c)
            // A variant this slow has already answered the question; keep the run short.
            if DispatchTime.now().uptimeNanoseconds - start > 10_000_000_000 { break }
        }
        return (cpu.sorted(), Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }

    func run() async {
        let launch = msSinceProcessStart()
        await pause(1500)
        let emptyMB = footprintMB()
        let c0 = mainThreadCPU()
        let w0 = DispatchTime.now().uptimeNanoseconds
        hooks.load()
        await pause(1)
        let loadWall = Double(DispatchTime.now().uptimeNanoseconds - w0) / 1e6
        await pause(2000)
        let loadCPU = mainThreadCPU() - c0
        let loadedMB = footprintMB()
        hooks.type(); await pause(1000)
        let typing = await series(100, gap: 30) { _ in self.hooks.type() }
        let typedMB = footprintMB()
        let scroll = await series(300, gap: 12) { self.hooks.scroll($0) }
        await pause(500)
        func pct(_ a: [Double], _ p: Double) -> Double { a[min(a.count - 1, Int(Double(a.count) * p))] }
        func r(_ d: Double) -> Double { (d * 100).rounded() / 100 }
        let result: [String: Any] = [
            "variant": name, "kb": Workload.kilobytes, "launch_ms": r(launch),
            "load_cpu_ms": r(loadCPU), "load_block_ms": r(loadWall),
            "key_p50_ms": r(pct(typing.cpu, 0.5)), "key_p95_ms": r(pct(typing.cpu, 0.95)), "key_max_ms": r(typing.cpu.last!), "key_count": typing.cpu.count, "own_sync_p50_ms": r(pct(ownSync.sorted(), 0.5)),
            "scroll_p50_ms": r(pct(scroll.cpu, 0.5)), "scroll_p95_ms": r(pct(scroll.cpu, 0.95)), "scroll_max_ms": r(scroll.cpu.last!),
            "mb_empty": r(emptyMB), "mb_loaded": r(loadedMB), "mb_typed": r(typedMB), "mb_end": r(footprintMB()),
        ]
        let data = try! JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print("PROBE " + String(data: data, encoding: .utf8)!)
        fflush(stdout)
        let log = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("results.jsonl")
        let old = (try? Data(contentsOf: log)) ?? Data()
        try? (old + data + Data("\n".utf8)).write(to: log)
        await pause(300)
        exit(0)
    }
}

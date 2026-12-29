import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: WindowController?
    private var pending: [URL] = []

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    /// Unit tests load the app only for its code.
    private var isTesting: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    func applicationDidFinishLaunching(_ n: Notification) {
        guard !isTesting else { return }
        let zoom = UserDefaults.standard.double(forKey: "Zoom")
        if zoom > 0 { Theme.zoom = CGFloat(zoom) }
        let w = WindowController()
        window = w
        NSApp.mainMenu = MainMenu.make(target: w)
        #if BENCH
        w.newTab()
        w.showWindow(nil)
        w.benchmark()
        #else
        w.restoreSession()
        w.showWindow(nil)
        #endif
        pending.forEach(w.open)
        pending = []
        if ProcessInfo.processInfo.environment["CHECK"] == nil { NSApp.activate() }
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        if let window { urls.forEach(window.open); window.showWindow(nil) } else { pending += urls }
    }
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply { window?.saveSession(); return .terminateNow }
    func applicationDidBecomeActive(_ n: Notification) { window?.checkDisk() }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { window?.showWindow(nil); return true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}

import UIKit

final class Controller: UIViewController, UITextViewDelegate {
    let left = UITextView(), right = UITextView()
    var runner: BenchRunner!
    override func viewDidLoad() {
        let stack = UIStackView(arrangedSubviews: [left, right])
        stack.distribution = .fillEqually
        stack.frame = view.bounds
        stack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(stack)
        for t in [left, right] { t.backgroundColor = Workload.bg; t.autocorrectionType = .no; t.spellCheckingType = .no }
        left.textStorage.delegate = self
    }
    var loading = false, started = false
    override func viewDidAppear(_ a: Bool) {
        super.viewDidAppear(a)
        guard !started else { return }
        started = true
        left.becomeFirstResponder()
        runner = BenchRunner("UIKit Catalyst", ProbeHooks(
            load: { [self] in
                loading = true
                left.attributedText = NSAttributedString(string: Workload.markdown, attributes: [.font: Workload.mono, .foregroundColor: Workload.fg])
                right.attributedText = Workload.styleAll(Workload.markdown)
                loading = false
                let mid = NSRange(location: left.textStorage.length / 2, length: 0)
                left.selectedRange = mid
                left.scrollRangeToVisible(mid); right.scrollRangeToVisible(mid)
            },
            type: { [self] in left.insertText("x") },
            scroll: { [self] i in right.setContentOffset(CGPoint(x: 0, y: CGFloat(i) * 120), animated: false) }))
        Task { await runner.run() }
    }
}
extension Controller: @preconcurrency NSTextStorageDelegate {
    func textStorage(_ s: NSTextStorage, didProcessEditing m: NSTextStorage.EditActions, range: NSRange, changeInLength delta: Int) {
        guard !loading, m.contains(.editedCharacters) else { return }
        let ns = s.string as NSString
        let line = ns.lineRange(for: range)
        timed { right.textStorage.replaceCharacters(in: NSRange(location: line.location, length: line.length - delta), with: Workload.style(ns.substring(with: line))) }
    }
}

@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1200, height: 800))
        window!.rootViewController = Controller()
        window!.makeKeyAndVisible()
        return true
    }
}

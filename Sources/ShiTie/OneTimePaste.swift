import AppKit

/// 让剪贴板里的机密只能用一次：按下 ⌘V 后清除；没按则两分钟后清除。
///
/// 监听按键需要辅助功能权限，只在剪贴板里有机密时监听，且只看是不是 ⌘V。
/// 用菜单粘贴、或没有权限时，由两分钟的期限兜底。
final class OneTimePaste {
    private static let expiry: TimeInterval = 120
    /// 给目标应用留出读取剪贴板的时间。
    private static let grace: TimeInterval = 1

    private let monitor: ClipboardMonitor
    private let onChange: (Bool) -> Void
    private var keyMonitor: Any?
    private var timer: Timer?
    private var count: Int?

    init(monitor: ClipboardMonitor, onChange: @escaping (_ isActive: Bool) -> Void) {
        self.monitor = monitor
        self.onChange = onChange
    }

    func begin(ifStill count: Int) {
        guard monitor.pasteboard.changeCount == count else { return }
        stop()
        self.count = count
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v" else { return }
            self?.clear(after: Self.grace)
        }
        clear(after: Self.expiry)
        onChange(true)
    }

    /// 剪贴板已换成别的内容，不用再管。
    func pasteboardChanged() {
        if let count, monitor.pasteboard.changeCount != count { stop() }
    }

    private func clear(after delay: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.monitor.pasteboard.changeCount == self.count {
                self.monitor.pasteboard.clearContents()
                self.monitor.ignoreCurrentContents()
            }
            self.stop()
        }
    }

    private func stop() {
        guard count != nil else { return }
        timer?.invalidate()
        keyMonitor.map(NSEvent.removeMonitor)
        (timer, keyMonitor, count) = (nil, nil, nil)
        onChange(false)
    }
}

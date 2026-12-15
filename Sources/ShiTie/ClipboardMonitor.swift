import AppKit
import ShiTieCore
import Vision

/// 轮询剪贴板计数（macOS 没有变更通知），变化时保存一份完整副本。
final class ClipboardMonitor {
    let pasteboard: NSPasteboard
    private let store: ClipStore
    private let onChange: () -> Void
    private let work = DispatchQueue(label: "shitie.capture", qos: .utility)
    /// 识别较慢，单独排队，不能挡住后面的保存。
    private let recognition = DispatchQueue(label: "shitie.recognition", qos: .utility)
    private var seen: Int
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    var isPaused = false

    init(pasteboard: NSPasteboard, store: ClipStore, onChange: @escaping () -> Void) {
        self.pasteboard = pasteboard
        self.store = store
        self.onChange = onChange
        seen = pasteboard.changeCount
    }

    func start() {
        // 预防 App Nap 放慢后台定时器而漏掉复制。不阻止电脑睡眠。
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "记录剪贴板")
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 我们自己写入剪贴板后调用，避免把它当成新的复制。
    func ignoreCurrentContents() { seen = pasteboard.changeCount }

    private func poll() {
        guard pasteboard.changeCount != seen else { return }
        seen = pasteboard.changeCount
        guard !isPaused, let snapshot = Snapshot(pasteboard: pasteboard) else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let app = SourceApp(id: front?.bundleIdentifier ?? "", name: front?.localizedName ?? "未知来源")
        work.async { [self] in
            do {
                let id = try store.add(snapshot, from: app)
                DispatchQueue.main.async(execute: onChange)
                guard snapshot.kind == .image, let data = snapshot.imageData else { return }
                recognition.async { self.makeSearchable(id, data) }
            } catch {
                NSLog("拾贴：保存失败 \(error)")
            }
        }
    }

    private func makeSearchable(_ id: String, _ image: Data) {
        guard let text = Self.recognizeText(image), !text.isEmpty else { return }
        do { try store.addSearchText(text, to: id) } catch { NSLog("拾贴：保存识别文字失败 \(error)") }
    }

    /// 本机识别图片里的文字，供搜索使用。
    private static func recognizeText(_ data: Data) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        do {
            try VNImageRequestHandler(data: data).perform([request])
        } catch {
            NSLog("拾贴：图片文字识别失败 \(error)")
            return nil
        }
        return request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

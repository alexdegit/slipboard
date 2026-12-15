import AppKit
import ShiTieCore
import Vision

/// 轮询剪贴板计数（macOS 没有变更通知），变化时保存一份完整副本。
final class ClipboardMonitor {
    let pasteboard: NSPasteboard
    private let store: ClipStore
    /// 参数是条目 id 和当时的剪贴板计数。
    private let onSaved: (String, Int) -> Void
    /// 检测到机密、因此没有保存。参数是当时的剪贴板计数。
    private let onSecretIgnored: (Int) -> Void
    private let onFailure: (Error) -> Void
    private let onRecognized: () -> Void
    /// 密码管理器里复制的一律不记录，即使它没打保密标记。
    private static let excludedApps: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.bitwarden.desktop", "com.1password.1password",
        "com.agilebits.onepassword7", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass",
        "org.keepassxc.keepassxc", "com.markmcguill.strongbox.mac", "in.sinew.Enpass-Desktop", "me.proton.pass.electron",
    ]
    private let work = DispatchQueue(label: "shitie.capture", qos: .utility)
    /// 识别较慢，单独排队，不能挡住后面的保存。
    private let recognition = DispatchQueue(label: "shitie.recognition", qos: .utility)
    /// 本次运行中识别失败的图片，只在 recognition 队列上访问。
    private var failedRecognition: Set<String> = []
    private var seen: Int
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    var onPasteboardChange: () -> Void = {}
    var isPaused = false
    var ignoresSecrets = true
    var ignoresTransient = true

    init(pasteboard: NSPasteboard, store: ClipStore, onSaved: @escaping (String, Int) -> Void,
         onSecretIgnored: @escaping (Int) -> Void, onFailure: @escaping (Error) -> Void, onRecognized: @escaping () -> Void) {
        self.pasteboard = pasteboard
        self.store = store
        self.onSaved = onSaved
        self.onSecretIgnored = onSecretIgnored
        self.onFailure = onFailure
        self.onRecognized = onRecognized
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
        recognition.async { self.recognizePending() }
    }

    /// 我们自己写入剪贴板后调用，避免把它当成新的复制。
    func ignoreCurrentContents() { seen = pasteboard.changeCount }

    private func poll() {
        guard pasteboard.changeCount != seen else { return }
        seen = pasteboard.changeCount
        let count = seen
        onPasteboardChange()
        let front = NSWorkspace.shared.frontmostApplication
        guard !isPaused, !Self.excludedApps.contains(front?.bundleIdentifier ?? ""),
              let snapshot = Snapshot(pasteboard: pasteboard, ignoringTransient: ignoresTransient) else { return }
        let app = SourceApp(id: front?.bundleIdentifier ?? "", name: front?.localizedName ?? "未知来源")
        let ignoresSecrets = ignoresSecrets
        work.async { [self] in
            if ignoresSecrets, snapshot.containsSecret {
                DispatchQueue.main.async { self.onSecretIgnored(count) }
                return
            }
            do {
                let id = try store.add(snapshot, from: app)
                DispatchQueue.main.async { self.onSaved(id, count) }
                if snapshot.kind == .image { recognition.async { self.recognizePending() } }
            } catch {
                NSLog("拾贴：保存失败 \(error)")
                DispatchQueue.main.async { self.onFailure(error) }
            }
        }
    }

    /// 识别所有还没识别的图片，包括上次退出前没做完的。
    private func recognizePending() {
        for id in store.imagesAwaitingRecognition() where !failedRecognition.contains(id) {
            do {
                guard let image = try store.snapshot(id).imageData, let text = Self.recognizeText(image) else {
                    // 识别失败不等于没有密码：保持待识别，下次启动再试。
                    failedRecognition.insert(id)
                    continue
                }
                try store.setRecognizedText(text, for: id)
                DispatchQueue.main.async(execute: onRecognized)
            } catch {
                failedRecognition.insert(id)
                NSLog("拾贴：保存识别文字失败 \(error)")
            }
        }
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

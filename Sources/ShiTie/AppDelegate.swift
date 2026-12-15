import AppKit
import Carbon.HIToolbox
import ServiceManagement
import ShiTieCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: ShelfModel!
    private var shelf: ShelfController!
    private var monitor: ClipboardMonitor!
    private var hotKey: HotKey!
    private var oneTimePaste: OneTimePaste!
    private var statusItem: NSStatusItem!
    private let defaults = UserDefaults.standard

    private var shortcut: Shortcut {
        get { defaults.string(forKey: "shortcut").flatMap(Shortcut.init) ?? .controlV }
        set { defaults.set(newValue.rawValue, forKey: "shortcut") }
    }

    /// 保留天数，0 表示永久。
    private var retentionDays: Int {
        get { defaults.integer(forKey: "retentionDays") }
        set { defaults.set(newValue, forKey: "retentionDays") }
    }

    /// 单独复制的密码、密钥保留多少分钟，0 表示不自动删除。
    private var secretMinutes: Int {
        get { defaults.object(forKey: "secretMinutes") as? Int ?? 60 }
        set { defaults.set(newValue, forKey: "secretMinutes") }
    }

    private var ignoresSecrets: Bool {
        get { defaults.object(forKey: "ignoresSecrets") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ignoresSecrets"); applyRules() }
    }

    private var ignoresTransient: Bool {
        get { defaults.object(forKey: "ignoresTransient") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "ignoresTransient"); applyRules() }
    }

    private func applyRules() {
        monitor.ignoresSecrets = ignoresSecrets
        monitor.ignoresTransient = ignoresTransient
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        // 环境变量只用于测试。测试目录用单独的密钥，别的程序无法借此让拾贴解开真实历史。
        let environment = ProcessInfo.processInfo.environment
        let testRoot = environment["SHITIE_HOME"].map { URL(filePath: $0) }
        let root = testRoot ?? URL.applicationSupportDirectory.appending(path: "ShiTie")
        let pasteboard = testRoot == nil ? .general : NSPasteboard(name: .init(environment["SHITIE_PASTEBOARD"] ?? "shitie.test"))

        do {
            let vault = try KeyStore.vault(account: testRoot == nil ? "history" : "test",
                                           allowCreate: !ClipStore.hasEncryptedHistory(at: root))
            model = ShelfModel(store: try ClipStore(root: root, vault: vault))
        } catch let error as StoreError where error == .alreadyOpen {
            return NSApp.terminate(nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = "拾贴无法打开历史记录"
            alert.informativeText = "\(root.path)\n\(error)"
            alert.runModal()
            return NSApp.terminate(nil)
        }
        shelf = ShelfController(model: model)
        monitor = ClipboardMonitor(pasteboard: pasteboard, store: model.store, onSaved: { [weak self] id, count in
            guard let self else { return }
            if self.model.store.isSecretOnly(id) { self.oneTimePaste.begin(ifStill: count) }
            if self.shelf.isVisible { self.model.reload() }
        }, onSecretIgnored: { [weak self] count in
            self?.oneTimePaste.begin(ifStill: count)
        }, onFailure: { [weak self] error in
            self?.model.notice = "有内容没能保存：\(error.localizedDescription)"
        }, onRecognized: { [weak self] in
            guard let self, self.shelf.isVisible else { return }
            self.model.reload()
        })
        oneTimePaste = OneTimePaste(monitor: monitor) { [weak self] in self?.updateStatusIcon(holdsSecret: $0) }
        monitor.onPasteboardChange = { [weak self] in self?.oneTimePaste.pasteboardChanged() }
        applyRules()
        model.paste = { [weak self] in self?.paste($0, plain: $1) }
        model.copy = { [weak self] clip in
            if self?.putOnPasteboard(clip, plain: false) == true { self?.shelf.hide() }
        }
        installStatusItem()
        installEditMenu()
        hotKey = HotKey { [weak self] in self?.shelf.toggle() }
        registerShortcut()
        purgeExpired()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.purgeExpired() }
        monitor.start()
        if environment["SHITIE_SHOW"] != nil { shelf.show() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        shelf.show()
        return false
    }

    // MARK: 粘贴

    private func putOnPasteboard(_ clip: Clip, plain: Bool) -> Bool {
        do {
            let snapshot = try model.store.snapshot(clip.id)
            let content = plain ? snapshot.plainText.map(Snapshot.init(plainText:)) ?? snapshot : snapshot
            content.write(to: monitor.pasteboard, concealed: clip.isSensitive)
            monitor.ignoreCurrentContents()
            if model.store.isSecretOnly(clip.id) { oneTimePaste.begin(ifStill: monitor.pasteboard.changeCount) }
            try model.store.touch(clip.id)
            return true
        } catch {
            NSLog("拾贴：取回内容失败 \(error)")
            model.notice = "取回内容失败：\(error.localizedDescription)"
            return false
        }
    }

    private func paste(_ clip: Clip, plain: Bool) {
        guard putOnPasteboard(clip, plain: plain) else { return }
        shelf.hide()
        // 没有权限时系统会弹出说明；内容已在剪贴板，手动 ⌘V 也能用。
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(prompt) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            let source = CGEventSource(stateID: .combinedSessionState)
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: isDown)
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    private func purgeExpired() {
        model.attempt {
            if secretMinutes > 0 {
                try model.store.deleteUngrouped(before: .now.addingTimeInterval(-60 * Double(secretMinutes)), secretsOnly: true)
            }
            if retentionDays > 0 {
                try model.store.deleteUngrouped(before: .now.addingTimeInterval(-86400 * Double(retentionDays)))
            }
        }
        if shelf.isVisible { model.reload() }
    }

    private func registerShortcut() {
        if !hotKey.register(shortcut) { model.notice = "\(shortcut.label) 已被其他应用占用，请在菜单栏换一个" }
    }

    // MARK: 菜单

    private func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(holdsSecret: false)
        statusItem.menu = NSMenu()
        statusItem.menu?.delegate = self
    }

    /// 剪贴板里有机密时显示锁，让人知道它只能粘贴一次。
    private func updateStatusIcon(holdsSecret: Bool) {
        let label = holdsSecret ? "拾贴：剪贴板里有机密，粘贴一次后清除" : "拾贴"
        statusItem.button?.image = NSImage(systemSymbolName: holdsSecret ? "lock.fill" : "square.stack.3d.down.right", accessibilityDescription: label)
        statusItem.button?.toolTip = label
    }

    /// 无 Dock 图标的应用也需要编辑菜单，搜索框里的 ⌘V、⌘A 才有效。
    private func installEditMenu() {
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = NSMenu()
        main.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        addPermissionWarnings(to: menu)
        add("打开拾贴（\(shortcut.label)）", to: menu) { $0.shelf.show() }
        add(monitor.isPaused ? "继续记录" : "暂停记录", to: menu) { $0.monitor.isPaused.toggle() }
        menu.addItem(.separator())

        let shortcuts = NSMenu()
        for option in Shortcut.allCases {
            add(option.label, to: shortcuts, checked: option == shortcut) { $0.shortcut = option; $0.registerShortcut() }
        }
        menu.addItem(withTitle: "快捷键", action: nil, keyEquivalent: "").submenu = shortcuts

        let retention = NSMenu()
        for (days, label) in [(7, "一周"), (30, "一个月"), (365, "一年"), (0, "永久")] {
            add(label, to: retention, checked: days == retentionDays) { $0.retentionDays = days; $0.purgeExpired() }
        }
        menu.addItem(withTitle: "保留历史", action: nil, keyEquivalent: "").submenu = retention

        let rules = NSMenu()
        add("忽略机密内容（不保存，只能粘贴一次）", to: rules, checked: ignoresSecrets) { $0.ignoresSecrets.toggle() }
        add("忽略瞬时内容（其他应用的临时数据）", to: rules, checked: ignoresTransient) { $0.ignoresTransient.toggle() }
        menu.addItem(withTitle: "规则", action: nil, keyEquivalent: "").submenu = rules

        let secrets = NSMenu()
        for (minutes, label) in [(10, "10 分钟后删除"), (60, "1 小时后删除"), (1440, "1 天后删除"), (0, "不自动删除")] {
            add(label, to: secrets, checked: minutes == secretMinutes) { $0.secretMinutes = minutes; $0.purgeExpired() }
        }
        menu.addItem(withTitle: "已保存的密码和密钥", action: nil, keyEquivalent: "").submenu = secrets

        let opensAtLogin = SMAppService.mainApp.status == .enabled
        add("登录时打开", to: menu, checked: opensAtLogin) { app in
            app.model.attempt { opensAtLogin ? try SMAppService.mainApp.unregister() : try SMAppService.mainApp.register() }
        }
        menu.addItem(.separator())
        add("清空历史…", to: menu) { $0.confirmClear() }
        add("退出拾贴", to: menu) { _ in NSApp.terminate(nil) }
    }

    private func addPermissionWarnings(to menu: NSMenu) {
        let count = menu.items.count
        if !AXIsProcessTrusted() {
            add("⚠️ 允许自动粘贴（辅助功能）…", to: menu) { _ in Self.openPrivacySettings("Privacy_Accessibility") }
        }
        if #available(macOS 15.4, *), [.ask, .alwaysDeny].contains(monitor.pasteboard.accessBehavior) {
            add("⚠️ 允许读取剪贴板…", to: menu) { _ in Self.openPrivacySettings("Privacy_Pasteboard") }
        }
        if menu.items.count > count { menu.addItem(.separator()) }
    }

    private static func openPrivacySettings(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = "清空剪贴板历史？"
        alert.informativeText = "分组里的内容会保留，其余记录和文件备份会被永久删除。"
        alert.addButton(withTitle: "清空").hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { model.attempt { try model.store.deleteUngrouped() } }
    }

    private func add(_ title: String, to menu: NSMenu, checked: Bool = false, action: @escaping (AppDelegate) -> Void) {
        let item = NSMenuItem(title: title, action: #selector(runMenuItem), keyEquivalent: "")
        item.target = self
        item.representedObject = action
        item.state = checked ? .on : .off
        menu.addItem(item)
    }

    @objc private func runMenuItem(_ item: NSMenuItem) {
        (item.representedObject as? (AppDelegate) -> Void)?(self)
    }
}

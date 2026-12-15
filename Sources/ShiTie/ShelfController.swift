import AppKit
import Carbon.HIToolbox
import Combine
import ShiTieCore
import SwiftUI

/// 不激活自己的应用，这样原来的窗口一直保有输入位置，可以直接粘贴回去。
final class ShelfPanel: NSPanel {
    init(level: NSWindow.Level, content: some View) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        animationBehavior = .none
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        contentView = host
    }
    override var canBecomeKey: Bool { true }
}

final class ShelfController {
    private static let height: CGFloat = 330

    private let model: ShelfModel
    private let shelf: ShelfPanel
    private let preview: ShelfPanel
    private var monitors: [Any] = []
    private var observers: Set<AnyCancellable> = []
    private(set) var isVisible = false

    init(model: ShelfModel) {
        self.model = model
        shelf = ShelfPanel(level: .popUpMenu, content: ShelfView(model: model))
        shelf.title = "拾贴"
        preview = ShelfPanel(level: .popUpMenu, content: PreviewView(model: model))
        preview.title = "拾贴预览"
        preview.hasShadow = true
        model.$previewing.combineLatest(model.$selectedID).receive(on: RunLoop.main)
            .sink { [weak self] showing, id in self?.updatePreview(showing && id != nil) }.store(in: &observers)
    }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        guard !isVisible, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? .main else { return }
        isVisible = true
        model.prepareToShow()
        let frame = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: Self.height)
        shelf.setFrame(frame.offsetBy(dx: 0, dy: -40), display: true)
        shelf.alphaValue = 0
        shelf.makeKeyAndOrderFront(nil)
        focusSearch()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            shelf.animator().setFrame(frame, display: true)
            shelf.animator().alphaValue = 1
        }
        installMonitors()
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        model.previewing = false
        preview.orderOut(nil)
        shelf.orderOut(nil)
    }

    private func focusSearch() {
        func find(_ view: NSView?) -> NSSearchField? {
            (view as? NSSearchField) ?? view?.subviews.lazy.compactMap(find).first
        }
        shelf.contentView?.layoutSubtreeIfNeeded()
        if let field = find(shelf.contentView) { shelf.makeFirstResponder(field) }
    }

    private func updatePreview(_ show: Bool) {
        guard show, isVisible, let area = shelf.screen?.visibleFrame else { return preview.orderOut(nil) }
        let bottom = shelf.frame.maxY + 14
        let size = NSSize(width: min(760, area.width - 80), height: min(540, area.maxY - bottom - 14))
        preview.setFrame(NSRect(x: area.midX - size.width / 2, y: bottom, width: size.width, height: size.height), display: true)
        preview.orderFront(nil)
    }

    private func installMonitors() {
        // 点到别的应用就收起。
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.hide() }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard let self, event.window === self.shelf else { return event }
            return self.handle(event) ? nil : event
        }) { monitors.append(m) }
        // 普通鼠标只有纵向滚轮，转成横向。
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            guard event.window === self?.shelf, !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0,
                  let copy = event.cgEvent?.copy() else { return event }
            for (vertical, horizontal) in [(CGEventField.scrollWheelEventDeltaAxis1, CGEventField.scrollWheelEventDeltaAxis2),
                                           (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2),
                                           (.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2)] {
                let value = copy.getIntegerValueField(vertical)
                copy.setIntegerValueField(vertical, value: 0)
                copy.setIntegerValueField(horizontal, value: value)
            }
            return NSEvent(cgEvent: copy) ?? event
        }) { monitors.append(m) }
    }

    /// 返回 true 表示按键已处理，不再交给搜索框。
    private func handle(_ event: NSEvent) -> Bool {
        // 输入法正在组字时，所有按键都归输入法。
        if (shelf.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = Int(event.keyCode)

        if flags == .command, let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(digit) {
            if digit <= model.clips.count { model.paste(model.clips[digit - 1], false) }
            return true
        }
        switch (key, flags) {
        case (kVK_LeftArrow, []): model.move(-1)
        case (kVK_RightArrow, []): model.move(1)
        case (kVK_LeftArrow, .command), (kVK_Tab, .shift): model.cycleBoard(-1)
        case (kVK_RightArrow, .command), (kVK_Tab, []): model.cycleBoard(1)
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): model.selected.map { model.paste($0, false) }
        case (kVK_Return, .shift): model.selected.map { model.paste($0, true) }
        case (kVK_Delete, .command): model.selected.map(model.delete)
        case (kVK_ANSI_C, .command): model.selected.map(model.copy)
        case (kVK_Space, []) where model.query.isEmpty || model.previewing: model.previewing.toggle()
        case (kVK_Escape, _):
            if model.previewing { model.previewing = false }
            else if !model.query.isEmpty { model.query = "" }
            else { hide() }
        default: return false
        }
        return true
    }
}

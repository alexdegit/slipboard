import Carbon.HIToolbox

enum Shortcut: String, CaseIterable {
    case controlV, optionV, controlCommandV, shiftCommandV

    var label: String {
        switch self {
        case .controlV: return "⌃V"
        case .optionV: return "⌥V"
        case .controlCommandV: return "⌃⌘V"
        case .shiftCommandV: return "⇧⌘V"
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .controlV: return UInt32(controlKey)
        case .optionV: return UInt32(optionKey)
        case .controlCommandV: return UInt32(controlKey | cmdKey)
        case .shiftCommandV: return UInt32(shiftKey | cmdKey)
        }
    }
}

/// 全局快捷键，不需要辅助功能权限。
final class HotKey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    /// 返回 false 表示被其他应用占用。
    @discardableResult
    func register(_ shortcut: Shortcut) -> Bool {
        if let key { UnregisterEventHotKey(key) }
        key = nil
        return RegisterEventHotKey(UInt32(kVK_ANSI_V), shortcut.modifiers, EventHotKeyID(signature: 0x53685469, id: 1),
                                   GetApplicationEventTarget(), 0, &key) == noErr
    }
}

import Carbon
import Foundation

extension Notification.Name {
    static let floatTodoTogglePanel = Notification.Name("floatTodoTogglePanel")
    static let floatTodoFocusInput = Notification.Name("floatTodoFocusInput")
    static let floatTodoMouseEntered = Notification.Name("floatTodoMouseEntered")
    static let floatTodoMouseExited = Notification.Name("floatTodoMouseExited")
}

/// 全局快捷键：⌃⌥T (Control + Option + T)
/// 用 Carbon RegisterEventHotKey，不需要辅助功能权限，也不需要第三方库。
final class HotKeyManager {
    static let shared = HotKeyManager()

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var installed = false

    func setEnabled(_ enabled: Bool) {
        enabled ? register() : unregister()
    }

    private func register() {
        guard !installed else { return }

        let hotKeyID = EventHotKeyID(signature: 0x46544F44 /* 'FTOD' */, id: 1)
        var ref: EventHotKeyRef?
        let modifiers = UInt32(controlKey | optionKey)
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_T),
            modifiers,
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        guard status == noErr else { return }   // 被别的 app 占用了就静默跳过
        hotKeyRef = ref

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, _, _ in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .floatTodoTogglePanel, object: nil)
            }
            return noErr
        }
        InstallEventHandler(GetEventDispatcherTarget(), callback, 1, &spec, nil, &handlerRef)
        installed = true
    }

    private func unregister() {
        if let handler = handlerRef {
            RemoveEventHandler(handler)
            handlerRef = nil
        }
        if let key = hotKeyRef {
            UnregisterEventHotKey(key)
            hotKeyRef = nil
        }
        installed = false
    }
}

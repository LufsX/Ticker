import Carbon
import Foundation

/// Owned and configured on the app's main thread, where Carbon dispatches hotkey events.
final class HotKeys {
    private static let signature: OSType = 0x5469636B // Tick
    private static var nextID: UInt32 = 0
    private var id: UInt32 = 0
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?

    private var shortcut: (UInt32, UInt32)?

    @discardableResult
    func configure(_ spec: String, action: @escaping () -> Void) -> String? {
        guard !spec.isEmpty else { remove(); return nil }
        guard let (key, modifiers) = Self.parse(spec) else {
            return L("不支持的快捷键 %@。", spec)
        }
        if let shortcut, shortcut == (key, modifiers) {
            self.action = action
            return nil
        }
        let target = GetApplicationEventTarget()
        if handler == nil {
            let status = installHandler(on: target)
            guard status == noErr else { return L("无法安装快捷键处理程序（%d）。", Int(status)) }
        }
        Self.nextID &+= 1
        let newID = Self.nextID
        var replacement: EventHotKeyRef?
        let status = RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: Self.signature, id: newID),
                                         target, 0, &replacement)
        guard status == noErr, let replacement else {
            if registration == nil { remove() }
            return L("无法注册快捷键 %@（%d）。", spec, Int(status))
        }
        if let registration { UnregisterEventHotKey(registration) }
        registration = replacement
        id = newID
        shortcut = (key, modifiers)
        self.action = action
        return nil
    }

    private func installHandler(on target: EventTargetRef?) -> OSStatus {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let owner = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            guard status == noErr, pressed.signature == HotKeys.signature, pressed.id == owner.id,
                  let action = owner.action else { return OSStatus(eventNotHandledErr) }
            action()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func remove() {
        shortcut = nil
        action = nil
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
    }

    deinit { remove() }

    static func parse(_ spec: String) -> (UInt32, UInt32)? {
        let parts = spec.lowercased().components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let last = parts.last, let key = keys[last] else { return nil }
        var modifiers = 0
        for part in parts.dropLast() {
            switch part {
            case "ctrl", "control": modifiers |= controlKey
            case "opt", "option", "alt": modifiers |= optionKey
            case "cmd", "command": modifiers |= cmdKey
            case "shift": modifiers |= shiftKey
            default: return nil
            }
        }
        return (UInt32(key), UInt32(modifiers))
    }

    private static let keys = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
        "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
        "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
        "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1,
        "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
        "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4,
        "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        "f13": kVK_F13, "f14": kVK_F14, "f15": kVK_F15, "f16": kVK_F16,
        "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19, "f20": kVK_F20,
        "space": kVK_Space, "return": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
    ]
}

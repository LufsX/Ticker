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

    // Compact pure-value Carbon keycode tables (stored in __TEXT,__const with zero pointer fixups)
    private static let letterCodes: [UInt8] = [
        0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
        0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06
    ]
    private static let digitCodes: [UInt8] = [
        0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19
    ]
    private static let fnCodes: [UInt8] = [
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D,
        0x67, 0x6F, 0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A
    ]

    static func keyName(for code: UInt16) -> String? {
        guard code <= 0xFF else { return nil }
        let byte = UInt8(code)
        if let idx = letterCodes.firstIndex(of: byte) {
            return String(UnicodeScalar(UInt8(ascii: "a") + UInt8(idx)))
        }
        if let idx = digitCodes.firstIndex(of: byte) { return String(idx) }
        if let idx = fnCodes.firstIndex(of: byte) { return "f\(idx + 1)" }
        switch byte {
        case 0x31: return "space"
        case 0x24: return "return"
        case 0x30: return "tab"
        case 0x7B: return "left"
        case 0x7C: return "right"
        case 0x7E: return "up"
        case 0x7D: return "down"
        default: return nil
        }
    }

    private static func keyCode(for token: String) -> UInt32? {
        if token.utf8.count == 1, let c = token.utf8.first {
            if c >= 97 && c <= 122 { return UInt32(letterCodes[Int(c - 97)]) }
            if c >= 48 && c <= 57 { return UInt32(digitCodes[Int(c - 48)]) }
        }
        if token.hasPrefix("f"), let n = Int(token.dropFirst()), (1...20).contains(n) {
            return UInt32(fnCodes[n - 1])
        }
        switch token {
        case "space": return UInt32(kVK_Space)
        case "return": return UInt32(kVK_Return)
        case "tab": return UInt32(kVK_Tab)
        case "escape": return UInt32(kVK_Escape)
        case "left": return UInt32(kVK_LeftArrow)
        case "right": return UInt32(kVK_RightArrow)
        case "up": return UInt32(kVK_UpArrow)
        case "down": return UInt32(kVK_DownArrow)
        default: return nil
        }
    }

    static func parse(_ spec: String) -> (UInt32, UInt32)? {
        let parts = spec.lowercased().components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let last = parts.last, let key = keyCode(for: last) else { return nil }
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
        return (key, UInt32(modifiers))
    }
}

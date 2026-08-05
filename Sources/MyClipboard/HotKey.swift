import Carbon.HIToolbox
import AppKit

// Carbon RegisterEventHotKey：全局热键，无需辅助功能权限
final class HotKey {
    private var ref: EventHotKeyRef?
    private let handler: () -> Void
    private let hotKeyID: UInt32

    private static var installed = false
    private static var registry: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1

    init?(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        self.handler = handler
        hotKeyID = Self.nextID
        Self.nextID += 1

        Self.installHandlerIfNeeded()

        var hkRef: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x4D_43_4C_50) /* MCLP */, id: hotKeyID)
        let status = RegisterEventHotKey(
            keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hkRef)
        guard status == noErr, let hkRef else { return nil }
        ref = hkRef
        Self.registry[hotKeyID] = self
    }

    // registry 对实例持强引用，靠 deinit 注销不可达；必须显式调用
    func unregister() {
        if let ref {
            UnregisterEventHotKey(ref)
            self.ref = nil
        }
        Self.registry[hotKeyID] = nil
    }

    deinit {
        unregister()
    }

    private static func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            HotKey.registry[id.id]?.handler()
            return noErr
        }, 1, &eventType, nil, nil)
    }
}

// 一组唤出热键。id 由组合本身决定，同组合天然去重
struct HotKeyBinding: Codable, Equatable, Identifiable {
    var keyCode: Int
    var carbonModifiers: Int
    var display: String

    var id: String { "\(carbonModifiers)-\(keyCode)" }

    static let maxCount = 3
}

// 旧版三预设，仅用于设置迁移
enum HotKeyPreset: String {
    case ctrlCmdSpace, ctrlCmdC, ctrlCmdB

    var display: String {
        switch self {
        case .ctrlCmdSpace: return "⌃⌘Space"
        case .ctrlCmdC: return "⌃⌘C"
        case .ctrlCmdB: return "⌃⌘B"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .ctrlCmdSpace: return UInt32(kVK_Space)
        case .ctrlCmdC: return UInt32(kVK_ANSI_C)
        case .ctrlCmdB: return UInt32(kVK_ANSI_B)
        }
    }

    var modifiers: UInt32 {
        UInt32(cmdKey | controlKey)
    }
}

extension NSEvent.ModifierFlags {
    var carbonFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.command) { flags |= UInt32(cmdKey) }
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.option) { flags |= UInt32(optionKey) }
        if contains(.shift) { flags |= UInt32(shiftKey) }
        return flags
    }
}

enum HotKeyFormat {
    private static let specialKeys: [UInt16: String] = [
        UInt16(kVK_Space): "Space", UInt16(kVK_Return): "↩", UInt16(kVK_Tab): "⇥",
        UInt16(kVK_Delete): "⌫", UInt16(kVK_Escape): "⎋",
        UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
        UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
        UInt16(kVK_F1): "F1", UInt16(kVK_F2): "F2", UInt16(kVK_F3): "F3",
        UInt16(kVK_F4): "F4", UInt16(kVK_F5): "F5", UInt16(kVK_F6): "F6",
        UInt16(kVK_F7): "F7", UInt16(kVK_F8): "F8", UInt16(kVK_F9): "F9",
        UInt16(kVK_F10): "F10", UInt16(kVK_F11): "F11", UInt16(kVK_F12): "F12",
    ]

    static func display(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        if let name = specialKeys[keyCode] {
            s += name
        } else if let c = characters, !c.isEmpty {
            s += c.uppercased()
        } else {
            s += "key\(keyCode)"
        }
        return s
    }
}

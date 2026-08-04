import AppKit

// macOS 15.4+ 粘贴板隐私：程序化读取会弹系统提醒，
// 除非用户在 系统设置 > 隐私与安全性 中对本 app 设为"始终允许"
enum PasteboardPrivacy {
    static var needsOnboarding: Bool {
        if #available(macOS 15.4, *) {
            return NSPasteboard.general.accessBehavior != .alwaysAllow
        }
        return false
    }

    static let hint = """
        macOS 会在剪贴板工具后台读取剪贴板时反复弹出确认。
        请在 系统设置 > 隐私与安全性 > 粘贴板 中，将 MyClipboard 设为"始终允许"。
        """
}

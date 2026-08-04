import Foundation
import Combine
import ServiceManagement

// 开机自启：以 SMAppService 状态为唯一事实源，不落 UserDefaults
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

final class SettingsStore: ObservableObject {
    private let defaults: UserDefaults

    @Published var quotaBytes: Int64 {
        didSet { defaults.set(quotaBytes, forKey: "quotaBytes") }
    }
    // 超配额时是否自动淘汰最旧未固定条目；默认关闭，只提示、由看板手动清理
    @Published var autoEvict: Bool {
        didSet { defaults.set(autoEvict, forKey: "autoEvict") }
    }
    @Published var pollInterval: Double {
        didSet { defaults.set(pollInterval, forKey: "pollInterval") }
    }
    // 自定义热键：Carbon keyCode + Carbon 修饰键 + 展示串
    @Published var hotkeyKeyCode: Int {
        didSet { defaults.set(hotkeyKeyCode, forKey: "hotkeyKeyCode") }
    }
    @Published var hotkeyModifiers: Int {
        didSet { defaults.set(hotkeyModifiers, forKey: "hotkeyModifiers") }
    }
    @Published var hotkeyDisplay: String {
        didSet { defaults.set(hotkeyDisplay, forKey: "hotkeyDisplay") }
    }
    // "center" | "mouse"
    @Published var popupPosition: String {
        didSet { defaults.set(popupPosition, forKey: "popupPosition") }
    }
    // 不记录这些 bundle id 的复制内容
    @Published var ignoredApps: [String] {
        didSet { defaults.set(ignoredApps, forKey: "ignoredApps") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let quota = defaults.object(forKey: "quotaBytes") as? Int64
        quotaBytes = quota ?? (1 << 30) // 默认 1GB
        autoEvict = defaults.bool(forKey: "autoEvict")
        let interval = defaults.object(forKey: "pollInterval") as? Double
        pollInterval = interval ?? 0.2
        if let kc = defaults.object(forKey: "hotkeyKeyCode") as? Int {
            hotkeyKeyCode = kc
            hotkeyModifiers = defaults.object(forKey: "hotkeyModifiers") as? Int ?? 0
            hotkeyDisplay = defaults.string(forKey: "hotkeyDisplay") ?? "?"
        } else {
            // 旧版预设迁移
            let preset = HotKeyPreset(rawValue:
                defaults.string(forKey: "hotkeyPreset") ?? "") ?? .ctrlCmdSpace
            hotkeyKeyCode = Int(preset.keyCode)
            hotkeyModifiers = Int(preset.modifiers)
            hotkeyDisplay = preset.display
        }
        popupPosition = defaults.string(forKey: "popupPosition") ?? "center"
        ignoredApps = defaults.stringArray(forKey: "ignoredApps") ?? []
    }

    func setHotkey(keyCode: Int, carbonModifiers: Int, display: String) {
        hotkeyKeyCode = keyCode
        hotkeyModifiers = carbonModifiers
        hotkeyDisplay = display
    }
}

import Foundation
import Combine
import Carbon.HIToolbox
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
    // 自定义唤出热键，可配多组（上限 HotKeyBinding.maxCount），行为相同
    @Published var hotkeys: [HotKeyBinding] {
        didSet {
            defaults.set(try? JSONEncoder().encode(hotkeys), forKey: "hotkeys")
        }
    }
    // "center" | "mouse"
    @Published var popupPosition: String {
        didSet { defaults.set(popupPosition, forKey: "popupPosition") }
    }
    // 不记录这些 bundle id 的复制内容
    @Published var ignoredApps: [String] {
        didSet { defaults.set(ignoredApps, forKey: "ignoredApps") }
    }
    // MARK: - 划词翻译配置
    @Published var translateEndpoint: String {
        didSet { defaults.set(translateEndpoint, forKey: "translateEndpoint") }
    }
    @Published var translateModel: String {
        didSet { defaults.set(translateModel, forKey: "translateModel") }
    }
    @Published var translateAPIKey: String {
        didSet { defaults.set(translateAPIKey, forKey: "translateAPIKey") }
    }
    @Published var translateHotkey: HotKeyBinding {
        didSet {
            defaults.set(try? JSONEncoder().encode(translateHotkey), forKey: "translateHotkey")
        }
    }

    static let defaultTranslateHotkey = HotKeyBinding(
        keyCode: Int(kVK_ANSI_T),
        carbonModifiers: Int(cmdKey | controlKey),
        display: "⌃⌘T")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let quota = defaults.object(forKey: "quotaBytes") as? Int64
        quotaBytes = quota ?? (1 << 30) // 默认 1GB
        autoEvict = defaults.bool(forKey: "autoEvict")
        let interval = defaults.object(forKey: "pollInterval") as? Double
        pollInterval = interval ?? 0.2
        // 迁移两级：多组 → 旧单组三字段 → 更旧的预设。旧 key 保留不删，便于回退旧版本
        if let data = defaults.data(forKey: "hotkeys"),
           let list = try? JSONDecoder().decode([HotKeyBinding].self, from: data),
           !list.isEmpty {
            hotkeys = list
        } else if let kc = defaults.object(forKey: "hotkeyKeyCode") as? Int {
            hotkeys = [HotKeyBinding(
                keyCode: kc,
                carbonModifiers: defaults.object(forKey: "hotkeyModifiers") as? Int ?? 0,
                display: defaults.string(forKey: "hotkeyDisplay") ?? "?")]
        } else {
            let preset = HotKeyPreset(rawValue:
                defaults.string(forKey: "hotkeyPreset") ?? "") ?? .ctrlCmdSpace
            hotkeys = [HotKeyBinding(
                keyCode: Int(preset.keyCode),
                carbonModifiers: Int(preset.modifiers),
                display: preset.display)]
        }
        popupPosition = defaults.string(forKey: "popupPosition") ?? "center"
        ignoredApps = defaults.stringArray(forKey: "ignoredApps") ?? []
        translateEndpoint = defaults.string(forKey: "translateEndpoint") ?? "http://192.168.160.90:8081/v1"
        translateModel = defaults.string(forKey: "translateModel") ?? "Qwen4-35B-A3B"
        translateAPIKey = defaults.string(forKey: "translateAPIKey") ?? ""
        if let data = defaults.data(forKey: "translateHotkey"),
           let hk = try? JSONDecoder().decode(HotKeyBinding.self, from: data) {
            translateHotkey = hk
        } else {
            translateHotkey = Self.defaultTranslateHotkey
        }
    }

    // replacing 为 nil 表示新增；录到的组合与已有重复时保留首次出现的位置
    func setHotkey(_ binding: HotKeyBinding, replacing id: String?) {
        var list = hotkeys
        if let id, let idx = list.firstIndex(where: { $0.id == id }) {
            list[idx] = binding
        } else if list.count < HotKeyBinding.maxCount {
            list.append(binding)
        } else {
            return
        }
        var seen = Set<String>()
        hotkeys = list.filter { seen.insert($0.id).inserted }
    }

    func removeHotkey(_ id: String) {
        guard hotkeys.count > 1 else { return }
        hotkeys.removeAll { $0.id == id }
    }
}

import AppKit
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var core: AppCore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        do {
            core = try AppCore()
            core?.start()
        } catch {
            let alert = NSAlert()
            alert.messageText = "MyClipboard 启动失败"
            alert.informativeText = "\(error)"
            alert.runModal()
            NSApp.terminate(nil)
        }
    }
}

final class AppCore: NSObject, NSMenuDelegate {
    let settings: SettingsStore
    let db: ClipDatabase
    let quota: QuotaManager
    let panel: PanelController
    let translatePanel: TranslatePanelController
    let manager: ManagerWindowController

    private var monitor: ClipboardMonitor?
    private var hotKeys: [HotKey] = []
    private var translateHotKey: HotKey?
    private var statusItem: NSStatusItem?
    private var usageMenuItem: NSMenuItem?
    private var openPanelMenuItem: NSMenuItem?
    private var translateMenuItem: NSMenuItem?
    private var cancellables = Set<AnyCancellable>()
    // 捕获处理（哈希/转码/写库）串行后台执行，不占主线程
    private let captureQueue = DispatchQueue(label: "com.gxk.myclipboard.capture", qos: .utility)

    static var dataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MyClipboard")
    }

    init(dataDirectory: URL = AppCore.dataDirectory) throws {
        settings = SettingsStore()
        db = try ClipDatabase(directory: dataDirectory)
        quota = QuotaManager(db: db, settings: settings)
        panel = PanelController(db: db, settings: settings)
        translatePanel = TranslatePanelController(settings: settings)
        manager = ManagerWindowController(db: db, quota: quota, settings: settings)
        super.init()
    }

    func start() {
        panel.onOpenManager = { [weak self] in
            self?.panel.hide()
            self?.manager.show()
        }
        panel.onTranslateText = { [weak self] text in
            self?.translatePanel.showWithText(text)
        }
        setupMainMenu()
        setupStatusItem()
        registerHotKeys()
        registerTranslateHotKey()
        startMonitor()

        // @Published 在 willSet 阶段发布，sink 里回读属性拿到的是旧值；
        // receive(on:) 把投递推迟到下一个 runloop，届时属性已赋值完成
        settings.$hotkeys
            .dropFirst().removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.registerHotKeys() }
            .store(in: &cancellables)
        settings.$translateHotkey
            .dropFirst().removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.registerTranslateHotKey() }
            .store(in: &cancellables)
        settings.$pollInterval
            .dropFirst().removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.startMonitor() }
            .store(in: &cancellables)

        if PasteboardPrivacy.needsOnboarding {
            showPrivacyOnboarding()
        }
    }

    private func startMonitor() {
        monitor?.stop()
        let m = ClipboardMonitor(shouldIgnoreApp: { [weak self] bundleID in
            guard let self, let bundleID else { return false }
            return self.settings.ignoredApps.contains(bundleID)
        }) { [weak self] capture in
            guard let self else { return }
            captureQueue.async {
                do {
                    try self.db.insert(capture)
                    try self.quota.enforceIfEnabled()
                } catch {
                    NSLog("capture insert failed: \(error)")
                }
            }
        }
        m.start(interval: settings.pollInterval)
        monitor = m
    }

    // 多组热键行为相同；被占用的组合注册失败，静默跳过
    private func registerHotKeys() {
        hotKeys.forEach { $0.unregister() }
        hotKeys = settings.hotkeys.compactMap { b in
            HotKey(keyCode: UInt32(b.keyCode), modifiers: UInt32(b.carbonModifiers)) { [weak self] in
                self?.panel.toggle()
            }
        }
    }

    private func registerTranslateHotKey() {
        translateHotKey?.unregister()
        let b = settings.translateHotkey
        translateHotKey = HotKey(keyCode: UInt32(b.keyCode), modifiers: UInt32(b.carbonModifiers)) { [weak self] in
            guard let self else { return }
            self.translatePanel.triggerFromSelection(monitor: self.monitor)
        }
    }

    // accessory 应用无主菜单则 ⌘W/⌘C/⌘V 等键等价无处分发
    private func setupMainMenu() {
        let main = NSMenu()

        let fileItem = NSMenuItem()
        let file = NSMenu(title: "文件")
        file.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = file
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "doc.on.clipboard", accessibilityDescription: "MyClipboard")

        let menu = NSMenu()
        menu.delegate = self
        let open = NSMenuItem(title: "打开剪贴板面板", action: #selector(openPanel), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        openPanelMenuItem = open
        let trans = NSMenuItem(title: "划词翻译", action: #selector(openTranslate), keyEquivalent: "")
        trans.target = self
        menu.addItem(trans)
        translateMenuItem = trans
        let board = NSMenuItem(title: "管理看板…", action: #selector(openManager), keyEquivalent: "")
        board.target = self
        menu.addItem(board)
        menu.addItem(.separator())
        let usage = NSMenuItem(title: "占用统计中…", action: nil, keyEquivalent: "")
        usage.isEnabled = false
        menu.addItem(usage)
        usageMenuItem = usage
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 MyClipboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        item.menu = menu
        statusItem = item
    }

    // 打开菜单时才计算占用，平时零开销；热键提示同时刷新（设置页改动后不会过时）
    func menuNeedsUpdate(_ menu: NSMenu) {
        openPanelMenuItem?.toolTip = settings.hotkeys.map(\.display).joined(separator: " / ")
        translateMenuItem?.toolTip = settings.translateHotkey.display
        guard let s = try? quota.status() else { return }
        let over = s.isOver ? "（已超配额）" : ""
        usageMenuItem?.title =
            "占用 \(formatBytes(s.usage.totalBytes)) / \(formatBytes(s.quotaBytes))\(over) · \(s.usage.itemCount) 条"
    }

    @objc private func openPanel() {
        panel.show()
    }

    @objc private func openTranslate() {
        translatePanel.triggerFromSelection(monitor: monitor)
    }

    @objc private func openManager() {
        manager.show()
    }

    private func showPrivacyOnboarding() {
        let alert = NSAlert()
        alert.messageText = "需要剪贴板访问授权"
        alert.informativeText = PasteboardPrivacy.hint
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security")!)
        }
    }
}

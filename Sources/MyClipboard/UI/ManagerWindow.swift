import AppKit
import Carbon.HIToolbox
import SwiftUI

final class ManagerWindowController: NSWindowController {
    convenience init(db: ClipDatabase, quota: QuotaManager, settings: SettingsStore) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.title = "MyClipboard 管理看板"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: ManagerView(model: ManagerModel(db: db, quota: quota), settings: settings))
        self.init(window: window)
    }

    func show() {
        // macOS 14 起 NSApp.activate() 为协作式异步，首次激活可能晚于窗口前置，
        // 导致窗口落在原前台 app 之后：orderFrontRegardless 先保证 z 序，makeKey 等激活落定
        NSApp.activate()
        window?.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            self?.window?.makeKeyAndOrderFront(nil)
        }
    }
}

final class ManagerModel: ObservableObject {
    let db: ClipDatabase
    let quota: QuotaManager

    @Published var items: [ClipItem] = []
    @Published var totalCount = 0
    @Published var query = ""
    @Published var kindFilter: ItemKind?
    @Published var tagFilter: String?
    @Published var allTags: [Tag] = []
    @Published var favoritesOnly = false
    @Published var selection = Set<Int64?>()
    @Published var status: QuotaManager.Status?
    @Published var message = ""
    @Published var preview: ItemPreview?
    @Published var itemTags: [Int64: [ClipDatabase.TagInfo]] = [:]
    private var previewTask: Task<Void, Never>?

    static let pageSize = 2000
    private var loadedLimit = ManagerModel.pageSize
    private var loading = false

    var hasMore: Bool { items.count < totalCount }

    init(db: ClipDatabase, quota: QuotaManager) {
        self.db = db
        self.quota = quota
    }

    // 过滤条件变化时从第一页重新开始
    func filterChanged() {
        loadedLimit = Self.pageSize
        reload()
    }

    func loadMore() {
        guard hasMore, !loading else { return }
        loadedLimit += Self.pageSize
        reload()
    }

    func reload() {
        let q = query
        let kind = kindFilter
        let favOnly = favoritesOnly
        let tags = tagFilter.map { [$0] } ?? []
        let limit = loadedLimit
        loading = true
        Task.detached { [db, quota] in
            let items = (try? db.items(matching: q, kind: kind, favoritesOnly: favOnly,
                                       tags: tags, limit: limit)) ?? []
            let total = (try? db.count(matching: q, kind: kind,
                                       favoritesOnly: favOnly, tags: tags)) ?? 0
            let tagMap = (try? db.tags(forItems: items.compactMap(\.id))) ?? [:]
            let allTags = (try? db.allTagsInUse()) ?? []
            let status = try? quota.status()
            await MainActor.run { [weak self] in
                self?.items = items
                self?.totalCount = total
                self?.itemTags = tagMap
                self?.allTags = allTags
                self?.status = status
                self?.loading = false
            }
        }
    }

    var selectedIDs: [Int64] { selection.compactMap { $0 } }

    var selectedBytes: Int64 {
        let ids = Set(selectedIDs)
        return items.filter { $0.id.map(ids.contains) ?? false }
            .reduce(0) { $0 + $1.totalBytes }
    }

    func deleteSelected() {
        let ids = selectedIDs
        Task.detached { [db] in
            let freed = (try? db.delete(ids: ids)) ?? 0
            await MainActor.run { [weak self] in
                self?.selection.removeAll()
                self?.message = "已删除 \(ids.count) 条，释放 \(formatBytes(freed))"
                self?.reload()
            }
        }
    }

    func togglePin(_ item: ClipItem) {
        guard let id = item.id else { return }
        try? db.setPinned(id, !item.pinned)
        reload()
    }

    func toggleFavorite(_ item: ClipItem) {
        guard let id = item.id else { return }
        try? db.setFavorite(id, !item.favorite)
        reload()
    }

    // 仅单选时加载预览
    func selectionChanged() {
        previewTask?.cancel()
        guard selection.count == 1, let id = selection.first ?? nil,
              let item = items.first(where: { $0.id == id }) else {
            preview = nil
            return
        }
        previewTask = Task.detached { [db] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let p = ItemPreview.load(item: item, db: db)
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.preview = p
            }
        }
    }
}

struct ManagerView: View {
    @ObservedObject var model: ManagerModel
    @ObservedObject var settings: SettingsStore

    var body: some View {
        TabView {
            HistoryTab(model: model)
                .tabItem { Label("历史", systemImage: "clock") }
            StorageTab(model: model, settings: settings)
                .tabItem { Label("存储", systemImage: "internaldrive") }
            ImportTab(model: model)
                .tabItem { Label("导入", systemImage: "square.and.arrow.down") }
            SettingsTab(settings: settings)
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .padding(8)
        .onAppear { model.reload() }
    }
}

// MARK: - 历史

struct HistoryTab: View {
    @ObservedObject var model: ManagerModel
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 0) {
            historyList
            Divider()
            PreviewPane(preview: model.preview,
                        tags: model.preview?.item.id
                            .flatMap { model.itemTags[$0] }?.map(\.name) ?? [])
                .frame(width: 300)
        }
        .onChange(of: model.selection) { model.selectionChanged() }
    }

    private var historyList: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("搜索…", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onChange(of: model.query) { model.filterChanged() }
                Picker("类型", selection: $model.kindFilter) {
                    Text("全部").tag(ItemKind?.none)
                    ForEach(ItemKind.allCases, id: \.self) { k in
                        Text(k.label).tag(ItemKind?.some(k))
                    }
                }
                .frame(maxWidth: 160)
                .onChange(of: model.kindFilter) { model.filterChanged() }
                Picker("标签", selection: $model.tagFilter) {
                    Text("全部").tag(String?.none)
                    ForEach(model.allTags) { t in
                        Text(t.name).tag(String?.some(t.name))
                    }
                }
                .frame(maxWidth: 160)
                .onChange(of: model.tagFilter) { model.filterChanged() }
                Toggle("只看收藏", isOn: $model.favoritesOnly)
                    .onChange(of: model.favoritesOnly) { model.filterChanged() }
                Spacer()
                if !model.selection.isEmpty {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Text("删除所选 (\(model.selection.count))")
                    }
                }
            }

            Table(model.items, selection: $model.selection) {
                TableColumn("预览") { item in
                    HStack(spacing: 6) {
                        if item.favorite {
                            Image(systemName: "heart.fill")
                                .font(.caption2).foregroundStyle(.pink)
                        }
                        if item.pinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2).foregroundStyle(.orange)
                        }
                        Text(item.previewText.replacingOccurrences(of: "\n", with: " "))
                            .lineLimit(1)
                    }
                    // 滚到已加载末尾时自动取下一页
                    .onAppear {
                        if item.id == model.items.last?.id { model.loadMore() }
                    }
                }
                .width(min: 200, ideal: 320)
                TableColumn("类型") { Text($0.kind.label) }.width(50)
                TableColumn("标签") { item in
                    Text((item.id.flatMap { model.itemTags[$0] } ?? [])
                        .map(\.name).joined(separator: ", "))
                        .lineLimit(1)
                }
                .width(min: 60, ideal: 110)
                TableColumn("来源") { Text($0.appBundleID ?? "-").lineLimit(1) }
                    .width(min: 80, ideal: 140)
                TableColumn("最近使用") {
                    Text($0.lastUsedAt.formatted(date: .abbreviated, time: .shortened))
                }
                .width(140)
                TableColumn("大小") { Text(formatBytes($0.totalBytes)) }.width(70)
            }
            .contextMenu(forSelectionType: Int64?.self) { ids in
                if ids.count == 1, let id = ids.first ?? nil,
                   let item = model.items.first(where: { $0.id == id }) {
                    Button(item.pinned ? "取消固定" : "固定") { model.togglePin(item) }
                    Button(item.favorite ? "取消收藏" : "收藏") { model.toggleFavorite(item) }
                }
                Button("删除", role: .destructive) {
                    model.selection = ids
                    confirmDelete = true
                }
            }

            HStack {
                Text("已显示 \(model.items.count) / 共 \(model.totalCount) 条")
                    .foregroundStyle(.secondary).font(.caption)
                if model.hasMore {
                    Button("加载更多") { model.loadMore() }
                        .font(.caption).buttonStyle(.link)
                }
                Spacer()
                Text(model.message).foregroundStyle(.secondary).font(.caption)
            }
        }
        .padding(8)
        .confirmationDialog(
            "删除 \(model.selection.count) 条记录？将释放约 \(formatBytes(model.selectedBytes))",
            isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { model.deleteSelected() }
            Button("取消", role: .cancel) {}
        }
    }
}

// MARK: - 存储

struct StorageTab: View {
    @ObservedObject var model: ManagerModel
    @ObservedObject var settings: SettingsStore

    @State private var cleanupDays = 90
    @State private var cleanupKind: ItemKind?
    @State private var previewResult = ""
    @State private var confirmCleanup = false

    var body: some View {
        Form {
            if let s = model.status {
                Section("占用") {
                    ProgressView(value: min(s.fraction, 1.0)) {
                        HStack {
                            Text("\(formatBytes(s.usage.totalBytes)) / \(formatBytes(s.quotaBytes))")
                            if s.isOver {
                                Label("已超配额，请在下方清理", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    LabeledContent(
                        "条目",
                        value: "\(s.usage.itemCount)（固定 \(s.usage.pinnedCount)，收藏 \(s.usage.favoriteCount)）")
                    LabeledContent("数据库", value: formatBytes(s.usage.dbBytes))
                    LabeledContent("外置文件", value: formatBytes(s.usage.blobBytes))
                    ForEach(ItemKind.allCases, id: \.self) { k in
                        if let b = s.usage.bytesByKind[k] {
                            LabeledContent(k.label, value: formatBytes(b))
                        }
                    }
                }
            }
            Section("按条件清理（固定与收藏条目不受影响）") {
                Stepper("清理 \(cleanupDays) 天前未使用的条目", value: $cleanupDays, in: 1...3650)
                Picker("类型", selection: $cleanupKind) {
                    Text("全部").tag(ItemKind?.none)
                    ForEach(ItemKind.allCases, id: \.self) { k in
                        Text(k.label).tag(ItemKind?.some(k))
                    }
                }
                HStack {
                    Button("预览") {
                        let date = Date().addingTimeInterval(-Double(cleanupDays) * 86400)
                        if let r = try? model.db.previewCleanup(olderThan: date, kind: cleanupKind) {
                            previewResult = "将删除 \(r.count) 条，释放约 \(formatBytes(r.bytes))"
                        }
                    }
                    Button("执行清理", role: .destructive) {
                        let date = Date().addingTimeInterval(-Double(cleanupDays) * 86400)
                        if let r = try? model.db.previewCleanup(olderThan: date, kind: cleanupKind) {
                            previewResult = "将删除 \(r.count) 条，释放约 \(formatBytes(r.bytes))"
                        }
                        confirmCleanup = true
                    }
                    Text(previewResult).foregroundStyle(.secondary)
                }
            }
            Section {
                Button("立即回收空间 (vacuum)") {
                    try? model.db.vacuum()
                    model.reload()
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.reload() }
        .confirmationDialog(
            "确认清理？\(previewResult)",
            isPresented: $confirmCleanup) {
            Button("清理", role: .destructive) {
                let date = Date().addingTimeInterval(-Double(cleanupDays) * 86400)
                Task.detached { [model, cleanupKind] in
                    let freed = (try? model.db.cleanup(olderThan: date, kind: cleanupKind)) ?? 0
                    await MainActor.run {
                        model.message = "已释放 \(formatBytes(freed))"
                        model.reload()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

// MARK: - 导入

// 两步显式操作：扫描（探测路径与数据量）→ 导入。渲染路径零文件系统访问
struct ImportTab: View {
    @ObservedObject var model: ManagerModel
    @State private var scanning = false
    @State private var scanInfo: MaccyImporter.ScanInfo?
    @State private var scanError = ""
    @State private var running = false
    @State private var progressText = ""
    @State private var resultText = ""

    var body: some View {
        Form {
            Section("从 Maccy 导入") {
                Text("导入活跃条目，并从变更日志恢复被条数上限删除的历史（含原始时间），图片转码压缩，重复内容去重。Maccy 无需退出。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(scanning ? "扫描中…" : "扫描 Maccy 数据") {
                        runScan()
                    }
                    .disabled(scanning || running)
                    Text(scanError).foregroundStyle(.secondary)
                }
            }
            if let info = scanInfo {
                Section("扫描结果") {
                    LabeledContent("数据库", value: info.path)
                    LabeledContent("活跃条目", value: "\(info.liveItems)")
                    LabeledContent("可恢复历史", value: "约 \(info.recoverableGroups) 组")
                    HStack {
                        Button(running ? "导入中…" : "开始导入") {
                            runImport()
                        }
                        .disabled(running)
                        Text(running ? progressText : resultText)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func runScan() {
        scanning = true
        scanError = ""
        Task.detached {
            do {
                let info = try MaccyImporter.scan()
                await MainActor.run {
                    scanInfo = info
                    scanning = false
                }
            } catch {
                await MainActor.run {
                    scanError = error.localizedDescription
                    scanInfo = nil
                    scanning = false
                }
            }
        }
    }

    private func runImport() {
        running = true
        resultText = ""
        Task.detached { [model] in
            do {
                let summary = try MaccyImporter.run(into: model.db) { p in
                    Task { @MainActor in progressText = p }
                }
                await MainActor.run {
                    resultText = "导入 \(summary.imported) 条，恢复历史 \(summary.recovered) 条，去重 \(summary.duplicates)，跳过 \(summary.skipped)"
                    running = false
                    model.reload()
                }
            } catch {
                await MainActor.run {
                    resultText = "导入失败：\(error.localizedDescription)"
                    running = false
                }
            }
        }
    }
}

// MARK: - 设置

struct SettingsTab: View {
    @ObservedObject var settings: SettingsStore
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var launchError = ""
    @State private var newIgnoredApp = ""
    @State private var recording: RecordTarget?
    @State private var keyMonitor: Any?
    @State private var testingTranslate = false
    @State private var translateTestResult = ""

    private enum RecordTarget: Equatable {
        case new
        case replace(String)
        case translate
    }

    var body: some View {
        Form {
            Section("通用") {
                Toggle("开机自启", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) {
                        do {
                            try LaunchAtLogin.set(launchAtLogin)
                            launchError = ""
                        } catch {
                            launchError = "设置失败：\(error.localizedDescription)"
                            launchAtLogin = LaunchAtLogin.isEnabled
                        }
                    }
                if !launchError.isEmpty {
                    Text(launchError).font(.caption).foregroundStyle(.red)
                }
                Text("移动 app 位置后需重新开关一次。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("弹出位置", selection: $settings.popupPosition) {
                    Text("屏幕居中").tag("center")
                    Text("鼠标位置").tag("mouse")
                }
            }
            Section("配额") {
                HStack {
                    TextField("磁盘配额 (GB)", value: Binding(
                        get: { Double(settings.quotaBytes) / Double(1 << 30) },
                        set: { settings.quotaBytes = Int64($0 * Double(1 << 30)) }
                    ), format: .number.precision(.fractionLength(0...1)))
                    .frame(maxWidth: 220)
                    Text("GB")
                }
                Toggle("超配额时自动淘汰最旧条目（固定与收藏除外）", isOn: $settings.autoEvict)
                Text("关闭时（默认）超配额只提示，需在「存储」页手动清理。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("捕获") {
                Picker("轮询间隔", selection: $settings.pollInterval) {
                    Text("100ms").tag(0.1)
                    Text("200ms").tag(0.2)
                    Text("500ms").tag(0.5)
                }
            }
            Section("忽略的应用（不记录其复制内容）") {
                ForEach(settings.ignoredApps, id: \.self) { id in
                    HStack {
                        Text(id)
                        Spacer()
                        Button {
                            settings.ignoredApps.removeAll { $0 == id }
                        } label: {
                            Image(systemName: "minus.circle").foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    Menu("从运行中的应用添加") {
                        ForEach(runningAppIDs, id: \.self) { id in
                            Button(id) { addIgnoredApp(id) }
                        }
                    }
                    .frame(maxWidth: 200)
                    TextField("或输入 bundle id", text: $newIgnoredApp)
                        .onSubmit { addIgnoredApp(newIgnoredApp) }
                    Button("添加") { addIgnoredApp(newIgnoredApp) }
                        .disabled(newIgnoredApp.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("热键（唤出面板，最多 \(HotKeyBinding.maxCount) 组）") {
                ForEach(settings.hotkeys) { hk in
                    HStack {
                        Button(recording == .replace(hk.id) ? "按下新组合键…（⎋ 取消）" : hk.display) {
                            recording == .replace(hk.id) ? stopRecording() : startRecording(.replace(hk.id))
                        }
                        Spacer()
                        Button {
                            settings.removeHotkey(hk.id)
                        } label: {
                            Image(systemName: "minus.circle").foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .disabled(settings.hotkeys.count <= 1)
                    }
                }
                if settings.hotkeys.count < HotKeyBinding.maxCount {
                    Button(recording == .new ? "按下新组合键…（⎋ 取消）" : "添加热键") {
                        recording == .new ? stopRecording() : startRecording(.new)
                    }
                }
                Text("多组热键行为相同。需包含 ⌘/⌃/⌥ 至少一个修饰键。被系统占用的组合（如「表情与符号」的 ⌃⌘Space）注册后也不会触发。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("划词翻译（OpenAI 兼容 API）") {
                HStack {
                    Text("翻译热键")
                    Spacer()
                    Button(recording == .translate ? "按下新组合键…（⎋ 取消）" : settings.translateHotkey.display) {
                        recording == .translate ? stopRecording() : startRecording(.translate)
                    }
                }
                TextField("API 地址", text: $settings.translateEndpoint)
                    .textFieldStyle(.roundedBorder)
                TextField("模型名称", text: $settings.translateModel)
                    .textFieldStyle(.roundedBorder)
                SecureField("API Key（本地服务可留空）", text: $settings.translateAPIKey)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button(testingTranslate ? "测试中…" : "测试连接") {
                        runTranslateTest()
                    }
                    .disabled(testingTranslate)
                    if !translateTestResult.isEmpty {
                        Text(translateTestResult)
                            .font(.caption)
                            .foregroundStyle(translateTestResult.hasPrefix("连接成功") ? .green : .red)
                    }
                }
                Text("支持全局划词按热键翻译（需授权「辅助功能」权限），或在剪贴板面板中选中历史按 ⌘E 直接翻译。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func startRecording(_ target: RecordTarget) {
        stopRecording()
        recording = target
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            let flags = event.modifierFlags
                .intersection([.command, .control, .option, .shift])
            // 纯 shift 或无修饰键会与正常输入冲突，不接受
            guard !flags.intersection([.command, .control, .option]).isEmpty else {
                return nil
            }
            let display = HotKeyFormat.display(
                keyCode: event.keyCode, flags: flags,
                characters: event.charactersIgnoringModifiers)
            let binding = HotKeyBinding(
                keyCode: Int(event.keyCode),
                carbonModifiers: Int(flags.carbonFlags),
                display: display)
            switch target {
            case .new:
                settings.setHotkey(binding, replacing: nil)
            case .replace(let id):
                settings.setHotkey(binding, replacing: id)
            case .translate:
                settings.translateHotkey = binding
            }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        recording = nil
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    private var runningAppIDs: [String] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .sorted()
    }

    private func addIgnoredApp(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !settings.ignoredApps.contains(trimmed) else { return }
        settings.ignoredApps.append(trimmed)
        newIgnoredApp = ""
    }

    private func runTranslateTest() {
        testingTranslate = true
        translateTestResult = ""
        let ep = settings.translateEndpoint
        let key = settings.translateAPIKey
        Task {
            let res = await LLMTranslator.testConnection(endpoint: ep, apiKey: key)
            await MainActor.run {
                testingTranslate = false
                switch res {
                case .success(let msg): translateTestResult = msg
                case .failure(let err): translateTestResult = "失败：\(err.localizedDescription)"
                }
            }
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

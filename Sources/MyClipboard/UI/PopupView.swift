import SwiftUI

// 弹出面板与看板历史页共用的预览数据；load 在后台线程调用
struct ItemPreview {
    var item: ClipItem
    var text: String?
    var image: NSImage?
    var truncated = false

    static func load(item: ClipItem, db: ClipDatabase) -> ItemPreview {
        var text: String?
        var image: NSImage?
        var truncated = false
        if let id = item.id, let contents = try? db.contents(forItem: id) {
            if item.kind == .image {
                if let c = contents.first(where: { $0.type == PBType.heic }),
                   let d = db.loadData(c) {
                    image = NSImage(data: d)
                }
            }
            if image == nil {
                if let c = contents.first(where: { $0.type == PBType.plainText }),
                   let d = db.loadData(c) {
                    text = String(data: d, encoding: .utf8)
                } else if let c = contents.first(where: { $0.type == PBType.fileURL }),
                          let d = db.loadData(c) {
                    text = String(data: d, encoding: .utf8)
                }
                if let t = text, t.count > PopupModel.previewCharLimit {
                    text = String(t.prefix(PopupModel.previewCharLimit))
                    truncated = true
                }
            }
        }
        return ItemPreview(item: item, text: text, image: image, truncated: truncated)
    }
}

final class PopupModel: ObservableObject {
    private let db: ClipDatabase
    var onClose: () -> Void = {}
    var onOpenManager: () -> Void = {}
    var onTranslateText: (String) -> Void = { _ in }

    @Published var query = ""
    @Published var favoritesOnly = false
    @Published var items: [ClipItem] = []
    @Published var selectedIndex = 0 {
        didSet { schedulePreview() }
    }
    @Published var preview: ItemPreview?
    // 搜索时每条候选的命中片段与当前关键词（用于行内展示与高亮）
    @Published var snippets: [Int64: String] = [:]
    @Published var currentTerm = ""
    // 标签：筛选条候选、chips 选中集合（多选 AND）、当前列表各条目的标签
    @Published var allTags: [Tag] = []
    @Published var selectedTags: Set<String> = []
    @Published var itemTags: [Int64: [ClipDatabase.TagInfo]] = [:]
    // 标签编辑：非 nil 表示正在为该条目编辑，顶部出现编辑条
    @Published var editingTagsFor: Int64?
    @Published var tagDraft = ""

    // 大文本只预览开头：SwiftUI Text 排版超长字符串会卡主线程
    static let previewCharLimit = 20_000

    private var searchTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    // 代际守卫：detached 查询完成顺序不保证与发起顺序一致，
    // 只允许最后一次发起的查询更新 UI，否则慢的旧结果会覆盖新结果
    private var generation = 0

    init(db: ClipDatabase) {
        self.db = db
    }

    // 仅主线程调用
    func reload() {
        query = ""
        favoritesOnly = false
        selectedTags = []
        editingTagsFor = nil
        reloadTags()
        fetch("")
    }

    func toggleFavoritesFilter() {
        favoritesOnly.toggle()
        fetch(query)
    }

    // 筛选条 chips 开关
    func toggleTagFilter(_ name: String) {
        if selectedTags.contains(name) {
            selectedTags.remove(name)
        } else {
            selectedTags.insert(name)
        }
        fetch(query)
    }

    private func reloadTags() {
        Task.detached { [db] in
            let tags = (try? db.allTagsInUse()) ?? []
            await MainActor.run { [weak self] in self?.allTags = tags }
        }
    }

    func queryChanged() {
        searchTask?.cancel()
        let q = query
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in self?.fetch(q) }
        }
    }

    private func fetch(_ q: String) {
        generation += 1
        let gen = generation
        let favOnly = favoritesOnly
        // `#标签` 语法：从查询剥离，与 chips 选中集合并集；其余词走文本检索
        var tags = selectedTags
        var textTerms: [String] = []
        for w in q.split(whereSeparator: \.isWhitespace) {
            if w.hasPrefix("#"), w.count > 1 {
                tags.insert(String(w.dropFirst()))
            } else {
                textTerms.append(String(w))
            }
        }
        let textQuery = textTerms.joined(separator: " ")
        let tagList = tags.sorted()
        Task.detached { [db] in
            let result = (try? db.items(matching: textQuery, favoritesOnly: favOnly,
                                        tags: tagList, limit: 300)) ?? []
            let ids = result.compactMap(\.id)
            let tagMap = (try? db.tags(forItems: ids)) ?? [:]
            let term = textTerms.first ?? ""
            let snips = term.isEmpty ? [:]
                : ((try? db.snippets(ids: ids, term: term)) ?? [:])
            await MainActor.run { [weak self] in
                guard let self, gen == self.generation else { return }
                self.items = result
                self.itemTags = tagMap
                self.snippets = snips
                self.currentTerm = term
                self.selectedIndex = 0
                self.schedulePreview()
            }
        }
    }

    // 预览懒加载：选中后小延迟再读 blob，方向键快速滚动时不产生 IO
    private func schedulePreview() {
        previewTask?.cancel()
        guard items.indices.contains(selectedIndex) else {
            preview = nil
            return
        }
        let item = items[selectedIndex]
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

    func moveSelection(_ delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = max(0, min(items.count - 1, selectedIndex + delta))
    }

    func copySelected(plainTextOnly: Bool = false) {
        guard items.indices.contains(selectedIndex) else { return }
        let item = items[selectedIndex]
        let dbRef = db
        Task.detached {
            PasteboardWriter.write(item: item, db: dbRef, plainTextOnly: plainTextOnly)
        }
        onClose()
    }

    func copy(at index: Int) {
        selectedIndex = index
        copySelected()
    }

    func translateSelected() {
        translate(at: selectedIndex)
    }

    func translate(at index: Int) {
        guard items.indices.contains(index), let id = items[index].id else { return }
        let item = items[index]
        let dbRef = db
        let callback = onTranslateText
        onClose()
        Task.detached {
            var text: String?
            if let contents = try? dbRef.contents(forItem: id),
               let c = contents.first(where: { $0.type == PBType.plainText }),
               let d = dbRef.loadData(c) {
                text = String(data: d, encoding: .utf8)
            }
            let final = (text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? text! : item.previewText
            await MainActor.run {
                callback(final)
            }
        }
    }

    // 就地更新 pin 状态，不重查（保持列表位置；下次打开面板按新排序）
    func togglePin(at index: Int) {
        guard items.indices.contains(index), let id = items[index].id else { return }
        let newValue = !items[index].pinned
        items[index].pinned = newValue
        let dbRef = db
        Task.detached { try? dbRef.setPinned(id, newValue) }
    }

    func togglePinSelected() {
        togglePin(at: selectedIndex)
    }

    // 同 togglePin：就地更新，筛选中取消收藏的条目留到下次取数才消失
    func toggleFavorite(at index: Int) {
        guard items.indices.contains(index), let id = items[index].id else { return }
        let newValue = !items[index].favorite
        items[index].favorite = newValue
        let dbRef = db
        Task.detached { try? dbRef.setFavorite(id, newValue) }
    }

    func toggleFavoriteSelected() {
        toggleFavorite(at: selectedIndex)
    }

    func deleteSelected() {
        guard items.indices.contains(selectedIndex), let id = items[selectedIndex].id else { return }
        items.remove(at: selectedIndex)
        if selectedIndex >= items.count {
            selectedIndex = max(0, items.count - 1)
        }
        schedulePreview()
        let dbRef = db
        Task.detached { try? dbRef.delete(ids: [id]) }
    }

    // MARK: - 标签编辑

    func beginEditTags(at index: Int) {
        guard items.indices.contains(index), let id = items[index].id else { return }
        editingTagsFor = id
        tagDraft = (itemTags[id] ?? []).map(\.name).joined(separator: ", ")
    }

    func beginEditTagsSelected() {
        beginEditTags(at: selectedIndex)
    }

    // 保存时 diff：新增写 manual，被删的走 removeTag（auto 会记录否决）
    func commitEditTags() {
        guard let id = editingTagsFor else { return }
        editingTagsFor = nil
        let newNames = Set(tagDraft.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty })
        let old = itemTags[id] ?? []
        let toAdd = newNames.subtracting(old.map(\.name))
        let toRemove = old.filter { !newNames.contains($0.name) }
        guard !toAdd.isEmpty || !toRemove.isEmpty else { return }
        let dbRef = db
        Task.detached {
            for n in toAdd { try? dbRef.addTag(itemId: id, name: n) }
            for t in toRemove { try? dbRef.removeTag(itemId: id, tagId: t.id) }
            let map = (try? dbRef.tags(forItems: [id])) ?? [:]
            let all = (try? dbRef.allTagsInUse()) ?? []
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.itemTags[id] = map[id] ?? []
                self.allTags = all
            }
        }
    }

    func cancelEditTags() {
        editingTagsFor = nil
    }

    // 预览面板 meta 用
    func tagNames(forItem id: Int64?) -> [String] {
        guard let id else { return [] }
        return (itemTags[id] ?? []).map(\.name)
    }
}

struct PopupView: View {
    @ObservedObject var model: PopupModel
    @FocusState private var searchFocused: Bool
    @FocusState private var tagEditFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField("搜索历史…", text: $model.query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($searchFocused)
                .onChange(of: model.query) { model.queryChanged() }
                .onSubmit { model.copySelected() }
                .onKeyPress(.upArrow) { model.moveSelection(-1); return .handled }
                .onKeyPress(.downArrow) { model.moveSelection(1); return .handled }
                .onKeyPress(phases: .down) { press in
                    if press.key == .return, press.modifiers.contains(.shift) {
                        model.copySelected(plainTextOnly: true)
                        return .handled
                    }
                    guard press.modifiers.contains(.command) else { return .ignored }
                    // backspace 依输入路径不同可能表示为 KeyEquivalent.delete、DEL(0x7F) 或 BS(0x08)
                    if press.key == .delete
                        || press.characters == "\u{7F}"
                        || press.characters == "\u{08}" {
                        model.deleteSelected()
                        return .handled
                    }
                    switch press.characters {
                    case "p":
                        model.togglePinSelected()
                        return .handled
                    case "l":
                        model.toggleFavoriteSelected()
                        return .handled
                    case "t":
                        model.beginEditTagsSelected()
                        return .handled
                    case "f":
                        model.toggleFavoritesFilter()
                        return .handled
                    case "e":
                        model.translateSelected()
                        return .handled
                    case ",":
                        model.onOpenManager()
                        return .handled
                    case "1"..."9":
                        let idx = Int(press.characters)! - 1
                        if model.items.indices.contains(idx) { model.copy(at: idx) }
                        return .handled
                    default:
                        return .ignored
                    }
                }

            Divider()

            if model.editingTagsFor != nil {
                tagEditBar
                Divider()
            }

            if !model.allTags.isEmpty {
                tagFilterBar
                Divider()
            }

            if model.items.isEmpty {
                Spacer()
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                HStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                // 行身份必须唯一且用 item.id：此前叠加 .id(idx) 序号身份，
                                // 数组替换后序号不变，LazyVStack 缓存不失效，列表冻结在旧内容
                                ForEach(Array(model.items.enumerated()), id: \.element.id) { idx, item in
                                    PopupRow(item: item, selected: idx == model.selectedIndex,
                                             index: idx,
                                             snippet: item.id.flatMap { model.snippets[$0] },
                                             term: model.currentTerm,
                                             tags: model.tagNames(forItem: item.id))
                                        .gesture(TapGesture(count: 2).onEnded {
                                            model.copy(at: idx)
                                        })
                                        .simultaneousGesture(TapGesture().onEnded {
                                            model.selectedIndex = idx
                                        })
                                        .contextMenu {
                                            Button(item.pinned ? "取消固定" : "固定 (⌘P)") {
                                                model.togglePin(at: idx)
                                            }
                                            Button(item.favorite ? "取消收藏" : "收藏 (⌘L)") {
                                                model.toggleFavorite(at: idx)
                                            }
                                            Button("编辑标签 (⌘T)") {
                                                model.beginEditTags(at: idx)
                                            }
                                            Button("翻译 (⌘E)") {
                                                model.translate(at: idx)
                                            }
                                            Button("删除 (⌘⌫)", role: .destructive) {
                                                model.selectedIndex = idx
                                                model.deleteSelected()
                                            }
                                        }
                                }
                            }
                        }
                        .onChange(of: model.selectedIndex) {
                            if model.items.indices.contains(model.selectedIndex) {
                                proxy.scrollTo(model.items[model.selectedIndex].id)
                            }
                        }
                        .onChange(of: model.items.first?.id) {
                            if let first = model.items.first?.id {
                                proxy.scrollTo(first, anchor: .top)
                            }
                        }
                    }
                    .frame(width: 300)

                    Divider()

                    PreviewPane(preview: model.preview,
                                tags: model.tagNames(forItem: model.preview?.item.id))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                Divider()

                HStack(spacing: 12) {
                    keyHint("↩", "复制")
                    keyHint("⇧↩", "纯文本")
                    keyHint("⌘P", "固定")
                    keyHint("⌘L", "收藏")
                    keyHint("⌘T", "标签")
                    keyHint("⌘E", "翻译")
                    keyHint("⌘F", "只看收藏", active: model.favoritesOnly)
                    keyHint("⌘⌫", "删除")
                    keyHint("⌘,", "管理")
                    keyHint("esc", "关闭")
                    Spacer()
                    Text("\(model.items.count) 条")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
            }
        }
        .frame(width: 760, height: 480)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onAppear { searchFocused = true }
    }

    // 标签编辑条：⌘T / 右键菜单唤出，Enter 保存、Esc 取消
    private var tagEditBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "tag")
                .foregroundStyle(.secondary)
            TextField("标签（逗号分隔，Enter 保存 / Esc 取消）", text: $model.tagDraft)
                .textFieldStyle(.plain)
                .focused($tagEditFocused)
                .onSubmit {
                    model.commitEditTags()
                    searchFocused = true
                }
                .onExitCommand {
                    model.cancelEditTags()
                    searchFocused = true
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onAppear { tagEditFocused = true }
    }

    // 标签筛选条：点击切换，多选 AND；与搜索框的 `#标签` 语法并集生效
    private var tagFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .foregroundStyle(.tertiary)
                ForEach(model.allTags) { tag in
                    let active = model.selectedTags.contains(tag.name)
                    Text(tag.name)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            active ? Color.accentColor.opacity(0.35)
                                   : Color.secondary.opacity(0.12),
                            in: Capsule())
                        .onTapGesture { model.toggleTagFilter(tag.name) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    // 空列表时底栏不显示，退出收藏筛选的提示只能放这里
    private var emptyMessage: String {
        switch (model.favoritesOnly, model.query.isEmpty) {
        case (true, true): return "暂无收藏（⌘F 返回全部）"
        case (true, false): return "收藏中无匹配结果（⌘F 返回全部）"
        case (false, true): return "暂无历史"
        case (false, false): return "无匹配结果"
        }
    }

    private func keyHint(_ key: String, _ label: String, active: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.caption2.monospaced())
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
            Text(label)
        }
        .foregroundStyle(active ? AnyShapeStyle(Color.pink) : AnyShapeStyle(.secondary))
    }
}

struct PopupRow: View {
    let item: ClipItem
    let selected: Bool
    var index: Int = 99
    var snippet: String?
    var term: String = ""
    var tags: [String] = []

    var body: some View {
        HStack(spacing: 8) {
            if let thumb = item.thumbnail, let img = NSImage(data: thumb) {
                Image(nsImage: img)
                    .resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 44, maxHeight: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(systemName: iconName)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
            }
            Text(displayText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(tags.prefix(2), id: \.self) { t in
                Text(t)
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.18), in: Capsule())
            }
            if tags.count > 2 {
                Text("+\(tags.count - 2)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if item.favorite {
                Image(systemName: "heart.fill")
                    .font(.caption2).foregroundStyle(.pink)
            }
            if item.pinned {
                Image(systemName: "pin.fill")
                    .font(.caption2).foregroundStyle(.orange)
            }
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(selected ? Color.accentColor.opacity(0.25) : .clear)
        .contentShape(Rectangle())
    }

    // 搜索时展示命中片段并高亮关键词；否则展示文本开头
    private var displayText: AttributedString {
        let raw = (snippet ?? item.previewText).replacingOccurrences(of: "\n", with: " ")
        var a = AttributedString(raw)
        if !term.isEmpty,
           let r = a.range(of: term, options: [.caseInsensitive]) {
            a[r].inlinePresentationIntent = .stronglyEmphasized
            a[r].foregroundColor = .orange
        }
        return a
    }

    private var iconName: String {
        switch item.kind {
        case .text: return "doc.plaintext"
        case .image: return "photo"
        case .file: return "folder"
        }
    }
}

struct PreviewPane: View {
    let preview: ItemPreview?
    var tags: [String] = []

    var body: some View {
        if let p = preview {
            VStack(spacing: 0) {
                Group {
                    if let image = p.image {
                        Image(nsImage: image)
                            .resizable().aspectRatio(contentMode: .fit)
                            .padding(12)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            Text(p.text ?? p.item.previewText)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                    }
                }
                .frame(maxHeight: .infinity)

                Divider()

                VStack(alignment: .leading, spacing: 3) {
                    if p.truncated {
                        Label("大文本仅预览开头，复制不受影响", systemImage: "info.circle")
                            .foregroundStyle(.orange)
                    }
                    metaRow("类型", p.item.kind.label)
                    if !tags.isEmpty {
                        metaRow("标签", tags.joined(separator: ", "))
                    }
                    if let app = p.item.appBundleID {
                        metaRow("来源", app)
                    }
                    metaRow("复制于", p.item.createdAt.formatted(date: .abbreviated, time: .shortened))
                    metaRow("最近使用", p.item.lastUsedAt.formatted(.relative(presentation: .named)))
                    metaRow("大小", formatBytes(p.item.totalBytes))
                }
                .font(.caption)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("无预览")
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func metaRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 56, alignment: .leading)
            Text(value).lineLimit(1)
        }
    }
}

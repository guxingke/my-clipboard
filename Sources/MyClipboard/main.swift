import AppKit
import Carbon.HIToolbox

// swift run MyClipboard --selftest：无 UI 验证存储层全链路与热键设置迁移
if CommandLine.arguments.contains("--selftest") {
    do {
        try runSelfTest()
        print("selftest OK")
        exit(0)
    } catch {
        print("selftest FAILED: \(error)")
        exit(1)
    }
}

// swift run MyClipboard --import-dry-run：导入真实 Maccy 库到临时目录做验证，不触碰正式数据
if CommandLine.arguments.contains("--import-dry-run") {
    do {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("myclipboard-importtest-\(ProcessInfo.processInfo.processIdentifier)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try ClipDatabase(directory: dir)
        let t0 = Date()
        let s = try MaccyImporter.run(into: db) { print($0) }
        let u = try db.usage()
        print("imported=\(s.imported) recovered=\(s.recovered) duplicates=\(s.duplicates) skipped=\(s.skipped)")
        print("耗时 \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        print("目标库: 条目 \(u.itemCount)，DB \(formatBytes(u.dbBytes))，blobs \(formatBytes(u.blobBytes))")
        exit(0)
    } catch {
        print("import dry-run FAILED: \(error)")
        exit(1)
    }
}

// swift run MyClipboard --query <q>：用 app 的检索代码路径直接查生产库
if let i = CommandLine.arguments.firstIndex(of: "--query"),
   CommandLine.arguments.count > i + 1 {
    let q = CommandLine.arguments[i + 1]
    do {
        let db = try ClipDatabase(directory: AppCore.dataDirectory)
        let items = try db.items(matching: q, limit: 300)
        let term = q.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let snips = try db.snippets(ids: items.compactMap(\.id), term: term)
        print("q='\(q)' -> \(items.count) items, \(snips.count) snippets")
        for it in items.prefix(15) {
            let p = it.previewText.replacingOccurrences(of: "\n", with: " ").prefix(40)
            let s = it.id.flatMap { snips[$0] }.map { " | snip: \($0.prefix(40))" } ?? ""
            print("  [\(it.id ?? -1)] pin=\(it.pinned ? 1 : 0) fav=\(it.favorite ? 1 : 0) \(p)\(s)")
        }
        exit(0)
    } catch {
        print("query FAILED: \(error)")
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

func runSelfTest() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("myclipboard-selftest-\(ProcessInfo.processInfo.processIdentifier)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try ClipDatabase(directory: dir)

    // 文本插入 + 中文 FTS + 短查询 LIKE
    let text = "剪贴板历史工具性能测试 hello world"
    let cap = Capture(
        contents: [(PBType.plainText, Data(text.utf8))],
        appBundleID: "com.test", date: Date())
    guard let item = try db.insert(cap), let id = item.id else {
        throw NSError(domain: "selftest", code: 1, userInfo: [NSLocalizedDescriptionKey: "insert failed"])
    }
    assert(try! db.insert(cap) == nil, "去重失败")
    assert(try! db.items(matching: "历史工具", limit: 10).count == 1, "中文 FTS 失败")
    assert(try! db.items(matching: "性能", limit: 10).count == 1, "短查询 LIKE 失败")
    assert(try! db.items(matching: "hello", limit: 10).count == 1, "英文 FTS 失败")
    assert(try! db.items(matching: "不存在的词", limit: 10).isEmpty, "误命中")

    // 大内容外置
    let big = Data(repeating: 0x41, count: 100_000)
    let bigCap = Capture(contents: [(PBType.plainText, big)], appBundleID: nil, date: Date())
    let bigItem = try db.insert(bigCap)!
    let contents = try db.contents(forItem: bigItem.id!)
    assert(contents.first?.blobPath != nil, "大内容未外置")
    assert(db.loadData(contents.first!)?.count == big.count, "blob 读回失败")

    // 统计与删除回收
    var usage = try db.usage()
    assert(usage.itemCount == 2)

    // 收藏：可筛选，且免于时间清理（显式删除仍然生效）
    let favCap = Capture(
        contents: [(PBType.plainText, Data("收藏保护测试".utf8))],
        appBundleID: nil, date: Date(timeIntervalSinceNow: -365 * 86400))
    let favItem = try db.insert(favCap)!
    try db.setFavorite(favItem.id!, true)
    assert(try! db.items(matching: "", favoritesOnly: true, limit: 10).count == 1, "收藏筛选失败")
    assert(try! db.usage().favoriteCount == 1, "收藏计数失败")
    let cleaned = try db.cleanup(olderThan: Date(timeIntervalSinceNow: -86400), kind: nil)
    assert(cleaned == 0, "收藏条目被时间清理删除")
    assert(try! db.usage().itemCount == 3, "清理误删")

    let freed = try db.delete(ids: [id, bigItem.id!, favItem.id!])
    assert(freed > 0, "删除未计量")
    usage = try db.usage()
    assert(usage.itemCount == 0, "删除不彻底")
    assert(usage.blobBytes == 0, "blob 文件未清理")
    assert(try! db.items(matching: "历史工具", limit: 10).isEmpty, "FTS 未同步删除")

    try checkTags(db)
    try checkHotkeyMigration()
}

// 标签：自动推理、手动增删、否决记录、筛选 AND 语义、级联删除
private func checkTags(_ db: ClipDatabase) throws {
    // JWT 捕获后自动贴 JWT 标签
    let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9" +
        ".eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIn0" +
        ".SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJVadQssw5c"
    let jwtItem = try db.insert(Capture(
        contents: [(PBType.plainText, Data(jwt.utf8))], appBundleID: nil, date: Date()))!
    let jwtTags = try db.tags(forItem: jwtItem.id!)
    assert(jwtTags.map(\.name).contains("JWT"), "JWT 标签推理失败: \(jwtTags.map(\.name))")
    assert(jwtTags.first { $0.name == "JWT" }?.source == "auto", "自动标签来源应为 auto")

    // ssh 命令贴 SSH + IP；user@host 形式不应误判为邮箱
    let sshItem = try db.insert(Capture(
        contents: [(PBType.plainText, Data("ssh deploy@192.168.1.10 -p 2222".utf8))],
        appBundleID: nil, date: Date()))!
    let sshTagNames = try db.tags(forItem: sshItem.id!).map(\.name)
    assert(sshTagNames.contains("SSH"), "SSH 标签推理失败: \(sshTagNames)")
    assert(sshTagNames.contains("IP"), "IP 标签推理失败: \(sshTagNames)")
    assert(!sshTagNames.contains("邮箱"), "ssh user@host 误判为邮箱")

    // 手动加标签
    try db.addTag(itemId: jwtItem.id!, name: "工作")
    assert(try! db.tags(forItem: jwtItem.id!).first { $0.name == "工作" }?.source == "manual",
           "手动标签失败")

    // 移除 auto 标签 → 记录否决
    let jwtTag = try db.tags(forItem: jwtItem.id!).first { $0.name == "JWT" }!
    try db.removeTag(itemId: jwtItem.id!, tagId: jwtTag.id)
    assert(try! !db.tags(forItem: jwtItem.id!).contains { $0.name == "JWT" }, "标签移除失败")
    let rejected = try db.pool.read {
        try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM item_tag_rejected WHERE itemId = ?",
                         arguments: [jwtItem.id!])!
    }
    assert(rejected == 1, "auto 标签否决未记录")

    // 筛选：单标签命中，多标签 AND
    let byTag = try db.items(matching: "", tags: ["工作"], limit: 10)
    assert(byTag.count == 1 && byTag[0].id == jwtItem.id!, "标签筛选失败")
    assert(try! db.items(matching: "", tags: ["工作", "SSH"], limit: 10).isEmpty,
           "多标签 AND 语义失败")
    assert(try! db.count(matching: "", tags: ["SSH"]) == 1, "count 标签筛选失败")
    assert(try! db.allTagsInUse().count >= 3, "allTagsInUse 失败")

    // 删除条目后关联级联清理
    try db.delete(ids: [jwtItem.id!, sshItem.id!])
    let left = try db.pool.read {
        try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM item_tag")!
    }
    assert(left == 0, "item_tag 未级联删除")
}

// 热键设置：两级迁移 + 多组增删去重，用独立 UserDefaults suite，不碰真实设置
private func checkHotkeyMigration() throws {
    let suite = "myclipboard-selftest-\(ProcessInfo.processInfo.processIdentifier)"
    guard let ud = UserDefaults(suiteName: suite) else {
        throw NSError(domain: "selftest", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "无法创建 UserDefaults suite"])
    }
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    // 空设置 → 默认预设
    assert(SettingsStore(defaults: ud).hotkeys.map(\.display) == ["⌃⌘Space"], "默认热键失败")

    // 更旧的预设
    ud.set("ctrlCmdB", forKey: "hotkeyPreset")
    assert(SettingsStore(defaults: ud).hotkeys.map(\.display) == ["⌃⌘B"], "预设迁移失败")

    // 旧单组三字段优先于预设
    ud.set(11, forKey: "hotkeyKeyCode")
    ud.set(Int(cmdKey | controlKey), forKey: "hotkeyModifiers")
    ud.set("⌃⌘B", forKey: "hotkeyDisplay")
    let s = SettingsStore(defaults: ud)
    assert(s.hotkeys.count == 1 && s.hotkeys[0].keyCode == 11, "单组迁移失败")

    // 增删与上限
    s.setHotkey(HotKeyBinding(keyCode: 8, carbonModifiers: Int(cmdKey | controlKey),
                              display: "⌃⌘C"), replacing: nil)
    s.setHotkey(HotKeyBinding(keyCode: 49, carbonModifiers: Int(cmdKey | optionKey),
                              display: "⌥⌘Space"), replacing: nil)
    assert(s.hotkeys.count == 3, "添加热键失败")
    s.setHotkey(HotKeyBinding(keyCode: 12, carbonModifiers: Int(cmdKey), display: "⌘Q"),
                replacing: nil)
    assert(s.hotkeys.count == 3, "超过上限仍被添加")
    // 同组合重复添加不增行
    s.setHotkey(s.hotkeys[0], replacing: nil)
    assert(s.hotkeys.count == 3, "重复组合未去重")

    s.removeHotkey(s.hotkeys[0].id)
    assert(s.hotkeys.count == 2, "删除热键失败")
    s.removeHotkey(s.hotkeys[0].id)
    s.removeHotkey(s.hotkeys[0].id)
    assert(s.hotkeys.count == 1, "最后一组热键被删除")

    // 落盘后重新读取
    let saved = s.hotkeys
    assert(SettingsStore(defaults: ud).hotkeys == saved, "多组热键持久化失败")
}

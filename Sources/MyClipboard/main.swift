import AppKit

// swift run MyClipboard --selftest：无 UI 验证存储层全链路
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
}

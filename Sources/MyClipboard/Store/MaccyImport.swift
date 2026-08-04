import Foundation
import GRDB

// 一次性导入 Maccy 历史：只读打开其容器内 SwiftData 库，
// 只取活跃条目（跳过孤儿内容行），TIFF 在导入时转码，按 hash 去重
enum MaccyImporter {
    static var defaultDBURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Containers/org.p0deje.Maccy/Data/Library/Application Support/Maccy/Storage.sqlite")
    }

    struct Summary {
        var imported = 0
        var recovered = 0
        var duplicates = 0
        var skipped = 0
    }

    struct ScanInfo {
        var path: String
        var liveItems: Int
        var recoverableGroups: Int
    }

    private static var whitelistSQL: String {
        PBType.captureWhitelist.map { "'" + $0 + "'" }.joined(separator: ",")
    }

    // 只读探测：路径、活跃条目数、可恢复历史组数
    static func scan(at url: URL = defaultDBURL) throws -> ScanInfo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(domain: "MaccyImporter", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "未找到 Maccy 数据库"])
        }
        var config = Configuration()
        config.readonly = true
        let source = try DatabaseQueue(path: url.path, configuration: config)
        return try source.read { db in
            let live = try Int.fetchOne(db, sql: "SELECT count(*) FROM ZHISTORYITEM") ?? 0
            let groups = try Int.fetchOne(db, sql: """
                SELECT count(DISTINCT c.ZTRANSACTIONID)
                FROM ZHISTORYITEMCONTENT h
                JOIN ACHANGE c ON c.ZENTITY = 2 AND c.ZCHANGETYPE = 0 AND c.ZENTITYPK = h.Z_PK
                WHERE h.ZITEM IS NULL AND h.ZTYPE IN (\(whitelistSQL))
                """) ?? 0
            return ScanInfo(path: url.path, liveItems: live, recoverableGroups: groups)
        }
    }

    static func run(from sourceURL: URL = defaultDBURL,
                    into db: ClipDatabase,
                    progress: @escaping (String) -> Void) throws -> Summary {
        var config = Configuration()
        config.readonly = true
        let source = try DatabaseQueue(path: sourceURL.path, configuration: config)

        struct MaccyItem {
            var pk: Int64
            var firstCopiedAt: Double?
            var lastCopiedAt: Double?
            var application: String?
            var pin: String?
        }

        let items: [MaccyItem] = try source.read { sdb in
            try Row.fetchAll(sdb, sql: """
                SELECT Z_PK, ZFIRSTCOPIEDAT, ZLASTCOPIEDAT, ZAPPLICATION, ZPIN
                FROM ZHISTORYITEM ORDER BY ZLASTCOPIEDAT ASC
                """).map {
                MaccyItem(pk: $0["Z_PK"], firstCopiedAt: $0["ZFIRSTCOPIEDAT"],
                          lastCopiedAt: $0["ZLASTCOPIEDAT"],
                          application: $0["ZAPPLICATION"], pin: $0["ZPIN"])
            }
        }

        var summary = Summary()
        for (i, mi) in items.enumerated() {
            let contents: [(type: String, data: Data)] = try source.read { sdb in
                try Row.fetchAll(sdb, sql: """
                    SELECT ZTYPE, ZVALUE FROM ZHISTORYITEMCONTENT WHERE ZITEM = ?
                    """, arguments: [mi.pk]).compactMap {
                    guard let type: String = $0["ZTYPE"], let data: Data = $0["ZVALUE"]
                    else { return nil }
                    return (type, data)
                }
            }
            let usable = contents.filter { PBType.captureWhitelist.contains($0.type) }
            if usable.isEmpty {
                summary.skipped += 1
                continue
            }

            // Core Data 时间基准 2001-01-01
            let lastUsed = mi.lastCopiedAt.map { Date(timeIntervalSinceReferenceDate: $0) } ?? Date()
            let created = mi.firstCopiedAt.map { Date(timeIntervalSinceReferenceDate: $0) } ?? lastUsed

            let capture = Capture(contents: usable, appBundleID: mi.application, date: lastUsed)
            if let inserted = try db.insert(capture) {
                let pinned = (mi.pin?.isEmpty == false)
                try db.overrideMeta(inserted.id!, createdAt: created, pinned: pinned)
                summary.imported += 1
            } else {
                summary.duplicates += 1
            }
            if (i + 1) % 20 == 0 || i + 1 == items.count {
                progress("活跃条目 \(i + 1)/\(items.count)")
            }
        }

        try recoverOrphans(source: source, into: db, summary: &summary, progress: progress)
        return summary
    }

    // 孤儿恢复：被 Maccy 条数上限删掉的条目，内容行仍在（ZITEM 置空）。
    // 通过 SwiftData 变更日志（ACHANGE/ATRANSACTION）取回插入事务：
    // 同一事务的内容行 = 同一次复制，事务时间戳 = 复制时间
    private static func recoverOrphans(source: DatabaseQueue,
                                       into db: ClipDatabase,
                                       summary: inout Summary,
                                       progress: @escaping (String) -> Void) throws {
        let typeList = whitelistSQL

        var processed = 0
        try source.read { sdb in
            let cursor = try Row.fetchCursor(sdb, sql: """
                SELECT h.ZTYPE AS type, h.ZVALUE AS value,
                       c.ZTRANSACTIONID AS tx, t.ZTIMESTAMP AS ts
                FROM ZHISTORYITEMCONTENT h
                JOIN ACHANGE c ON c.ZENTITY = 2 AND c.ZCHANGETYPE = 0 AND c.ZENTITYPK = h.Z_PK
                JOIN ATRANSACTION t ON t.Z_PK = c.ZTRANSACTIONID
                WHERE h.ZITEM IS NULL AND h.ZTYPE IN (\(typeList))
                ORDER BY c.ZTRANSACTIONID, h.Z_PK
                """)

            var currentTx: Int64 = -1
            var currentTs: Double = 0
            var group: [(type: String, data: Data)] = []

            func flush() {
                guard !group.isEmpty else { return }
                let date = Date(timeIntervalSinceReferenceDate: currentTs)
                let capture = Capture(contents: group, appBundleID: nil, date: date)
                do {
                    if let inserted = try db.insert(capture) {
                        try db.overrideMeta(inserted.id!, createdAt: date, pinned: false)
                        summary.recovered += 1
                    } else {
                        summary.duplicates += 1
                    }
                } catch {
                    summary.skipped += 1
                }
                group.removeAll()
                processed += 1
                if processed % 200 == 0 {
                    progress("恢复历史 \(processed) 组…")
                }
            }

            while let row = try cursor.next() {
                let tx: Int64 = row["tx"]
                if tx != currentTx {
                    flush()
                    currentTx = tx
                    currentTs = row["ts"]
                }
                if let type: String = row["type"], let data: Data = row["value"] {
                    group.append((type, data))
                }
            }
            flush()
        }
        progress("恢复完成，共 \(processed) 组")
    }
}

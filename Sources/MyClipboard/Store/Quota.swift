import Foundation

// 软配额：超限默认只报告，不删任何数据；autoEvict 开启后才淘汰最旧的未固定且未收藏条目
final class QuotaManager {
    private let db: ClipDatabase
    private let settings: SettingsStore

    init(db: ClipDatabase, settings: SettingsStore) {
        self.db = db
        self.settings = settings
    }

    struct Status {
        var usage: StorageUsage
        var quotaBytes: Int64
        var isOver: Bool { usage.totalBytes > quotaBytes }
        var fraction: Double {
            quotaBytes > 0 ? Double(usage.totalBytes) / Double(quotaBytes) : 0
        }
    }

    func status() throws -> Status {
        Status(usage: try db.usage(), quotaBytes: settings.quotaBytes)
    }

    // 新条目写入后调用；返回淘汰掉的字节数
    @discardableResult
    func enforceIfEnabled() throws -> Int64 {
        guard settings.autoEvict else { return 0 }
        var freed: Int64 = 0
        var rounds = 0
        while try status().isOver, rounds < 20 {
            let ids = try db.oldestEvictableIDs(limit: 50)
            if ids.isEmpty { break }
            freed += try db.delete(ids: ids)
            rounds += 1
        }
        return freed
    }
}

import Foundation
import GRDB

enum ItemKind: String, Codable, CaseIterable {
    case text, image, file

    var label: String {
        switch self {
        case .text: return "文本"
        case .image: return "图片"
        case .file: return "文件"
        }
    }
}

struct ClipItem: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "item"

    var id: Int64?
    var createdAt: Date
    var lastUsedAt: Date
    var appBundleID: String?
    var kind: ItemKind
    var previewText: String
    var contentHash: String
    var totalBytes: Int64
    var pinned: Bool
    // 收藏：免于清理与自动淘汰，不参与排序置顶
    var favorite: Bool = false
    var thumbnail: Data?

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

struct ClipContent: Codable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "content"

    var id: Int64?
    var itemId: Int64
    var type: String
    var inlineData: Data?
    var blobPath: String?
    var bytes: Int64

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

struct Tag: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Hashable {
    static let databaseTableName = "tag"

    var id: Int64?
    var name: String

    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

struct ItemTag: Codable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "item_tag"

    var itemId: Int64
    var tagId: Int64
    // 'auto'（推理器贴的）| 'manual'（用户加的）
    var source: String
}

// 一次剪贴板捕获（原始类型 + 数据），存储前经过转码/落盘
struct Capture {
    var contents: [(type: String, data: Data)]
    var appBundleID: String?
    var date: Date
}

struct StorageUsage {
    var dbBytes: Int64 = 0
    var blobBytes: Int64 = 0
    var itemCount: Int = 0
    var pinnedCount: Int = 0
    var favoriteCount: Int = 0
    var bytesByKind: [ItemKind: Int64] = [:]

    var totalBytes: Int64 { dbBytes + blobBytes }
}

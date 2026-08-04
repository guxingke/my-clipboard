import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// 大 blob 外置存储：blobs/<hash前2位>/<hash>.<ext>
// DB 只存相对路径，删除条目时级联删除文件
final class BlobStore {
    let baseURL: URL

    init(baseURL: URL) throws {
        self.baseURL = baseURL
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
    }

    func store(_ data: Data, hash: String, ext: String) throws -> String {
        let dir = String(hash.prefix(2))
        let rel = "\(dir)/\(hash).\(ext)"
        let dirURL = baseURL.appendingPathComponent(dir)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let fileURL = baseURL.appendingPathComponent(rel)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try data.write(to: fileURL)
        }
        return rel
    }

    func url(for relativePath: String) -> URL {
        baseURL.appendingPathComponent(relativePath)
    }

    func read(_ relativePath: String) -> Data? {
        try? Data(contentsOf: url(for: relativePath))
    }

    func delete(_ relativePath: String) {
        try? FileManager.default.removeItem(at: url(for: relativePath))
    }

    func totalBytes() -> Int64 {
        guard let e = FileManager.default.enumerator(
            at: baseURL, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

enum ImageCoder {
    // 剪贴板原始图（常为未压缩 TIFF）→ HEIC，体积可缩两个数量级
    static func heicData(from imageData: Data, quality: Double = 0.8) -> Data? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [
            kCGImageDestinationLossyCompressionQuality: quality,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    // 列表行缩略图，内联存 DB
    static func thumbnailJPEG(from imageData: Data, maxPixel: Int = 240) -> Data? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, thumb, [
            kCGImageDestinationLossyCompressionQuality: 0.7,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    // 写回剪贴板时 HEIC → PNG（应用普遍接受）
    static func pngData(from imageData: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    static func pixelSize(of imageData: Data) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }
}

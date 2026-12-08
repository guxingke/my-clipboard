import AppKit

// changeCount 轮询（macOS 无剪贴板变更事件）。比较整数，无 IO
final class ClipboardMonitor {
    private var timer: Timer?
    private var lastChangeCount: Int
    var paused = false
    private let shouldIgnoreApp: (String?) -> Bool
    private let onCapture: (Capture) -> Void

    init(shouldIgnoreApp: @escaping (String?) -> Bool = { _ in false },
         onCapture: @escaping (Capture) -> Void) {
        self.shouldIgnoreApp = shouldIgnoreApp
        self.onCapture = onCapture
        lastChangeCount = NSPasteboard.general.changeCount
    }

    func start(interval: TimeInterval) {
        stop()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.poll()
        }
        t.tolerance = interval / 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func syncChangeCount() {
        lastChangeCount = NSPasteboard.general.changeCount
    }

    private func poll() {
        guard !paused else { return }
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount

        // 忽略列表判定在读取剪贴板内容之前，被忽略的 app 不产生任何读取
        let sourceApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if shouldIgnoreApp(sourceApp) { return }

        guard let types = pb.types else { return }
        let rawTypes = Set(types.map(\.rawValue))
        // 跳过：瞬态内容（自动填充等）、密码管理器标记的机密内容、自己写回的内容
        if rawTypes.contains(PBType.transient)
            || rawTypes.contains(PBType.concealed)
            || rawTypes.contains(PBType.selfMarker) {
            return
        }

        var contents: [(type: String, data: Data)] = []
        for t in PBType.captureWhitelist where rawTypes.contains(t) {
            if let data = pb.data(forType: NSPasteboard.PasteboardType(t)) {
                contents.append((t, data))
            }
        }
        guard !contents.isEmpty else { return }

        let capture = Capture(
            contents: contents,
            appBundleID: sourceApp,
            date: Date())
        onCapture(capture)
    }
}

// 从历史写回剪贴板；带 selfMarker 避免被再次捕获
enum PasteboardWriter {
    // plainTextOnly: 只写纯文本表示（去格式）；无纯文本时退回完整写回
    static func write(item: ClipItem, db: ClipDatabase, plainTextOnly: Bool = false) {
        guard let id = item.id, var contents = try? db.contents(forItem: id) else { return }
        if plainTextOnly {
            let plain = contents.filter { $0.type == PBType.plainText }
            if !plain.isEmpty { contents = plain }
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(Data(), forType: NSPasteboard.PasteboardType(PBType.selfMarker))
        for c in contents {
            guard let data = db.loadData(c) else { continue }
            if c.type == PBType.heic {
                // 存储为 HEIC，写回转 PNG（应用普遍接受）
                if let png = ImageCoder.pngData(from: data) {
                    pb.setData(png, forType: .png)
                    pb.setData(png, forType: .tiff)
                }
            } else {
                pb.setData(data, forType: NSPasteboard.PasteboardType(c.type))
            }
        }
        try? db.markUsed(id)
    }
}

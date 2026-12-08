import AppKit
import SwiftUI

// 无边框浮动面板，可成为 key window 但不激活 app（不打断前台应用焦点）
final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }

    // 主菜单 ⌘W 落到无边框面板时收起而非报警声
    override func performClose(_ sender: Any?) {
        orderOut(nil)
    }
}

// 面板常驻预建：唤出路径只做 元数据查询 + orderFront，无同步 blob IO
final class PanelController: NSObject, NSWindowDelegate {
    private let panel: Panel
    private let model: PopupModel
    private let settings: SettingsStore

    var onOpenManager: () -> Void {
        get { model.onOpenManager }
        set { model.onOpenManager = newValue }
    }

    var onTranslateText: (String) -> Void {
        get { model.onTranslateText }
        set { model.onTranslateText = newValue }
    }

    init(db: ClipDatabase, settings: SettingsStore) {
        self.settings = settings
        model = PopupModel(db: db)
        panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered, defer: false)
        super.init()

        panel.isFloatingPanel = true
        // 必须在 isFloatingPanel 之后设置：isFloatingPanel=true 会把 level 重置为 .floating(3)，
        // 低层级会被 iTerm2 hotkey window(22) / Chrome 自动填充(999)压住；screenSaver(1000) 与 Maccy 一致
        panel.level = .screenSaver
        panel.collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self

        model.onClose = { [weak self] in self?.hide() }
        let host = NSHostingView(rootView: PopupView(model: model))
        panel.contentView = host
    }

    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    func show() {
        model.reload()
        positionOnActiveScreen()
        // 非激活面板在本 app 处于后台时，需 orderFrontRegardless 强制置顶
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func hide() {
        panel.orderOut(nil)
    }

    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first {
            NSMouseInRect(mouse, $0.frame, false)
        } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = panel.frame.size

        var origin: NSPoint
        if settings.popupPosition == "mouse" {
            origin = NSPoint(x: mouse.x - size.width / 2, y: mouse.y - size.height / 2)
        } else {
            origin = NSPoint(
                x: frame.midX - size.width / 2,
                y: frame.midY - size.height / 2 + frame.height * 0.1)
        }
        origin.x = max(frame.minX, min(origin.x, frame.maxX - size.width))
        origin.y = max(frame.minY, min(origin.y, frame.maxY - size.height))
        panel.setFrameOrigin(origin)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}

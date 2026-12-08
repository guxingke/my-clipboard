import AppKit
import Carbon.HIToolbox
import SwiftUI

final class TranslateModel: ObservableObject {
    let settings: SettingsStore
    var onClose: () -> Void = {}

    @Published var sourceText = ""
    @Published var outputText = ""
    @Published var mode: TranslateMode = .smart
    @Published var isStreaming = false
    @Published var isPinned = false
    @Published var editingSource = false
    @Published var errorMessage = ""
    @Published var metrics = TranslateMetrics()
    @Published var copiedFeedback = false
    @Published var needsAccessibilityHint = false

    private var streamTask: Task<Void, Never>?

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func translate(_ text: String, mode: TranslateMode? = nil) {
        if let mode { self.mode = mode }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        sourceText = trimmed
        outputText = ""
        errorMessage = ""
        metrics = TranslateMetrics()
        copiedFeedback = false
        editingSource = trimmed.isEmpty

        guard !trimmed.isEmpty else {
            streamTask?.cancel()
            isStreaming = false
            return
        }
        startStream()
    }

    func retranslate() {
        editingSource = false
        translate(sourceText, mode: mode)
    }

    func switchMode(_ newMode: TranslateMode) {
        guard mode != newMode else { return }
        mode = newMode
        if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            startStream()
        }
    }

    func cycleMode() {
        let all = TranslateMode.allCases
        guard let idx = all.firstIndex(of: mode) else { return }
        switchMode(all[(idx + 1) % all.count])
    }

    func cancel() {
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
    }

    func copyOutput(closeIfUnpinned: Bool = false) {
        let text = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copiedFeedback = true
        if closeIfUnpinned && !isPinned {
            onClose()
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            self?.copiedFeedback = false
        }
    }

    private func startStream() {
        streamTask?.cancel()
        outputText = ""
        errorMessage = ""
        metrics = TranslateMetrics()
        isStreaming = true

        let text = sourceText
        let currentMode = mode
        let endpoint = settings.translateEndpoint
        let modelName = settings.translateModel
        let apiKey = settings.translateAPIKey

        streamTask = Task { [weak self] in
            do {
                try await LLMTranslator.streamTranslate(
                    text: text,
                    mode: currentMode,
                    endpoint: endpoint,
                    model: modelName,
                    apiKey: apiKey,
                    onDelta: { [weak self] delta in
                        self?.outputText += delta
                    },
                    onMetrics: { [weak self] m in
                        self?.metrics = m
                    }
                )
                await MainActor.run { [weak self] in
                    self?.isStreaming = false
                }
            } catch is CancellationError {
                await MainActor.run { [weak self] in
                    self?.isStreaming = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.errorMessage = error.localizedDescription
                    self?.isStreaming = false
                }
            }
        }
    }
}

final class TranslatePanelController: NSObject, NSWindowDelegate {
    private let panel: Panel
    let model: TranslateModel
    private var keyMonitor: Any?

    init(settings: SettingsStore) {
        model = TranslateModel(settings: settings)
        panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 350),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless, .resizable],
            backing: .buffered, defer: false)
        super.init()

        panel.minSize = NSSize(width: 400, height: 230)
        panel.maxSize = NSSize(width: 780, height: 680)
        panel.isFloatingPanel = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self

        model.onClose = { [weak self] in self?.hide() }
        panel.contentView = NSHostingView(rootView: TranslateView(model: model))
        installKeyMonitor()
    }

    deinit {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
    }

    // 窗口级全键盘支持：不依赖焦点落在特定 SwiftUI 控件上
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible, self.panel.isKeyWindow else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let keyCode = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Esc：编辑态先退回阅读态，阅读态直接关闭浮窗
        if keyCode == UInt16(kVK_Escape) {
            if model.editingSource && !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.editingSource = false
            } else {
                hide()
            }
            return true
        }

        // ⌘ 组合键（编辑态与阅读态通用）
        if flags == .command {
            switch chars {
            case "1":
                model.switchMode(.smart)
                return true
            case "2":
                model.switchMode(.plain)
                return true
            case "3":
                model.switchMode(.explain)
                return true
            case "r":
                model.retranslate()
                return true
            case "p":
                model.isPinned.toggle()
                return true
            case "i":
                model.editingSource = true
                return true
            case "c":
                // 如果用户正在选中局部文本，放行给系统默认复制；否则一键复制整段译文
                if !hasActiveTextSelection() && !model.outputText.isEmpty {
                    model.copyOutput(closeIfUnpinned: false)
                    return true
                }
                return false
            default:
                if keyCode == UInt16(kVK_Return) {
                    if model.editingSource {
                        model.retranslate()
                    } else {
                        model.copyOutput(closeIfUnpinned: true)
                    }
                    return true
                }
                return false
            }
        }

        // 非编辑态（无修饰键）快捷操作
        if !model.editingSource && flags.isEmpty {
            if keyCode == UInt16(kVK_Return) {
                model.copyOutput(closeIfUnpinned: true)
                return true
            }
            if keyCode == UInt16(kVK_Tab) {
                model.cycleMode()
                return true
            }
        }

        return false
    }

    private func hasActiveTextSelection() -> Bool {
        if let tv = panel.firstResponder as? NSTextView {
            return tv.selectedRange().length > 0
        }
        return false
    }

    func triggerFromSelection(monitor: ClipboardMonitor?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let trusted = SelectionGrabber.isAccessibilityTrusted(prompt: false)
            let grabbed = await SelectionGrabber.grabSelectedText(monitor: monitor)
            self.model.needsAccessibilityHint = !trusted && (grabbed == nil)
            self.showNearMouse()
            if let grabbed, !grabbed.isEmpty {
                self.model.translate(grabbed)
            } else {
                // 未抓到选中文本时，自动进入输入框供直接打字/粘贴
                self.model.translate("")
            }
        }
    }

    func showWithText(_ text: String, mode: TranslateMode = .smart) {
        model.needsAccessibilityHint = false
        showNearMouse()
        model.translate(text, mode: mode)
    }

    func showNearMouse() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first {
            NSMouseInRect(mouse, $0.frame, false)
        } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let size = panel.frame.size
            // 优先放在光标右下方，贴边时自动翻转回屏幕内
            var x = mouse.x + 12
            var y = mouse.y - size.height - 16
            if x + size.width > frame.maxX {
                x = mouse.x - size.width - 12
            }
            if y < frame.minY {
                y = mouse.y + 16
            }
            x = max(frame.minX + 8, min(x, frame.maxX - size.width - 8))
            y = max(frame.minY + 8, min(y, frame.maxY - size.height - 8))
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func hide() {
        model.cancel()
        model.editingSource = false
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        if !model.isPinned {
            hide()
        }
    }
}

import AppKit
import SwiftUI

struct TranslateView: View {
    @ObservedObject var model: TranslateModel
    @FocusState private var sourceFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            sourceArea
            Divider()
            resultArea
            Divider()
            footerBar
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator, lineWidth: 0.5)
        )
        .onChange(of: model.editingSource) {
            if model.editingSource {
                DispatchQueue.main.async { sourceFocused = true }
            } else {
                sourceFocused = false
            }
        }
        .onAppear {
            if model.editingSource || model.sourceText.isEmpty {
                DispatchQueue.main.async { sourceFocused = true }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Array(TranslateMode.allCases.enumerated()), id: \.element.id) { idx, m in
                    Button {
                        model.switchMode(m)
                    } label: {
                        HStack(spacing: 3) {
                            Text("⌘\(idx + 1)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(m.label)
                                .font(.caption)
                                .fontWeight(model.mode == m ? .semibold : .regular)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(model.mode == m ? Color.accentColor.opacity(0.18) : Color.clear)
                        )
                        .foregroundStyle(model.mode == m ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            if let ttft = model.metrics.ttftMs {
                Text("\(ttft)ms")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            if let tps = model.metrics.tokensPerSec {
                Text(String(format: "%.0f t/s", tps))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            Button {
                model.isPinned.toggle()
            } label: {
                Image(systemName: model.isPinned ? "pin.fill" : "pin")
                    .font(.caption)
                    .foregroundStyle(model.isPinned ? .orange : .secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(model.isPinned ? "取消钉住 (⌘P)" : "钉住浮窗 (⌘P)")

            Button {
                model.onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("关闭 (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var sourceArea: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.editingSource || model.sourceText.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    TextField("输入或粘贴文本，按 ↩ 翻译…", text: $model.sourceText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .lineLimit(1...4)
                        .focused($sourceFocused)
                        .onSubmit {
                            model.retranslate()
                        }
                    Button("翻译") {
                        model.retranslate()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                HStack(alignment: .top, spacing: 6) {
                    Text(model.sourceText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        model.editingSource = true
                    } label: {
                        Image(systemName: "pencil")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("编辑原文 (⌘I)")
                }
            }

            if model.needsAccessibilityHint {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("授予「辅助功能」权限后可直接划词取词")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("去授权") {
                        _ = SelectionGrabber.isAccessibilityTrusted(prompt: true)
                    }
                    .font(.caption2)
                    .buttonStyle(.link)
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
    }

    private var resultArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if !model.errorMessage.isEmpty {
                    Label(model.errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                } else if model.outputText.isEmpty && model.isStreaming {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在翻译…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else if model.outputText.isEmpty {
                    Text("选中任意文本按翻译热键，或直接在此输入并按 ↩。")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                } else {
                    Text(model.outputText)
                        .font(.body)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if model.isStreaming {
                ProgressView()
                    .controlSize(.mini)
            }
            shortcutHint("↩", model.editingSource ? "翻译" : "复制")
            shortcutHint("⇥", "切模式")
            shortcutHint("⌘R", "重翻")
            shortcutHint("⌘I", "编辑")
            shortcutHint("⌘P", "钉住", active: model.isPinned)
            shortcutHint("esc", "关闭")
            Spacer()
            Button {
                model.copyOutput(closeIfUnpinned: false)
            } label: {
                Label(model.copiedFeedback ? "已复制" : "复制",
                      systemImage: model.copiedFeedback ? "checkmark" : "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.outputText.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func shortcutHint(_ key: String, _ label: String, active: Bool = false) -> some View {
        HStack(spacing: 3) {
            Text(key)
                .font(.caption2)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(active ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 3))
            Text(label)
                .font(.caption2)
        }
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
    }
}

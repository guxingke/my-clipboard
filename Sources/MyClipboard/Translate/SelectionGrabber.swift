import AppKit
import ApplicationServices
import Carbon.HIToolbox

// 全局取词（三级策略，零剪贴板历史污染）：
// 1. AX API 直接读 kAXSelectedTextAttribute（零侵入）
// 2. AX API 触发前台应用菜单栏 Edit -> Copy（完全避免 ⌃⌘T 与 ⌘C / ⌃⌘C 修饰键粘连冲突）
// 3. 等待物理 Control/Option/Shift 松开后，通过 CGEvent 发送 ⌘C 并还原原剪贴板
enum SelectionGrabber {
    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @MainActor
    static func grabSelectedText(monitor: ClipboardMonitor?) async -> String? {
        let trusted = isAccessibilityTrusted(prompt: false)
        let frontApp = NSWorkspace.shared.frontmostApplication
        NSLog("[Translate] grabSelectedText: trusted=\(trusted) frontApp=\(frontApp?.bundleIdentifier ?? "nil")")

        if trusted, let axText = grabViaAccessibility(), !axText.isEmpty {
            NSLog("[Translate] Level 1 (AXSelectedText) hit, len=\(axText.count)")
            return axText
        }
        return await grabViaCopyFallback(monitor: monitor, frontApp: frontApp, trusted: trusted)
    }

    private static func grabViaAccessibility() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
            let focused = focusedObj
        else {
            return nil
        }
        let element = focused as! AXUIElement
        var selectedObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, kAXSelectedTextAttribute as CFString, &selectedObj) == .success,
            let text = selectedObj as? String
        else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @MainActor
    private static func grabViaCopyFallback(
        monitor: ClipboardMonitor?,
        frontApp: NSRunningApplication?,
        trusted: Bool
    ) async -> String? {
        let pb = NSPasteboard.general
        let savedItems = snapshotPasteboard(pb)
        let beforeCount = pb.changeCount

        // 暂停剪贴板历史捕获，避免取词过程污染历史
        monitor?.paused = true
        defer {
            restorePasteboard(pb, items: savedItems)
            monitor?.syncChangeCount()
            monitor?.paused = false
        }

        // Level 2：优先通过 AX 触发前台应用菜单里的 Copy（不受 ⌃⌘T 物理按键未松开影响）
        if trusted, let pid = frontApp?.processIdentifier, triggerMenuCopy(pid: pid) {
            if let grabbed = await waitForPasteboardChange(pb: pb, beforeCount: beforeCount) {
                NSLog("[Translate] Level 2 (AX Menu Copy) hit, len=\(grabbed.count)")
                return grabbed
            }
        }

        // Level 3：等用户松开 Control/Option/Shift（避免 ⌃ + ⌘C 变成 ⌃⌘C 撞热键），再发 ⌘C
        await waitForConflictingModifiersRelease()
        postCommandC()

        if let grabbed = await waitForPasteboardChange(pb: pb, beforeCount: beforeCount) {
            NSLog("[Translate] Level 3 (CGEvent ⌘C) hit, len=\(grabbed.count)")
            return grabbed
        }
        NSLog("[Translate] All grab levels returned nil (changeCount unchanged: \(beforeCount))")
        return nil
    }

    private static func waitForPasteboardChange(pb: NSPasteboard, beforeCount: Int) async -> String? {
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(15))
            if pb.changeCount != beforeCount {
                let grabbed = pb.string(forType: .string)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (grabbed?.isEmpty == false) ? grabbed : nil
            }
        }
        return nil
    }

    private static func waitForConflictingModifiersRelease() async {
        // 最多等 300ms 让用户松开 ⌃/⌥/⇧
        for _ in 0..<20 {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            let conflicting: CGEventFlags = [.maskControl, .maskAlternate, .maskShift]
            if flags.intersection(conflicting).isEmpty {
                return
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    // 遍历前台应用菜单栏寻找 ⌘C（无额外修饰键）对应的 Copy 菜单项并执行 AXPress
    private static func triggerMenuCopy(pid: pid_t) -> Bool {
        let appEl = AXUIElementCreateApplication(pid)
        var menuBarObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &menuBarObj) == .success,
              let menuBar = menuBarObj
        else { return false }

        var topItemsObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &topItemsObj) == .success,
              let topItems = topItemsObj as? [AXUIElement]
        else { return false }

        for topItem in topItems {
            var subMenusObj: CFTypeRef?
            guard AXUIElementCopyAttributeValue(topItem, kAXChildrenAttribute as CFString, &subMenusObj) == .success,
                  let subMenus = subMenusObj as? [AXUIElement]
            else { continue }
            for menu in subMenus {
                var itemsObj: CFTypeRef?
                guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsObj) == .success,
                      let items = itemsObj as? [AXUIElement]
                else { continue }
                for item in items {
                    var cmdCharObj: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(item, kAXMenuItemCmdCharAttribute as CFString, &cmdCharObj) == .success,
                          let cmdChar = cmdCharObj as? String,
                          cmdChar.uppercased() == "C"
                    else { continue }
                    var modObj: CFTypeRef?
                    let mod = (AXUIElementCopyAttributeValue(item, kAXMenuItemCmdModifiersAttribute as CFString, &modObj) == .success)
                        ? (modObj as? Int ?? 0) : 0
                    // kMenuNoModifiers(0) 表示纯 ⌘C（无 Shift/Option/Control）
                    guard mod == 0 else { continue }
                    var enabledObj: CFTypeRef?
                    if AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledObj) == .success,
                       let enabled = enabledObj as? Bool, !enabled {
                        return false
                    }
                    return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }

    private static func postCommandC() {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return }
        let keyCode = CGKeyCode(kVK_ANSI_C)
        let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    private static func snapshotPasteboard(_ pb: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        guard let items = pb.pasteboardItems else { return [] }
        return items.map { item in
            item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }
    }

    private static func restorePasteboard(_ pb: NSPasteboard, items: [[(NSPasteboard.PasteboardType, Data)]]) {
        pb.clearContents()
        guard !items.isEmpty else { return }
        var restored: [NSPasteboardItem] = []
        for entry in items {
            let item = NSPasteboardItem()
            for (type, data) in entry {
                item.setData(data, forType: type)
            }
            restored.append(item)
        }
        pb.writeObjects(restored)
    }
}

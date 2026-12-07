import Cocoa
import ApplicationServices

// MARK: - 划词来源上下文（记录来源应用、目标无障碍元素、选区范围与可编辑性）

struct SelectionSourceContext {
    let app: NSRunningApplication
    let element: AXUIElement
    let rawSelectedText: String
    let trimmedText: String
    let selectedRange: CFRange?
    let isEditable: Bool
}

enum SelectedTextBoundsResult {
    case matched(CGRect)
    case farFromMouse(CGRect)
    case unavailable
}

enum InputReplaceResult {
    case success
    case appNotRunning
    case focusLostOrUnsupported(String)
}

// MARK: - 零剪贴板输入框文本替换引擎（严格遵守红线 1：全程绝不触碰 NSPasteboard）

enum InputTextReplacer {
    
    private static let editableRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField"
    ]
    
    // MARK: - 1. 精细化可编辑输入框检测
    
    /// 判断给定 AXUIElement（或其近邻祖先）是否属于可编辑输入控件，并返回最准确的可编辑元素句柄
    static func resolveEditableElement(from element: AXUIElement) -> (element: AXUIElement, isEditable: Bool) {
        if checkDirectlyEditable(element) {
            return (element, true)
        }
        
        // Chromium / WebKit 的 contenteditable 富文本节点常暴露 AXEditableAncestor
        var editableAncestorVal: AnyObject?
        if AXUIElementCopyAttributeValue(element, "AXEditableAncestor" as CFString, &editableAncestorVal) == .success,
           let ancestor = editableAncestorVal,
           CFGetTypeID(ancestor) == AXUIElementGetTypeID() {
            let ancestorEl = ancestor as! AXUIElement
            if !isElementExplicitlyDisabled(ancestorEl) {
                return (ancestorEl, true)
            }
        }
        
        // 若划中了输入框内部的 AXStaticText / AXGroup，向上追溯最多 4 层父节点查找实际可编辑容器
        var current: AXUIElement = element
        for _ in 0..<4 {
            var parentVal: AnyObject?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentVal) == .success,
                  let parent = parentVal,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            let parentEl = parent as! AXUIElement
            if checkDirectlyEditable(parentEl) {
                return (parentEl, true)
            }
            current = parentEl
        }
        
        return (element, false)
    }
    
    private static func isElementExplicitlyDisabled(_ element: AXUIElement) -> Bool {
        var enabledVal: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledVal) == .success,
           let enabled = enabledVal as? Bool,
           !enabled {
            return true
        }
        return false
    }
    
    private static func checkDirectlyEditable(_ element: AXUIElement) -> Bool {
        if isElementExplicitlyDisabled(element) {
            return false
        }
        
        // 最权威判定：kAXSelectedTextAttribute 直接可写
        var selectedSettable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &selectedSettable) == .success,
           selectedSettable.boolValue {
            return true
        }
        
        // 其次检查常见输入控件角色 + 可写/可编辑标记（过滤只读 AXTextArea 文档阅读器）
        var roleVal: AnyObject?
        let role = (AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleVal) == .success)
            ? (roleVal as? String ?? "")
            : ""
        
        var subroleVal: AnyObject?
        let subrole = (AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleVal) == .success)
            ? (subroleVal as? String ?? "")
            : ""
        
        var editableFlagVal: AnyObject?
        if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableFlagVal) == .success,
           let isEdit = editableFlagVal as? Bool, isEdit {
            return true
        }
        
        if editableRoles.contains(role) || editableRoles.contains(subrole) {
            var valueSettable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &valueSettable) == .success,
               valueSettable.boolValue {
                return true
            }
            // 对于 AXTextField / AXComboBox / AXSearchField（单行输入框），即使 Web/Electron 代理未报 settable 通常仍可编辑
            if role == (kAXTextFieldRole as String) || role == (kAXComboBoxRole as String) || subrole == "AXSearchField" {
                return true
            }
        }
        
        return false
    }
    
    /// 读取元素的 UTF-16 选中范围 CFRange
    static func readSelectedRange(from element: AXUIElement) -> CFRange? {
        var rangeVal: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeVal) == .success,
              let val = rangeVal,
              CFGetTypeID(val) == AXValueGetTypeID() else {
            return nil
        }
        let axVal = val as! AXValue
        guard AXValueGetType(axVal) == .cfRange else { return nil }
        var range = CFRange(location: 0, length: 0)
        if AXValueGetValue(axVal, .cfRange, &range) {
            return range
        }
        return nil
    }
    
    /// 读取选中文本在 AppKit 全局屏幕坐标系下的真实外接矩形（兼容原生 AXBoundsForRange 与浏览器 AXBoundsForTextMarkerRange）
    static func resolveSelectedTextScreenBounds(
        from element: AXUIElement,
        range: CFRange?,
        nearMouseRect mouseRect: CGRect,
        maxDistance: CGFloat = 160
    ) -> SelectedTextBoundsResult {
        guard let cgRect = readRawSelectedTextCGRect(from: element, range: range) else {
            return .unavailable
        }
        guard cgRect.width >= 2, cgRect.height >= 4 else {
            return .unavailable
        }
        
        // Quartz 全局坐标 (主屏左上原点) -> AppKit 全局坐标 (主屏左下原点)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return .unavailable }
        let appKitRect = CGRect(
            x: cgRect.origin.x,
            y: primaryHeight - (cgRect.origin.y + cgRect.height),
            width: cgRect.width,
            height: cgRect.height
        )
        
        // 合理性校验：区分「紧邻鼠标选区」与「远离当前点击点的残留旧选区/误选文本」
        let expandedMouse = mouseRect.insetBy(dx: -maxDistance, dy: -maxDistance)
        if appKitRect.intersects(expandedMouse) {
            return .matched(appKitRect)
        }
        return .farFromMouse(appKitRect)
    }
    
    /// 兼容旧调用接口：仅在选区矩形有效且靠近鼠标时返回 AppKit 坐标矩形
    static func readSelectedTextScreenBounds(
        from element: AXUIElement,
        range: CFRange?,
        nearMouseRect mouseRect: CGRect
    ) -> CGRect? {
        if case .matched(let rect) = resolveSelectedTextScreenBounds(
            from: element,
            range: range,
            nearMouseRect: mouseRect
        ) {
            return rect
        }
        return nil
    }
    
    /// 从原生控件或 Chromium/WebKit AXWebArea 读取选区在 Quartz 屏幕坐标系下的原始 CGRect
    private static func readRawSelectedTextCGRect(from element: AXUIElement, range: CFRange?) -> CGRect? {
        // 路径 1：原生 Cocoa / AppKit / 输入框的 kAXBoundsForRangeParameterizedAttribute
        if var cfRange = range, cfRange.length > 0,
           let axRange = AXValueCreate(.cfRange, &cfRange) {
            var boundsVal: AnyObject?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXBoundsForRangeParameterizedAttribute as CFString,
                axRange,
                &boundsVal
            ) == .success,
               let rect = extractCGRect(from: boundsVal) {
                return rect
            }
        }
        
        // 路径 2：Chrome / Safari / Edge / Arc / Electron WebView 的 AXSelectedTextMarkerRange + AXBoundsForTextMarkerRange
        var current: AXUIElement = element
        for _ in 0..<4 {
            var markerRangeVal: AnyObject?
            if AXUIElementCopyAttributeValue(current, "AXSelectedTextMarkerRange" as CFString, &markerRangeVal) == .success,
               let markerRange = markerRangeVal {
                var boundsVal: AnyObject?
                if AXUIElementCopyParameterizedAttributeValue(
                    current,
                    "AXBoundsForTextMarkerRange" as CFString,
                    markerRange,
                    &boundsVal
                ) == .success,
                   let rect = extractCGRect(from: boundsVal) {
                    return rect
                }
            }
            
            var parentVal: AnyObject?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentVal) == .success,
                  let parent = parentVal,
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                break
            }
            current = parent as! AXUIElement
        }
        
        return nil
    }
    
    private static func extractCGRect(from value: AnyObject?) -> CGRect? {
        guard let val = value, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        let axBounds = val as! AXValue
        guard AXValueGetType(axBounds) == .cgRect else { return nil }
        var cgRect = CGRect.zero
        guard AXValueGetValue(axBounds, .cgRect, &cgRect) else { return nil }
        guard cgRect.origin.x.isFinite, cgRect.origin.y.isFinite,
              cgRect.width.isFinite, cgRect.height.isFinite,
              cgRect.width >= 2, cgRect.height >= 4 else {
            return nil
        }
        return cgRect
    }
    
    // MARK: - 2. 三级零剪贴板精准替换执行引擎
    
    /// 将译文精准替换覆盖到原输入框选区（策略 1: AX SelectedText → 策略 2: AX Value UTF-16 区间替换 → 策略 3: CGEvent Unicode 键入）
    @MainActor
    static func replace(context: SelectionSourceContext, with replacementText: String) async -> InputReplaceResult {
        guard !context.app.isTerminated else {
            return .appNotRunning
        }
        
        let finalText = preserveSurroundingWhitespace(originalRaw: context.rawSelectedText, replacement: replacementText)
        
        // 1. 将焦点平稳归还给来源应用，等待其成为前台应用（最多 320ms）
        context.app.activate(options: [])
        let activated = await waitUntilFrontmost(pid: context.app.processIdentifier, timeoutMs: 320)
        // 给目标窗口极短时间恢复选区焦点态
        try? await Task.sleep(nanoseconds: activated ? 55_000_000 : 80_000_000)
        
        // 解析当前最佳目标元素（优先原句柄，同时备选来源应用当前的 focusedElement）
        let targetCandidates = candidateElements(for: context)
        
        // 策略 1：AX kAXSelectedTextAttribute 直接原子写入（原生 AppKit / SwiftUI / Xcode / Notes / Safari 秒级精准）
        for el in targetCandidates {
            if tryReplaceViaAXSelectedText(element: el, context: context, replacement: finalText) {
                return .success
            }
        }
        
        // 策略 2：AX kAXValueAttribute UTF-16 精确区间替换 + 重置光标到译文末尾（无需依赖活跃选区高亮）
        for el in targetCandidates {
            if tryReplaceViaAXValueRange(element: el, context: context, replacement: finalText) {
                return .success
            }
        }
        
        // 策略 3：零剪贴板 CGEventKeyboardSetUnicodeString 安全键入（兼容 Chrome / Electron / 微信 / 飞书等富文本输入框）
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == context.app.processIdentifier {
            let hasVerifiedSelection = targetCandidates.contains { hasMatchingSelection(in: $0, context: context) }
            if hasVerifiedSelection {
                postUnicodeStringViaCGEvent(finalText)
                return .success
            }
            
            // 尝试先通过 AX 恢复选区，再执行 Unicode 键入
            if let range = context.selectedRange {
                for el in targetCandidates {
                    if restoreSelectionIfTextMatches(in: el, range: range, expectedRaw: context.rawSelectedText) {
                        try? await Task.sleep(nanoseconds: 25_000_000)
                        postUnicodeStringViaCGEvent(finalText)
                        return .success
                    }
                }
            }
        }
        
        return .focusLostOrUnsupported("原输入框已失焦或不支持直接写回，可点击「复制译文」手动粘贴")
    }
    
    // MARK: - 辅助方法
    
    private static func preserveSurroundingWhitespace(originalRaw: String, replacement: String) -> String {
        let trimmedReplacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedReplacement.isEmpty else { return replacement }
        
        var leading = ""
        for ch in originalRaw {
            if ch == " " || ch == "\t" {
                leading.append(ch)
            } else {
                break
            }
        }
        
        var trailing = ""
        for ch in originalRaw.reversed() {
            if ch == " " || ch == "\t" {
                trailing.insert(ch, at: trailing.startIndex)
            } else {
                break
            }
        }
        
        return leading + trimmedReplacement + trailing
    }
    
    @MainActor
    private static func waitUntilFrontmost(pid: pid_t, timeoutMs: Int) async -> Bool {
        let stepMs = 25
        let steps = max(1, timeoutMs / stepMs)
        for _ in 0..<steps {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                return true
            }
            try? await Task.sleep(nanoseconds: UInt64(stepMs) * 1_000_000)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    
    private static func candidateElements(for context: SelectionSourceContext) -> [AXUIElement] {
        var list: [AXUIElement] = [context.element]
        let appEl = AXUIElementCreateApplication(context.app.processIdentifier)
        var focusedVal: AnyObject?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedVal) == .success,
           let focused = focusedVal,
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let focusedEl = focused as! AXUIElement
            if !CFEqual(focusedEl, context.element) {
                list.append(focusedEl)
            }
        }
        return list
    }
    
    private static func readStringAttribute(_ attr: CFString, from element: AXUIElement) -> String? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attr, &val) == .success else { return nil }
        return val as? String
    }
    
    private static func textMatches(_ candidate: String?, context: SelectionSourceContext) -> Bool {
        guard let cand = candidate, !cand.isEmpty else { return false }
        if cand == context.rawSelectedText { return true }
        return cand.trimmingCharacters(in: .whitespacesAndNewlines) == context.trimmedText
    }
    
    private static func hasMatchingSelection(in element: AXUIElement, context: SelectionSourceContext) -> Bool {
        if let sel = readStringAttribute(kAXSelectedTextAttribute as CFString, from: element),
           textMatches(sel, context: context) {
            return true
        }
        if let range = readSelectedRange(from: element), range.length > 0,
           let val = readStringAttribute(kAXValueAttribute as CFString, from: element) {
            let nsVal = val as NSString
            let nsRange = NSRange(location: range.location, length: range.length)
            if nsRange.location >= 0 && nsRange.location + nsRange.length <= nsVal.length {
                let sub = nsVal.substring(with: nsRange)
                if textMatches(sub, context: context) {
                    return true
                }
            }
        }
        return false
    }
    
    private static func restoreSelectionIfTextMatches(in element: AXUIElement, range: CFRange, expectedRaw: String) -> Bool {
        guard range.length > 0,
              let val = readStringAttribute(kAXValueAttribute as CFString, from: element) else {
            return false
        }
        let nsVal = val as NSString
        let nsRange = NSRange(location: range.location, length: range.length)
        guard nsRange.location >= 0 && nsRange.location + nsRange.length <= nsVal.length else {
            return false
        }
        let sub = nsVal.substring(with: nsRange)
        guard sub == expectedRaw || sub.trimmingCharacters(in: .whitespacesAndNewlines) == expectedRaw.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        var mutableRange = range
        guard let axRange = AXValueCreate(.cfRange, &mutableRange) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange) == .success
    }
    
    /// 策略 1：直接写 kAXSelectedTextAttribute
    private static func tryReplaceViaAXSelectedText(element: AXUIElement, context: SelectionSourceContext, replacement: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            return false
        }
        
        // 若选区因短暂切窗而丢失，尝试先校验并恢复原选区
        if !hasMatchingSelection(in: element, context: context) {
            guard let savedRange = context.selectedRange,
                  restoreSelectionIfTextMatches(in: element, range: savedRange, expectedRaw: context.rawSelectedText) else {
                return false
            }
        }
        
        let valueBefore = readStringAttribute(kAXValueAttribute as CFString, from: element)
        let status = AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, replacement as CFTypeRef)
        guard status == .success else { return false }
        
        // 回读校验，防止某些 Electron 控件假返回 .success 但实际未修改内容
        if let valueAfter = readStringAttribute(kAXValueAttribute as CFString, from: element) {
            if valueAfter != valueBefore || replacement == context.rawSelectedText {
                return true
            }
            return false
        }
        let selectedAfter = readStringAttribute(kAXSelectedTextAttribute as CFString, from: element)
        return selectedAfter != context.rawSelectedText || replacement == context.rawSelectedText
    }
    
    /// 策略 2：通过 kAXValueAttribute 执行 UTF-16 精确区间替换
    private static func tryReplaceViaAXValueRange(element: AXUIElement, context: SelectionSourceContext, replacement: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            return false
        }
        
        guard let currentVal = readStringAttribute(kAXValueAttribute as CFString, from: element) else {
            return false
        }
        let nsVal = currentVal as NSString
        
        // 定位最可靠的替换区间
        var targetRange: NSRange? = nil
        if let activeRange = readSelectedRange(from: element), activeRange.length > 0 {
            let nr = NSRange(location: activeRange.location, length: activeRange.length)
            if nr.location >= 0 && nr.location + nr.length <= nsVal.length {
                let sub = nsVal.substring(with: nr)
                if textMatches(sub, context: context) {
                    targetRange = nr
                }
            }
        }
        if targetRange == nil, let savedRange = context.selectedRange, savedRange.length > 0 {
            let nr = NSRange(location: savedRange.location, length: savedRange.length)
            if nr.location >= 0 && nr.location + nr.length <= nsVal.length {
                let sub = nsVal.substring(with: nr)
                if textMatches(sub, context: context) {
                    targetRange = nr
                }
            }
        }
        // 兜底：若整个输入框的全部文本正好就是原选中文本
        if targetRange == nil && textMatches(currentVal, context: context) {
            targetRange = NSRange(location: 0, length: nsVal.length)
        }
        
        guard let matchRange = targetRange else { return false }
        
        let newValue = nsVal.replacingCharacters(in: matchRange, with: replacement)
        let status = AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, newValue as CFTypeRef)
        guard status == .success else { return false }
        
        // 将光标精准定位到替换后译文的末尾
        var caretRange = CFRange(location: matchRange.location + (replacement as NSString).length, length: 0)
        if let axCaret = AXValueCreate(.cfRange, &caretRange) {
            _ = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axCaret)
        }
        
        if let verified = readStringAttribute(kAXValueAttribute as CFString, from: element) {
            return verified == newValue
        }
        return true
    }
    
    /// 策略 3：零剪贴板 CGEventKeyboardSetUnicodeString 分块安全键入（支持任意中英文/Emoji，换行使用 Shift+Return 防止聊天框误发送）
    private static func postUnicodeStringViaCGEvent(_ text: String) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        
        for (lineIndex, line) in lines.enumerated() {
            let utf16Units = Array(line.utf16)
            var idx = 0
            let chunkSize = 16
            while idx < utf16Units.count {
                let end = min(idx + chunkSize, utf16Units.count)
                var slice = Array(utf16Units[idx..<end])
                
                // 使用非字母虚拟键码 0xFFFF 承载 Unicode 字符串，避免中文拼音输入法误将 kVK_ANSI_A (0) 拦截入组字框
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 0xFFFF, keyDown: true),
                   let up = CGEvent(keyboardEventSource: source, virtualKey: 0xFFFF, keyDown: false) {
                    down.flags = []
                    up.flags = []
                    down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
                
                idx = end
                if idx < utf16Units.count {
                    usleep(2_000)
                }
            }
            
            // 多行译文中的换行使用 Shift+Return，避免在微信/Slack/网页聊天框里意外直接发出消息
            if lineIndex < lines.count - 1 {
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: true),
                   let up = CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: false) {
                    down.flags = .maskShift
                    up.flags = .maskShift
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                    usleep(3_000)
                }
            }
        }
    }
}

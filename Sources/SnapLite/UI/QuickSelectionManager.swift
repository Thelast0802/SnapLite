import Cocoa
import SwiftUI
import ApplicationServices

// MARK: - 划词快捷面板 (非激活式无边框浮动 Panel)

final class QuickSelectionPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 276, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isReleasedWhenClosed = false
    }
    
    override var canBecomeKey: Bool {
        return false
    }
    
    override var canBecomeMain: Bool {
        return false
    }
}

// MARK: - 划词快捷胶囊栏视图模型

@MainActor
final class QuickSelectionViewModel: ObservableObject {
    @Published var isCopied: Bool = false
    @Published var hoveredItem: String? = nil
}

// MARK: - 划词快捷胶囊栏视图 (纯白悬浮胶囊，舒适字重与无直角阴影)

struct QuickSelectionBarView: View {
    let text: String
    var onTranslate: () -> Void
    var onCopy: () -> Void
    var onAskAI: () -> Void
    var onClose: () -> Void
    
    @StateObject private var vm = QuickSelectionViewModel()
    
    var body: some View {
        HStack(spacing: 4) {
            // 1. 翻译
            Button(action: onTranslate) {
                HStack(spacing: 4) {
                    Image(systemName: "character.bubble.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                    Text("翻译")
                        .font(.system(size: 12, weight: .medium))
                        .tracking(0.15)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(vm.hoveredItem == "trans" ? SnapTheme.accent.opacity(0.12) : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .onHover { h in vm.hoveredItem = h ? "trans" : nil }
            
            Divider()
                .frame(height: 12)
                .opacity(0.35)
            
            // 2. 复制 (严格遵循红线 1：仅当用户主动点击此处时才执行剪贴板写入)
            Button(action: {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
                    vm.isCopied = true
                }
                onCopy()
            }) {
                HStack(spacing: 4) {
                    Image(systemName: vm.isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(vm.isCopied ? SnapTheme.successGreen : .primary.opacity(0.75))
                    Text(vm.isCopied ? "✓ 已复制" : "复制")
                        .font(.system(size: 12, weight: .medium))
                        .tracking(0.15)
                        .foregroundColor(vm.isCopied ? SnapTheme.successGreen : .primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(vm.hoveredItem == "copy" ? SnapTheme.fclashInnerBg : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .onHover { h in vm.hoveredItem = h ? "copy" : nil }
            
            Divider()
                .frame(height: 12)
                .opacity(0.35)
            
            // 3. 问 AI
            Button(action: onAskAI) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(SnapTheme.aiPurple)
                    Text("问 AI")
                        .font(.system(size: 12, weight: .medium))
                        .tracking(0.15)
                        .foregroundColor(SnapTheme.aiPurple)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(vm.hoveredItem == "ai" ? SnapTheme.aiPurple.opacity(0.12) : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .onHover { h in vm.hoveredItem = h ? "ai" : nil }
            
            // 4. 手动退场按钮 ✕
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .background(
                        Circle()
                            .fill(vm.hoveredItem == "close" ? SnapTheme.fclashInnerBg : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .onHover { h in vm.hoveredItem = h ? "close" : nil }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(
            Capsule(style: .continuous)
                .fill(SnapTheme.fclashCardBg)
                .shadow(color: Color.black.opacity(0.14), radius: 6, x: 0, y: 3)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .padding(8)
    }
}

// MARK: - 划词未授权引导小胶囊视图

struct QuickSelectionPermissionPromptView: View {
    var onAuthorize: () -> Void
    var onClose: () -> Void
    
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(SnapTheme.warningOrange)
            
            Text("划词需辅助功能权限")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.primary)
            
            Button(action: onAuthorize) {
                Text("去授权")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(SnapTheme.accent)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(3)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(
            Capsule(style: .continuous)
                .fill(SnapTheme.fclashCardBg)
                .shadow(color: Color.black.opacity(0.14), radius: 6, x: 0, y: 3)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(SnapTheme.warningOrange.opacity(0.35), lineWidth: 1)
        )
        .padding(8)
    }
}

// MARK: - 全局划词管理器 (100% 只读 Accessibility API，零剪贴板触碰)

@MainActor
final class GlobalSelectionManager: ObservableObject {
    static let shared = GlobalSelectionManager()
    
    private var globalMouseUpMonitor: Any?
    private var localMouseUpMonitor: Any?
    private var globalMouseDownMonitor: Any?
    private var localMouseDownMonitor: Any?
    
    private var quickPanel: QuickSelectionPanel?
    private var currentSelectedText: String = ""
    private var currentSourceContext: SelectionSourceContext? = nil
    
    private var lastMouseDownLocation: NSPoint = .zero
    private var lastMouseDownTime: TimeInterval = 0
    private var lastPromptTime: TimeInterval = 0
    private var lastMouseDownHitRole: String = ""
    private var preClickSelectionText: String? = nil
    private var pendingInspectWorkItem: DispatchWorkItem?
    
    /// 明确属于媒体/按钮/控件的非文本 AX 角色（双击或轻划这类元素绝不应弹出划词栏）
    private static let hardNonTextRoles: Set<String> = [
        kAXImageRole as String,
        kAXButtonRole as String,
        kAXPopUpButtonRole as String,
        kAXMenuButtonRole as String,
        kAXCheckBoxRole as String,
        kAXRadioButtonRole as String,
        kAXDisclosureTriangleRole as String,
        kAXSliderRole as String,
        kAXScrollBarRole as String,
        kAXValueIndicatorRole as String,
        kAXIncrementorRole as String,
        kAXToolbarRole as String,
        kAXSplitterRole as String,
        kAXMenuItemRole as String,
        kAXMenuRole as String,
        kAXMenuBarItemRole as String,
        kAXBusyIndicatorRole as String,
        kAXProgressIndicatorRole as String,
        "AXTabButton",
        "AXDockItem",
        "AXGrowArea",
        "AXMatte",
        "AXRuler",
        "AXRulerMarker"
    ]
    
    /// 明确属于文本承载的 AX 角色（用于在宿主未暴露选区坐标时辅助确认双击目标为文字）
    private static let explicitTextRoles: Set<String> = [
        kAXStaticTextRole as String,
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField",
        "AXHeading"
    ]
    
    /// 浏览器/系统选区中常见的不可见占位符（例如 Chromium 选中 <img> 时会返回 U+FFFC 对象替换符）
    private static let invisibleSelectionScalars: Set<Unicode.Scalar> = [
        Unicode.Scalar(0xFFFC)!, // Object Replacement Character (<img> / inline attachment)
        Unicode.Scalar(0xFFFD)!, // Replacement Character
        Unicode.Scalar(0x200B)!, // Zero Width Space
        Unicode.Scalar(0x200C)!, // Zero Width Non-Joiner
        Unicode.Scalar(0x200D)!, // Zero Width Joiner
        Unicode.Scalar(0x2060)!, // Word Joiner
        Unicode.Scalar(0xFEFF)!, // BOM / Zero Width No-Break Space
        Unicode.Scalar(0x00AD)!  // Soft Hyphen
    ]
    
    private init() {}
    
    func setup() {
        tearDownMonitors()
        
        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.handleMouseUp(event)
        }
        localMouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.handleMouseUp(event)
            return event
        }
        
        globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            self?.handleMouseDown(event)
        }
        localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            self?.handleMouseDown(event)
            return event
        }
    }
    
    private var hasInstalledMonitors: Bool {
        globalMouseUpMonitor != nil
            && localMouseUpMonitor != nil
            && globalMouseDownMonitor != nil
            && localMouseDownMonitor != nil
    }
    
    func refreshMonitorsIfTrusted(force: Bool = false) {
        guard force || !hasInstalledMonitors else { return }
        if AccessibilityManager.isAccessibilityTrusted() {
            setup()
        }
    }
    
    private func tearDownMonitors() {
        pendingInspectWorkItem?.cancel()
        pendingInspectWorkItem = nil
        if let m = globalMouseUpMonitor { NSEvent.removeMonitor(m); globalMouseUpMonitor = nil }
        if let m = localMouseUpMonitor { NSEvent.removeMonitor(m); localMouseUpMonitor = nil }
        if let m = globalMouseDownMonitor { NSEvent.removeMonitor(m); globalMouseDownMonitor = nil }
        if let m = localMouseDownMonitor { NSEvent.removeMonitor(m); localMouseDownMonitor = nil }
    }
    
    /// 已知会与本应用主线程产生同步 XPC 死锁的系统远程面板/沙盒服务标识
    private static let blockedAXBundleIds: Set<String> = [
        "com.apple.appkit.xpc.openAndSavePanelService",
        "com.apple.appkit.xpc.openAndSavePanelService.arm64",
        "com.apple.security.pboxd"
    ]
    
    /// 立即取消任何尚未执行的延迟划词检测并清空点击快照（供截屏/保存面板拉起前调用）
    func cancelPendingInspection() {
        pendingInspectWorkItem?.cancel()
        pendingInspectWorkItem = nil
        lastMouseDownHitRole = ""
        preClickSelectionText = nil
    }
    
    /// 统一安全护栏：当本应用正在截屏、弹出保存面板、处于前台激活态或存在模态窗口时，
    /// 绝对禁止在主线程执行任何同步 AXUIElement 调用，彻底杜绝 SnapLite 主线程 ⇄ openAndSavePanelService / 自身 NSApplicationAccessibility 的 AB-BA 死锁。
    private func shouldSuppressAXInspection() -> Bool {
        if let app = AppDelegate.shared, app.isCapturing || app.isPresentingSavePanel {
            return true
        }
        if NSApp.isActive || NSApp.modalWindow != nil {
            return true
        }
        return false
    }
    
    /// 校验目标前台应用是否为安全的外部应用（排除本进程及无常规 bundleId / 远程面板 XPC 服务）
    private func isSafeExternalApp(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        guard let bundleId = app.bundleIdentifier, !bundleId.isEmpty else {
            return false
        }
        if bundleId == Bundle.main.bundleIdentifier {
            return false
        }
        if Self.blockedAXBundleIds.contains(bundleId)
            || bundleId.hasPrefix("com.apple.appkit.xpc.") {
            return false
        }
        return true
    }
    
    /// 校验命中的 AX 元素所属进程：若属于本进程、无常规 bundleId 或 openAndSavePanelService 等 XPC 进程，一律禁止读取其 AX 属性
    private func isSafeExternalAXElement(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else {
            return false
        }
        if pid == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        guard let runningApp = NSRunningApplication(processIdentifier: pid),
              let bundleId = runningApp.bundleIdentifier,
              !bundleId.isEmpty else {
            return false
        }
        if bundleId == Bundle.main.bundleIdentifier {
            return false
        }
        if Self.blockedAXBundleIds.contains(bundleId)
            || bundleId.hasPrefix("com.apple.appkit.xpc.") {
            return false
        }
        return true
    }
    
    private func handleMouseDown(_ event: NSEvent) {
        // 新的点击开始时立刻取消上一次尚未执行的延迟检测，避免快速连续翻图/连点堆积触发
        pendingInspectWorkItem?.cancel()
        pendingInspectWorkItem = nil
        
        let mouseLoc = NSEvent.mouseLocation
        lastMouseDownLocation = mouseLoc
        lastMouseDownTime = ProcessInfo.processInfo.systemUptime
        
        if let panel = quickPanel, panel.isVisible, !panel.frame.contains(mouseLoc) {
            hide()
        }
        
        // 最高优先级死锁防线：本应用截屏、保存面板、自身激活或模态窗口期间绝不发起任何同步 AX 调用
        if shouldSuppressAXInspection() {
            lastMouseDownHitRole = ""
            preClickSelectionText = nil
            return
        }
        
        guard AIConfig.shared.isQuickSelectionEnabled,
              AccessibilityManager.isAccessibilityTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication,
              isSafeExternalApp(frontApp),
              !AIConfig.shared.isAppExcluded(bundleId: frontApp.bundleIdentifier) else {
            lastMouseDownHitRole = ""
            if event.clickCount <= 1 {
                preClickSelectionText = nil
            }
            return
        }
        
        // 记录按下位置命中的 AX 元素角色，用于区分「点在图片/按钮上」还是「点在文字上」
        if let hitEl = hitTestElement(at: mouseLoc) {
            lastMouseDownHitRole = axRole(of: hitEl)
        } else {
            lastMouseDownHitRole = ""
        }
        
        // 在一次新的点击序列（clickCount == 1）开始前，快照当前页面是否已存在残留旧选区
        if event.clickCount <= 1 {
            preClickSelectionText = readQuickFocusedSelectionText(for: frontApp)
        }
    }
    
    private func handleMouseUp(_ event: NSEvent) {
        // 最高优先级死锁防线：本应用截屏、保存面板、自身激活或模态窗口期间立即清理状态并退出
        if shouldSuppressAXInspection() {
            cancelPendingInspection()
            return
        }
        
        guard AIConfig.shared.isQuickSelectionEnabled else { return }
        
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              isSafeExternalApp(frontApp),
              !AIConfig.shared.isAppExcluded(bundleId: frontApp.bundleIdentifier) else {
            cancelPendingInspection()
            return
        }
        
        let mouseUpLocation = NSEvent.mouseLocation
        let dist = hypot(mouseUpLocation.x - lastMouseDownLocation.x, mouseUpLocation.y - lastMouseDownLocation.y)
        let isDrag = dist > 8.0
        let clickCount = event.clickCount
        // 仅允许双击（选词）和三击（选段）；4 连击及以上一律视为快速翻页/连点操作，直接忽略
        let isMultiClick = !isDrag && clickCount >= 2 && clickCount <= 3
        
        if !isDrag {
            guard isMultiClick && AIConfig.shared.isQuickSelectionMultiClickEnabled else {
                return
            }
        }
        
        if !AccessibilityManager.isAccessibilityTrusted() {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastPromptTime > 3.0 {
                lastPromptTime = now
                showPermissionPrompt(at: mouseUpLocation)
            }
            return
        }
        
        let mouseDownLocation = lastMouseDownLocation
        let downRole = lastMouseDownHitRole
        let preClickText = preClickSelectionText
        let isIBeamCursor = isCurrentSystemCursorTextual()
        
        pendingInspectWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.inspectSelection(
                mouseDown: mouseDownLocation,
                mouseUp: mouseUpLocation,
                isDrag: isDrag,
                clickCount: clickCount,
                mouseDownHitRole: downRole,
                preClickSelectionText: preClickText,
                wasIBeamCursor: isIBeamCursor
            )
        }
        pendingInspectWorkItem = workItem
        // 多击稍多等待 30ms：既留给浏览器更新选区，也方便用户快速连续翻图时下一次 mouseDown 及时取消本次检测
        let delay: TimeInterval = isDrag ? 0.08 : 0.11
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }
    
    /// 根据鼠标起止点构造估算的文字选区矩形（单行/双击自动补足行高与宽度）
    private func estimatedMouseSelectionRect(down: NSPoint, up: NSPoint) -> CGRect {
        let rawMinX = min(down.x, up.x)
        let rawMaxX = max(down.x, up.x)
        let rawMinY = min(down.y, up.y)
        let rawMaxY = max(down.y, up.y)
        
        let rawW = rawMaxX - rawMinX
        let rawH = rawMaxY - rawMinY
        
        let width = max(rawW, 32)
        let height = max(rawH, 24)
        let x = rawW < 32 ? ((rawMinX + rawMaxX) / 2 - width / 2) : rawMinX
        let y = rawH < 24 ? ((rawMinY + rawMaxY) / 2 - height / 2) : rawMinY
        return CGRect(x: x, y: y, width: width, height: height)
    }
    
    /// 过滤对象替换符（<img> 选中产生的 U+FFFC）及零宽字符，避免图片节点被误判为有效文字
    private func sanitizeSelectedText(_ raw: String) -> String? {
        var filteredScalars = String.UnicodeScalarView()
        filteredScalars.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            if Self.invisibleSelectionScalars.contains(scalar) {
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar)
                && scalar != "\n" && scalar != "\r" && scalar != "\t" {
                continue
            }
            filteredScalars.append(scalar)
        }
        let cleaned = String(filteredScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
    
    private func containsMeaningfulWordCharacter(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }
    
    private func isCurrentSystemCursorTextual() -> Bool {
        guard let current = NSCursor.currentSystem else { return false }
        if current == NSCursor.iBeam || current == NSCursor.iBeamCursorForVerticalLayout {
            return true
        }
        return current.image.tiffRepresentation == NSCursor.iBeam.image.tiffRepresentation
    }
    
    private func hitTestElement(at mouseLoc: NSPoint) -> AXUIElement? {
        guard !shouldSuppressAXInspection() else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 1080
        let cgPoint = CGPoint(x: mouseLoc.x, y: primaryHeight - mouseLoc.y)
        let systemWide = AXUIElementCreateSystemWide()
        var elementAtPos: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(cgPoint.x), Float(cgPoint.y), &elementAtPos) == .success,
           let el = elementAtPos,
           isSafeExternalAXElement(el) {
            return el
        }
        return nil
    }
    
    private func axRole(of element: AXUIElement) -> String {
        guard !shouldSuppressAXInspection(), isSafeExternalAXElement(element) else { return "" }
        var roleVal: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleVal) == .success,
           let role = roleVal as? String {
            return role
        }
        return ""
    }
    
    /// 判断某个元素（或其直接子元素）是否实际命中了非文本媒体/按钮控件（如网页图片查看器）
    private func isNonTextControlRole(_ role: String) -> Bool {
        Self.hardNonTextRoles.contains(role)
    }
    
    private func readQuickFocusedSelectionText(for frontApp: NSRunningApplication) -> String? {
        guard !shouldSuppressAXInspection(), isSafeExternalApp(frontApp) else { return nil }
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        var focusedElement: AnyObject?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement) == .success,
           let element = focusedElement {
            let axEl = element as! AXUIElement
            guard isSafeExternalAXElement(axEl) else { return nil }
            if let raw = extractRawText(from: axEl), let sanitized = sanitizeSelectedText(raw) {
                return sanitized
            }
        }
        return nil
    }
    
    private func inspectSelection(
        mouseDown: NSPoint,
        mouseUp: NSPoint,
        isDrag: Bool,
        clickCount: Int,
        mouseDownHitRole: String,
        preClickSelectionText: String?,
        wasIBeamCursor: Bool
    ) {
        guard !shouldSuppressAXInspection() else { return }
        let upElement = hitTestElement(at: mouseUp)
        let upRole = upElement.map { axRole(of: $0) } ?? ""
        
        // 防线 1：双击 / 三击时，如果光标位于图片（AXImage）、按钮（AXButton）等非文本元素上，直接拦截
        if !isDrag {
            if isNonTextControlRole(upRole) || isNonTextControlRole(mouseDownHitRole) {
                return
            }
        } else {
            // 即便是轻度手抖形成的拖拽（例如快速连点翻图时手指移动了 >8pt），起止都在图片/按钮/滚动条上也直接拦截
            if isNonTextControlRole(upRole) && isNonTextControlRole(mouseDownHitRole) {
                return
            }
        }
        
        fetchSelectedContext(at: mouseUp, hitElement: upElement) { [weak self] result in
            guard let self = self, let fetched = result else { return }
            let ctx = fetched.context
            guard let trimmed = self.sanitizeSelectedText(ctx.rawSelectedText),
                  trimmed.count >= 1 && trimmed.count <= 30000 else {
                return
            }
            
            // 防线 2：多击模式下，禁止包含图片/附件占位符（U+FFFC），且必须包含有效字母/数字/汉字
            if !isDrag {
                if ctx.rawSelectedText.unicodeScalars.contains(Unicode.Scalar(0xFFFC)!) {
                    return
                }
                if !self.containsMeaningfulWordCharacter(trimmed) {
                    return
                }
            }
            
            let mouseRect = self.estimatedMouseSelectionRect(down: mouseDown, up: mouseUp)
            let maxDist: CGFloat = isDrag ? 140 : 52
            
            // 优先使用实际提供选区的原始 AX 元素解析坐标（确保浏览器 AXWebArea 的 TextMarkerRange 命中）
            var boundsResult = InputTextReplacer.resolveSelectedTextScreenBounds(
                from: fetched.selectionElement,
                range: ctx.selectedRange,
                nearMouseRect: mouseRect,
                maxDistance: maxDist
            )
            if case .unavailable = boundsResult, !CFEqual(fetched.selectionElement, ctx.element) {
                boundsResult = InputTextReplacer.resolveSelectedTextScreenBounds(
                    from: ctx.element,
                    range: ctx.selectedRange,
                    nearMouseRect: mouseRect,
                    maxDistance: maxDist
                )
            }
            
            let anchorRect: CGRect
            switch boundsResult {
            case .matched(let rect):
                // 双击单个词时若选区高度异常巨大却只有寥寥数字，通常是连带选中了图片容器而非正文
                if !isDrag && clickCount == 2 && rect.height > 180 && trimmed.count < 40 {
                    return
                }
                // 若此次多击完全没有改变页面之前的残留旧选区，且光标并没有真正落在该选区矩形内，视为残留误触
                if !isDrag, let pre = preClickSelectionText, pre == trimmed,
                   !rect.insetBy(dx: -24, dy: -20).contains(mouseUp) {
                    return
                }
                anchorRect = rect
                
            case .farFromMouse:
                // 防线 3：宿主明确返回了真实文字选区坐标，且远离当前鼠标操作位置（例如页面他处旧选区或图外误选），坚决拦截！
                return
                
            case .unavailable:
                // 防线 4：当宿主未暴露选区坐标时，多击模式必须满足更严格的合法性校验
                if !isDrag {
                    // (a) 若与点击前残留旧选区完全一致，无法证明是本次点击产生的选词 -> 拦截
                    if let pre = preClickSelectionText, pre == trimmed {
                        return
                    }
                    // (b) 光标既不在明确文本元素上，又不是 I-Beam 文本光标（例如网页相册的透明翻页 div 遮罩 + 箭头/手型光标）-> 拦截
                    let hitIsText = Self.explicitTextRoles.contains(upRole)
                        || Self.explicitTextRoles.contains(mouseDownHitRole)
                    if !hitIsText && !wasIBeamCursor {
                        return
                    }
                }
                anchorRect = mouseRect
            }
            
            self.currentSelectedText = trimmed
            self.currentSourceContext = ctx
            self.show(anchorRect: anchorRect, text: trimmed, sourceContext: ctx)
        }
    }
    
    private struct FetchedSelection {
        let context: SelectionSourceContext
        let selectionElement: AXUIElement
    }
    
    private func fetchSelectedContext(
        at mouseLoc: NSPoint,
        hitElement: AXUIElement?,
        completion: @escaping (FetchedSelection?) -> Void
    ) {
        guard !shouldSuppressAXInspection() else {
            completion(nil)
            return
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              isSafeExternalApp(frontApp),
              !AIConfig.shared.isAppExcluded(bundleId: frontApp.bundleIdentifier) else {
            completion(nil)
            return
        }
        
        let fetched = getSelectedContextViaAX(at: mouseLoc, hitElement: hitElement)
        completion(fetched)
    }
    
    private func extractRawText(from element: AXUIElement) -> String? {
        guard !shouldSuppressAXInspection(), isSafeExternalAXElement(element) else { return nil }
        var selectedTextValue: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedTextValue) == .success,
           let str = selectedTextValue as? String {
            if sanitizeSelectedText(str) != nil { return str }
        }
        
        var rangeValue: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
           let range = rangeValue {
            var textInRange: AnyObject?
            if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, range, &textInRange) == .success,
               let str = textInRange as? String {
                if sanitizeSelectedText(str) != nil { return str }
            }
        }
        
        return nil
    }
    
    private func buildSelectionContext(app: NSRunningApplication, element: AXUIElement, rawText: String) -> FetchedSelection {
        let resolved = InputTextReplacer.resolveEditableElement(from: element)
        let range = InputTextReplacer.readSelectedRange(from: resolved.element)
            ?? InputTextReplacer.readSelectedRange(from: element)
        let cleaned = sanitizeSelectedText(rawText) ?? rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let ctx = SelectionSourceContext(
            app: app,
            element: resolved.element,
            rawSelectedText: rawText,
            trimmedText: cleaned,
            selectedRange: range,
            isEditable: resolved.isEditable
        )
        return FetchedSelection(context: ctx, selectionElement: element)
    }
    
    private func getSelectedContextViaAX(at mouseLoc: NSPoint, hitElement: AXUIElement?) -> FetchedSelection? {
        guard !shouldSuppressAXInspection() else { return nil }
        guard AccessibilityManager.isAccessibilityTrusted() else { return nil }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              isSafeExternalApp(frontApp) else { return nil }
        
        let pid = frontApp.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        
        // 优先检查鼠标实际命中的元素及其父节点，减少读取到页面无关焦点旧选区的概率
        if let el = hitElement ?? hitTestElement(at: mouseLoc), isSafeExternalAXElement(el) {
            if let str = extractRawText(from: el) {
                return buildSelectionContext(app: frontApp, element: el, rawText: str)
            }
            var parentVal: AnyObject?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentVal) == .success,
               let parentEl = parentVal {
                let axParent = parentEl as! AXUIElement
                if isSafeExternalAXElement(axParent), let str = extractRawText(from: axParent) {
                    return buildSelectionContext(app: frontApp, element: axParent, rawText: str)
                }
            }
        }
        
        var focusedElement: AnyObject?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement) == .success,
           let element = focusedElement {
            let axEl = element as! AXUIElement
            if isSafeExternalAXElement(axEl), let str = extractRawText(from: axEl) {
                return buildSelectionContext(app: frontApp, element: axEl, rawText: str)
            }
        }
        
        var focusedWindow: AnyObject?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success,
           let win = focusedWindow {
            let axWin = win as! AXUIElement
            if isSafeExternalAXElement(axWin) {
                if let str = extractRawText(from: axWin) {
                    return buildSelectionContext(app: frontApp, element: axWin, rawText: str)
                }
                var winFocusedEl: AnyObject?
                if AXUIElementCopyAttributeValue(axWin, kAXFocusedUIElementAttribute as CFString, &winFocusedEl) == .success,
                   let el = winFocusedEl {
                    let axEl = el as! AXUIElement
                    if isSafeExternalAXElement(axEl), let str = extractRawText(from: axEl) {
                        return buildSelectionContext(app: frontApp, element: axEl, rawText: str)
                    }
                }
            }
        }
        
        if let str = extractRawText(from: appElement) {
            return buildSelectionContext(app: frontApp, element: appElement, rawText: str)
        }
        
        let systemWide = AXUIElementCreateSystemWide()
        var systemFocusedElement: AnyObject?
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &systemFocusedElement) == .success,
           let element = systemFocusedElement {
            let axEl = element as! AXUIElement
            if isSafeExternalAXElement(axEl), let str = extractRawText(from: axEl) {
                return buildSelectionContext(app: frontApp, element: axEl, rawText: str)
            }
        }
        
        return nil
    }
    
    func show(anchorRect: CGRect, text: String, sourceContext: SelectionSourceContext? = nil) {
        if quickPanel == nil {
            quickPanel = QuickSelectionPanel()
        }
        guard let panel = quickPanel else { return }
        
        let barView = QuickSelectionBarView(
            text: text,
            onTranslate: { [weak self] in
                self?.hide()
                AppDelegate.shared?.showTranslateHUD(text: text, sourceContext: sourceContext, near: anchorRect)
            },
            onCopy: { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                    self?.hide()
                }
            },
            onAskAI: { [weak self] in
                self?.hide()
                AppDelegate.shared?.showAskAIHUD(text: text, near: anchorRect)
            },
            onClose: { [weak self] in
                self?.hide()
            }
        )
        
        let hosting = TransparentHostingView(rootView: barView)
        hosting.sizingOptions = []
        panel.contentView = hosting
        
        let size = hosting.fittingSize
        let panelWidth = max(size.width, 264)
        let panelHeight: CGFloat = 52
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: panelWidth, height: panelHeight))
        
        let screen = FloatingHUDPanel.resolveTargetScreen(for: anchorRect)
        let screenFrame = screen.visibleFrame
        
        // 划词胶囊自带 8pt 外圈透明阴影边距：优先停靠在被选中文字正上方 6pt，空间不足则停靠正下方
        let capsuleShadowPad: CGFloat = 8
        let visualGap: CGFloat = 6
        var originX = anchorRect.midX - panelWidth / 2
        var originY = anchorRect.maxY + visualGap - capsuleShadowPad
        
        if originY + panelHeight > screenFrame.maxY - 6 {
            originY = anchorRect.minY - panelHeight - visualGap + capsuleShadowPad
        }
        if originY < screenFrame.minY + 6 {
            originY = screenFrame.minY + 6
        }
        if originX < screenFrame.minX + 6 {
            originX = screenFrame.minX + 6
        }
        if originX + panelWidth > screenFrame.maxX - 6 {
            originX = screenFrame.maxX - panelWidth - 6
        }
        
        panel.setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight), display: true, animate: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1.0
        }
    }
    
    private func showPermissionPrompt(at mouseLoc: NSPoint) {
        if quickPanel == nil {
            quickPanel = QuickSelectionPanel()
        }
        guard let panel = quickPanel else { return }
        
        let promptView = QuickSelectionPermissionPromptView(
            onAuthorize: { [weak self] in
                self?.hide()
                AccessibilityManager.resetAndRequestAccessibilityAccess()
                PermissionDragHUDPanel.shared.show(for: .accessibility)
            },
            onClose: { [weak self] in
                self?.hide()
            }
        )
        
        let hosting = TransparentHostingView(rootView: promptView)
        panel.contentView = hosting
        
        let size = hosting.fittingSize
        let panelWidth = max(size.width, 252)
        let panelHeight: CGFloat = 52
        
        let screen = FloatingHUDPanel.resolveTargetScreen(for: CGRect(origin: mouseLoc, size: .zero))
        let screenFrame = screen.visibleFrame
        
        var originX = mouseLoc.x - panelWidth / 2
        var originY = mouseLoc.y + 8
        if originY + panelHeight > screenFrame.maxY - 10 {
            originY = mouseLoc.y - panelHeight - 10
        }
        if originX < screenFrame.minX + 10 { originX = screenFrame.minX + 10 }
        if originX + panelWidth > screenFrame.maxX - 10 { originX = screenFrame.maxX - panelWidth - 10 }
        
        panel.setFrame(NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1.0
        }
    }
    
    func hide() {
        guard let panel = quickPanel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 0.0
        }, completionHandler: {
            panel.orderOut(nil)
        })
    }
}

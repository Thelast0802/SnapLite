import Cocoa
import SwiftUI
import ApplicationServices

// MARK: - Maccy 2.x 风格剪贴板历史无边框浮动面板

@MainActor
final class ClipboardHistoryPanel: NSPanel {
    
    nonisolated static let shadowPadding: CGFloat = 12
    nonisolated static let compactCardWidth: CGFloat = 368
    nonisolated static let previewPaneWidth: CGFloat = 292
    nonisolated static let maxPanelHeight: CGFloat = 516
    nonisolated static let previewMinPanelHeight: CGFloat = 468
    
    private let viewModel = ClipboardHistoryViewModel()
    private var hostingView: TransparentHostingView<ClipboardHistoryView>?
    private var previousFrontmostApp: NSRunningApplication?
    private var lastAnchorScreen: NSScreen?
    private var lastCloseTime: TimeInterval = 0
    
    private var outsideClickGlobalMonitor: Any?
    private var outsideClickLocalMonitor: Any?
    private var keyMonitor: Any?
    
    private struct PopupPlacementResult {
        let frame: CGRect
        let mode: ClipboardPopupPosition
        let anchorSource: String
        let mouseLocation: CGPoint
        let targetScreen: NSScreen
        let caretStatus: String
    }
    
    /// 当前是否刚刚通过点击外部关闭（防点击状态栏图标关闭后立刻又被图标回调重开的抖动）
    var justClosedByOutsideClick: Bool {
        ProcessInfo.processInfo.systemUptime - lastCloseTime < 0.18
    }
    
    init() {
        let initialWidth = ClipboardHistoryPanel.currentTotalWidth()
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: initialWidth, height: ClipboardHistoryPanel.maxPanelHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovableByWindowBackground = false
        self.isReleasedWhenClosed = false
        self.hidesOnDeactivate = false
        
        wireCallbacks()
    }
    
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    
    static func currentTotalWidth() -> CGFloat {
        let cardW = compactCardWidth + (ClipboardConfig.shared.showPreviewPane ? previewPaneWidth : 0)
        return cardW + shadowPadding * 2
    }
    
    /// 按当前记录条目数与预览区状态动态计算紧凑优雅的面板高度（条数较少时不留大块空白，对标 Maccy 紧凑视觉）
    static func preferredPanelHeight(for items: [ClipboardItem], showPreview: Bool) -> CGFloat {
        let chromeHeight: CGFloat = 46 + 118 + shadowPadding * 2 // 搜索栏 + 底部功能栏 + 阴影边距
        let listHeight: CGFloat
        if items.isEmpty {
            listHeight = 140
        } else {
            var sum: CGFloat = 14
            for item in items.prefix(12) {
                sum += (item.kind == .image ? 42 : 31)
            }
            let hasBothGroups = items.contains(where: { $0.isPinned }) && items.contains(where: { !$0.isPinned })
            if hasBothGroups { sum += 8 }
            listHeight = min(max(sum, 124), 328)
        }
        let natural = min(maxPanelHeight, chromeHeight + listHeight)
        return showPreview ? max(natural, previewMinPanelHeight) : natural
    }
    
    private func wireCallbacks() {
        viewModel.onSelectAndPaste = { [weak self] item, plainTextOnly, forceCopyOnly in
            guard let self = self else { return }
            let targetApp = self.previousFrontmostApp
            self.hidePanel()
            ClipboardManager.shared.selectAndPaste(
                item: item,
                plainTextOnly: plainTextOnly,
                forceCopyOnly: forceCopyOnly,
                targetApp: targetApp
            )
        }
        
        viewModel.onOpenOCR = { [weak self] item in
            guard let self = self,
                  item.kind == .image,
                  let cgImage = ClipboardStore.shared.loadFullCGImage(for: item) else { return }
            let anchorFrame = self.frame
            self.hidePanel()
            AppDelegate.shared?.openOCRFromClipboard(image: cgImage, near: anchorFrame)
        }
        
        viewModel.onOpenTranslate = { [weak self] item in
            guard let self = self else { return }
            let anchorFrame = self.frame
            if item.kind == .image, let cgImage = ClipboardStore.shared.loadFullCGImage(for: item) {
                self.hidePanel()
                AppDelegate.shared?.openTranslateFromClipboard(image: cgImage, near: anchorFrame)
            } else if item.kind == .text, let text = item.text, !text.isEmpty {
                self.hidePanel()
                AppDelegate.shared?.openTranslateFromClipboard(text: text, near: anchorFrame)
            }
        }
        
        viewModel.onOpenAskAI = { [weak self] item in
            guard let self = self else { return }
            let anchorFrame = self.frame
            if item.kind == .image, let cgImage = ClipboardStore.shared.loadFullCGImage(for: item) {
                self.hidePanel()
                AppDelegate.shared?.openAskAIFromClipboard(image: cgImage, near: anchorFrame)
            } else if item.kind == .text, let text = item.text, !text.isEmpty {
                self.hidePanel()
                AppDelegate.shared?.openAskAIFromClipboard(text: text, near: anchorFrame)
            }
        }
        
        viewModel.onStartCapture = { [weak self] in
            self?.hidePanel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                AppDelegate.shared?.startCapture()
            }
        }
        
        viewModel.onOpenMainSettings = { [weak self] in
            self?.hidePanel()
            AppDelegate.shared?.openSettingsHome()
        }
        
        viewModel.onOpenClipboardSettings = { [weak self] in
            self?.hidePanel()
            AppDelegate.shared?.openClipboardSettings()
        }
        
        viewModel.onTogglePreviewPane = { [weak self] _ in
            self?.updateFrameForPreviewToggle()
        }
        
        viewModel.onClose = { [weak self] in
            self?.hidePanel()
        }
    }
    
    // MARK: - 弹出与隐藏
    
    func showPanel(statusBarAnchorRect: CGRect? = nil, forceStatusBarAnchor: Bool = false) {
        // 记住呼出前的前台应用，供选中条目后无缝交还焦点自动粘贴
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            self.previousFrontmostApp = front
        }
        
        viewModel.resetForShow()
        
        let totalWidth = Self.currentTotalWidth()
        let totalHeight = Self.preferredPanelHeight(
            for: ClipboardManager.shared.items,
            showPreview: ClipboardConfig.shared.showPreviewPane
        )
        let panelSize = CGSize(width: totalWidth, height: totalHeight)
        
        // 复用同一个 TransparentHostingView 实例，避免每次呼出重建整棵 SwiftUI 视图树引发的首帧白闪/毛玻璃合成抖动
        let hosting: TransparentHostingView<ClipboardHistoryView>
        if let existing = self.hostingView, self.contentView === existing {
            hosting = existing
        } else {
            let created = TransparentHostingView(rootView: ClipboardHistoryView(vm: viewModel))
            created.sizingOptions = []
            self.hostingView = created
            self.contentView = created
            hosting = created
        }
        hosting.frame = NSRect(origin: .zero, size: panelSize)
        
        let placement = computePopupPlacement(
            panelSize: panelSize,
            statusBarAnchorRect: statusBarAnchorRect,
            forceStatusBarAnchor: forceStatusBarAnchor
        )
        
        // 先完成目标 frame 设置与离屏子树布局/预绘制，再一次性置前激活，消除首帧跳动与冗余窗口排序
        self.setFrame(placement.frame, display: false, animate: false)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        self.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        
        logPlacementDiagnostics(placement)
        startMonitors()
    }
    
    private func logPlacementDiagnostics(_ placement: PopupPlacementResult) {
        guard DiagnosticLogger.shared.isEnabledThreadSafe else { return }
        let screens = NSScreen.screens
        let screenIdx = screens.firstIndex(of: placement.targetScreen) ?? -1
        let screenName = placement.targetScreen.localizedName
        let vf = placement.targetScreen.visibleFrame
        let pf = placement.frame
        let maccyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "org.p0deje.Maccy").isEmpty
        
        let msg = String(
            format: "showPanel | mode=%@ anchor=%@ mouse=(%.1f,%.1f) screen=#%d(%@) visible=(%.1f,%.1f,%.1f,%.1f) panel=(%.1f,%.1f,%.1f,%.1f) caret=%@ maccyRunning=%@",
            placement.mode.rawValue,
            placement.anchorSource,
            placement.mouseLocation.x, placement.mouseLocation.y,
            screenIdx, screenName,
            vf.origin.x, vf.origin.y, vf.size.width, vf.size.height,
            pf.origin.x, pf.origin.y, pf.size.width, pf.size.height,
            placement.caretStatus,
            maccyRunning ? "true" : "false"
        )
        DiagnosticLogger.shared.log(msg, category: "Clipboard")
    }
    
    func hidePanel() {
        stopMonitors()
        lastCloseTime = ProcessInfo.processInfo.systemUptime
        if self.isVisible {
            self.orderOut(nil)
        }
    }
    
    /// 展开或折叠右侧预览区时，保持面板顶边固定，平滑调整宽高并自动防屏幕边缘溢出
    private func updateFrameForPreviewToggle() {
        guard self.isVisible else { return }
        let newWidth = Self.currentTotalWidth()
        let newHeight = Self.preferredPanelHeight(
            for: ClipboardManager.shared.items,
            showPreview: ClipboardConfig.shared.showPreviewPane
        )
        let screen = lastAnchorScreen ?? FloatingHUDPanel.resolveTargetScreen(for: self.frame)
        let sf = screen.visibleFrame
        let edgePad: CGFloat = 4
        
        var newX = self.frame.origin.x
        let maxX = max(sf.minX + edgePad, sf.maxX - newWidth - edgePad)
        if newX > maxX { newX = maxX }
        if newX < sf.minX + edgePad { newX = sf.minX + edgePad }
        
        // 保持顶边位置不变，向下自然伸展或收缩
        let currentTopY = self.frame.maxY
        var newY = currentTopY - newHeight
        let minY = sf.minY + edgePad
        let maxY = max(minY, sf.maxY - newHeight - edgePad)
        newY = min(max(newY, minY), maxY)
        
        let targetFrame = NSRect(x: newX, y: newY, width: newWidth, height: newHeight)
        if let hosting = self.contentView {
            hosting.frame = NSRect(origin: .zero, size: targetFrame.size)
        }
        self.setFrame(targetFrame, display: true, animate: false)
    }
    
    // MARK: - 精准多屏与光标/菜单栏定位计算（纯函数可单测）
    
    /// 获取 AppKit 主屏高度（优先取 frame.origin == .zero 的物理主屏，避免多屏拓扑变化偏移）
    static func primaryScreenHeight(from screenFrames: [CGRect]) -> CGFloat {
        if let primary = screenFrames.first(where: { $0.origin == .zero }) {
            return primary.height
        }
        return screenFrames.first?.height ?? 0
    }
    
    /// 解析坐标点所属显示器（精准支持负坐标扩展屏及边界贴边场景）
    static func resolveScreen(for point: CGPoint, in screens: [NSScreen]) -> NSScreen {
        if let exact = screens.first(where: { NSMouseInRect(point, $0.frame, false) || $0.frame.contains(point) }) {
            return exact
        }
        if let nearest = screens.min(by: { a, b in
            squaredDistance(from: point, to: a.frame) < squaredDistance(from: point, to: b.frame)
        }) {
            return nearest
        }
        return NSScreen.main ?? screens[0]
    }
    
    private static func squaredDistance(from pt: CGPoint, to rect: CGRect) -> CGFloat {
        let clampedX = min(max(pt.x, rect.minX), rect.maxX)
        let clampedY = min(max(pt.y, rect.minY), rect.maxY)
        let dx = pt.x - clampedX
        let dy = pt.y - clampedY
        return dx * dx + dy * dy
    }
    
    /// 校验并将 AX 返回的 CG 坐标光标矩形转换为 AppKit 坐标，严格限定在当前鼠标所在物理显示器内
    static func validatedCaretAppKitPoint(
        fromCG cgRect: CGRect,
        primaryHeight: CGFloat,
        constrainedTo mouseScreenFrame: CGRect
    ) -> (point: CGPoint?, status: String) {
        guard primaryHeight > 0 else { return (nil, "invalid_primary_height") }
        guard cgRect.origin.x.isFinite, cgRect.origin.y.isFinite,
              cgRect.size.width.isFinite, cgRect.size.height.isFinite else {
            return (nil, "invalid_nonfinite")
        }
        guard !(cgRect.origin.x == 0 && cgRect.origin.y == 0) else {
            return (nil, "invalid_zero_origin")
        }
        guard cgRect.size.height > 0, cgRect.size.height <= 200 else {
            return (nil, "invalid_height")
        }
        guard cgRect.size.width >= 0, cgRect.size.width <= 2000 else {
            return (nil, "invalid_width")
        }
        
        let pt = CGPoint(x: cgRect.origin.x, y: primaryHeight - (cgRect.origin.y + cgRect.size.height))
        guard mouseScreenFrame.contains(pt) else {
            return (nil, "off_mouse_screen")
        }
        return (pt, "ok")
    }
    
    /// 纯函数计算跟随鼠标指针 / 同屏输入光标时的面板全局坐标（计入 shadowPadding = 12，使可见卡片左上角干净贴靠指针右下方）
    static func computeCursorAnchoredFrame(
        anchorPoint: CGPoint,
        panelSize: CGSize,
        visibleFrame sf: CGRect,
        shadowPadding pad: CGFloat = shadowPadding,
        isCaret: Bool = false
    ) -> CGRect {
        let edgePad: CGFloat = 4
        let minX = sf.minX + edgePad
        let maxX = max(minX, sf.maxX - panelSize.width - edgePad)
        let minY = sf.minY + edgePad
        let maxY = max(minY, sf.maxY - panelSize.height - edgePad)
        
        // 可见圆角卡片距锚点留出舒适间隙，不遮挡鼠标指针热区
        let gapX: CGFloat = isCaret ? 4 : 10
        let gapY: CGFloat = isCaret ? 6 : 12
        
        // 可见卡片左上角 (cardLeft, cardTop) = (panelX + pad, panelY + panelH - pad)
        let rawX = anchorPoint.x + gapX - pad
        let x = min(max(rawX, minX), maxX)
        
        let rawYBelow = anchorPoint.y - gapY - panelSize.height + pad
        let y: CGFloat
        if rawYBelow >= minY {
            y = min(rawYBelow, maxY)
        } else {
            // 下方空间不足时翻转到指针/光标上方
            let aboveGap: CGFloat = isCaret ? 24 : gapY
            let rawYAbove = anchorPoint.y + aboveGap - pad
            y = min(max(rawYAbove, minY), maxY)
        }
        
        return CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
    }
    
    private func computePopupPlacement(
        panelSize: CGSize,
        statusBarAnchorRect: CGRect?,
        forceStatusBarAnchor: Bool
    ) -> PopupPlacementResult {
        let mode: ClipboardPopupPosition = forceStatusBarAnchor ? .statusBar : ClipboardConfig.shared.popupPosition
        let mouseLoc = NSEvent.mouseLocation
        let allScreens = NSScreen.screens
        let mouseScreen = Self.resolveScreen(for: mouseLoc, in: allScreens)
        let pad = Self.shadowPadding
        let edgePad: CGFloat = 4
        
        switch mode {
        case .statusBar:
            if let sbRect = statusBarAnchorRect {
                let screen = FloatingHUDPanel.resolveTargetScreen(for: sbRect)
                self.lastAnchorScreen = screen
                let sf = screen.visibleFrame
                let minX = sf.minX + edgePad
                let maxX = max(minX, sf.maxX - panelSize.width - edgePad)
                let minY = sf.minY + edgePad
                let maxY = max(minY, sf.maxY - panelSize.height - edgePad)
                
                // 视觉顶边贴紧菜单栏图标下方 4pt
                let x = min(max(sbRect.midX - panelSize.width / 2, minX), maxX)
                let y = min(max(sbRect.minY - panelSize.height + pad - 4, minY), maxY)
                return PopupPlacementResult(
                    frame: CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height),
                    mode: mode,
                    anchorSource: "statusBar",
                    mouseLocation: mouseLoc,
                    targetScreen: screen,
                    caretStatus: "skipped"
                )
            }
            // 无状态栏坐标时退回当前鼠标所在屏幕居中
            fallthrough
            
        case .center:
            self.lastAnchorScreen = mouseScreen
            let sf = mouseScreen.visibleFrame
            let x = sf.midX - panelSize.width / 2
            let y = sf.midY - panelSize.height / 2
            return PopupPlacementResult(
                frame: CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height),
                mode: mode,
                anchorSource: "center",
                mouseLocation: mouseLoc,
                targetScreen: mouseScreen,
                caretStatus: "skipped"
            )
            
        case .cursor:
            // 100% 以当前鼠标位置与鼠标所在显示器为准，彻底杜绝被其他屏幕的文本输入光标劫持
            self.lastAnchorScreen = mouseScreen
            let frame = Self.computeCursorAnchoredFrame(
                anchorPoint: mouseLoc,
                panelSize: panelSize,
                visibleFrame: mouseScreen.visibleFrame,
                shadowPadding: pad,
                isCaret: false
            )
            return PopupPlacementResult(
                frame: frame,
                mode: mode,
                anchorSource: "mouse",
                mouseLocation: mouseLoc,
                targetScreen: mouseScreen,
                caretStatus: "skipped_mouse_mode"
            )
            
        case .caret:
            // 优先贴近同屏文本输入光标；若不可用、坐标异常或不在鼠标所在屏，则回退到鼠标指针
            self.lastAnchorScreen = mouseScreen
            let caretResult = currentTextCaretScreenPoint(constrainedTo: mouseScreen)
            let anchorPoint = caretResult.point ?? mouseLoc
            let usingCaret = (caretResult.point != nil)
            let frame = Self.computeCursorAnchoredFrame(
                anchorPoint: anchorPoint,
                panelSize: panelSize,
                visibleFrame: mouseScreen.visibleFrame,
                shadowPadding: pad,
                isCaret: usingCaret
            )
            return PopupPlacementResult(
                frame: frame,
                mode: mode,
                anchorSource: usingCaret ? "caret" : "mouse",
                mouseLocation: mouseLoc,
                targetScreen: mouseScreen,
                caretStatus: caretResult.status
            )
        }
    }
    
    /// 尝试通过只读 AX API 读取当前前台应用文本输入光标的全局屏幕坐标（严格限定在鼠标所在屏，杜绝跨屏飞窗）
    private func currentTextCaretScreenPoint(constrainedTo mouseScreen: NSScreen) -> (point: CGPoint?, status: String) {
        guard AccessibilityManager.isAccessibilityTrusted() else {
            return (nil, "ax_untrusted")
        }
        let targetApp: NSRunningApplication?
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            targetApp = front
        } else {
            targetApp = previousFrontmostApp
        }
        guard let app = targetApp, !app.isTerminated else {
            return (nil, "no_front_app")
        }
        
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var focusedVal: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedVal) == .success,
              let focused = focusedVal,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return (nil, "no_focused_el")
        }
        let el = focused as! AXUIElement
        guard var range = InputTextReplacer.readSelectedRange(from: el) else {
            return (nil, "no_selected_range")
        }
        range.length = 0
        guard let axRange = AXValueCreate(.cfRange, &range) else {
            return (nil, "ax_range_failed")
        }
        
        var boundsVal: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(
            el,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            axRange,
            &boundsVal
        ) == .success,
              let bVal = boundsVal,
              CFGetTypeID(bVal) == AXValueGetTypeID() else {
            return (nil, "no_bounds")
        }
        let axBounds = bVal as! AXValue
        guard AXValueGetType(axBounds) == .cgRect else {
            return (nil, "not_cgrect")
        }
        var cgRect = CGRect.zero
        guard AXValueGetValue(axBounds, .cgRect, &cgRect) else {
            return (nil, "extract_failed")
        }
        
        let primaryHeight = Self.primaryScreenHeight(from: NSScreen.screens.map { $0.frame })
        return Self.validatedCaretAppKitPoint(
            fromCG: cgRect,
            primaryHeight: primaryHeight,
            constrainedTo: mouseScreen.frame
        )
    }
    
    // MARK: - 全键盘流与外部点击关闭监听
    
    private func startMonitors() {
        stopMonitors()
        
        outsideClickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isVisible else { return }
                let mouseLoc = NSEvent.mouseLocation
                if !self.frame.contains(mouseLoc) {
                    self.hidePanel()
                }
            }
        }
        
        outsideClickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, self.isVisible else { return event }
            if event.window == self || event.window?.parent == self {
                return event
            }
            let mouseLoc = NSEvent.mouseLocation
            if !self.frame.contains(mouseLoc) {
                self.hidePanel()
            }
            return event
        }
        
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.isVisible, self.isKeyWindow else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }
    
    private func stopMonitors() {
        if let m = outsideClickGlobalMonitor { NSEvent.removeMonitor(m); outsideClickGlobalMonitor = nil }
        if let m = outsideClickLocalMonitor { NSEvent.removeMonitor(m); outsideClickLocalMonitor = nil }
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }
    
    /// 全键盘导航处理（智能放行中文输入法 IME 组字态 hasMarkedText）
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // 若搜索框正处于中文/日文输入法选字组字状态，绝不拦截方向键和回车键！
        if let fieldEditor = self.firstResponder as? NSTextView, fieldEditor.hasMarkedText() {
            return false
        }
        
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        
        // ESC 关闭面板
        if event.keyCode == 53 && mods.isEmpty {
            hidePanel()
            return true
        }
        
        // 方向键上下选择
        if event.keyCode == 125 && mods.isEmpty { // Down
            viewModel.moveSelection(delta: 1)
            return true
        }
        if event.keyCode == 126 && mods.isEmpty { // Up
            viewModel.moveSelection(delta: -1)
            return true
        }
        
        // Tab 切换右侧详情预览面板
        if event.keyCode == 48 && mods.isEmpty {
            viewModel.togglePreview()
            return true
        }
        
        // Return / Enter：↵ 粘贴，⇧↵ 纯文本粘贴，⌥↵ 仅写入剪贴板
        if event.keyCode == 36 || event.keyCode == 76 {
            if mods.isEmpty {
                viewModel.triggerSelectedPaste(plainTextOnly: false, forceCopyOnly: false)
                return true
            } else if mods == .shift {
                viewModel.triggerSelectedPaste(plainTextOnly: true, forceCopyOnly: false)
                return true
            } else if mods == .option {
                viewModel.triggerSelectedPaste(plainTextOnly: false, forceCopyOnly: true)
                return true
            } else if mods == [.option, .shift] {
                viewModel.triggerSelectedPaste(plainTextOnly: true, forceCopyOnly: true)
                return true
            }
        }
        
        // ⌥P 置顶/取消置顶
        if event.keyCode == 35 && mods == .option {
            viewModel.togglePinSelected()
            return true
        }
        
        // ⌥⌫ 删除当前选中条目
        if event.keyCode == 51 && mods == .option {
            viewModel.deleteSelected()
            return true
        }
        
        // ⌥⇧⌘⌫ 清除全部未置顶历史
        if event.keyCode == 51 && mods == [.option, .shift, .command] {
            ClipboardManager.shared.clearUnpinnedHistory()
            viewModel.ensureValidSelection()
            return true
        }
        
        // ⌘, 打开剪贴板设置板块
        if event.keyCode == 43 && mods == .command {
            hidePanel()
            AppDelegate.shared?.openClipboardSettings()
            return true
        }
        
        // ⇧⌘1 ~ ⇧⌘9 或 ⌘1 ~ ⌘9 快速直选前 9 条
        let numberKeyMap: [UInt16: Int] = [
            18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9
        ]
        if let idx = numberKeyMap[event.keyCode] {
            if mods == [.shift, .command] || mods == .command {
                viewModel.triggerQuickIndex(idx, plainTextOnly: false)
                return true
            } else if mods == [.option, .command] {
                viewModel.triggerQuickIndex(idx, plainTextOnly: true)
                return true
            }
        }
        
        return false
    }
    
    override func close() {
        stopMonitors()
        hostingView = nil
        super.close()
    }
}

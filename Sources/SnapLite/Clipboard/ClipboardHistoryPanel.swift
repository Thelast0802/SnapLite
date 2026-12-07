import Cocoa
import SwiftUI
import ApplicationServices

// MARK: - Maccy 2.x 风格剪贴板历史无边框浮动面板

@MainActor
final class ClipboardHistoryPanel: NSPanel {
    
    static let shadowPadding: CGFloat = 12
    static let compactCardWidth: CGFloat = 368
    static let previewPaneWidth: CGFloat = 292
    static let maxPanelHeight: CGFloat = 516
    static let previewMinPanelHeight: CGFloat = 468
    
    private let viewModel = ClipboardHistoryViewModel()
    private var previousFrontmostApp: NSRunningApplication?
    private var lastAnchorScreen: NSScreen?
    private var lastCloseTime: TimeInterval = 0
    
    private var outsideClickGlobalMonitor: Any?
    private var outsideClickLocalMonitor: Any?
    private var keyMonitor: Any?
    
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
        
        let hostingView = TransparentHostingView(rootView: ClipboardHistoryView(vm: viewModel))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: panelSize)
        self.contentView = hostingView
        
        let targetFrame = computePopupFrame(
            panelSize: panelSize,
            statusBarAnchorRect: statusBarAnchorRect,
            forceStatusBarAnchor: forceStatusBarAnchor
        )
        
        self.setFrame(targetFrame, display: true, animate: false)
        self.invalidateShadow()
        self.makeKeyAndOrderFront(nil)
        self.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        
        startMonitors()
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
    
    // MARK: - 精准多屏与光标/菜单栏定位计算
    
    private func computePopupFrame(
        panelSize: CGSize,
        statusBarAnchorRect: CGRect?,
        forceStatusBarAnchor: Bool
    ) -> CGRect {
        let mode: ClipboardPopupPosition = forceStatusBarAnchor ? .statusBar : ClipboardConfig.shared.popupPosition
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
                return CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
            }
            // 无状态栏坐标时退回屏幕居中
            fallthrough
            
        case .center:
            let screen = FloatingHUDPanel.resolveTargetScreen(for: nil)
            self.lastAnchorScreen = screen
            let sf = screen.visibleFrame
            let x = sf.midX - panelSize.width / 2
            let y = sf.midY - panelSize.height / 2
            return CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
            
        case .cursor:
            // 优先贴近当前文本输入光标（若读取成功且有效），否则贴近鼠标光标
            let anchorPoint = currentTextCaretScreenPoint() ?? NSEvent.mouseLocation
            let anchorRect = CGRect(x: anchorPoint.x, y: anchorPoint.y, width: 1, height: 22)
            let screen = FloatingHUDPanel.resolveTargetScreen(for: anchorRect)
            self.lastAnchorScreen = screen
            let sf = screen.visibleFrame
            
            let minX = sf.minX + edgePad
            let maxX = max(minX, sf.maxX - panelSize.width - edgePad)
            let minY = sf.minY + edgePad
            let maxY = max(minY, sf.maxY - panelSize.height - edgePad)
            
            // 优先在光标右下方舒适展开，若靠右或靠下自动翻折保持完整可见
            var x = anchorPoint.x - 24
            if x > maxX { x = maxX }
            if x < minX { x = minX }
            
            var y = anchorPoint.y - panelSize.height + pad - 8
            if y < minY {
                // 下方空间不够则翻转到光标上方
                y = min(maxY, anchorPoint.y + 18 - pad)
            }
            y = min(max(y, minY), maxY)
            
            return CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
        }
    }
    
    /// 尝试通过只读 AX API 读取当前前台应用文本输入光标的全局屏幕坐标（不触发任何剪贴板或修改操作）
    private func currentTextCaretScreenPoint() -> CGPoint? {
        guard AccessibilityManager.isAccessibilityTrusted(),
              let app = previousFrontmostApp,
              !app.isTerminated else { return nil }
        
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var focusedVal: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focusedVal) == .success,
              let focused = focusedVal,
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            return nil
        }
        let el = focused as! AXUIElement
        guard var range = InputTextReplacer.readSelectedRange(from: el) else { return nil }
        range.length = 0
        guard let axRange = AXValueCreate(.cfRange, &range) else { return nil }
        
        var boundsVal: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(
            el,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            axRange,
            &boundsVal
        ) == .success,
              let bVal = boundsVal,
              CFGetTypeID(bVal) == AXValueGetTypeID() else {
            return nil
        }
        let axBounds = bVal as! AXValue
        guard AXValueGetType(axBounds) == .cgRect else { return nil }
        var cgRect = CGRect.zero
        guard AXValueGetValue(axBounds, .cgRect, &cgRect) else { return nil }
        guard cgRect.origin.x != 0 || cgRect.origin.y != 0 else { return nil }
        
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard primaryHeight > 0 else { return nil }
        let pt = CGPoint(x: cgRect.origin.x, y: primaryHeight - (cgRect.origin.y + cgRect.height))
        
        // 确认落在某个有效物理显示器范围内
        let isValid = NSScreen.screens.contains { $0.frame.contains(pt) }
        return isValid ? pt : nil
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
        super.close()
    }
}

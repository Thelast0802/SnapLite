import Cocoa
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let openSnapLiteSettings = Notification.Name("SnapLite_OpenSettings")
    static let selectSnapLiteSettingsTab = Notification.Name("SnapLite_SelectSettingsTab")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, SelectionViewDelegate {
    
    static var shared: AppDelegate? {
        NSApp.delegate as? AppDelegate
    }
    
    private var statusItem: NSStatusItem!
    private var overlayPanel: OverlayPanel?
    private var hudPanel: FloatingHUDPanel?
    private var clipboardPanel: ClipboardHistoryPanel?
    private var toastPanel: NSPanel?
    private var toastDismissWorkItem: DispatchWorkItem?
    private var settingsWindow: NSWindow?
    private var activeSavePanel: NSSavePanel?
    private var isPreparingSavePanel: Bool = false
    
    // 持久保活令牌，彻底禁止 macOS 对后台菜单栏应用启用 App Nap 休眠，杜绝快捷键冷启动延迟
    private var appNapActivityToken: NSObjectProtocol?
    // 记录上次启动截屏的时间，防止冷启动重复触发打断正在进行的选区
    private var lastCaptureStartTime: TimeInterval = 0
    
    var isCapturing: Bool {
        overlayPanel != nil
    }
    
    var isPresentingSavePanel: Bool {
        isPreparingSavePanel || activeSavePanel != nil
    }
    
    var isHUDOpen: Bool {
        hudPanel?.isVisible == true
    }
    
    var isHUDPinned: Bool {
        HUDState.shared.isPinned
    }
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        DiagnosticLogger.shared.installUncaughtExceptionHandler()
        DiagnosticLogger.shared.log("App launching | macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", category: "Lifecycle")
        
        // 1. 禁用 App Nap 与自动终止，保证在任何显示器、全屏应用或长时间闲置后快捷键首次按下即刻响应（同时允许系统正常息屏休眠）
        appNapActivityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInteractive, .automaticTerminationDisabled, .suddenTerminationDisabled],
            reason: "SnapLite Global HotKey Instant Response"
        )
        
        // 2. 首次运行新构建版本时，自动清除 Mac 系统中残留的旧版本 TCC 权限记录
        CaptureManager.autoResetStalePermissionsIfNeeded()
        
        setupAppIcon()
        setupMainMenu()
        setupStatusItem()
        setupHotKey()
        
        SelectionCanvasFont.warmup()
        VisionOCRService.warmup()
        GlobalSelectionManager.shared.setup()
        ClipboardManager.shared.startMonitoring()
        FinderCommandExecutor.shared.bootstrap()
        
        let hasCompletedOnboarding = UserDefaults.standard.bool(forKey: "SnapLite_HasCompletedOnboarding")
        let hasScreen = CaptureManager.hasScreenCaptureAccess()
        let hasAccessibility = AccessibilityManager.isAccessibilityTrusted()
        
        if !hasCompletedOnboarding || !hasScreen || !hasAccessibility {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                OnboardingPermissionPanel.shared.show()
            }
        }
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openSettings),
            name: .openSnapLiteSettings,
            object: nil
        )
        
        if CommandLine.arguments.contains("--settings") {
            openSettings()
        }
    }
    
    private func setupAppIcon() {
        if let iconUrl = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: iconUrl) {
            NSApp.applicationIconImage = img
        } else if let pngUrl = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
                  let img = NSImage(contentsOf: pngUrl) {
            NSApp.applicationIconImage = img
        }
    }
    
    private func setupMainMenu() {
        let mainMenu = NSMenu()
        
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 简映", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "打开主控制台 / 仪表盘...", action: #selector(openSettings), keyEquivalent: ",")
        appMenu.addItem(withTitle: "权限与授权向导...", action: #selector(openOnboardingGuide), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "退出 简映", action: #selector(quitApp), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)
        
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        
        NSApp.mainMenu = mainMenu
    }
    
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        if let button = statusItem.button {
            if let icon = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "简映") {
                icon.isTemplate = true
                button.image = icon
            } else {
                button.title = "⌖"
            }
            button.target = self
            button.action = #selector(onStatusBarButtonClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "简映 · 左键：展开剪贴板历史 · 右键：功能菜单"
        }
    }
    
    private func statusBarButtonScreenRect() -> CGRect? {
        guard let button = statusItem?.button, let win = button.window else { return nil }
        return win.convertToScreen(button.convert(button.bounds, to: nil))
    }
    
    @objc private func onStatusBarButtonClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = (event?.type == .rightMouseUp) || (event?.modifierFlags.contains(.control) == true)
        
        if isRightClick || ClipboardConfig.shared.statusBarClickBehavior == .menuOnLeftClick {
            clipboardPanel?.hidePanel()
            showStatusBarMenu()
            return
        }
        
        // 左键默认行为：直接展开/收起剪贴板历史面板（停靠于菜单栏图标正下方）
        if let panel = clipboardPanel, panel.isVisible || panel.justClosedByOutsideClick {
            panel.hidePanel()
        } else {
            showClipboardHistory(forceStatusBarAnchor: true)
        }
    }
    
    private func showStatusBarMenu() {
        let menu = NSMenu()
        
        let captureDisplay = HotKeyManager.shared.currentDisplay
        let clipDisplay = HotKeyManager.shared.clipboardHotKeyDisplay
        
        menu.addItem(NSMenuItem(title: "截屏 / OCR / 翻译 (\(captureDisplay))", action: #selector(onMenuStartCapture), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "剪贴板历史 (\(clipDisplay))", action: #selector(onMenuOpenClipboardHistory), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        
        let pauseTitle = ClipboardManager.shared.isPaused ? "恢复记录剪贴板" : "暂停记录剪贴板"
        menu.addItem(NSMenuItem(title: pauseTitle, action: #selector(onMenuToggleClipboardPause), keyEquivalent: ""))
        
        let unpinnedCount = ClipboardManager.shared.unpinnedCount
        let clearItem = NSMenuItem(
            title: unpinnedCount > 0 ? "清除未置顶剪贴板历史 (\(unpinnedCount) 条)" : "清除未置顶剪贴板历史",
            action: #selector(onMenuClearClipboardHistory),
            keyEquivalent: ""
        )
        clearItem.isEnabled = unpinnedCount > 0
        menu.addItem(clearItem)
        menu.addItem(NSMenuItem.separator())
        
        menu.addItem(NSMenuItem(title: "设置...", action: #selector(openSettingsHome), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "访达右键设置...", action: #selector(openFinderSettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "剪贴板偏好设置...", action: #selector(openClipboardSettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "权限与授权向导...", action: #selector(openOnboardingGuide), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "退出 简映", action: #selector(quitApp), keyEquivalent: "q"))
        
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }
    
    private func setupHotKey() {
        HotKeyManager.shared.register { [weak self] in
            self?.startCapture()
        }
        HotKeyManager.shared.registerClipboardHotKey { [weak self] in
            self?.toggleClipboardHistoryFromHotKey()
        }
    }
    
    @objc func onMenuStartCapture() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
            self?.startCapture()
        }
    }
    
    @objc func onMenuOpenClipboardHistory() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.showClipboardHistory(forceStatusBarAnchor: true)
        }
    }
    
    @objc func onMenuToggleClipboardPause() {
        ClipboardManager.shared.togglePause()
    }
    
    @objc func onMenuClearClipboardHistory() {
        ClipboardManager.shared.clearUnpinnedHistory()
    }
    
    func toggleClipboardHistoryFromHotKey() {
        guard ClipboardConfig.shared.isEnabled else { return }
        if isCapturing || isPresentingSavePanel { return }
        
        if let panel = clipboardPanel, panel.isVisible {
            panel.hidePanel()
        } else {
            showClipboardHistory(forceStatusBarAnchor: false)
        }
    }
    
    func showClipboardHistory(forceStatusBarAnchor: Bool) {
        GlobalSelectionManager.shared.hide()
        if clipboardPanel == nil {
            clipboardPanel = ClipboardHistoryPanel()
        }
        clipboardPanel?.showPanel(
            statusBarAnchorRect: statusBarButtonScreenRect(),
            forceStatusBarAnchor: forceStatusBarAnchor
        )
    }
    
    // MARK: - 剪贴板历史一键联动 SnapLite OCR / 翻译 / 问 AI
    
    func openOCRFromClipboard(image: CGImage, near anchorRect: CGRect) {
        showHUD(near: anchorRect, placement: .besideSelection) { [weak self] in
            OCRResultView(image: image) {
                self?.closeHUD()
            }
        }
    }
    
    func openTranslateFromClipboard(image: CGImage, near anchorRect: CGRect) {
        showHUD(near: anchorRect, placement: .besideSelection) { [weak self] in
            TranslateView(image: image) {
                self?.closeHUD()
            }
        }
    }
    
    func openTranslateFromClipboard(text: String, near anchorRect: CGRect) {
        showHUD(near: anchorRect, placement: .besideSelection) { [weak self] in
            TranslateView(text: text) {
                self?.closeHUD()
            }
        }
    }
    
    func openAskAIFromClipboard(image: CGImage, near anchorRect: CGRect) {
        showHUD(near: anchorRect, placement: .besideSelection) { [weak self] in
            AskAIView(image: image) {
                self?.closeHUD()
            }
        }
    }
    
    func openAskAIFromClipboard(text: String, near anchorRect: CGRect) {
        showHUD(near: anchorRect, placement: .besideSelection) { [weak self] in
            AskAIView(text: text) {
                self?.closeHUD()
            }
        }
    }
    
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            _ = FinderCommandExecutor.shared.handleIncomingURL(url)
        }
    }

    @objc func openFinderSettings() {
        openSettings()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .selectSnapLiteSettingsTab, object: SettingsTab.finder.rawValue)
        }
    }

    @objc func openClipboardSettings() {
        openSettings()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .selectSnapLiteSettingsTab, object: SettingsTab.clipboard.rawValue)
        }
    }
    
    @objc func openAIQuickPromptsSettings() {
        openSettings()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .selectSnapLiteSettingsTab, object: SettingsTab.models.rawValue)
        }
    }
    
    @objc func startCapture() {
        if isPreparingSavePanel {
            return
        }
        if let savePanel = activeSavePanel {
            NSApp.activate(ignoringOtherApps: true)
            savePanel.makeKeyAndOrderFront(nil)
            return
        }
        
        let now = ProcessInfo.processInfo.systemUptime
        
        // 防中断核心保护：若当前截屏面板刚打开 (< 0.55s) 或用户正在拖拽/标注/原位翻译中，绝不暴力关闭重建
        if let existingPanel = overlayPanel, existingPanel.isVisible {
            let selView = existingPanel.selectionView
            if (now - lastCaptureStartTime < 0.55) || selView.isInteracting {
                existingPanel.orderFrontRegardless()
                existingPanel.makeKey()
                return
            }
        }
        
        GlobalSelectionManager.shared.hide()
        clipboardPanel?.hidePanel()
        overlayPanel?.close()
        overlayPanel = nil
        hudPanel?.close()
        hudPanel = nil
        
        if !CaptureManager.hasScreenCaptureAccess() {
            DiagnosticLogger.shared.logError("startCapture aborted: missing screen capture access", category: "Capture")
            OnboardingPermissionPanel.shared.show()
            return
        }
        
        // 精准定位当前鼠标光标所在的物理显示器（支持多屏无缝切换）
        let mouseLoc = NSEvent.mouseLocation
        let allScreens = NSScreen.screens
        let targetScreen = allScreens.first { NSMouseInRect(mouseLoc, $0.frame, false) }
            ?? allScreens.first { $0.frame.contains(mouseLoc) }
            ?? NSScreen.main
            ?? allScreens[0]
        let screenIdx = allScreens.firstIndex(of: targetScreen) ?? -1
        let screenName = targetScreen.localizedName
        
        let tCaptureStart = ProcessInfo.processInfo.systemUptime
        guard let screenImage = CaptureManager.captureScreen(targetScreen) else {
            DiagnosticLogger.shared.logError("CGDisplayCreateImage returned nil for screen #\(screenIdx)(\(screenName)) \(targetScreen.frame)", category: "Capture")
            let alert = NSAlert()
            alert.messageText = "截屏失败"
            alert.informativeText = "无法获取当前显示器图像，请检查屏幕权限设置。"
            alert.runModal()
            return
        }
        let tAfterCapture = ProcessInfo.processInfo.systemUptime
        let captureMs = Int((tAfterCapture - tCaptureStart) * 1000)
        
        let panel = OverlayPanel(screen: targetScreen, backgroundImage: screenImage)
        panel.selectionView.delegate = self
        let tAfterPanelInit = ProcessInfo.processInfo.systemUptime
        let initMs = Int((tAfterPanelInit - tAfterCapture) * 1000)
        
        self.overlayPanel = panel
        self.lastCaptureStartTime = tAfterPanelInit
        
        let imgW = screenImage.width
        let imgH = screenImage.height
        panel.selectionView.onFirstDrawComplete = { drawDoneUptime in
            let firstDrawMs = Int((drawDoneUptime - tAfterPanelInit) * 1000)
            let totalMs = Int((drawDoneUptime - now) * 1000)
            DiagnosticLogger.shared.log(
                "Overlay first draw | screen=#\(screenIdx)(\(screenName)) \(imgW)x\(imgH) capture=\(captureMs)ms init=\(initMs)ms draw=\(firstDrawMs)ms total=\(totalMs)ms",
                category: "Capture"
            )
        }
        
        // 严格发挥 .nonactivatingPanel 零激活特性：单次 orderFrontRegardless + makeKey 避免双次 OrderWindowGroup RPC 竞争
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(panel.selectionView)
        
        let tAfterOrder = ProcessInfo.processInfo.systemUptime
        let orderMs = Int((tAfterOrder - tAfterPanelInit) * 1000)
        DiagnosticLogger.shared.log(
            "Captured screen #\(screenIdx)(\(screenName)) \(imgW)x\(imgH) | capture=\(captureMs)ms init=\(initMs)ms order=\(orderMs)ms",
            category: "Capture"
        )
    }
    
    func selectionViewDidCancel(_ view: SelectionView) {
        overlayPanel?.close()
        overlayPanel = nil
    }
    
    func selectionView(_ view: SelectionView, didAction action: SelectionAction, cropImage: CGImage, selectionScreenRect: CGRect) {
        if action == .save {
            // 立即标记保存面板准备中并取消任何在途划词 AX 探测，消除 overlayPanel 关闭到 NSSavePanel 创建之间的 80ms 状态空窗
            isPreparingSavePanel = true
            GlobalSelectionManager.shared.cancelPendingInspection()
            GlobalSelectionManager.shared.hide()
            
            // 先立即隐藏全屏遮罩（零视觉延迟），待当前 NSButton 事件追踪循环与 WindowServer 销毁完全结束后
            // 再关闭 OverlayPanel 并拉起系统 NSSavePanel，避免在按钮回调栈内销毁 contentView 并立即触发远程 XPC 保存面板导致卡死
            let panelToClose = overlayPanel
            overlayPanel = nil
            panelToClose?.orderOut(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                panelToClose?.close()
                self?.presentSaveImagePanel(image: cropImage, near: selectionScreenRect)
            }
            return
        }
        
        overlayPanel?.close()
        overlayPanel = nil
        
        switch action {
        case .copy:
            CaptureManager.copyToPasteboard(image: cropImage)
            
        case .save:
            break
            
        case .ocr:
            showHUD(near: selectionScreenRect, placement: .besideSelection) { [weak self] in
                OCRResultView(image: cropImage) {
                    self?.closeHUD()
                }
            }
            
        case .ocrCopyDirectly:
            performSilentOCRAndCopy(image: cropImage, near: selectionScreenRect)
            
        case .translate:
            showHUD(near: selectionScreenRect, placement: .besideSelection) { [weak self] in
                TranslateView(image: cropImage) {
                    self?.closeHUD()
                }
            }
            
        case .askAI:
            showHUD(near: selectionScreenRect, placement: .besideSelection) { [weak self] in
                AskAIView(image: cropImage) {
                    self?.closeHUD()
                }
            }
        }
    }
    
    /// 弹出系统原生保存面板，将当前截图（含标注）无损保存至用户选择的本地文件夹
    private func presentSaveImagePanel(image: CGImage, near selectionRect: CGRect) {
        if let existing = activeSavePanel {
            isPreparingSavePanel = false
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        
        GlobalSelectionManager.shared.cancelPendingInspection()
        GlobalSelectionManager.shared.hide()
        
        let panel = NSSavePanel()
        panel.title = "保存截图"
        panel.message = "选择保存位置与文件名（支持 PNG / JPEG）"
        panel.prompt = "保存"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = CaptureManager.defaultScreenshotFileName()
        
        // 不在主线程同步调用 FileManager.fileExists 探测 TCC 受保护目录（如桌面/文稿），
        // 直接交由系统 Powerbox 远程面板进程安全解析目录（若目录不存在系统会自动回退默认位置）
        let lastDirKey = "SnapLite_LastSaveDirectory"
        if let savedPath = UserDefaults.standard.string(forKey: lastDirKey), !savedPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else if let desktopURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first {
            panel.directoryURL = desktopURL
        }
        
        // 先绑定 activeSavePanel 再清 isPreparingSavePanel，确保 isPresentingSavePanel 全程连续为 true 无空窗
        self.activeSavePanel = panel
        self.isPreparingSavePanel = false
        // 严禁手动覆盖 panel.level = .modalPanel：在 LSUIElement 菜单栏应用中强制提升 NSSavePanel 层级
        // 会干扰 macOS 14+ NSRemoteSavePanel 远程 XPC 桥接，且可能遮挡系统 TCC 目录授权弹窗造成假死
        NSApp.activate(ignoringOtherApps: true)
        
        panel.begin { [weak self] response in
            // 在回调内同步取出 URL，延迟到下一个 RunLoop 释放 activeSavePanel，确保关闭按钮的 mouseUp 仍处于保护态
            let targetURL: URL? = (response == .OK) ? panel.url : nil
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.activeSavePanel = nil
                self.isPreparingSavePanel = false
                guard let targetURL else { return }
                
                let dirPath = targetURL.deletingLastPathComponent().path
                UserDefaults.standard.set(dirPath, forKey: lastDirKey)
                
                let fileName = targetURL.lastPathComponent
                let ext = targetURL.pathExtension.lowercased()
                let imgW = image.width
                let imgH = image.height
                
                Task { @MainActor [weak self] in
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try CaptureManager.saveImage(image, to: targetURL)
                        }.value
                        DiagnosticLogger.shared.log(
                            "Saved screenshot \(imgW)x\(imgH) format=\(ext.isEmpty ? "png" : ext)",
                            category: "Capture"
                        )
                        self?.showFloatingToast(
                            message: "已保存截图：\(fileName)",
                            isSuccess: true,
                            near: selectionRect
                        )
                    } catch {
                        DiagnosticLogger.shared.logError(
                            "Save screenshot failed: \(error.localizedDescription)",
                            category: "Capture"
                        )
                        self?.showFloatingToast(
                            message: "保存失败：\(error.localizedDescription)",
                            isSuccess: false,
                            near: selectionRect
                        )
                    }
                }
            }
        }
    }
    
    /// 静默离线提取文字并直接写入剪贴板（不展开大浮窗，在选区附近给出轻提示后自动退场）
    private func performSilentOCRAndCopy(image: CGImage, near selectionRect: CGRect) {
        Task { @MainActor [weak self] in
            do {
                let blocks = try await VisionOCRService.recognize(cgImage: image)
                let merged = VisionOCRService.mergeText(from: blocks).trimmingCharacters(in: .whitespacesAndNewlines)
                if merged.isEmpty {
                    self?.showFloatingToast(message: "选区内未检测到清晰文字", isSuccess: false, near: selectionRect)
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(merged, forType: .string)
                self?.showFloatingToast(message: "已提取并复制文本（共 \(merged.count) 字）", isSuccess: true, near: selectionRect)
            } catch {
                DiagnosticLogger.shared.logError("Silent OCR failed: \(error.localizedDescription)", category: "OCR")
                self?.showFloatingToast(message: "文字提取失败：\(error.localizedDescription)", isSuccess: false, near: selectionRect)
            }
        }
    }
    
    /// 非激活、零干扰轻提示胶囊（精准锚定在选区附近，绝不抢占宿主焦点）
    func showFloatingToast(message: String, isSuccess: Bool = true, near anchorRect: CGRect) {
        toastDismissWorkItem?.cancel()
        toastPanel?.orderOut(nil)
        
        let panel: NSPanel
        if let existing = toastPanel {
            panel = existing
        } else {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 260, height: 52),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.isReleasedWhenClosed = false
            self.toastPanel = p
            panel = p
        }
        
        let toastView = HStack(spacing: 7) {
            Image(systemName: isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(isSuccess ? SnapTheme.successGreen : SnapTheme.warningOrange)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(SnapTheme.fclashCardBg)
                .shadow(color: Color.black.opacity(0.16), radius: 8, x: 0, y: 3)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .padding(10)
        
        let hosting = TransparentHostingView(rootView: toastView)
        hosting.sizingOptions = []
        let fitting = hosting.fittingSize
        let size = NSSize(width: max(180, fitting.width), height: max(48, fitting.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.contentView = hosting
        
        let screen = FloatingHUDPanel.resolveTargetScreen(for: anchorRect)
        let sf = screen.visibleFrame
        let minX = sf.minX + 8
        let maxX = max(minX, sf.maxX - size.width - 8)
        let minY = sf.minY + 8
        let maxY = max(minY, sf.maxY - size.height - 8)
        
        let posX = min(max(anchorRect.midX - size.width / 2, minX), maxX)
        var posY = anchorRect.maxY + 4
        if posY > maxY {
            posY = anchorRect.midY - size.height / 2
        }
        posY = min(max(posY, minY), maxY)
        
        panel.setFrame(NSRect(origin: NSPoint(x: posX, y: posY), size: size), display: true, animate: false)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 1.0
        }
        
        let dismissItem = DispatchWorkItem { [weak self] in
            guard let p = self?.toastPanel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                p.animator().alphaValue = 0
            }, completionHandler: {
                p.orderOut(nil)
            })
        }
        toastDismissWorkItem = dismissItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.55, execute: dismissItem)
    }
    
    func showHUD(
        near rect: CGRect? = nil,
        placement: HUDAnchorPlacement = .besideSelection,
        @ViewBuilder content: () -> some View
    ) {
        hudPanel?.close()
        let hud = FloatingHUDPanel(contentRect: NSRect(origin: .zero, size: FloatingHUDPanel.defaultSize))
        self.hudPanel = hud
        hud.show(with: content(), near: rect, placement: placement)
    }
    
    func showTranslateHUD(text: String, sourceContext: SelectionSourceContext? = nil, near rect: CGRect? = nil) {
        showHUD(near: rect, placement: .nearTextSelection) { [weak self] in
            TranslateView(text: text, sourceContext: sourceContext) {
                self?.closeHUD()
            }
        }
    }
    
    /// 执行输入框译文覆盖替换（严格零剪贴板触碰；未锁定图钉时先暂藏浮窗以顺畅交还焦点）
    func performReplaceInSourceInput(context: SelectionSourceContext, replacementText: String) async -> InputReplaceResult {
        let shouldAutoClose = !HUDState.shared.isPinned
        if shouldAutoClose {
            hudPanel?.orderOut(nil)
        }
        
        let result = await InputTextReplacer.replace(context: context, with: replacementText)
        
        switch result {
        case .success:
            if shouldAutoClose {
                closeHUD()
            }
        case .appNotRunning, .focusLostOrUnsupported:
            if shouldAutoClose, let hud = hudPanel {
                hud.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        return result
    }
    
    func showAskAIHUD(text: String, near rect: CGRect? = nil) {
        showHUD(near: rect, placement: .nearTextSelection) { [weak self] in
            AskAIView(text: text) {
                self?.closeHUD()
            }
        }
    }
    
    func closeHUD() {
        hudPanel?.close()
        hudPanel = nil
    }
    
    @objc func openSettingsHome() {
        openSettings()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .selectSnapLiteSettingsTab, object: SettingsTab.dashboard.rawValue)
        }
    }

    @objc func openSettings() {
        // 打开设置窗口时动态显示 Dock 图标，便于从其他应用切回设置页
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            setupAppIcon()
        }

        if let win = settingsWindow {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 670),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "简映"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.minSize = NSSize(width: 900, height: 620)
        win.isMovableByWindowBackground = true
        let activeScreen = FloatingHUDPanel.resolveTargetScreen(for: nil)
        let sf = activeScreen.visibleFrame
        win.setFrameOrigin(NSPoint(
            x: sf.midX - win.frame.width / 2,
            y: sf.midY - win.frame.height / 2
        ))
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.acceptsMouseMovedEvents = true
        win.contentView = NSHostingView(rootView: SettingsView())
        
        self.settingsWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let win = settingsWindow {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            openSettingsHome()
        }
        return true
    }
    
    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow,
              closedWindow === settingsWindow else { return }
        // 窗口关闭后立即卸载 SwiftUI NSHostingView（触发 .onDisappear 停掉权限轮询定时器，
        // 彻底释放隐藏窗口与图标渲染资源，杜绝闲置后台主线程与外接屏重绘开销）
        closedWindow.delegate = nil
        closedWindow.contentView = nil
        settingsWindow = nil

        // 关闭设置窗口后立即隐藏 Dock 图标，保持仅在顶部菜单栏常驻运行
        DispatchQueue.main.async { [weak self] in
            guard self?.settingsWindow == nil else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }
    
    @objc func openOnboardingGuide() {
        OnboardingPermissionPanel.shared.show()
    }
    
    @objc func checkPermission() {
        if CaptureManager.hasScreenCaptureAccess() && AccessibilityManager.isAccessibilityTrusted() {
            let alert = NSAlert()
            alert.messageText = "权限已全部就绪"
            alert.informativeText = "简映 已获得系统屏幕录制与辅助功能权限，所有功能均可正常使用。"
            alert.alertStyle = .informational
            alert.runModal()
        } else {
            OnboardingPermissionPanel.shared.show()
        }
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        HotKeyManager.shared.unregister()
        ClipboardManager.shared.stopMonitoring()
        ClipboardManager.shared.performQuitCleanupIfNeeded()
    }
    
    @objc func quitApp() {
        HotKeyManager.shared.unregister()
        ClipboardManager.shared.stopMonitoring()
        ClipboardManager.shared.performQuitCleanupIfNeeded()
        clipboardPanel?.close()
        overlayPanel?.close()
        hudPanel?.close()
        isPreparingSavePanel = false
        activeSavePanel?.cancel(nil)
        activeSavePanel = nil
        settingsWindow?.delegate = nil
        settingsWindow?.contentView = nil
        settingsWindow?.close()
        settingsWindow = nil
        NSApp.terminate(nil)
    }
}

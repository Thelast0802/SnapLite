import Cocoa

final class OverlayPanel: NSPanel {
    
    private var fallbackGlobalKeyMonitor: Any?
    
    init(screen: NSScreen, backgroundImage: CGImage) {
        // 核心设计：使用 .nonactivatingPanel 样式且不调用 activateAllWindows！
        // 在 macOS 多显示器与多桌面 Space 环境下，无需等待系统异步切换激活应用焦点，
        // 彻底避免异步激活延迟到达导致选区拖拽突然中断，同时在当前鼠标所在屏幕 0 延迟瞬时浮现。
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        
        self.animationBehavior = .none
        self.level = .screenSaver
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.isFloatingPanel = true
        self.becomesKeyOnlyIfNeeded = false
        self.worksWhenModal = true
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.isReleasedWhenClosed = false
        self.hidesOnDeactivate = false
        self.setFrame(screen.frame, display: true)
        
        let selectionView = SelectionView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            screen: screen,
            backgroundImage: backgroundImage,
            backingScale: screen.backingScaleFactor
        )
        self.contentView = selectionView
        installFallbackKeyMonitor()
    }
    
    /// 非激活态浮窗按键兜底：当全屏应用仍持有系统键盘焦点时，依然保证 ESC 取消与截屏快捷键即刻响应
    private func installFallbackKeyMonitor() {
        removeFallbackKeyMonitor()
        fallbackGlobalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            DispatchQueue.main.async {
                guard let self = self, self.isVisible, !self.isKeyWindow else { return }
                if let selView = self.contentView as? SelectionView {
                    selView.handleKeyEvent(event)
                }
            }
        }
    }
    
    private func removeFallbackKeyMonitor() {
        if let m = fallbackGlobalKeyMonitor {
            NSEvent.removeMonitor(m)
            fallbackGlobalKeyMonitor = nil
        }
    }
    
    override var canBecomeKey: Bool {
        return true
    }
    
    override var canBecomeMain: Bool {
        return false
    }
    
    override func close() {
        removeFallbackKeyMonitor()
        if let selView = contentView as? SelectionView {
            selView.delegate = nil
        }
        contentView = nil
        super.close()
    }
    
    deinit {
        removeFallbackKeyMonitor()
    }
}

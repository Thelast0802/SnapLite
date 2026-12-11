import Cocoa

final class OverlayPanel: NSPanel {
    
    let selectionView: SelectionView
    private var fallbackGlobalKeyMonitor: Any?
    
    init(screen: NSScreen, backgroundImage: CGImage) {
        let contentBounds = NSRect(origin: .zero, size: screen.frame.size)
        let selView = SelectionView(
            frame: contentBounds,
            screen: screen,
            backgroundImage: backgroundImage,
            backingScale: screen.backingScaleFactor
        )
        selView.autoresizingMask = [.width, .height]
        self.selectionView = selView
        
        // 核心设计：直接调用 NSWindow 真正的指定构造器 init(contentRect:styleMask:backing:defer:)，
        // 严禁调用带 screen: 参数的便利构造器（其内部会动态回调子类未实现的 init(contentRect:styleMask:backing:defer:) 导致 SIGTRAP），
        // 传入完整 screen.frame 即可一次落在目标物理显示器上，同时用独立 CALayer.contents 零拷贝承载 4K 截屏背景。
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
        self.isOpaque = true
        self.backgroundColor = .black
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.isReleasedWhenClosed = false
        self.hidesOnDeactivate = false
        self.setFrame(screen.frame, display: false)
        
        let containerView = NSView(frame: contentBounds)
        containerView.wantsLayer = true
        containerView.layer?.isOpaque = true
        
        let backgroundView = NSView(frame: contentBounds)
        backgroundView.autoresizingMask = [.width, .height]
        backgroundView.wantsLayer = true
        if let bgLayer = backgroundView.layer {
            bgLayer.contents = backgroundImage
            bgLayer.contentsScale = screen.backingScaleFactor
            bgLayer.contentsGravity = .resize
            bgLayer.magnificationFilter = .nearest
            bgLayer.isOpaque = true
        }
        
        containerView.addSubview(backgroundView)
        containerView.addSubview(selView)
        self.contentView = containerView
        installFallbackKeyMonitor()
    }
    
    /// 非激活态浮窗按键兜底：当全屏应用仍持有系统键盘焦点时，依然保证 ESC 取消与截屏快捷键即刻响应
    private func installFallbackKeyMonitor() {
        removeFallbackKeyMonitor()
        fallbackGlobalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            DispatchQueue.main.async {
                guard let self = self, self.isVisible, !self.isKeyWindow else { return }
                self.selectionView.handleKeyEvent(event)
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
        selectionView.delegate = nil
        selectionView.onFirstDrawComplete = nil
        contentView = nil
        super.close()
    }
    
    deinit {
        removeFallbackKeyMonitor()
    }
}

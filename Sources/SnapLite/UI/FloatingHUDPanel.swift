import Cocoa
import SwiftUI

// MARK: - 悬浮大窗口全局状态 (管理单次有效 / 锁定图钉)

@MainActor
final class HUDState: ObservableObject {
    static let shared = HUDState()
    
    @Published var isPinned: Bool = false
    
    private init() {}
    
    func reset() {
        isPinned = false
    }
}

// MARK: - 悬浮窗锚点排布策略

enum HUDAnchorPlacement {
    /// 截图选区展开（OCR / 截图翻译 / 问 AI）：优先紧贴选区右侧 → 左侧 → 下方 → 上方
    case besideSelection
    /// 划词文本展开（划词翻译 / 划词问 AI）：优先紧贴选中文字正下方 → 正上方 → 右侧 → 左侧，绝不遮挡当前行原文
    case nearTextSelection
}

// MARK: - 完全透明无直角底边的 NSHostingView 子类 (消除 macOS 默认矩形图层底影)

final class TransparentHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool {
        return false
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }
}

// MARK: - 悬浮大窗口 Panel (无直角底影、多屏精准锚点定位、物理拖拽、点击外部自动关闭与锁定图钉)

final class FloatingHUDPanel: NSPanel {
    
    static let defaultSize = CGSize(width: 544, height: 460)
    /// 内部 SwiftUI 视图外围留出的纯透明阴影呼吸边距
    static let shadowPadding: CGFloat = 12
    
    private var isDraggingHUD = false
    private var dragStartMouseLocation: NSPoint = .zero
    private var dragStartWindowOrigin: NSPoint = .zero
    
    private var outsideClickGlobalMonitor: Any?
    private var outsideClickLocalMonitor: Any?
    
    init(contentRect: NSRect) {
        // 关键修复：去掉 .resizable！在 macOS 中 .borderless + .resizable 会导致系统底层绘制直角矩形外框
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.isOpaque = false
        self.backgroundColor = .clear
        // 关闭系统矩形窗口阴影，完全由内部圆角卡片自身绘制平滑连续圆角阴影，彻底根除直角底边残影
        self.hasShadow = false
        self.isMovableByWindowBackground = false
        self.isReleasedWhenClosed = false
        self.hidesOnDeactivate = false
    }
    
    override var canBecomeKey: Bool {
        return true
    }
    
    override var canBecomeMain: Bool {
        return false
    }
    
    // MARK: - 多屏感知与四向不遮挡智能锚点定位算法
    
    /// 根据全局屏幕锚点矩形精准解析目标显示器（杜绝副屏操作时窗口飞回主屏）
    static func resolveTargetScreen(for anchorRect: CGRect?, explicitScreen: NSScreen? = nil) -> NSScreen {
        if let explicit = explicitScreen {
            return explicit
        }
        
        if let rect = anchorRect {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            if let byCenter = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) || $0.frame.contains(center) }) {
                return byCenter
            }
            var bestScreen: NSScreen? = nil
            var bestArea: CGFloat = 0
            for scr in NSScreen.screens {
                let inter = scr.frame.intersection(rect)
                if !inter.isNull {
                    let area = inter.width * inter.height
                    if area > bestArea {
                        bestArea = area
                        bestScreen = scr
                    }
                }
            }
            if let best = bestScreen {
                return best
            }
        }
        
        let mouseLoc = NSEvent.mouseLocation
        if let byMouse = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) || $0.frame.contains(mouseLoc) }) {
            return byMouse
        }
        return NSScreen.main ?? NSScreen.screens[0]
    }
    
    /// 纯函数计算悬浮窗在目标屏幕内的最佳全局坐标：
    /// 1. 计入 12pt 透明阴影外边距，使可见卡片与选区/文字边缘恰好保持 10pt 舒适视觉间距；
    /// 2. 按场景顺序依次尝试四个紧邻方位（完全不越界、零遮挡原文）；
    /// 3. 遇到超大/满屏选区四向均无法完全零重叠时，选与锚点重叠面积最小且贴近操作区的位置，绝不盲目扔到无关角落。
    static func computeAnchoredFrame(
        panelSize: CGSize = defaultSize,
        anchorRect: CGRect?,
        screenVisibleFrame screenFrame: CGRect,
        placement: HUDAnchorPlacement
    ) -> CGRect {
        let edgePad: CGFloat = 4
        let minX = screenFrame.minX + edgePad
        let maxX = max(minX, screenFrame.maxX - panelSize.width - edgePad)
        let minY = screenFrame.minY + edgePad
        let maxY = max(minY, screenFrame.maxY - panelSize.height - edgePad)
        
        func clampX(_ x: CGFloat) -> CGFloat { min(max(x, minX), maxX) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(y, minY), maxY) }
        
        guard let anchor = anchorRect else {
            // 无显式锚点时，优先围绕当前鼠标光标附近展示而非固定主屏中央
            let mouse = NSEvent.mouseLocation
            if screenFrame.contains(mouse) {
                let x = clampX(mouse.x - panelSize.width / 2)
                let y = clampY(mouse.y - panelSize.height - 16)
                return CGRect(x: x, y: y, width: panelSize.width, height: panelSize.height)
            }
            return CGRect(
                x: clampX(screenFrame.midX - panelSize.width / 2),
                y: clampY(screenFrame.midY - panelSize.height / 2),
                width: panelSize.width,
                height: panelSize.height
            )
        }
        
        // 可见卡片距锚点边缘的期望视觉间距为 10pt；因 panelFrame 自带 12pt 透明阴影边距，实际外框偏移为 -2pt
        let visualGap: CGFloat = 10
        let frameGap: CGFloat = visualGap - shadowPadding
        
        // 垂直方向智能对齐：高选区顶边对齐原文首行，矮选区/单行文字垂直居中对齐
        let sideAlignedY: CGFloat = {
            if anchor.height > panelSize.height * 0.62 {
                return clampY(anchor.maxY - panelSize.height + shadowPadding)
            } else {
                return clampY(anchor.midY - panelSize.height / 2)
            }
        }()
        let horizCenteredX = clampX(anchor.midX - panelSize.width / 2)
        
        enum Side { case right, left, below, above }
        
        let order: [Side] = {
            switch placement {
            case .besideSelection:
                return [.right, .left, .below, .above]
            case .nearTextSelection:
                return [.below, .above, .right, .left]
            }
        }()
        
        func candidate(for side: Side) -> (frame: CGRect, fitsCleanly: Bool) {
            switch side {
            case .right:
                let rawX = anchor.maxX + frameGap
                let fits = rawX <= maxX
                return (CGRect(x: clampX(rawX), y: sideAlignedY, width: panelSize.width, height: panelSize.height), fits)
            case .left:
                let rawX = anchor.minX - panelSize.width - frameGap
                let fits = rawX >= minX
                return (CGRect(x: clampX(rawX), y: sideAlignedY, width: panelSize.width, height: panelSize.height), fits)
            case .below:
                let rawY = anchor.minY - panelSize.height - frameGap
                let fits = rawY >= minY
                return (CGRect(x: horizCenteredX, y: clampY(rawY), width: panelSize.width, height: panelSize.height), fits)
            case .above:
                let rawY = anchor.maxY + frameGap
                let fits = rawY <= maxY
                return (CGRect(x: horizCenteredX, y: clampY(rawY), width: panelSize.width, height: panelSize.height), fits)
            }
        }
        
        var allCandidates: [CGRect] = []
        for side in order {
            let c = candidate(for: side)
            if c.fitsCleanly {
                return c.frame
            }
            allCandidates.append(c.frame)
        }
        
        // 兜底（超大选区四向都无法完全零重叠）：在所有贴边候选里选可见卡片与锚点重叠面积最小者，次选距锚点最近者
        var bestFrame = allCandidates[0]
        var bestOverlap = CGFloat.greatestFiniteMagnitude
        var bestDistance = CGFloat.greatestFiniteMagnitude
        
        for cand in allCandidates {
            let visibleCard = cand.insetBy(dx: shadowPadding, dy: shadowPadding)
            let inter = visibleCard.intersection(anchor)
            let overlapArea = inter.isNull ? 0 : (inter.width * inter.height)
            let dist = hypot(visibleCard.midX - anchor.midX, visibleCard.midY - anchor.midY)
            
            if overlapArea < bestOverlap - 1.0 || (abs(overlapArea - bestOverlap) <= 1.0 && dist < bestDistance) {
                bestOverlap = overlapArea
                bestDistance = dist
                bestFrame = cand
            }
        }
        
        return bestFrame
    }
    
    // MARK: - 原生物理拖拽与点击透传 (严格遵守红线 2：顶部拖拽区，排除右侧图钉与关闭按钮)
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            dragStartMouseLocation = NSEvent.mouseLocation
            dragStartWindowOrigin = frame.origin
            isDraggingHUD = false
        case .leftMouseDragged:
            let currentMouse = NSEvent.mouseLocation
            let dx = currentMouse.x - dragStartMouseLocation.x
            let dy = currentMouse.y - dragStartMouseLocation.y
            if !isDraggingHUD && hypot(dx, dy) > 3.0 {
                let loc = event.locationInWindow
                // 计入外围 12pt 透明阴影边距后，顶部 60pt 为拖拽区，排除右侧 96pt 按钮区
                if loc.y >= frame.height - 60 && loc.x < frame.width - 96 {
                    isDraggingHUD = true
                }
            }
            if isDraggingHUD {
                self.setFrameOrigin(NSPoint(x: dragStartWindowOrigin.x + dx, y: dragStartWindowOrigin.y + dy))
                return
            }
        case .leftMouseUp:
            if isDraggingHUD {
                isDraggingHUD = false
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }
    
    func show(
        with view: some View,
        near rect: CGRect? = nil,
        placement: HUDAnchorPlacement = .besideSelection,
        on screen: NSScreen? = nil
    ) {
        HUDState.shared.reset()
        
        let panelSize = FloatingHUDPanel.defaultSize
        let targetScreen = FloatingHUDPanel.resolveTargetScreen(for: rect, explicitScreen: screen)
        let targetFrame = FloatingHUDPanel.computeAnchoredFrame(
            panelSize: panelSize,
            anchorRect: rect,
            screenVisibleFrame: targetScreen.visibleFrame,
            placement: placement
        )
        
        let hostingView = TransparentHostingView(rootView: view)
        // 禁止 SwiftUI 隐式改写窗口尺寸/坐标，确保浮窗 100% 精准停留在计算出的锚点附近
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: panelSize)
        self.contentView = hostingView
        
        self.setFrame(targetFrame, display: true, animate: false)
        self.invalidateShadow()
        self.makeKeyAndOrderFront(nil)
        self.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        
        startOutsideClickMonitoring()
    }
    
    private func startOutsideClickMonitoring() {
        stopOutsideClickMonitoring()
        
        outsideClickGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isVisible else { return }
                if !HUDState.shared.isPinned {
                    let mouseLoc = NSEvent.mouseLocation
                    if !self.frame.contains(mouseLoc) {
                        AppDelegate.shared?.closeHUD()
                    }
                }
            }
        }
        
        outsideClickLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, self.isVisible else { return event }
            
            if event.window == self || event.window?.parent == self {
                return event
            }
            
            let mouseLoc = NSEvent.mouseLocation
            if self.frame.contains(mouseLoc) {
                return event
            }
            
            if !HUDState.shared.isPinned {
                AppDelegate.shared?.closeHUD()
            }
            return event
        }
    }
    
    private func stopOutsideClickMonitoring() {
        if let m = outsideClickGlobalMonitor {
            NSEvent.removeMonitor(m)
            outsideClickGlobalMonitor = nil
        }
        if let m = outsideClickLocalMonitor {
            NSEvent.removeMonitor(m)
            outsideClickLocalMonitor = nil
        }
    }
    
    override func close() {
        stopOutsideClickMonitoring()
        self.contentView = nil
        super.close()
    }
}

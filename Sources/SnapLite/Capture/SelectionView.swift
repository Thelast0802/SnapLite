import Cocoa

// MARK: - 安全字体缓存与属性构造器（彻底规避 macOS 27.x 上 monospacedSystemFont 动态字体丢失导致 CoreText ApplyFont nil 闪退）

@MainActor
enum SelectionCanvasFont {
    static let loupeHexFont: NSFont = resolveMonospaceFont(size: 10.5, bold: true)
    static let loupeCoordFont: NSFont = resolveMonospaceFont(size: 9.5, bold: false)
    static let dimensionBadgeFont: NSFont = resolveMonospaceFont(size: 11.0, bold: true)
    static let windowHoverBadgeFont: NSFont = resolveSystemFont(size: 11.5, weight: .semibold)
    
    /// 提前预热直连本地磁盘字体的缓存，避免首次截屏重绘时触发动态字体解析失败
    static func warmup() {
        _ = loupeHexFont
        _ = loupeCoordFont
        _ = dimensionBadgeFont
        _ = windowHoverBadgeFont
    }
    
    /// 优先加载直连本地磁盘文件的 Menlo / monospacedDigitSystemFont (SFNS.ttf)，绝不调用无磁盘 URL 的 monospacedSystemFont
    static func resolveMonospaceFont(size: CGFloat, bold: Bool) -> NSFont {
        let safeSize = (size.isFinite && size >= 6.0) ? size : 11.0
        let postScriptName = bold ? "Menlo-Bold" : "Menlo-Regular"
        if let menlo = NSFont(name: postScriptName, size: safeSize), isValidFont(menlo) {
            return menlo
        }
        let digitFont = NSFont.monospacedDigitSystemFont(ofSize: safeSize, weight: bold ? .bold : .regular)
        if isValidFont(digitFont) {
            return digitFont
        }
        return resolveSystemFont(size: safeSize, weight: bold ? .bold : .regular)
    }
    
    static func resolveSystemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let safeSize = (size.isFinite && size >= 6.0) ? size : 12.0
        let sys = NSFont.systemFont(ofSize: safeSize, weight: weight)
        if isValidFont(sys) {
            return sys
        }
        if let fallback = NSFont.userFont(ofSize: safeSize), isValidFont(fallback) {
            return fallback
        }
        return NSFont.labelFont(ofSize: safeSize)
    }
    
    /// 防御性指针校验：即使 Objective-C nonnull 方法在系统异常状态下返回底层空指针，也绝不流入属性字典
    private static func isValidFont(_ font: NSFont) -> Bool {
        let rawPtr = unsafeBitCast(font as AnyObject?, to: UnsafeRawPointer?.self)
        guard rawPtr != nil else { return false }
        return font.pointSize.isFinite && font.pointSize > 0
    }
    
    static func makeAttributes(
        font: NSFont,
        color: NSColor,
        paragraphStyle: NSParagraphStyle? = nil
    ) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [:]
        if isValidFont(font) {
            attrs[.font] = font
        } else {
            let backup = NSFont.labelFont(ofSize: 11.0)
            if isValidFont(backup) {
                attrs[.font] = backup
            }
        }
        if unsafeBitCast(color as AnyObject?, to: UnsafeRawPointer?.self) != nil {
            attrs[.foregroundColor] = color
        }
        if let para = paragraphStyle {
            attrs[.paragraphStyle] = para
        }
        return attrs
    }
}

@MainActor
protocol SelectionViewDelegate: AnyObject {
    func selectionViewDidCancel(_ view: SelectionView)
    func selectionView(_ view: SelectionView, didAction action: SelectionAction, cropImage: CGImage, selectionScreenRect: CGRect)
}

enum SelectionAction {
    case copy
    case save
    case ocr
    case ocrCopyDirectly
    case translate
    case askAI
}

// MARK: - 屏幕原位翻译绘制图层 (自适应原文大小、防多行重叠碰撞、居中完整渲染零裁切)

final class InPlaceTranslateOverlayView: NSView {
    var blocks: [TranslatedBlock] = []
    var isShowingOriginal: Bool = false {
        didSet { needsDisplay = true }
    }
    
    private struct LayoutItem {
        let text: String
        let origRect: CGRect
        var cardRect: CGRect
        var fontSize: CGFloat
        var isSingleLine: Bool
    }
    
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !isShowingOriginal, !blocks.isEmpty else { return }
        
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bgColor = isDark ? NSColor(white: 0.13, alpha: 0.96) : NSColor(white: 1.0, alpha: 0.97)
        let strokeColor = isDark ? NSColor(white: 0.32, alpha: 0.50) : NSColor(white: 0.86, alpha: 0.75)
        let textColor = isDark ? NSColor.white : NSColor(white: 0.10, alpha: 1.0)
        
        // 第一步：将归一化坐标转换为视图坐标，并按原文字块真实视觉高度计算自适应字号与背景框
        var items: [LayoutItem] = []
        items.reserveCapacity(blocks.count)
        
        let rawRects: [CGRect] = blocks.map { b in
            CGRect(
                x: b.boundingBox.origin.x * bounds.width,
                y: b.boundingBox.origin.y * bounds.height,
                width: b.boundingBox.width * bounds.width,
                height: b.boundingBox.height * bounds.height
            )
        }
        
        for (idx, block) in blocks.enumerated() {
            let textToDraw = (block.targetText.isEmpty ? block.sourceText : block.targetText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !textToDraw.isEmpty else { continue }
            
            let r = rawRects[idx]
            let x = r.origin.x
            let y = r.origin.y
            let w = r.width
            let h = r.height
            
            // 计算该块右侧是否有同一水平行的相邻文字块（用于决定当译文稍宽时能否向右自然延展）
            var rightLimit = bounds.width - 2
            for (otherIdx, otherRect) in rawRects.enumerated() where otherIdx != idx {
                let verticalOverlap = min(r.maxY, otherRect.maxY) - max(r.minY, otherRect.minY)
                if verticalOverlap > min(h, otherRect.height) * 0.35 && otherRect.minX > r.minX + 4 {
                    rightLimit = min(rightLimit, otherRect.minX - 4)
                }
            }
            let maxAvailableWidth = max(w, rightLimit - x)
            
            // 核心修复 1：根据原文字块的实际高度 h 自适应匹配初始字号（标题大、正文适中、小字紧凑）
            var fontSize = min(max(h * 0.72, 8.5), 26.0)
            if !fontSize.isFinite { fontSize = 12.0 }
            let padX: CGFloat = 3.0
            
            var font = SelectionCanvasFont.resolveSystemFont(size: fontSize, weight: .medium)
            var singleLineSize = (textToDraw as NSString).size(
                withAttributes: SelectionCanvasFont.makeAttributes(font: font, color: textColor)
            )
            
            // 若单行宽度超过原框宽度，优先尝试在右侧空白区域内微扩，否则自动按比例缩小字号以完整容纳全部文字
            if singleLineSize.width + padX * 2 > w {
                if singleLineSize.width + padX * 2 <= maxAvailableWidth {
                    // 右侧有充足空白，允许背景框自然延展，保持字号清晰
                } else {
                    let scale = max(0.62, (maxAvailableWidth - padX * 2) / max(1, singleLineSize.width))
                    fontSize = max(8.0, fontSize * scale)
                    font = SelectionCanvasFont.resolveSystemFont(size: fontSize, weight: .medium)
                    singleLineSize = (textToDraw as NSString).size(
                        withAttributes: SelectionCanvasFont.makeAttributes(font: font, color: textColor)
                    )
                }
            }
            
            let finalWidth = min(maxAvailableWidth, max(w, singleLineSize.width + padX * 2))
            // 背景框高度严格贴合原框高度与实际字体行高，绝不盲目上下外扩 +4pt 侵占相邻行
            let neededHeight = max(h, singleLineSize.height + 1.5)
            let cardY = y + (h - neededHeight) / 2.0
            
            let cardRect = CGRect(
                x: max(1, x - 1),
                y: max(1, cardY),
                width: min(bounds.width - max(1, x - 1) - 1, finalWidth + 2),
                height: neededHeight
            )
            
            items.append(
                LayoutItem(
                    text: textToDraw,
                    origRect: r,
                    cardRect: cardRect,
                    fontSize: fontSize,
                    isSingleLine: singleLineSize.width <= cardRect.width
                )
            )
        }
        
        // 核心修复 2：按从上到下顺序检测并消解相邻多行之间的垂直重叠（防止上下两行背景框互相遮挡）
        items.sort { $0.cardRect.midY > $1.cardRect.midY }
        
        if items.count > 1 {
            for i in 0..<(items.count - 1) {
                for j in (i + 1)..<items.count {
                    let upper = items[i].cardRect
                    let lower = items[j].cardRect
                    
                    // 判断水平方向是否有交集
                    let horizOverlap = min(upper.maxX, lower.maxX) - max(upper.minX, lower.minX)
                    guard horizOverlap > 6 else { continue }
                    
                    // 若上行底边低于下行顶边（发生垂直堆叠挤压）
                    let overlapY = lower.maxY - upper.minY
                    if overlapY > -0.5 {
                        // 将两行交界线严格置于两原文字块的中心分界处，并微调两行字号防止越界
                        let midBoundary = (items[i].origRect.minY + items[j].origRect.maxY) / 2.0
                        let newUpperMinY = max(midBoundary + 0.5, items[i].origRect.minY)
                        let newLowerMaxY = min(midBoundary - 0.5, items[j].origRect.maxY)
                        
                        let upperNewH = max(10, upper.maxY - newUpperMinY)
                        items[i].cardRect.origin.y = newUpperMinY
                        items[i].cardRect.size.height = upperNewH
                        items[i].fontSize = min(items[i].fontSize, max(8.0, upperNewH * 0.72))
                        
                        let lowerNewH = max(10, newLowerMaxY - lower.minY)
                        items[j].cardRect.size.height = lowerNewH
                        items[j].fontSize = min(items[j].fontSize, max(8.0, lowerNewH * 0.72))
                    }
                }
            }
        }
        
        // 第二步：先统一绘制所有块的柔和背景底板，再统一在顶层绘制文字（防止后绘制的背景遮挡前一行文字边缘）
        for item in items {
            let radius = min(4.0, item.cardRect.height * 0.22)
            let path = NSBezierPath(roundedRect: item.cardRect, xRadius: radius, yRadius: radius)
            bgColor.setFill()
            path.fill()
            strokeColor.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
        
        // 第三步：顶层无裁切居中绘制文字，确保每个汉字笔画 100% 完整显示
        for item in items {
            let font = SelectionCanvasFont.resolveSystemFont(size: item.fontSize, weight: .medium)
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            para.alignment = .left
            
            let attrs = SelectionCanvasFont.makeAttributes(font: font, color: textColor, paragraphStyle: para)
            
            let str = item.text as NSString
            let textSize = str.size(withAttributes: attrs)
            let drawX = item.cardRect.minX + 3.0
            let drawY = item.cardRect.midY - textSize.height / 2.0
            
            // 使用宽松高度的绘制矩形，彻底杜绝 AppKit 因高度差 1~2px 而把汉字下半部分切掉的问题
            let drawRect = CGRect(
                x: drawX,
                y: drawY,
                width: max(10, item.cardRect.width - 5.0),
                height: textSize.height + 4.0
            )
            str.draw(in: drawRect, withAttributes: attrs)
        }
    }
}

// MARK: - 截屏工具栏按钮

final class SnapToolbarButton: NSButton {
    var isFeatured: Bool = false
    var isActiveTool: Bool = false {
        didSet { updateAppearance() }
    }
    var onHoverChanged: ((Bool) -> Void)?
    private var isHovering: Bool = false
    private var trackingAreaRef: NSTrackingArea?
    
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        let extraW: CGFloat = title.isEmpty ? 12 : 14
        return NSSize(width: max(30, size.width + extraW), height: 30)
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ref = trackingAreaRef { removeTrackingArea(ref) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }
    
    func updateAppearance() {
        wantsLayer = true
        layer?.cornerRadius = 8
        if isActiveTool {
            layer?.backgroundColor = NSColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.16).cgColor
            contentTintColor = NSColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 1.0)
        } else if isHovering {
            if isFeatured {
                layer?.backgroundColor = NSColor(red: 0.55, green: 0.35, blue: 0.98, alpha: 0.14).cgColor
            } else {
                layer?.backgroundColor = NSColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.10).cgColor
            }
            contentTintColor = isFeatured
                ? NSColor(red: 0.55, green: 0.35, blue: 0.98, alpha: 1.0)
                : NSColor(white: 0.14, alpha: 1.0)
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            contentTintColor = isFeatured
                ? NSColor(red: 0.55, green: 0.35, blue: 0.98, alpha: 1.0)
                : NSColor(white: 0.14, alpha: 1.0)
        }
    }
    
    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovering = true
        updateAppearance()
        onHoverChanged?(true)
    }
    
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovering = false
        updateAppearance()
        onHoverChanged?(false)
    }
}

// MARK: - 标记配色与线宽圆点按钮

final class AnnotationSwatchButton: NSButton {
    let swatchColor: NSColor
    let dotDiameter: CGFloat
    var isSelectedSwatch: Bool = false {
        didSet { needsDisplay = true }
    }
    
    init(color: NSColor, dotDiameter: CGFloat = 13, target: AnyObject?, action: Selector?) {
        self.swatchColor = color
        self.dotDiameter = dotDiameter
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        self.target = target
        self.action = action
        self.title = ""
        self.isBordered = false
        self.bezelStyle = .regularSquare
        self.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        
        if isSelectedSwatch {
            let ringRadius = max(dotDiameter / 2.0 + 3.2, 8.8)
            let ringRect = CGRect(
                x: center.x - ringRadius,
                y: center.y - ringRadius,
                width: ringRadius * 2,
                height: ringRadius * 2
            )
            ctx.setStrokeColor(NSColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.95).cgColor)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: ringRect)
        }
        
        let dotRect = CGRect(
            x: center.x - dotDiameter / 2.0,
            y: center.y - dotDiameter / 2.0,
            width: dotDiameter,
            height: dotDiameter
        )
        ctx.setFillColor(swatchColor.cgColor)
        ctx.fillEllipse(in: dotRect)
        
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(0.7)
        ctx.strokeEllipse(in: dotRect)
        ctx.restoreGState()
    }
}

// MARK: - 智能吸附窗口信息模型

struct DetectedWindowInfo: Sendable {
    let title: String
    let owner: String
    let localRect: CGRect
}

// MARK: - 选区缩放控制点与几何计算工具（纯值类型，便于精确命中检测与单测验证）

enum SelectionResizeHandle: CaseIterable, Equatable, Sendable {
    case topLeft
    case top
    case topRight
    case right
    case bottomRight
    case bottom
    case bottomLeft
    case left
    
    /// 返回该控制点在选区矩形上的逻辑坐标（AppKit 左下角原点：maxY 为顶边，minY 为底边）
    func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft:     return CGPoint(x: rect.minX, y: rect.maxY)
        case .top:         return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight:    return CGPoint(x: rect.maxX, y: rect.maxY)
        case .right:       return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottom:      return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomLeft:  return CGPoint(x: rect.minX, y: rect.minY)
        case .left:        return CGPoint(x: rect.minX, y: rect.midY)
        }
    }
    
    var adjustsLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var adjustsRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var adjustsTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var adjustsBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
}

enum SelectionRectGeometry {
    static let defaultMinSize: CGFloat = 10.0
    
    /// 命中测试：优先检测 4 个角点，其次 4 条边中点，最后检测 4 条边框线
    static func hitTestHandle(
        at point: CGPoint,
        in rect: CGRect,
        handleRadius: CGFloat = 10.0,
        edgeTolerance: CGFloat = 5.0
    ) -> SelectionResizeHandle? {
        let corners: [SelectionResizeHandle] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
        if let bestCorner = closestHandle(in: corners, to: point, in: rect, maxDistance: handleRadius) {
            return bestCorner
        }
        
        let midpoints: [SelectionResizeHandle] = [.top, .right, .bottom, .left]
        if let bestMidpoint = closestHandle(in: midpoints, to: point, in: rect, maxDistance: handleRadius) {
            return bestMidpoint
        }
        
        // 选区达到一定尺寸后，允许直接拖动四条边框线进行单方向缩放
        guard rect.width >= 20, rect.height >= 20 else { return nil }
        
        let withinX = point.x >= rect.minX - edgeTolerance && point.x <= rect.maxX + edgeTolerance
        let withinY = point.y >= rect.minY - edgeTolerance && point.y <= rect.maxY + edgeTolerance
        
        let distTop = withinX ? abs(point.y - rect.maxY) : .greatestFiniteMagnitude
        let distBottom = withinX ? abs(point.y - rect.minY) : .greatestFiniteMagnitude
        let distLeft = withinY ? abs(point.x - rect.minX) : .greatestFiniteMagnitude
        let distRight = withinY ? abs(point.x - rect.maxX) : .greatestFiniteMagnitude
        
        let edgeCandidates: [(SelectionResizeHandle, CGFloat)] = [
            (.top, distTop),
            (.bottom, distBottom),
            (.left, distLeft),
            (.right, distRight)
        ]
        if let best = edgeCandidates.min(by: { $0.1 < $1.1 }), best.1 <= edgeTolerance {
            return best.0
        }
        return nil
    }
    
    private static func closestHandle(
        in handles: [SelectionResizeHandle],
        to point: CGPoint,
        in rect: CGRect,
        maxDistance: CGFloat
    ) -> SelectionResizeHandle? {
        var bestHandle: SelectionResizeHandle? = nil
        var bestDistance = maxDistance
        for handle in handles {
            let pt = handle.point(in: rect)
            let dist = hypot(point.x - pt.x, point.y - pt.y)
            if dist <= bestDistance {
                bestDistance = dist
                bestHandle = handle
            }
        }
        return bestHandle
    }
    
    /// 根据锚定初始矩形、拖动的控制点与当前光标位置计算新选区：
    /// 自动钳制在屏幕边界内、支持反向越过对边自动翻转归一化、并保证最小尺寸不小于 minSize。
    static func resizedRect(
        from anchor: CGRect,
        handle: SelectionResizeHandle,
        dragPoint: CGPoint,
        within bounds: CGRect,
        minSize: CGFloat = defaultMinSize
    ) -> CGRect {
        let px = min(max(bounds.minX, dragPoint.x), bounds.maxX)
        let py = min(max(bounds.minY, dragPoint.y), bounds.maxY)
        
        let effectiveMinW = min(max(1.0, minSize), bounds.width)
        let effectiveMinH = min(max(1.0, minSize), bounds.height)
        
        var minX = anchor.minX
        var maxX = anchor.maxX
        var minY = anchor.minY
        var maxY = anchor.maxY
        
        if handle.adjustsLeft {
            let fixedX = anchor.maxX
            (minX, maxX) = normalizedSpan(
                fixed: fixedX,
                moving: px,
                lowerBound: bounds.minX,
                upperBound: bounds.maxX,
                minLength: effectiveMinW
            )
        } else if handle.adjustsRight {
            let fixedX = anchor.minX
            (minX, maxX) = normalizedSpan(
                fixed: fixedX,
                moving: px,
                lowerBound: bounds.minX,
                upperBound: bounds.maxX,
                minLength: effectiveMinW
            )
        }
        
        if handle.adjustsBottom {
            let fixedY = anchor.maxY
            (minY, maxY) = normalizedSpan(
                fixed: fixedY,
                moving: py,
                lowerBound: bounds.minY,
                upperBound: bounds.maxY,
                minLength: effectiveMinH
            )
        } else if handle.adjustsTop {
            let fixedY = anchor.minY
            (minY, maxY) = normalizedSpan(
                fixed: fixedY,
                moving: py,
                lowerBound: bounds.minY,
                upperBound: bounds.maxY,
                minLength: effectiveMinH
            )
        }
        
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
    
    private static func normalizedSpan(
        fixed: CGFloat,
        moving: CGFloat,
        lowerBound: CGFloat,
        upperBound: CGFloat,
        minLength: CGFloat
    ) -> (CGFloat, CGFloat) {
        var low = min(fixed, moving)
        var high = max(fixed, moving)
        if high - low < minLength {
            if moving >= fixed {
                low = fixed
                high = min(upperBound, fixed + minLength)
                if high - low < minLength {
                    low = max(lowerBound, high - minLength)
                }
            } else {
                high = fixed
                low = max(lowerBound, fixed - minLength)
                if high - low < minLength {
                    high = min(upperBound, low + minLength)
                }
            }
        }
        return (low, high)
    }
    
    /// 整体平移选区，保持宽高不变且严格限制在屏幕边界内
    static func movedRect(from origin: CGRect, delta: CGPoint, within bounds: CGRect) -> CGRect {
        let width = min(origin.width, bounds.width)
        let height = min(origin.height, bounds.height)
        let clampedX = min(max(bounds.minX, origin.origin.x + delta.x), bounds.maxX - width)
        let clampedY = min(max(bounds.minY, origin.origin.y + delta.y), bounds.maxY - height)
        return CGRect(x: clampedX, y: clampedY, width: width, height: height)
    }
}

// MARK: - 主选区视图

final class SelectionView: NSView {
    weak var delegate: SelectionViewDelegate?
    var onFirstDrawComplete: ((TimeInterval) -> Void)?
    
    private let targetScreen: NSScreen
    private let backgroundImage: CGImage
    private let backingScale: CGFloat
    private var hasReportedFirstDraw = false
    
    private var isDragging = false
    private var hasDragged = false
    private var startPoint: CGPoint?
    private var currentRect: CGRect?
    private var mouseLocation: CGPoint = .zero
    
    // 选区缩放与整体平移交互状态
    private var activeResizeHandle: SelectionResizeHandle? = nil
    private var hoveredResizeHandle: SelectionResizeHandle? = nil
    private var resizeAnchorRect: CGRect? = nil
    private var isMovingSelection: Bool = false
    private var moveStartPoint: CGPoint? = nil
    private var moveOriginRect: CGRect? = nil
    
    private var detectedWindows: [DetectedWindowInfo] = []
    private var hoveredWindowRect: CGRect? = nil
    
    private var actionToolbar: NSView?
    private var annotationToolbar: NSView?
    private var annotateToggleButton: SnapToolbarButton?
    private var copyToolbarButton: SnapToolbarButton?
    private var copyHoverMenuView: NSView?
    private var copyHoverShowWorkItem: DispatchWorkItem?
    private var copyHoverHideWorkItem: DispatchWorkItem?
    private var isHoveringCopyTrigger: Bool = false
    private var isHoveringCopySubmenu: Bool = false
    private var ocrToolbarButton: SnapToolbarButton?
    private var ocrHoverMenuView: NSView?
    private var ocrHoverShowWorkItem: DispatchWorkItem?
    private var ocrHoverHideWorkItem: DispatchWorkItem?
    private var isHoveringOCRTrigger: Bool = false
    private var isHoveringOCRSubmenu: Bool = false
    private var trackingAreaRef: NSTrackingArea?
    
    // 轻量标记模式状态（默认使用矩形框选工具）
    private var isAnnotationMode: Bool = false
    private var activeAnnotationTool: AnnotationTool = .rectangle
    private var activeAnnotationColor: AnnotationColor = .red
    private var activeAnnotationStroke: AnnotationStrokeWidth = .medium
    private var annotations: [AnnotationItem] = []
    private var activeDrawingAnnotation: AnnotationItem? = nil
    private var isDrawingAnnotation: Bool = false
    
    // 防同一按键事件被重复处理的时间戳
    private var lastHandledKeyTimestamp: TimeInterval = -1
    
    private var inPlaceOverlayView: InPlaceTranslateOverlayView?
    private var inPlaceToolbar: NSView?
    private var inPlaceLoadingView: NSView?
    private var inPlaceBlocks: [TranslatedBlock] = []
    private var inPlaceFullText: String = ""
    private var isShowingOriginal: Bool = false
    private var inPlaceTargetLang: String = "中文（简体）"
    private var toastView: NSView?
    
    /// 当前是否正处于活跃的拖拽选区、缩放/移动选区、标记绘制或已有未保存标注状态（供 AppDelegate 防止快捷键误中断）
    var isInteracting: Bool {
        isDragging || activeResizeHandle != nil || isMovingSelection || isDrawingAnnotation || !annotations.isEmpty || inPlaceOverlayView != nil
    }
    
    /// 自绘 Retina 高清对角双向缩放光标（无私有 API 依赖）：↖↘ 与 ↗↙
    private static func makeDiagonalResizeCursor(degrees: CGFloat) -> NSCursor {
        let size = NSSize(width: 22, height: 22)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: degrees * .pi / 180.0)
            
            let arrowPath = CGMutablePath()
            // 水平双向箭头轮廓，旋转 45° / 135° 即得标准对角缩放光标
            arrowPath.move(to: CGPoint(x: -8.5, y: 0))
            arrowPath.addLine(to: CGPoint(x: -4.2, y: 4.0))
            arrowPath.addLine(to: CGPoint(x: -4.2, y: 1.5))
            arrowPath.addLine(to: CGPoint(x: 4.2, y: 1.5))
            arrowPath.addLine(to: CGPoint(x: 4.2, y: 4.0))
            arrowPath.addLine(to: CGPoint(x: 8.5, y: 0))
            arrowPath.addLine(to: CGPoint(x: 4.2, y: -4.0))
            arrowPath.addLine(to: CGPoint(x: 4.2, y: -1.5))
            arrowPath.addLine(to: CGPoint(x: -4.2, y: -1.5))
            arrowPath.addLine(to: CGPoint(x: -4.2, y: -4.0))
            arrowPath.closeSubpath()
            
            ctx.setLineJoin(.round)
            ctx.setLineWidth(2.2)
            ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.96))
            ctx.addPath(arrowPath)
            ctx.strokePath()
            
            ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0))
            ctx.addPath(arrowPath)
            ctx.fillPath()
            ctx.restoreGState()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 11, y: 11))
    }
    
    private static let diagonalNWSECursor: NSCursor = makeDiagonalResizeCursor(degrees: -45)
    private static let diagonalNESWCursor: NSCursor = makeDiagonalResizeCursor(degrees: 45)
    
    private func cursor(for handle: SelectionResizeHandle) -> NSCursor {
        switch handle {
        case .left, .right:
            return .resizeLeftRight
        case .top, .bottom:
            return .resizeUpDown
        case .topLeft, .bottomRight:
            return SelectionView.diagonalNWSECursor
        case .topRight, .bottomLeft:
            return SelectionView.diagonalNESWCursor
        }
    }
    
    /// 当选区左下角原点因缩放而变化时，平移已有标注的选区局部坐标以保持标注与屏幕画面像素对齐
    private func shiftAnnotations(by dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        for idx in annotations.indices {
            annotations[idx].startPoint.x += dx
            annotations[idx].startPoint.y += dy
            annotations[idx].endPoint.x += dx
            annotations[idx].endPoint.y += dy
            for pIdx in annotations[idx].points.indices {
                annotations[idx].points[pIdx].x += dx
                annotations[idx].points[pIdx].y += dy
            }
        }
    }
    
    static let snapCrosshairCursor: NSCursor = {
        let size = NSSize(width: 26, height: 26)
        let image = NSImage(size: size)
        image.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else {
            image.unlockFocus()
            return NSCursor.crosshair
        }
        
        let center = CGPoint(x: 13, y: 13)
        let length: CGFloat = 11.0
        let thickness: CGFloat = 2.6
        
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.95))
        ctx.setLineWidth(thickness + 1.8)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: center.x - length, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x + length, y: center.y))
        ctx.move(to: CGPoint(x: center.x, y: center.y - length))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + length))
        ctx.strokePath()
        
        ctx.setStrokeColor(CGColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 1.0))
        ctx.setLineWidth(thickness)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: center.x - length, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x + length, y: center.y))
        ctx.move(to: CGPoint(x: center.x, y: center.y - length))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + length))
        ctx.strokePath()
        
        ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fillEllipse(in: CGRect(x: center.x - 1.2, y: center.y - 1.2, width: 2.4, height: 2.4))
        
        image.unlockFocus()
        return NSCursor(image: image, hotSpot: NSPoint(x: 13, y: 13))
    }()
    
    init(frame: NSRect, screen: NSScreen, backgroundImage: CGImage, backingScale: CGFloat) {
        self.targetScreen = screen
        self.backgroundImage = backgroundImage
        self.backingScale = backingScale
        super.init(frame: frame)
        wantsLayer = true
        layer?.isOpaque = false
        
        // 将耗时的窗口列表枚举移至后台线程执行，彻底杜绝闲置后冷启动阻塞主线程导致选区卡顿/中断
        let screenFrame = screen.frame
        let viewBounds = self.bounds
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let results = Self.computeDetectedWindows(
                screenFrame: screenFrame,
                viewBounds: viewBounds,
                primaryHeight: primaryHeight
            )
            DispatchQueue.main.async { [weak self] in
                self?.applyScannedWindows(results, screenFrame: screenFrame)
            }
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private nonisolated static func computeDetectedWindows(
        screenFrame: CGRect,
        viewBounds: CGRect,
        primaryHeight: CGFloat
    ) -> [DetectedWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        
        let myPID = ProcessInfo.processInfo.processIdentifier
        var results: [DetectedWindowInfo] = []
        for win in list {
            let layer = win[kCGWindowLayer as String] as? Int ?? -1
            guard layer == 0 else { continue }
            
            let pid = win[kCGWindowOwnerPID as String] as? Int32 ?? 0
            if pid == myPID { continue }
            
            let owner = win[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "简映" || owner == "SnapLite" || owner == "Window Server" || owner == "Dock" || owner == "Notification Center" {
                continue
            }
            
            guard let boundsDict = win[kCGWindowBounds as String] as? [String: Any],
                  let qx = boundsDict["X"] as? CGFloat,
                  let qy = boundsDict["Y"] as? CGFloat,
                  let qw = boundsDict["Width"] as? CGFloat,
                  let qh = boundsDict["Height"] as? CGFloat else {
                continue
            }
            
            guard qw >= 80, qh >= 80 else { continue }
            
            let appKitY = primaryHeight - (qy + qh)
            let appKitRect = NSRect(x: qx, y: appKitY, width: qw, height: qh)
            
            let localX = appKitRect.origin.x - screenFrame.origin.x
            let localY = appKitRect.origin.y - screenFrame.origin.y
            let rawLocalRect = NSRect(x: localX, y: localY, width: qw, height: qh)
            let localRect = rawLocalRect.intersection(viewBounds)
            
            if !localRect.isNull && localRect.width >= 80 && localRect.height >= 80 {
                let title = win[kCGWindowName as String] as? String ?? owner
                results.append(DetectedWindowInfo(title: title, owner: owner, localRect: localRect))
            }
        }
        return results
    }
    
    private func applyScannedWindows(_ results: [DetectedWindowInfo], screenFrame: CGRect) {
        self.detectedWindows = results
        
        // 仅在尚未开始框选且没有选区时刷新悬停吸附框，绝不干扰正在进行的拖拽操作
        guard !isDragging, currentRect == nil, inPlaceOverlayView == nil else { return }
        let globalMouse = NSEvent.mouseLocation
        let localPoint = CGPoint(
            x: globalMouse.x - screenFrame.origin.x,
            y: globalMouse.y - screenFrame.origin.y
        )
        if bounds.contains(localPoint) {
            self.mouseLocation = localPoint
            if let matched = results.first(where: { $0.localRect.contains(localPoint) }) {
                self.hoveredWindowRect = matched.localRect
                self.needsDisplay = true
            }
        }
    }
    
    override var isOpaque: Bool {
        return false
    }
    
    override var acceptsFirstResponder: Bool {
        return true
    }
    
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        // 确保跨显示器首次点击无需二次激活即可直接框选
        return true
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        SelectionView.snapCrosshairCursor.set()
    }
    
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef = trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .cursorUpdate, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        self.trackingAreaRef = trackingArea
    }
    
    override func cursorUpdate(with event: NSEvent) {
        updateAppropriateCursor()
    }
    
    private func isPointInAnyToolbar(_ point: CGPoint) -> Bool {
        if let tb = actionToolbar, tb.frame.contains(point) { return true }
        if let atb = annotationToolbar, atb.frame.contains(point) { return true }
        if let copySub = copyHoverMenuView, copySub.frame.contains(point) { return true }
        if let ocrSub = ocrHoverMenuView, ocrSub.frame.contains(point) { return true }
        if let itb = inPlaceToolbar, itb.frame.contains(point) { return true }
        return false
    }
    
    private func updateAppropriateCursor() {
        if isPointInAnyToolbar(mouseLocation) {
            NSCursor.arrow.set()
            return
        }
        if let activeHandle = activeResizeHandle {
            cursor(for: activeHandle).set()
            return
        }
        if isMovingSelection {
            NSCursor.closedHand.set()
            return
        }
        if isAnnotationMode, let rect = currentRect, rect.contains(mouseLocation) {
            NSCursor.crosshair.set()
            return
        }
        if !isAnnotationMode, inPlaceOverlayView == nil, let rect = currentRect {
            if let handle = SelectionRectGeometry.hitTestHandle(at: mouseLocation, in: rect) {
                cursor(for: handle).set()
                return
            }
            if rect.contains(mouseLocation) {
                NSCursor.openHand.set()
                return
            }
            SelectionView.snapCrosshairCursor.set()
            return
        }
        if isDragging || currentRect == nil {
            SelectionView.snapCrosshairCursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }
    
    override func keyDown(with event: NSEvent) {
        if !handleKeyEvent(event) {
            super.keyDown(with: event)
        }
    }
    
    /// 统一键盘快捷键处理（同时供原生 keyDown 与 OverlayPanel 非激活兜底监听调用）
    @discardableResult
    func handleKeyEvent(_ event: NSEvent) -> Bool {
        if event.timestamp > 0 && abs(event.timestamp - lastHandledKeyTimestamp) < 0.03 {
            return true
        }
        lastHandledKeyTimestamp = event.timestamp
        
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        
        // ⌘Z 撤销最后一笔标记
        if mods == .command && event.keyCode == 6 {
            if !annotations.isEmpty {
                onUndoAnnotationClicked()
                return true
            }
            return false
        }
        
        // ⌘S 保存当前选区截图到本地文件夹
        if mods == .command && event.keyCode == 1 {
            if currentRect != nil {
                onSaveClicked()
                return true
            }
            return false
        }
        
        // 未按下 Command/Control/Option 时的单键快捷键
        guard mods.isEmpty else { return false }
        
        switch event.keyCode {
        case 53: // ESC
            delegate?.selectionViewDidCancel(self)
            return true
        case 36, 76: // Return / Enter
            if currentRect != nil {
                onCopyClicked()
            } else {
                delegate?.selectionViewDidCancel(self)
            }
            return true
        case 8: // C
            if currentRect != nil { onCopyClicked(); return true }
        case 1: // S (保存截图到本地)
            if currentRect != nil { onSaveClicked(); return true }
        case 2: // D (Draw / 标注切换)
            if currentRect != nil && inPlaceOverlayView == nil {
                onToggleAnnotationModeClicked()
                return true
            }
        case 31: // O (按默认设置执行 OCR；⇧O 触发另一种互补模式)
            if currentRect != nil {
                if event.modifierFlags.contains(.shift) {
                    onOCRAlternateClicked()
                } else {
                    onOCRClicked()
                }
                return true
            }
        case 17: // T
            if currentRect != nil { onTranslateClicked(); return true }
        case 0: // A
            if currentRect != nil { onAskAIClicked(); return true }
        case 18: // 1 -> 画笔
            if isAnnotationMode { selectAnnotationTool(.pen); return true }
        case 19: // 2 -> 荧光笔
            if isAnnotationMode { selectAnnotationTool(.highlighter); return true }
        case 20: // 3 -> 箭头
            if isAnnotationMode { selectAnnotationTool(.arrow); return true }
        case 21: // 4 -> 直线
            if isAnnotationMode { selectAnnotationTool(.line); return true }
        case 23: // 5 -> 矩形框
            if isAnnotationMode { selectAnnotationTool(.rectangle); return true }
        case 49: // Space
            if currentRect == nil, let hovered = hoveredWindowRect {
                currentRect = hovered
                showToolbar(for: hovered)
                needsDisplay = true
                return true
            }
        default:
            break
        }
        return false
    }
    
    private func clampToBounds(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(0, point.x), bounds.width),
            y: min(max(0, point.y), bounds.height)
        )
    }
    
    private func clampToSelection(_ point: CGPoint, rect: CGRect) -> CGPoint {
        CGPoint(
            x: min(max(rect.minX, point.x), rect.maxX),
            y: min(max(rect.minY, point.y), rect.maxY)
        )
    }
    
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        mouseLocation = point
        
        if inPlaceOverlayView != nil {
            if let toolbar = inPlaceToolbar, toolbar.frame.contains(point) {
                super.mouseDown(with: event)
                return
            }
            if let overlay = inPlaceOverlayView, overlay.frame.contains(point) {
                super.mouseDown(with: event)
                return
            }
            delegate?.selectionViewDidCancel(self)
            return
        }
        
        if let toolbar = actionToolbar, toolbar.frame.contains(point) {
            super.mouseDown(with: event)
            return
        }
        if let atb = annotationToolbar, atb.frame.contains(point) {
            super.mouseDown(with: event)
            return
        }
        if let copySub = copyHoverMenuView, copySub.frame.contains(point) {
            super.mouseDown(with: event)
            return
        }
        if let ocrSub = ocrHoverMenuView, ocrSub.frame.contains(point) {
            super.mouseDown(with: event)
            return
        }
        
        // 标注模式下在选区内部直接起笔绘制标记
        if isAnnotationMode, let rect = currentRect {
            if rect.contains(point) {
                let localPt = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
                isDrawingAnnotation = true
                activeDrawingAnnotation = AnnotationItem(
                    tool: activeAnnotationTool,
                    color: activeAnnotationColor,
                    lineWidth: activeAnnotationStroke.rawValue,
                    startPoint: localPt,
                    endPoint: localPt,
                    points: [localPt]
                )
                updateAppropriateCursor()
                needsDisplay = true
                return
            } else if !annotations.isEmpty {
                // 已有标注时误点选区外部，保护当前标注不被意外清空
                showToast("标注模式下请点击「标注」退出后再重选区域")
                return
            } else {
                // 尚未画任何标注时允许直接重新框选
                isAnnotationMode = false
                hideAnnotationToolbar()
            }
        }
        
        // 非标注模式下：已有选区时优先支持拖动 8 个控制点/4 条边框缩放，或拖动选区内部整体平移
        if !isAnnotationMode, let rect = currentRect {
            if let handle = SelectionRectGeometry.hitTestHandle(at: point, in: rect) {
                activeResizeHandle = handle
                hoveredResizeHandle = handle
                resizeAnchorRect = rect
                hideToolbar()
                updateAppropriateCursor()
                needsDisplay = true
                return
            }
            if rect.contains(point) {
                isMovingSelection = true
                moveStartPoint = clampToBounds(point)
                moveOriginRect = rect
                hoveredResizeHandle = nil
                hideToolbar()
                updateAppropriateCursor()
                needsDisplay = true
                return
            }
        }
        
        // 重新框选新区域时清理旧标记与缩放/移动状态
        annotations.removeAll()
        activeDrawingAnnotation = nil
        isDrawingAnnotation = false
        isAnnotationMode = false
        activeResizeHandle = nil
        hoveredResizeHandle = nil
        resizeAnchorRect = nil
        isMovingSelection = false
        moveStartPoint = nil
        moveOriginRect = nil
        hideToolbar()
        
        let clampedPoint = clampToBounds(point)
        isDragging = true
        hasDragged = false
        startPoint = clampedPoint
        mouseLocation = clampedPoint
        updateAppropriateCursor()
        needsDisplay = true
    }
    
    override func mouseDragged(with event: NSEvent) {
        guard inPlaceOverlayView == nil else { return }
        let rawPoint = convert(event.locationInWindow, from: nil)
        
        // 标注绘制中
        if isDrawingAnnotation, var item = activeDrawingAnnotation, let rect = currentRect {
            let clamped = clampToSelection(rawPoint, rect: rect)
            mouseLocation = clamped
            let localRaw = CGPoint(x: clamped.x - rect.minX, y: clamped.y - rect.minY)
            let shiftPressed = event.modifierFlags.contains(.shift)
            
            switch item.tool {
            case .pen, .highlighter:
                if let last = item.points.last {
                    if hypot(localRaw.x - last.x, localRaw.y - last.y) >= 1.5 {
                        item.points.append(localRaw)
                    }
                } else {
                    item.points.append(localRaw)
                }
                item.endPoint = localRaw
            case .line, .arrow, .rectangle:
                let constrained = AnnotationRenderer.constrainedEndPoint(
                    from: item.startPoint,
                    to: localRaw,
                    tool: item.tool,
                    shiftPressed: shiftPressed
                )
                item.endPoint = CGPoint(
                    x: min(max(0, constrained.x), rect.width),
                    y: min(max(0, constrained.y), rect.height)
                )
            }
            activeDrawingAnnotation = item
            needsDisplay = true
            return
        }
        
        // 拖拽控制点 / 边框实时调整选区大小
        if let handle = activeResizeHandle, let anchor = resizeAnchorRect {
            let clamped = clampToBounds(rawPoint)
            mouseLocation = clamped
            let oldRect = currentRect ?? anchor
            let newRect = SelectionRectGeometry.resizedRect(
                from: anchor,
                handle: handle,
                dragPoint: clamped,
                within: bounds
            )
            if !annotations.isEmpty {
                shiftAnnotations(by: oldRect.minX - newRect.minX, dy: oldRect.minY - newRect.minY)
            }
            currentRect = newRect
            updateAppropriateCursor()
            needsDisplay = true
            return
        }
        
        // 拖拽选区内部整体平移
        if isMovingSelection, let start = moveStartPoint, let origin = moveOriginRect {
            let clamped = clampToBounds(rawPoint)
            mouseLocation = clamped
            let delta = CGPoint(x: clamped.x - start.x, y: clamped.y - start.y)
            currentRect = SelectionRectGeometry.movedRect(from: origin, delta: delta, within: bounds)
            updateAppropriateCursor()
            needsDisplay = true
            return
        }
        
        guard isDragging, let start = startPoint else { return }
        let point = clampToBounds(rawPoint)
        mouseLocation = point
        updateAppropriateCursor()
        
        let dx = abs(point.x - start.x)
        let dy = abs(point.y - start.y)
        if dx > 4 || dy > 4 {
            hasDragged = true
            hoveredWindowRect = nil
            
            let minX = min(start.x, point.x)
            let minY = min(start.y, point.y)
            currentRect = CGRect(x: minX, y: minY, width: dx, height: dy)
            needsDisplay = true
        }
    }
    
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseLocation = point
        
        if !isDragging && activeResizeHandle == nil && !isMovingSelection && !isDrawingAnnotation && !isAnnotationMode && inPlaceOverlayView == nil,
           let rect = currentRect {
            let newHover = isPointInAnyToolbar(point) ? nil : SelectionRectGeometry.hitTestHandle(at: point, in: rect)
            if newHover != hoveredResizeHandle {
                hoveredResizeHandle = newHover
                needsDisplay = true
            }
        } else if hoveredResizeHandle != nil {
            hoveredResizeHandle = nil
            needsDisplay = true
        }
        
        updateAppropriateCursor()
        
        if !isDragging && !isDrawingAnnotation && currentRect == nil && inPlaceOverlayView == nil {
            if let matched = detectedWindows.first(where: { $0.localRect.contains(point) }) {
                hoveredWindowRect = matched.localRect
            } else {
                hoveredWindowRect = nil
            }
            needsDisplay = true
        } else if isDragging || activeResizeHandle != nil {
            needsDisplay = true
        }
    }
    
    override func mouseUp(with event: NSEvent) {
        if isDrawingAnnotation {
            isDrawingAnnotation = false
            if let item = activeDrawingAnnotation, item.isMeaningful {
                annotations.append(item)
                if let rect = currentRect {
                    showAnnotationToolbar(for: rect)
                }
            }
            activeDrawingAnnotation = nil
            updateAppropriateCursor()
            needsDisplay = true
            return
        }
        
        if activeResizeHandle != nil {
            activeResizeHandle = nil
            resizeAnchorRect = nil
            if let rect = currentRect {
                hoveredResizeHandle = isPointInAnyToolbar(mouseLocation)
                    ? nil
                    : SelectionRectGeometry.hitTestHandle(at: mouseLocation, in: rect)
                showToolbar(for: rect)
            }
            updateAppropriateCursor()
            needsDisplay = true
            return
        }
        
        if isMovingSelection {
            isMovingSelection = false
            moveStartPoint = nil
            moveOriginRect = nil
            if let rect = currentRect {
                showToolbar(for: rect)
            }
            updateAppropriateCursor()
            needsDisplay = true
            return
        }
        
        guard isDragging else { return }
        isDragging = false
        
        if hasDragged {
            guard let rect = currentRect, rect.width >= 10, rect.height >= 10 else {
                currentRect = nil
                hideToolbar()
                updateAppropriateCursor()
                needsDisplay = true
                return
            }
            showToolbar(for: rect)
            updateAppropriateCursor()
            needsDisplay = true
        } else {
            if let hovered = hoveredWindowRect {
                currentRect = hovered
                showToolbar(for: hovered)
                updateAppropriateCursor()
                needsDisplay = true
            } else {
                currentRect = nil
                hideToolbar()
                updateAppropriateCursor()
                needsDisplay = true
            }
        }
    }
    
    override func rightMouseDown(with event: NSEvent) {
        // 标注模式下右键快速撤销最后一笔；无标注时右键直接取消截屏
        if isAnnotationMode && !annotations.isEmpty {
            onUndoAnnotationClicked()
            return
        }
        delegate?.selectionViewDidCancel(self)
    }
    
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        
        // 4K/5K 截屏背景已由底层独立 CALayer.contents 零拷贝 GPU 直出，此处仅绘制轻量遮罩、选区框、标注与放大镜
        context.saveGState()
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.22))
        
        if let rect = currentRect, rect.width > 0, rect.height > 0 {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(rect)
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.fill(bounds)
            context.restoreGState()
            
            // 在选区内部实时绘制全部用户标记（严格裁剪在选区内）
            if inPlaceOverlayView == nil && (!annotations.isEmpty || activeDrawingAnnotation != nil) {
                context.saveGState()
                context.clip(to: rect)
                context.translateBy(x: rect.minX, y: rect.minY)
                context.setShouldAntialias(true)
                context.setAllowsAntialiasing(true)
                AnnotationRenderer.draw(annotations: annotations, in: context)
                if let current = activeDrawingAnnotation {
                    AnnotationRenderer.draw(item: current, in: context)
                }
                context.restoreGState()
            }
            
            drawDashedSelectionBorder(context: context, rect: rect)
            drawControlPoints(context: context, rect: rect)
            
            if inPlaceOverlayView == nil {
                drawDimensionBadge(for: rect)
            }
            if (isDragging || activeResizeHandle != nil) && !isDrawingAnnotation {
                drawMagnifierLoupe(context: context, at: mouseLocation)
            }
        } else if let hovered = hoveredWindowRect, !isDragging, currentRect == nil {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(hovered)
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.fill(bounds)
            context.restoreGState()
            
            context.saveGState()
            let borderPath = NSBezierPath(roundedRect: hovered, xRadius: 8, yRadius: 8)
            NSColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.95).setStroke()
            borderPath.lineWidth = 2.4
            borderPath.stroke()
            context.restoreGState()
            
            drawWindowHoverBadge(for: hovered)
            if mouseLocation != .zero {
                drawMagnifierLoupe(context: context, at: mouseLocation)
            }
        } else {
            context.fill(bounds)
            context.restoreGState()
            if mouseLocation != .zero && inPlaceOverlayView == nil {
                drawMagnifierLoupe(context: context, at: mouseLocation)
            }
        }
        
        if !hasReportedFirstDraw {
            hasReportedFirstDraw = true
            let completedAt = ProcessInfo.processInfo.systemUptime
            let cb = onFirstDrawComplete
            onFirstDrawComplete = nil
            cb?(completedAt)
        }
    }
    
    /// 零拷贝 9x9 放大镜取色器：仅裁切光标周围 9×9 像素块 (324 字节) 进行实时采样，微秒级零卡顿
    private func drawMagnifierLoupe(context: CGContext, at point: CGPoint) {
        let gridCount = 9
        let cellSize: CGFloat = 10
        let gridSide = CGFloat(gridCount) * cellSize
        let infoHeight: CGFloat = 44
        let loupeWidth: CGFloat = 114
        let loupeHeight: CGFloat = gridSide + infoHeight
        
        var lx = point.x + 20
        var ly = point.y - loupeHeight - 20
        if lx + loupeWidth > bounds.width - 10 {
            lx = point.x - loupeWidth - 20
        }
        if ly < 10 {
            ly = point.y + 20
        }
        
        let loupeRect = CGRect(x: lx, y: ly, width: loupeWidth, height: loupeHeight)
        
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
        let cardPath = NSBezierPath(roundedRect: loupeRect, xRadius: 12, yRadius: 12)
        NSColor(white: 0.12, alpha: 0.94).setFill()
        cardPath.fill()
        context.restoreGState()
        
        let centerPxX = Int(point.x * backingScale)
        let centerPxY = Int((bounds.height - point.y) * backingScale)
        let half = gridCount / 2
        
        // 仅解码 9x9 = 81 像素的极小缓冲区，彻底消除整屏位图拷贝
        var pixels = [UInt8](repeating: 0, count: gridCount * gridCount * 4)
        let imgBounds = CGRect(x: 0, y: 0, width: backgroundImage.width, height: backgroundImage.height)
        let desiredRect = CGRect(x: centerPxX - half, y: centerPxY - half, width: gridCount, height: gridCount)
        let clippedRect = desiredRect.intersection(imgBounds)
        
        if !clippedRect.isNull && clippedRect.width >= 1 && clippedRect.height >= 1,
           let patch = backgroundImage.cropping(to: clippedRect) {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            if let sampleCtx = CGContext(
                data: &pixels,
                width: gridCount,
                height: gridCount,
                bitsPerComponent: 8,
                bytesPerRow: gridCount * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                sampleCtx.interpolationQuality = .none
                let dstX = clippedRect.origin.x - desiredRect.origin.x
                let dstY = desiredRect.maxY - clippedRect.maxY
                sampleCtx.draw(patch, in: CGRect(x: dstX, y: dstY, width: clippedRect.width, height: clippedRect.height))
            }
        }
        
        let gridOriginX = lx + (loupeWidth - gridSide) / 2
        let gridOriginY = ly + infoHeight - 4
        var centerHex = "#000000"
        
        for row in 0..<gridCount {
            for col in 0..<gridCount {
                let offset = (row * gridCount + col) * 4
                let r = pixels[offset]
                let g = pixels[offset + 1]
                let b = pixels[offset + 2]
                
                let cellRect = CGRect(
                    x: gridOriginX + CGFloat(col) * cellSize,
                    y: gridOriginY + CGFloat(gridCount - 1 - row) * cellSize,
                    width: cellSize,
                    height: cellSize
                )
                context.setFillColor(
                    CGColor(
                        red: CGFloat(r) / 255.0,
                        green: CGFloat(g) / 255.0,
                        blue: CGFloat(b) / 255.0,
                        alpha: 1.0
                    )
                )
                context.fill(cellRect)
                
                context.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.12))
                context.setLineWidth(0.5)
                context.stroke(cellRect)
                
                if row == half && col == half {
                    centerHex = String(format: "#%02X%02X%02X", r, g, b)
                }
            }
        }
        
        let centerCell = CGRect(
            x: gridOriginX + CGFloat(half) * cellSize,
            y: gridOriginY + CGFloat(half) * cellSize,
            width: cellSize,
            height: cellSize
        )
        context.setStrokeColor(CGColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 1.0))
        context.setLineWidth(1.6)
        context.stroke(centerCell)
        
        let hexAttrs = SelectionCanvasFont.makeAttributes(
            font: SelectionCanvasFont.loupeHexFont,
            color: NSColor.white
        )
        let coordText = "(\(Int(point.x)), \(Int(point.y)))"
        let coordAttrs = SelectionCanvasFont.makeAttributes(
            font: SelectionCanvasFont.loupeCoordFont,
            color: NSColor(white: 0.72, alpha: 1.0)
        )
        
        NSAttributedString(string: centerHex, attributes: hexAttrs).draw(at: CGPoint(x: gridOriginX, y: ly + 19))
        NSAttributedString(string: coordText, attributes: coordAttrs).draw(at: CGPoint(x: gridOriginX, y: ly + 5))
    }
    
    private func drawWindowHoverBadge(for rect: CGRect) {
        let text = "单击捕获此窗口"
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        
        let attrs = SelectionCanvasFont.makeAttributes(
            font: SelectionCanvasFont.windowHoverBadgeFont,
            color: NSColor.white,
            paragraphStyle: para
        )
        
        let attrString = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrString.size()
        
        let paddingH: CGFloat = 11
        let paddingV: CGFloat = 4.5
        let badgeWidth = textSize.width + paddingH * 2
        let badgeHeight = textSize.height + paddingV * 2
        
        let badgeX = rect.midX - badgeWidth / 2
        var badgeY = rect.maxY - badgeHeight - 10
        if badgeY < rect.minY + 10 {
            badgeY = rect.midY - badgeHeight / 2
        }
        
        let badgeRect = CGRect(x: badgeX, y: badgeY, width: badgeWidth, height: badgeHeight)
        let bgPath = NSBezierPath(roundedRect: badgeRect, xRadius: badgeHeight / 2, yRadius: badgeHeight / 2)
        
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowOffset = NSSize(width: 0, height: -1.5)
        shadow.shadowBlurRadius = 4
        shadow.set()
        
        NSColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.96).setFill()
        bgPath.fill()
        NSGraphicsContext.restoreGraphicsState()
        
        attrString.draw(at: CGPoint(x: badgeRect.minX + paddingH, y: badgeRect.minY + paddingV))
    }
    
    private func drawDashedSelectionBorder(context: CGContext, rect: CGRect) {
        context.saveGState()
        let dashPattern: [CGFloat] = [4.0, 4.0]
        context.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.5))
        context.setLineWidth(1.6)
        context.stroke(rect)
        
        context.setLineDash(phase: 0, lengths: dashPattern)
        context.setStrokeColor(CGColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.95))
        context.setLineWidth(1.3)
        context.stroke(rect)
        context.restoreGState()
    }
    
    private func drawControlPoints(context: CGContext, rect: CGRect) {
        guard inPlaceOverlayView == nil else { return }
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 0.6), blur: 2.0, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
        
        for handle in SelectionResizeHandle.allCases {
            let pt = handle.point(in: rect)
            let isHighlighted = !isAnnotationMode && (activeResizeHandle == handle || hoveredResizeHandle == handle)
            
            if isAnnotationMode {
                let radius: CGFloat = 2.8
                let dotRect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
                context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.65))
                context.fillEllipse(in: dotRect)
                context.setStrokeColor(CGColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.55))
                context.setLineWidth(1.0)
                context.strokeEllipse(in: dotRect)
            } else if isHighlighted {
                let radius: CGFloat = 5.4
                let dotRect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
                context.setFillColor(CGColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 1.0))
                context.fillEllipse(in: dotRect)
                context.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
                context.setLineWidth(2.0)
                context.strokeEllipse(in: dotRect)
            } else {
                let radius: CGFloat = 4.2
                let dotRect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
                context.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
                context.fillEllipse(in: dotRect)
                context.setStrokeColor(CGColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.98))
                context.setLineWidth(1.4)
                context.strokeEllipse(in: dotRect)
            }
        }
        context.restoreGState()
    }
    
    private func drawDimensionBadge(for rect: CGRect) {
        let widthPx = Int(rect.width * backingScale)
        let heightPx = Int(rect.height * backingScale)
        let badgeText = annotations.isEmpty
            ? "\(widthPx) × \(heightPx)"
            : "\(widthPx) × \(heightPx) · \(annotations.count) 处标注"
        
        let attrs = SelectionCanvasFont.makeAttributes(
            font: SelectionCanvasFont.dimensionBadgeFont,
            color: NSColor(white: 0.12, alpha: 1.0)
        )
        let attrString = NSAttributedString(string: badgeText, attributes: attrs)
        let textSize = attrString.size()
        
        let paddingH: CGFloat = 8
        let paddingV: CGFloat = 3.5
        let badgeSize = CGSize(width: textSize.width + paddingH * 2, height: textSize.height + paddingV * 2)
        
        var badgeY = rect.maxY + 6
        if badgeY + badgeSize.height > bounds.height - 6 {
            badgeY = rect.minY - badgeSize.height - 6
        }
        var badgeX = rect.minX
        if badgeX + badgeSize.width > bounds.width - 6 {
            badgeX = bounds.width - badgeSize.width - 6
        }
        if badgeX < 6 { badgeX = 6 }
        
        let badgeRect = CGRect(origin: CGPoint(x: badgeX, y: badgeY), size: badgeSize)
        let bgPath = NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6)
        
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 4
        shadow.set()
        
        NSColor.white.setFill()
        bgPath.fill()
        NSGraphicsContext.restoreGraphicsState()
        
        attrString.draw(at: CGPoint(x: badgeRect.minX + paddingH, y: badgeRect.minY + paddingV))
    }
    
    private func makeFloatingBarShell(stack: NSStackView, cornerRadius: CGFloat = 13) -> (container: NSView, fittingSize: CGSize) {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = cornerRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = false
        container.layer?.shadowColor = NSColor.black.withAlphaComponent(0.15).cgColor
        container.layer?.shadowOpacity = 1.0
        container.layer?.shadowOffset = CGSize(width: 0, height: -3)
        container.layer?.shadowRadius = 10
        
        let toolbar = NSVisualEffectView()
        toolbar.appearance = NSAppearance(named: .aqua)
        toolbar.material = .popover
        toolbar.blendingMode = .withinWindow
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = cornerRadius
        toolbar.layer?.cornerCurve = .continuous
        toolbar.layer?.masksToBounds = true
        toolbar.layer?.backgroundColor = NSColor.white.cgColor
        toolbar.layer?.borderColor = NSColor(white: 0.86, alpha: 0.9).cgColor
        toolbar.layer?.borderWidth = 0.8
        
        toolbar.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: toolbar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor)
        ])
        
        container.addSubview(toolbar)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: container.topAnchor),
            toolbar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            toolbar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        
        container.layoutSubtreeIfNeeded()
        return (container, stack.fittingSize)
    }
    
    private func showToolbar(for rect: CGRect) {
        hideToolbar()
        
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.alignment = .centerY
        
        let copyBtn = makeToolbarButton(title: "复制", icon: "doc.on.doc", action: #selector(onCopyClicked), shortcutHint: nil)
        copyBtn.toolTip = "复制截图 (↵ / C) · 悬停可保存到本地 (S)"
        copyBtn.onHoverChanged = { [weak self] entering in
            self?.handleCopyTriggerHoverChanged(entering)
        }
        self.copyToolbarButton = copyBtn
        let annotateBtn = makeToolbarButton(title: "标注", icon: "pencil.tip.crop.circle", action: #selector(onToggleAnnotationModeClicked), shortcutHint: "D")
        annotateBtn.isActiveTool = isAnnotationMode
        self.annotateToggleButton = annotateBtn
        
        let isDirectCopyDefault = (AIConfig.shared.ocrDefaultAction == .copyDirectly)
        let ocrTooltip = isDirectCopyDefault
            ? "直接提取并复制文本 (O) · 悬停可展开浮窗 (⇧O)"
            : "提取文字并展开浮窗 (O) · 悬停可直接复制 (⇧O)"
        let ocrBtn = makeToolbarButton(title: "提取文字", icon: "text.viewfinder", action: #selector(onOCRClicked), shortcutHint: nil)
        ocrBtn.toolTip = ocrTooltip
        ocrBtn.onHoverChanged = { [weak self] entering in
            self?.handleOCRTriggerHoverChanged(entering)
        }
        self.ocrToolbarButton = ocrBtn
        let transBtn = makeToolbarButton(title: "翻译", icon: "character.bubble", action: #selector(onTranslateClicked), shortcutHint: "T")
        let cancelBtn = makeToolbarButton(title: "取消", icon: "xmark", action: #selector(onCancelClicked), shortcutHint: "Esc")
        let aiBtn = makeToolbarAIButton(title: "问问 AI", icon: "sparkles", action: #selector(onAskAIClicked), shortcutHint: "A")
        
        stack.addArrangedSubview(copyBtn)
        stack.addArrangedSubview(annotateBtn)
        stack.addArrangedSubview(ocrBtn)
        stack.addArrangedSubview(transBtn)
        stack.addArrangedSubview(makeSeparator())
        stack.addArrangedSubview(cancelBtn)
        stack.addArrangedSubview(aiBtn)
        
        let (container, fittingSize) = makeFloatingBarShell(stack: stack, cornerRadius: 13)
        
        var toolbarX = rect.maxX - fittingSize.width
        var toolbarY = rect.minY - fittingSize.height - 10
        if toolbarY < 10 { toolbarY = rect.maxY + 10 }
        if toolbarY + fittingSize.height > bounds.height - 10 {
            // 全屏或接近全屏选区时，稳妥停靠在选区底边内侧，绝不飞出屏幕外
            toolbarY = max(10, min(bounds.height - fittingSize.height - 10, rect.minY + 14))
        }
        if toolbarX < 10 { toolbarX = 10 }
        if toolbarX + fittingSize.width > bounds.width - 10 {
            toolbarX = bounds.width - fittingSize.width - 10
        }
        
        container.frame = CGRect(x: toolbarX, y: toolbarY, width: fittingSize.width, height: fittingSize.height)
        addSubview(container)
        self.actionToolbar = container
        
        if isAnnotationMode {
            showAnnotationToolbar(for: rect)
        }
    }
    
    /// 显示二级轻量标注子工具栏（5 种高频标记工具 + 5 色圆点 + 3 档线宽 + 撤销/清空）
    private func showAnnotationToolbar(for rect: CGRect) {
        hideAnnotationToolbar()
        guard let mainBar = actionToolbar else { return }
        
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        stack.alignment = .centerY
        
        // 1. 图形工具图标按钮（画笔 / 荧光笔 / 箭头 / 直线 / 矩形框）
        for (idx, tool) in AnnotationTool.allCases.enumerated() {
            let btn = makeIconToolbarButton(
                icon: tool.symbolName,
                tooltip: "\(tool.title) (快捷键: \(tool.shortcutHint))",
                action: #selector(onSelectAnnotationToolButton(_:)),
                tag: idx,
                isActive: tool == activeAnnotationTool
            )
            stack.addArrangedSubview(btn)
        }
        
        stack.addArrangedSubview(makeSeparator())
        
        // 2. 5 个精选高对比色圆点
        for (idx, color) in AnnotationColor.allCases.enumerated() {
            let swatch = AnnotationSwatchButton(
                color: color.nsColor,
                dotDiameter: 13,
                target: self,
                action: #selector(onSelectAnnotationColorButton(_:))
            )
            swatch.tag = idx
            swatch.isSelectedSwatch = (color == activeAnnotationColor)
            swatch.toolTip = color.title
            stack.addArrangedSubview(swatch)
        }
        
        stack.addArrangedSubview(makeSeparator())
        
        // 3. 3 档线宽圆点（细 / 中 / 粗）
        for (idx, width) in AnnotationStrokeWidth.allCases.enumerated() {
            let swatch = AnnotationSwatchButton(
                color: NSColor(white: 0.22, alpha: 1.0),
                dotDiameter: width.dotDiameter,
                target: self,
                action: #selector(onSelectAnnotationWidthButton(_:))
            )
            swatch.tag = idx
            swatch.isSelectedSwatch = (width == activeAnnotationStroke)
            swatch.toolTip = "线宽: \(width.title)"
            stack.addArrangedSubview(swatch)
        }
        
        stack.addArrangedSubview(makeSeparator())
        
        // 4. 撤销 (⌘Z) 与清空按钮
        let undoBtn = makeIconToolbarButton(
            icon: "arrow.uturn.backward",
            tooltip: "撤销上一笔标注 (⌘Z)",
            action: #selector(onUndoAnnotationClicked),
            tag: 0,
            isActive: false
        )
        undoBtn.isEnabled = !annotations.isEmpty
        undoBtn.alphaValue = annotations.isEmpty ? 0.38 : 1.0
        stack.addArrangedSubview(undoBtn)
        
        let clearBtn = makeIconToolbarButton(
            icon: "trash",
            tooltip: "清空全部标注",
            action: #selector(onClearAnnotationsClicked),
            tag: 0,
            isActive: false
        )
        clearBtn.isEnabled = !annotations.isEmpty
        clearBtn.alphaValue = annotations.isEmpty ? 0.38 : 1.0
        stack.addArrangedSubview(clearBtn)
        
        let (container, fittingSize) = makeFloatingBarShell(stack: stack, cornerRadius: 12)
        
        // 优先贴合主工具栏正下方；若贴近屏幕底部则自动翻至主工具栏正上方或选区上方
        var subX = mainBar.frame.maxX - fittingSize.width
        if subX < 10 { subX = 10 }
        if subX + fittingSize.width > bounds.width - 10 {
            subX = bounds.width - fittingSize.width - 10
        }
        
        let mainIsBelowSelection = mainBar.frame.maxY <= rect.minY + 2
        var subY: CGFloat
        if mainIsBelowSelection {
            let belowMain = mainBar.frame.minY - fittingSize.height - 8
            if belowMain >= 10 {
                subY = belowMain
            } else {
                let aboveSelection = rect.maxY + 10
                if aboveSelection + fittingSize.height <= bounds.height - 10 {
                    subY = aboveSelection
                } else {
                    subY = min(bounds.height - fittingSize.height - 10, mainBar.frame.maxY + 8)
                }
            }
        } else {
            let aboveMain = mainBar.frame.maxY + 8
            if aboveMain + fittingSize.height <= bounds.height - 10 {
                subY = aboveMain
            } else {
                subY = max(10, mainBar.frame.minY - fittingSize.height - 8)
            }
        }
        subY = min(max(10, subY), bounds.height - fittingSize.height - 10)
        
        container.frame = CGRect(x: subX, y: subY, width: fittingSize.width, height: fittingSize.height)
        addSubview(container)
        self.annotationToolbar = container
    }
    
    private func hideAnnotationToolbar() {
        annotationToolbar?.removeFromSuperview()
        annotationToolbar = nil
    }
    
    // MARK: - 「复制」悬停延展二级下拉按钮（零新增主栏按钮，悬停滑出「保存」到本地文件夹）
    
    private func handleCopyTriggerHoverChanged(_ entering: Bool) {
        isHoveringCopyTrigger = entering
        if entering {
            hideOCRHoverSubmenu()
            copyHoverHideWorkItem?.cancel()
            copyHoverHideWorkItem = nil
            guard copyHoverMenuView == nil else { return }
            copyHoverShowWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self = self, self.isHoveringCopyTrigger, self.actionToolbar != nil else { return }
                self.showCopyHoverSubmenu()
            }
            copyHoverShowWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: item)
        } else {
            copyHoverShowWorkItem?.cancel()
            copyHoverShowWorkItem = nil
            scheduleHideCopyHoverSubmenu()
        }
    }
    
    private func handleCopySubmenuHoverChanged(_ entering: Bool) {
        isHoveringCopySubmenu = entering
        if entering {
            copyHoverHideWorkItem?.cancel()
            copyHoverHideWorkItem = nil
        } else {
            scheduleHideCopyHoverSubmenu()
        }
    }
    
    private func scheduleHideCopyHoverSubmenu() {
        copyHoverHideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if !self.isHoveringCopyTrigger && !self.isHoveringCopySubmenu {
                self.hideCopyHoverSubmenu()
            }
        }
        copyHoverHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: item)
    }
    
    private func showCopyHoverSubmenu() {
        hideCopyHoverSubmenu()
        hideOCRHoverSubmenu()
        guard let mainBar = actionToolbar, let copyBtn = copyToolbarButton else { return }
        
        let subBtn = makeToolbarButton(title: "保存", icon: "square.and.arrow.down", action: #selector(onSaveClicked), shortcutHint: nil)
        subBtn.toolTip = "将当前截图（含标注）保存至本地文件夹 (快捷键: S / ⌘S)"
        subBtn.onHoverChanged = { [weak self] entering in
            self?.handleCopySubmenuHoverChanged(entering)
        }
        
        let stack = NSStackView(views: [subBtn])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.alignment = .centerY
        
        let (container, fittingSize) = makeFloatingBarShell(stack: stack, cornerRadius: 11)
        
        // 将二级下拉按钮水平居中对齐到「复制」按钮，并智能避开二级标注栏与屏幕上下边界
        let copyBtnRectInSelf = copyBtn.convert(copyBtn.bounds, to: self)
        var subX = copyBtnRectInSelf.midX - fittingSize.width / 2.0
        subX = min(max(10, subX), max(10, bounds.width - fittingSize.width - 10))
        
        let belowMainY = mainBar.frame.minY - fittingSize.height - 5
        let aboveMainY = mainBar.frame.maxY + 5
        
        let annotationIsBelowMain: Bool = {
            guard let atb = annotationToolbar else { return false }
            return atb.frame.maxY <= mainBar.frame.minY + 4
        }()
        
        var subY: CGFloat
        if !annotationIsBelowMain && belowMainY >= 10 {
            subY = belowMainY
        } else if aboveMainY + fittingSize.height <= bounds.height - 10 {
            subY = aboveMainY
        } else {
            subY = min(max(10, belowMainY), bounds.height - fittingSize.height - 10)
        }
        
        container.frame = CGRect(x: subX, y: subY, width: fittingSize.width, height: fittingSize.height)
        container.alphaValue = 0
        addSubview(container)
        self.copyHoverMenuView = container
        
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            container.animator().alphaValue = 1.0
        }
    }
    
    private func hideCopyHoverSubmenu() {
        copyHoverShowWorkItem?.cancel()
        copyHoverShowWorkItem = nil
        copyHoverHideWorkItem?.cancel()
        copyHoverHideWorkItem = nil
        isHoveringCopySubmenu = false
        copyHoverMenuView?.removeFromSuperview()
        copyHoverMenuView = nil
    }
    
    // MARK: - 「提取文字」悬停延展二级下拉按钮（零新增主栏按钮，随时切换直接复制 / 展开浮窗）
    
    private func handleOCRTriggerHoverChanged(_ entering: Bool) {
        isHoveringOCRTrigger = entering
        if entering {
            hideCopyHoverSubmenu()
            ocrHoverHideWorkItem?.cancel()
            ocrHoverHideWorkItem = nil
            guard ocrHoverMenuView == nil else { return }
            ocrHoverShowWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self = self, self.isHoveringOCRTrigger, self.actionToolbar != nil else { return }
                self.showOCRHoverSubmenu()
            }
            ocrHoverShowWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: item)
        } else {
            ocrHoverShowWorkItem?.cancel()
            ocrHoverShowWorkItem = nil
            scheduleHideOCRHoverSubmenu()
        }
    }
    
    private func handleOCRSubmenuHoverChanged(_ entering: Bool) {
        isHoveringOCRSubmenu = entering
        if entering {
            ocrHoverHideWorkItem?.cancel()
            ocrHoverHideWorkItem = nil
        } else {
            scheduleHideOCRHoverSubmenu()
        }
    }
    
    private func scheduleHideOCRHoverSubmenu() {
        ocrHoverHideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if !self.isHoveringOCRTrigger && !self.isHoveringOCRSubmenu {
                self.hideOCRHoverSubmenu()
            }
        }
        ocrHoverHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: item)
    }
    
    private func showOCRHoverSubmenu() {
        hideOCRHoverSubmenu()
        hideCopyHoverSubmenu()
        guard let mainBar = actionToolbar, let ocrBtn = ocrToolbarButton else { return }
        
        let isDirectCopyDefault = (AIConfig.shared.ocrDefaultAction == .copyDirectly)
        let altTitle = isDirectCopyDefault ? "提取并展开浮窗" : "提取并复制文本"
        let altIcon = isDirectCopyDefault ? "arrow.up.left.and.arrow.down.right" : "doc.on.doc"
        let altTip = isDirectCopyDefault
            ? "识别后展开独立浮窗查看或二次 AI 提取 (快捷键: ⇧O)"
            : "静默离线识别并直接写入剪贴板，不展开大浮窗 (快捷键: ⇧O)"
        
        let subBtn = makeToolbarButton(title: altTitle, icon: altIcon, action: #selector(onOCRAlternateClicked), shortcutHint: nil)
        subBtn.toolTip = altTip
        subBtn.onHoverChanged = { [weak self] entering in
            self?.handleOCRSubmenuHoverChanged(entering)
        }
        
        let stack = NSStackView(views: [subBtn])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.alignment = .centerY
        
        let (container, fittingSize) = makeFloatingBarShell(stack: stack, cornerRadius: 11)
        
        // 将二级下拉按钮水平居中对齐到「提取文字」按钮，并智能避开二级标注栏与屏幕上下边界
        let ocrBtnRectInSelf = ocrBtn.convert(ocrBtn.bounds, to: self)
        var subX = ocrBtnRectInSelf.midX - fittingSize.width / 2.0
        subX = min(max(10, subX), max(10, bounds.width - fittingSize.width - 10))
        
        let belowMainY = mainBar.frame.minY - fittingSize.height - 5
        let aboveMainY = mainBar.frame.maxY + 5
        
        let annotationIsBelowMain: Bool = {
            guard let atb = annotationToolbar else { return false }
            return atb.frame.maxY <= mainBar.frame.minY + 4
        }()
        
        var subY: CGFloat
        if !annotationIsBelowMain && belowMainY >= 10 {
            subY = belowMainY
        } else if aboveMainY + fittingSize.height <= bounds.height - 10 {
            subY = aboveMainY
        } else {
            subY = min(max(10, belowMainY), bounds.height - fittingSize.height - 10)
        }
        
        container.frame = CGRect(x: subX, y: subY, width: fittingSize.width, height: fittingSize.height)
        container.alphaValue = 0
        addSubview(container)
        self.ocrHoverMenuView = container
        
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            container.animator().alphaValue = 1.0
        }
    }
    
    private func hideOCRHoverSubmenu() {
        ocrHoverShowWorkItem?.cancel()
        ocrHoverShowWorkItem = nil
        ocrHoverHideWorkItem?.cancel()
        ocrHoverHideWorkItem = nil
        isHoveringOCRSubmenu = false
        ocrHoverMenuView?.removeFromSuperview()
        ocrHoverMenuView = nil
    }
    
    private func hideToolbar() {
        hideCopyHoverSubmenu()
        hideOCRHoverSubmenu()
        hideAnnotationToolbar()
        actionToolbar?.removeFromSuperview()
        actionToolbar = nil
        annotateToggleButton = nil
        copyToolbarButton = nil
        isHoveringCopyTrigger = false
        ocrToolbarButton = nil
        isHoveringOCRTrigger = false
        updateAppropriateCursor()
    }
    
    @objc private func onToggleAnnotationModeClicked() {
        guard let rect = currentRect else { return }
        hideCopyHoverSubmenu()
        hideOCRHoverSubmenu()
        isAnnotationMode.toggle()
        hoveredResizeHandle = nil
        annotateToggleButton?.isActiveTool = isAnnotationMode
        if isAnnotationMode {
            showAnnotationToolbar(for: rect)
        } else {
            hideAnnotationToolbar()
        }
        updateAppropriateCursor()
        needsDisplay = true
    }
    
    private func selectAnnotationTool(_ tool: AnnotationTool) {
        activeAnnotationTool = tool
        if let rect = currentRect, isAnnotationMode {
            showAnnotationToolbar(for: rect)
        }
    }
    
    @objc private func onSelectAnnotationToolButton(_ sender: NSButton) {
        let all = AnnotationTool.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        selectAnnotationTool(all[sender.tag])
    }
    
    @objc private func onSelectAnnotationColorButton(_ sender: NSButton) {
        let all = AnnotationColor.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        activeAnnotationColor = all[sender.tag]
        if let rect = currentRect, isAnnotationMode {
            showAnnotationToolbar(for: rect)
        }
    }
    
    @objc private func onSelectAnnotationWidthButton(_ sender: NSButton) {
        let all = AnnotationStrokeWidth.allCases
        guard sender.tag >= 0 && sender.tag < all.count else { return }
        activeAnnotationStroke = all[sender.tag]
        if let rect = currentRect, isAnnotationMode {
            showAnnotationToolbar(for: rect)
        }
    }
    
    @objc private func onUndoAnnotationClicked() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        needsDisplay = true
        if let rect = currentRect, isAnnotationMode {
            showAnnotationToolbar(for: rect)
        }
    }
    
    @objc private func onClearAnnotationsClicked() {
        guard !annotations.isEmpty else { return }
        annotations.removeAll()
        activeDrawingAnnotation = nil
        needsDisplay = true
        if let rect = currentRect, isAnnotationMode {
            showAnnotationToolbar(for: rect)
        }
    }
    
    private func makeToolbarButton(title: String, icon: String, action: Selector, shortcutHint: String? = nil) -> SnapToolbarButton {
        let btn = SnapToolbarButton(title: " " + title, target: self, action: action)
        btn.bezelStyle = .regularSquare
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        
        let config = NSImage.SymbolConfiguration(pointSize: 13.0, weight: .medium)
        if let img = NSImage(systemSymbolName: icon, accessibilityDescription: title)?.withSymbolConfiguration(config) {
            btn.image = img
            btn.imagePosition = .imageLeading
        }
        
        btn.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        btn.contentTintColor = NSColor(white: 0.14, alpha: 1.0)
        if let hint = shortcutHint {
            btn.toolTip = "\(title) (快捷键: \(hint))"
        }
        return btn
    }
    
    private func makeIconToolbarButton(icon: String, tooltip: String, action: Selector, tag: Int, isActive: Bool) -> SnapToolbarButton {
        let btn = SnapToolbarButton(title: "", target: self, action: action)
        btn.tag = tag
        btn.bezelStyle = .regularSquare
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: isActive ? .semibold : .medium)
        if let img = NSImage(systemSymbolName: icon, accessibilityDescription: tooltip)?.withSymbolConfiguration(config) {
            btn.image = img
            btn.imagePosition = .imageOnly
        }
        btn.toolTip = tooltip
        btn.isActiveTool = isActive
        return btn
    }
    
    private func makeToolbarAIButton(title: String, icon: String, action: Selector, shortcutHint: String? = nil) -> SnapToolbarButton {
        let btn = SnapToolbarButton(title: " " + title, target: self, action: action)
        btn.isFeatured = true
        btn.bezelStyle = .regularSquare
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 8
        
        let config = NSImage.SymbolConfiguration(pointSize: 13.0, weight: .semibold)
        if let img = NSImage(systemSymbolName: icon, accessibilityDescription: title)?.withSymbolConfiguration(config) {
            btn.image = img
            btn.imagePosition = .imageLeading
        }
        
        btn.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        btn.contentTintColor = NSColor(red: 0.55, green: 0.35, blue: 0.98, alpha: 1.0)
        if let hint = shortcutHint {
            btn.toolTip = "\(title) (快捷键: \(hint))"
        }
        return btn
    }
    
    private func makeSeparator() -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0
        box.fillColor = NSColor(white: 0.85, alpha: 0.9)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 1),
            box.heightAnchor.constraint(equalToConstant: 15)
        ])
        return box
    }
    
    private func getCroppedImage(includeAnnotations: Bool = false) -> CGImage? {
        guard let rect = currentRect else { return nil }
        guard let rawCropped = CaptureManager.crop(
            image: backgroundImage,
            selectionInPoints: rect,
            screenHeight: bounds.height,
            scale: backingScale
        ) else {
            return nil
        }
        if includeAnnotations && !annotations.isEmpty {
            return AnnotationRenderer.composeAnnotatedImage(
                baseImage: rawCropped,
                selectionSizeInPoints: rect.size,
                annotations: annotations
            )
        }
        return rawCropped
    }
    
    /// 将 SelectionView 局部选区坐标转换为 macOS 全局屏幕坐标（修复多显示器/副屏下 HUD 锚点偏移）
    private func globalScreenRect(for localRect: CGRect) -> CGRect {
        CGRect(
            x: targetScreen.frame.origin.x + localRect.origin.x,
            y: targetScreen.frame.origin.y + localRect.origin.y,
            width: localRect.width,
            height: localRect.height
        )
    }
    
    @objc private func onCopyClicked() {
        // 复制截图默认将用户绘制的高清标注无损合成到剪贴板图片中
        guard let cropped = getCroppedImage(includeAnnotations: true), let rect = currentRect else { return }
        hideCopyHoverSubmenu()
        delegate?.selectionView(self, didAction: .copy, cropImage: cropped, selectionScreenRect: globalScreenRect(for: rect))
    }
    
    @objc private func onSaveClicked() {
        // 保存截图默认将用户绘制的高清标注无损合成到导出图片中
        guard let cropped = getCroppedImage(includeAnnotations: true), let rect = currentRect else { return }
        hideCopyHoverSubmenu()
        delegate?.selectionView(self, didAction: .save, cropImage: cropped, selectionScreenRect: globalScreenRect(for: rect))
    }
    
    @objc private func onOCRClicked() {
        // OCR 文字识别使用纯净底图，防止红线/荧光笔干扰识别精度；按用户默认设置决定展开浮窗或直接复制
        guard let cropped = getCroppedImage(includeAnnotations: false), let rect = currentRect else { return }
        hideOCRHoverSubmenu()
        let action: SelectionAction = (AIConfig.shared.ocrDefaultAction == .copyDirectly) ? .ocrCopyDirectly : .ocr
        delegate?.selectionView(self, didAction: action, cropImage: cropped, selectionScreenRect: globalScreenRect(for: rect))
    }
    
    @objc private func onOCRAlternateClicked() {
        // 悬停二级下拉按钮 / ⇧O：触发与当前默认设置互补的另一种提取方式（免改设置随手切换）
        guard let cropped = getCroppedImage(includeAnnotations: false), let rect = currentRect else { return }
        hideOCRHoverSubmenu()
        let action: SelectionAction = (AIConfig.shared.ocrDefaultAction == .copyDirectly) ? .ocr : .ocrCopyDirectly
        delegate?.selectionView(self, didAction: action, cropImage: cropped, selectionScreenRect: globalScreenRect(for: rect))
    }
    
    @objc private func onTranslateClicked() {
        // 翻译使用纯净底图提取文字
        guard let cropped = getCroppedImage(includeAnnotations: false), let rect = currentRect else { return }
        if AIConfig.shared.translationStyle == .hudWindow {
            delegate?.selectionView(self, didAction: .translate, cropImage: cropped, selectionScreenRect: globalScreenRect(for: rect))
        } else {
            startInPlaceTranslation(croppedImage: cropped, rect: rect)
        }
    }
    
    @objc private func onAskAIClicked() {
        // 问问 AI 自动携带用户圈画的红框/箭头/划线标注，方便直接指重点向多模态大模型提问
        guard let cropped = getCroppedImage(includeAnnotations: true), let rect = currentRect else { return }
        delegate?.selectionView(self, didAction: .askAI, cropImage: cropped, selectionScreenRect: globalScreenRect(for: rect))
    }
    
    @objc private func onCancelClicked() {
        delegate?.selectionViewDidCancel(self)
    }
    
    private func startInPlaceTranslation(croppedImage: CGImage, rect: CGRect, targetLang: String? = nil) {
        if let lang = targetLang {
            self.inPlaceTargetLang = lang
        }
        hideToolbar()
        showInPlaceLoading(for: rect)
        
        let selectedLang = self.inPlaceTargetLang
        Task { @MainActor in
            do {
                let blocks = try await VisionOCRService.recognize(cgImage: croppedImage)
                guard !blocks.isEmpty else {
                    self.removeInPlaceLoading()
                    self.showToast("选区内未识别到文字")
                    self.showToolbar(for: rect)
                    return
                }
                
                let translatedBlocks: [TranslatedBlock]
                if AIConfig.shared.isConfigured {
                    if let aiBlocks = try? await LocalTranslationBridge.translateWithAI(blocks: blocks, targetLang: selectedLang) {
                        translatedBlocks = aiBlocks
                    } else {
                        translatedBlocks = try await LocalTranslationBridge.translateBlocksFree(blocks: blocks, targetLang: selectedLang)
                    }
                } else {
                    translatedBlocks = try await LocalTranslationBridge.translateBlocksFree(blocks: blocks, targetLang: selectedLang)
                }
                
                self.removeInPlaceLoading()
                self.inPlaceBlocks = translatedBlocks
                // 使用智能排版还原复制全部的译文文本结构
                let translatedOCRBlocks = translatedBlocks.map { OCRBlock(text: $0.targetText, boundingBox: $0.boundingBox) }
                self.inPlaceFullText = VisionOCRService.mergeText(from: translatedOCRBlocks)
                self.renderInPlaceTranslation(for: rect)
                self.showInPlaceToolbar(for: rect)
            } catch {
                self.removeInPlaceLoading()
                self.showToast("翻译失败: \(error.localizedDescription)")
                self.showToolbar(for: rect)
            }
        }
    }
    
    private func showInPlaceLoading(for rect: CGRect) {
        removeInPlaceLoading()
        
        let container = NSVisualEffectView()
        container.material = .hudWindow
        container.blendingMode = .withinWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        
        let label = NSTextField(labelWithString: "正在识别与原位覆盖翻译...")
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        
        let stack = NSStackView(views: [spinner, label])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        
        container.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        
        container.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        container.frame = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        
        addSubview(container)
        self.inPlaceLoadingView = container
    }
    
    private func removeInPlaceLoading() {
        inPlaceLoadingView?.removeFromSuperview()
        inPlaceLoadingView = nil
    }
    
    private func renderInPlaceTranslation(for rect: CGRect) {
        inPlaceOverlayView?.removeFromSuperview()
        let overlay = InPlaceTranslateOverlayView(frame: rect)
        overlay.blocks = inPlaceBlocks
        overlay.isShowingOriginal = isShowingOriginal
        addSubview(overlay)
        self.inPlaceOverlayView = overlay
    }
    
    private func showInPlaceToolbar(for rect: CGRect) {
        inPlaceToolbar?.removeFromSuperview()
        
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = false
        container.layer?.shadowColor = NSColor.black.withAlphaComponent(0.15).cgColor
        container.layer?.shadowOpacity = 1.0
        container.layer?.shadowOffset = CGSize(width: 0, height: -2)
        container.layer?.shadowRadius = 8
        
        let toolbar = NSVisualEffectView()
        toolbar.appearance = NSAppearance(named: .aqua)
        toolbar.material = .popover
        toolbar.blendingMode = .withinWindow
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = 12
        toolbar.layer?.cornerCurve = .continuous
        toolbar.layer?.masksToBounds = true
        toolbar.layer?.backgroundColor = NSColor.white.cgColor
        toolbar.layer?.borderColor = NSColor(white: 0.85, alpha: 0.9).cgColor
        toolbar.layer?.borderWidth = 0.8
        
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        stack.alignment = .centerY
        
        let langBtn = makeToolbarButton(title: "译为: \(inPlaceTargetLang) ▾", icon: "globe", action: #selector(onInPlaceLanguageClicked(_:)))
        let copyBtn = makeToolbarButton(title: "复制全部", icon: "doc.on.doc", action: #selector(onInPlaceCopyClicked))
        let compareBtn = makeToolbarButton(title: isShowingOriginal ? "显示译文" : "对比原文", icon: "eye", action: #selector(onInPlaceToggleOriginalClicked))
        let expandBtn = makeToolbarButton(title: "展开窗口", icon: "arrow.up.left.and.arrow.down.right", action: #selector(onInPlaceExpandClicked))
        let closeBtn = makeToolbarButton(title: "关闭", icon: "xmark", action: #selector(onCancelClicked))
        
        stack.addArrangedSubview(langBtn)
        stack.addArrangedSubview(makeSeparator())
        stack.addArrangedSubview(copyBtn)
        stack.addArrangedSubview(compareBtn)
        stack.addArrangedSubview(expandBtn)
        stack.addArrangedSubview(makeSeparator())
        stack.addArrangedSubview(closeBtn)
        
        toolbar.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: toolbar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor)
        ])
        
        container.addSubview(toolbar)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: container.topAnchor),
            toolbar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            toolbar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        
        container.layoutSubtreeIfNeeded()
        let fittingSize = stack.fittingSize
        
        var toolbarX = rect.maxX - fittingSize.width
        var toolbarY = rect.minY - fittingSize.height - 10
        if toolbarY < 12 { toolbarY = rect.maxY + 10 }
        if toolbarY + fittingSize.height > bounds.height - 12 {
            toolbarY = max(12, min(bounds.height - fittingSize.height - 12, rect.minY + 14))
        }
        if toolbarX < 12 { toolbarX = 12 }
        if toolbarX + fittingSize.width > bounds.width - 12 {
            toolbarX = bounds.width - fittingSize.width - 12
        }
        
        container.frame = CGRect(x: toolbarX, y: toolbarY, width: fittingSize.width, height: fittingSize.height)
        addSubview(container)
        self.inPlaceToolbar = container
    }
    
    @objc private func onInPlaceCopyClicked() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(inPlaceFullText, forType: .string)
        showToast("已复制全部译文")
    }
    
    @objc private func onInPlaceToggleOriginalClicked() {
        isShowingOriginal.toggle()
        inPlaceOverlayView?.isShowingOriginal = isShowingOriginal
        if let rect = currentRect {
            showInPlaceToolbar(for: rect)
        }
    }
    
    @objc private func onInPlaceExpandClicked() {
        guard let cropped = getCroppedImage(), let rect = currentRect else { return }
        delegate?.selectionView(self, didAction: .translate, cropImage: cropped, selectionScreenRect: globalScreenRect(for: rect))
    }
    
    @objc private func onInPlaceLanguageClicked(_ sender: NSButton) {
        let menu = NSMenu()
        let languages = ["中文（简体）", "英语", "日语", "韩语", "中文（繁体）", "法语", "德语", "西班牙语", "俄语"]
        for lang in languages {
            let item = NSMenuItem(title: lang, action: #selector(onSelectInPlaceLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = lang
            if lang == inPlaceTargetLang {
                item.state = .on
            }
            menu.addItem(item)
        }
        let location = NSPoint(x: 0, y: sender.bounds.height + 4)
        menu.popUp(positioning: nil, at: location, in: sender)
    }
    
    @objc private func onSelectInPlaceLanguage(_ item: NSMenuItem) {
        guard let lang = item.representedObject as? String else { return }
        self.inPlaceTargetLang = lang
        guard let cropped = getCroppedImage(), let rect = currentRect else { return }
        startInPlaceTranslation(croppedImage: cropped, rect: rect, targetLang: lang)
    }
    
    private func showToast(_ message: String) {
        toastView?.removeFromSuperview()
        
        let toast = NSVisualEffectView()
        toast.material = .hudWindow
        toast.state = .active
        toast.wantsLayer = true
        toast.layer?.cornerRadius = 10
        toast.layer?.masksToBounds = true
        
        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        
        let iv = NSImageView()
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        iv.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config)
        iv.contentTintColor = NSColor.systemGreen
        
        let stack = NSStackView(views: [iv, label])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
        
        toast.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: toast.topAnchor),
            stack.bottomAnchor.constraint(equalTo: toast.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: toast.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: toast.trailingAnchor)
        ])
        
        toast.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        var toastX = bounds.midX - size.width / 2
        var toastY = bounds.height * 0.15
        if let rect = currentRect {
            toastX = rect.midX - size.width / 2
            toastY = rect.maxY + 14
            if toastY + size.height > bounds.height - 12 {
                toastY = rect.minY + 14
            }
        }
        toastX = min(max(12, toastX), max(12, bounds.width - size.width - 12))
        toastY = min(max(12, toastY), max(12, bounds.height - size.height - 12))
        toast.frame = CGRect(x: toastX, y: toastY, width: size.width, height: size.height)
        
        addSubview(toast)
        self.toastView = toast
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            toast.removeFromSuperview()
            if self?.toastView == toast {
                self?.toastView = nil
            }
        }
    }
}

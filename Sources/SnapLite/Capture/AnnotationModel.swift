import Cocoa
import CoreGraphics

// MARK: - 截图轻量标记工具定义 (矩形框 / 箭头 / 直线 / 自由画笔 / 荧光笔)

enum AnnotationTool: String, CaseIterable {
    case pen
    case highlighter
    case arrow
    case line
    case rectangle
    
    var title: String {
        switch self {
        case .pen: return "自由画笔"
        case .highlighter: return "荧光笔划线"
        case .arrow: return "箭头"
        case .line: return "直线"
        case .rectangle: return "矩形框"
        }
    }
    
    var symbolName: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        }
    }
    
    var shortcutHint: String {
        switch self {
        case .pen: return "1"
        case .highlighter: return "2"
        case .arrow: return "3"
        case .line: return "4"
        case .rectangle: return "5"
        }
    }
}

enum AnnotationColor: CaseIterable {
    case red
    case orange
    case blue
    case green
    case yellow
    
    var title: String {
        switch self {
        case .red: return "标记红"
        case .orange: return "活力橙"
        case .blue: return "品牌蓝"
        case .green: return "翡翠绿"
        case .yellow: return "高亮黄"
        }
    }
    
    var nsColor: NSColor {
        switch self {
        case .red:    return NSColor(red: 1.00, green: 0.23, blue: 0.19, alpha: 1.0)
        case .orange: return NSColor(red: 1.00, green: 0.58, blue: 0.00, alpha: 1.0)
        case .blue:   return NSColor(red: 0.07, green: 0.47, blue: 1.00, alpha: 1.0)
        case .green:  return NSColor(red: 0.13, green: 0.77, blue: 0.45, alpha: 1.0)
        case .yellow: return NSColor(red: 1.00, green: 0.80, blue: 0.00, alpha: 1.0)
        }
    }
    
    var cgColor: CGColor {
        nsColor.cgColor
    }
}

enum AnnotationStrokeWidth: CGFloat, CaseIterable {
    case thin = 2.4
    case medium = 4.0
    case thick = 6.5
    
    var title: String {
        switch self {
        case .thin: return "细"
        case .medium: return "中"
        case .thick: return "粗"
        }
    }
    
    var dotDiameter: CGFloat {
        switch self {
        case .thin: return 5.0
        case .medium: return 8.0
        case .thick: return 11.0
        }
    }
}

/// 单条标记数据（所有坐标均以选区左下角为 (0, 0) 的逻辑点坐标表示）
struct AnnotationItem {
    let tool: AnnotationTool
    let color: AnnotationColor
    let lineWidth: CGFloat
    var startPoint: CGPoint
    var endPoint: CGPoint
    var points: [CGPoint]
    
    var isMeaningful: Bool {
        switch tool {
        case .pen, .highlighter:
            if points.count >= 2 {
                guard let first = points.first else { return false }
                return points.contains { hypot($0.x - first.x, $0.y - first.y) > 2.0 }
            }
            return false
        case .line, .arrow, .rectangle:
            return hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y) > 3.0
        }
    }
}

// MARK: - 统一 CoreGraphics 渲染与高清 Retina 合成器

enum AnnotationRenderer {
    
    /// 在选区坐标系（原点为选区左下角）内绘制单条标记
    static func draw(item: AnnotationItem, in context: CGContext) {
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        
        switch item.tool {
        case .pen:
            drawSmoothFreehand(
                points: item.points,
                color: item.color.cgColor,
                lineWidth: item.lineWidth,
                in: context
            )
            
        case .highlighter:
            let hiColor = item.color.nsColor.withAlphaComponent(0.36).cgColor
            context.setBlendMode(.normal)
            drawSmoothFreehand(
                points: item.points,
                color: hiColor,
                lineWidth: item.lineWidth * 4.2,
                in: context
            )
            
        case .line:
            context.setStrokeColor(item.color.cgColor)
            context.setLineWidth(item.lineWidth)
            context.move(to: item.startPoint)
            context.addLine(to: item.endPoint)
            context.strokePath()
            
        case .arrow:
            drawArrow(
                from: item.startPoint,
                to: item.endPoint,
                color: item.color.cgColor,
                lineWidth: item.lineWidth,
                in: context
            )
            
        case .rectangle:
            let rect = CGRect(
                x: min(item.startPoint.x, item.endPoint.x),
                y: min(item.startPoint.y, item.endPoint.y),
                width: abs(item.endPoint.x - item.startPoint.x),
                height: abs(item.endPoint.y - item.startPoint.y)
            )
            guard rect.width > 1, rect.height > 1 else { break }
            let radius = min(4.0, min(rect.width, rect.height) * 0.2)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setStrokeColor(item.color.cgColor)
            context.setLineWidth(item.lineWidth)
            context.addPath(path)
            context.strokePath()
        }
        
        context.restoreGState()
    }
    
    /// 绘制全部标记（在选区视图预览或导出合成时复用同一套逻辑，保证所见即所得）
    static func draw(annotations: [AnnotationItem], in context: CGContext) {
        for item in annotations {
            draw(item: item, in: context)
        }
    }
    
    /// 使用二次贝塞尔中点插值绘制丝滑无锯齿的自由曲线
    private static func drawSmoothFreehand(points: [CGPoint], color: CGColor, lineWidth: CGFloat, in context: CGContext) {
        guard points.count >= 2 else { return }
        context.setStrokeColor(color)
        context.setLineWidth(lineWidth)
        
        let path = CGMutablePath()
        path.move(to: points[0])
        
        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                path.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                path.addLine(to: last)
            }
        }
        
        context.addPath(path)
        context.strokePath()
    }
    
    /// 绘制清晰锐利的实心箭头（杆体微缩进底座，防止粗线宽顶秃尖端）
    private static func drawArrow(from start: CGPoint, to end: CGPoint, color: CGColor, lineWidth: CGFloat, in context: CGContext) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 2.0 else { return }
        
        let angle = atan2(dy, dx)
        let headLength = min(max(13.0, lineWidth * 4.0), length * 0.55)
        let headAngle: CGFloat = .pi / 6.5 // ~27.7° 优雅锐利箭头夹角
        
        let p1 = CGPoint(
            x: end.x - headLength * cos(angle - headAngle),
            y: end.y - headLength * sin(angle - headAngle)
        )
        let p2 = CGPoint(
            x: end.x - headLength * cos(angle + headAngle),
            y: end.y - headLength * sin(angle + headAngle)
        )
        // 杆体终点退回到箭头底部内侧，衔接严丝合缝
        let shaftEnd = CGPoint(
            x: end.x - headLength * 0.72 * cos(angle),
            y: end.y - headLength * 0.72 * sin(angle)
        )
        
        context.setStrokeColor(color)
        context.setLineWidth(lineWidth)
        context.move(to: start)
        context.addLine(to: shaftEnd)
        context.strokePath()
        
        let headPath = CGMutablePath()
        headPath.move(to: end)
        headPath.addLine(to: p1)
        headPath.addLine(to: shaftEnd)
        headPath.addLine(to: p2)
        headPath.closeSubpath()
        
        context.setFillColor(color)
        context.addPath(headPath)
        context.fillPath()
    }
    
    /// 将所有标记按 Retina 原生分辨率无损合成到裁剪后的 CGImage 中
    static func composeAnnotatedImage(
        baseImage: CGImage,
        selectionSizeInPoints: CGSize,
        annotations: [AnnotationItem]
    ) -> CGImage {
        guard !annotations.isEmpty,
              selectionSizeInPoints.width > 1,
              selectionSizeInPoints.height > 1 else {
            return baseImage
        }
        
        let width = baseImage.width
        let height = baseImage.height
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return baseImage
        }
        
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.setAllowsAntialiasing(true)
        
        // 1. 绘入原始高清底图
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        
        // 2. 映射到逻辑点坐标系并绘制全部标记
        let scaleX = CGFloat(width) / selectionSizeInPoints.width
        let scaleY = CGFloat(height) / selectionSizeInPoints.height
        ctx.saveGState()
        ctx.scaleBy(x: scaleX, y: scaleY)
        draw(annotations: annotations, in: ctx)
        ctx.restoreGState()
        
        return ctx.makeImage() ?? baseImage
    }
    
    /// Shift 键辅助约束终点（矩形为正方形，直线/箭头锁定 45° 倍数方向）
    static func constrainedEndPoint(from start: CGPoint, to rawEnd: CGPoint, tool: AnnotationTool, shiftPressed: Bool) -> CGPoint {
        guard shiftPressed else { return rawEnd }
        let dx = rawEnd.x - start.x
        let dy = rawEnd.y - start.y
        
        switch tool {
        case .rectangle:
            let side = max(abs(dx), abs(dy))
            return CGPoint(
                x: start.x + (dx >= 0 ? side : -side),
                y: start.y + (dy >= 0 ? side : -side)
            )
        case .line, .arrow:
            let dist = hypot(dx, dy)
            guard dist > 1 else { return rawEnd }
            let rawAngle = atan2(dy, dx)
            let snappedAngle = round(rawAngle / (.pi / 4.0)) * (.pi / 4.0)
            return CGPoint(
                x: start.x + dist * cos(snappedAngle),
                y: start.y + dist * sin(snappedAngle)
            )
        case .pen, .highlighter:
            return rawEnd
        }
    }
}

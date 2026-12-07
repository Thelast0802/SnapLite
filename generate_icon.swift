import Cocoa

let size: CGFloat = 1024
let canvas = NSImage(size: NSSize(width: size, height: size))

canvas.lockFocus()
guard let ctx = NSGraphicsContext.current?.cgContext else {
    fatalError("Failed to get graphics context")
}

// 1. macOS 规范图标尺寸与圆角 (824x824 在 1024x1024 画布中央)
let iconPadding: CGFloat = 100
let iconRect = CGRect(x: iconPadding, y: iconPadding, width: size - iconPadding * 2, height: size - iconPadding * 2)
let cornerRadius: CGFloat = 185

// 2. 外部物理软投影 (Apple 标准 App 图标阴影)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -28), blur: 32, color: NSColor.black.withAlphaComponent(0.28).cgColor)

let squirclePath = NSBezierPath(roundedRect: iconRect, xRadius: cornerRadius, yRadius: cornerRadius)
squirclePath.addClip()

// 3. 绚丽蓝紫色渐变底色 (与截图完全一致的鲜活科技蓝)
let colorSpace = CGColorSpaceCreateDeviceRGB()
let gradientColors = [
    NSColor(red: 0.16, green: 0.54, blue: 1.0, alpha: 1.0).cgColor, // 顶部亮蓝
    NSColor(red: 0.28, green: 0.40, blue: 0.98, alpha: 1.0).cgColor  // 底部皇家蓝
] as CFArray
let gradientLocations: [CGFloat] = [0.0, 1.0]
if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors, locations: gradientLocations) {
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
        end: CGPoint(x: iconRect.midX, y: iconRect.minY),
        options: []
    )
}

// 顶部柔和微光泽
let highlightColors = [
    NSColor.white.withAlphaComponent(0.22).cgColor,
    NSColor.white.withAlphaComponent(0.0).cgColor
] as CFArray
if let highlightGradient = CGGradient(colorsSpace: colorSpace, colors: highlightColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        highlightGradient,
        start: CGPoint(x: iconRect.midX, y: iconRect.maxY),
        end: CGPoint(x: iconRect.midX, y: iconRect.midY),
        options: []
    )
}
ctx.restoreGState()

// 4. 边缘微光描边 (Specular Border)
ctx.saveGState()
let strokePath = NSBezierPath(roundedRect: iconRect.insetBy(dx: 1.5, dy: 1.5), xRadius: cornerRadius - 1.5, yRadius: cornerRadius - 1.5)
NSColor.white.withAlphaComponent(0.35).setStroke()
strokePath.lineWidth = 3.0
strokePath.stroke()
ctx.restoreGState()

// 5. 核心符号：使用 Apple 原生系统 SF Symbol "viewfinder" (粗体，完美比例与圆角)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: NSColor.black.withAlphaComponent(0.18).cgColor)

let pointSize: CGFloat = 460
let symbolConfig = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
if let rawSymbol = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)?.withSymbolConfiguration(symbolConfig) {
    let symbolImage = NSImage(size: rawSymbol.size)
    symbolImage.lockFocus()
    NSColor.white.set()
    NSRect(origin: .zero, size: rawSymbol.size).fill()
    rawSymbol.draw(at: .zero, from: .zero, operation: .destinationIn, fraction: 1.0)
    symbolImage.unlockFocus()
    
    let drawRect = CGRect(
        x: iconRect.midX - rawSymbol.size.width / 2,
        y: iconRect.midY - rawSymbol.size.height / 2,
        width: rawSymbol.size.width,
        height: rawSymbol.size.height
    )
    symbolImage.draw(in: drawRect)
}
ctx.restoreGState()

canvas.unlockFocus()

// 保存 1024x1024 PNG
guard let tiffData = canvas.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiffData),
      let pngData = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to convert image to PNG")
}

let outputPath = "build/AppIcon_1024.png"
try! pngData.write(to: URL(fileURLWithPath: outputPath))
print("✅ Generated: \(outputPath)")

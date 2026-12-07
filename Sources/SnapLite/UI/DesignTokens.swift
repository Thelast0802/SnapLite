import SwiftUI
import AppKit

// MARK: - SnapLite Design System (FClash Bento 现代桌面级视觉规范 & 柔光拟物令牌)

struct SnapTheme {
    // 主色与品牌渐变 (FClash Electric Blue)
    static let accent = Color(red: 0.07, green: 0.47, blue: 1.0)        // FClash Electric Blue #1278FF
    static let accentSoft = Color(red: 0.07, green: 0.47, blue: 1.0).opacity(0.10)
    static let aiPurple = Color(red: 0.55, green: 0.35, blue: 0.98)     // AI Iris Violet #8C59FA
    static let aiPurpleSoft = Color(red: 0.55, green: 0.35, blue: 0.98).opacity(0.12)
    static let successGreen = Color(red: 0.13, green: 0.77, blue: 0.45) // Mint Emerald #22C55E
    static let warningAmber = Color(red: 0.96, green: 0.62, blue: 0.15) // Warm Amber #F59E0B
    static let warningOrange = Color(red: 0.98, green: 0.55, blue: 0.12)
    static let dangerRed = Color(red: 0.95, green: 0.28, blue: 0.28)
    
    // MARK: - FClash 专属自适应色板 (精准对齐 FClash 最新版 Bento 视觉)
    
    /// 左侧导航栏雾面冷灰底色 (#EBECEF / Dark #191B20)
    static let fclashSidebarBg = Color(NSColor(name: nil, dynamicProvider: { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.10, green: 0.11, blue: 0.13, alpha: 1.0)
            : NSColor(red: 0.918, green: 0.925, blue: 0.941, alpha: 1.0)
    }))
    
    /// 左侧导航栏选中胶囊底色 (#DFE2E8 / Dark #252830)
    static let fclashSidebarSelectedBg = Color(NSColor(name: nil, dynamicProvider: { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1.0)
            : NSColor(red: 0.871, green: 0.886, blue: 0.910, alpha: 1.0)
    }))
    
    /// 右侧主画布冷灰背景 (#F3F5F8 / Dark #14161A)
    static let fclashCanvasBg = Color(NSColor(name: nil, dynamicProvider: { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
            : NSColor(red: 0.953, green: 0.961, blue: 0.973, alpha: 1.0)
    }))
    
    /// Bento 卡片纯白表面 (#FFFFFF / Dark #1E2026)
    static let fclashCardBg = Color(NSColor(name: nil, dynamicProvider: { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    }))
    
    /// 卡片内部次级灰底容器 (#F2F4F7 / Dark #262932)
    static let fclashInnerBg = Color(NSColor(name: nil, dynamicProvider: { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1.0)
            : NSColor(red: 0.949, green: 0.957, blue: 0.969, alpha: 1.0)
    }))
    
    /// Hero 卡片右侧浅蓝波浪装饰色 (#E0EDFF / Dark #1278FF 18%)
    static let fclashHeroWave = Color(NSColor(name: nil, dynamicProvider: { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.07, green: 0.47, blue: 1.0, alpha: 0.16)
            : NSColor(red: 0.878, green: 0.929, blue: 1.0, alpha: 1.0)
    }))
    
    /// FClash 标志性亮绿状态胶囊底色 (#6DE684)
    static let fclashRunningGreenBg = Color(red: 0.427, green: 0.902, blue: 0.518)
    static let fclashRunningGreenText = Color(red: 0.05, green: 0.32, blue: 0.12)
    
    // 渐变光效
    static let accentGradient = LinearGradient(
        colors: [Color(red: 0.07, green: 0.47, blue: 1.0), Color(red: 0.20, green: 0.58, blue: 1.0)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let aiGradient = LinearGradient(
        colors: [Color(red: 0.55, green: 0.35, blue: 0.98), Color(red: 0.95, green: 0.40, blue: 0.70)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let subtleCardGradient = LinearGradient(
        colors: [Color.white.opacity(0.85), Color.white.opacity(0.60)],
        startPoint: .top,
        endPoint: .bottom
    )
    
    // 柔光背景与边框 (兼容全部旧视图调用)
    static let glassWindowBackground = fclashCanvasBg
    static let surfaceBackground = fclashInnerBg
    static let cardBackground = fclashCardBg
    static let inputBackground = fclashInnerBg
    
    static let hairlineBorder = Color.primary.opacity(0.06)
    static let subtleBorder = Color.primary.opacity(0.10)
    static let focusBorder = Color(red: 0.07, green: 0.47, blue: 1.0).opacity(0.65)
    
    // 文本色阶
    static let textPrimary = Color.primary
    static let textSecondary = Color.secondary
    static let textTertiary = Color.secondary.opacity(0.7)
    
    // 柔光微投影修饰符
    static func cardShadow<V: View>(_ content: V) -> some View {
        content
            .shadow(color: Color.black.opacity(0.035), radius: 8, x: 0, y: 3)
            .shadow(color: Color.black.opacity(0.02), radius: 2, x: 0, y: 1)
    }
    
    static func popoverShadow<V: View>(_ content: V) -> some View {
        content
            .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 2)
            .shadow(color: Color.black.opacity(0.12), radius: 24, x: 0, y: 10)
    }
}

// MARK: - FClash Bento 纯白圆角卡片容器

struct FClashBentoCard<Content: View>: View {
    var cornerRadius: CGFloat = 18
    var padding: CGFloat = 16
    var isSelected: Bool = false
    @ViewBuilder let content: () -> Content
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(SnapTheme.fclashCardBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    isSelected ? SnapTheme.accent : Color.primary.opacity(0.045),
                    lineWidth: isSelected ? 1.6 : 0.8
                )
        )
        .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0.032), radius: isSelected ? 12 : 8, x: 0, y: 3)
    }
}

// MARK: - FClash 标志性花瓣/齿轮波浪徽章形状 (Scallop Seal Shape)

struct FClashScallopShape: Shape {
    var lobes: Int = 12
    var amplitude: CGFloat = 0.075
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let baseRadius = min(rect.width, rect.height) / 2.0 * (1.0 / (1.0 + amplitude))
        let steps = 180
        
        for i in 0...steps {
            let theta = Double(i) / Double(steps) * 2.0 * Double.pi
            let r = Double(baseRadius) * (1.0 + Double(amplitude) * cos(Double(lobes) * theta))
            let x = center.x + CGFloat(r * cos(theta))
            let y = center.y + CGFloat(r * sin(theta))
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - FClash Hero 卡片右侧有机波浪装饰图形

struct FClashHeroWaveShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        
        path.move(to: CGPoint(x: w * 0.56, y: 0))
        path.addCurve(
            to: CGPoint(x: w * 0.52, y: h * 0.52),
            control1: CGPoint(x: w * 0.64, y: h * 0.18),
            control2: CGPoint(x: w * 0.44, y: h * 0.35)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.60, y: h),
            control1: CGPoint(x: w * 0.60, y: h * 0.70),
            control2: CGPoint(x: w * 0.48, y: h * 0.88)
        )
        path.addLine(to: CGPoint(x: w, y: h))
        path.addLine(to: CGPoint(x: w, y: 0))
        path.closeSubpath()
        return path
    }
}

// MARK: - FClash 底部平滑曲线波峰图 (Sparkline Area Chart)

struct FClashSparklineView: View {
    let points: [CGFloat] // 归一化 0.0 ~ 1.0
    var color: Color = SnapTheme.accent
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            if points.count >= 2 {
                ZStack {
                    // 渐变填充层
                    sparklinePath(in: CGSize(width: w, height: h), closed: true)
                        .fill(
                            LinearGradient(
                                colors: [color.opacity(0.22), color.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    
                    // 顶部平滑描边层
                    sparklinePath(in: CGSize(width: w, height: h), closed: false)
                        .stroke(color, style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
    
    private func sparklinePath(in size: CGSize, closed: Bool) -> Path {
        var path = Path()
        let stepX = size.width / CGFloat(max(1, points.count - 1))
        let coords: [CGPoint] = points.enumerated().map { idx, val in
            let clamped = min(max(val, 0.05), 0.95)
            return CGPoint(x: CGFloat(idx) * stepX, y: size.height * (1.0 - clamped))
        }
        
        guard let first = coords.first else { return path }
        path.move(to: first)
        
        for i in 1..<coords.count {
            let prev = coords[i - 1]
            let cur = coords[i]
            let midX = (prev.x + cur.x) / 2.0
            path.addCurve(
                to: cur,
                control1: CGPoint(x: midX, y: prev.y),
                control2: CGPoint(x: midX, y: cur.y)
            )
        }
        
        if closed, let last = coords.last {
            path.addLine(to: CGPoint(x: last.x, y: size.height))
            path.addLine(to: CGPoint(x: first.x, y: size.height))
            path.closeSubpath()
        }
        return path
    }
}

// MARK: - FClash 波浪形进度条 (Wavy Sine Progress Line)

struct FClashWavyProgressView: View {
    var progress: CGFloat = 0.72 // 0.0 ~ 1.0
    var activeColor: Color = SnapTheme.accent
    
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let midY = h / 2.0
            let activeWidth = max(12, min(w - 14, w * progress))
            
            ZStack(alignment: .leading) {
                // 右侧未用浅蓝直线轨道
                Path { p in
                    p.move(to: CGPoint(x: activeWidth + 4, y: midY))
                    p.addLine(to: CGPoint(x: w - 8, y: midY))
                }
                .stroke(activeColor.opacity(0.20), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                
                // 最右侧终点小圆点
                Circle()
                    .fill(activeColor)
                    .frame(width: 4, height: 4)
                    .position(x: w - 2, y: midY)
                
                // 左侧正弦波浪激活进度线
                Path { p in
                    let waveLength: CGFloat = 11.0
                    let amplitude: CGFloat = 2.6
                    p.move(to: CGPoint(x: 0, y: midY))
                    var x: CGFloat = 0
                    while x <= activeWidth {
                        let y = midY + sin((x / waveLength) * 2.0 * .pi) * amplitude
                        p.addLine(to: CGPoint(x: x, y: y))
                        x += 1.5
                    }
                }
                .stroke(activeColor, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(height: 10)
    }
}

// MARK: - FClash 大号胶囊开关 (Modern Pill Switch)

struct FClashSwitch: View {
    @Binding var isOn: Bool
    var activeColor: Color = SnapTheme.accent
    
    var body: some View {
        Button(action: {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                isOn.toggle()
            }
        }) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? activeColor : Color.primary.opacity(0.16))
                    .frame(width: 46, height: 25)
                
                Circle()
                    .fill(isOn ? Color.white : Color.primary.opacity(0.55))
                    .frame(width: 19, height: 19)
                    .shadow(color: Color.black.opacity(0.14), radius: 2, x: 0, y: 1)
                    .padding(.horizontal, 3)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 原生窗口拖拽手柄 (解决无边框自定义窗口拖拽失效问题)

struct WindowDragHandleView: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }
    func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

final class WindowDragNSView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

// MARK: - 苹果实体拟物键帽 / Physical Apple Keycap Badge

struct KeycapBadge: View {
    let key: String
    var symbol: String? = nil
    var isHighlighted: Bool = false
    
    var body: some View {
        HStack(spacing: 2) {
            if let symbol = symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
            }
            Text(key)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
        }
        .foregroundColor(isHighlighted ? SnapTheme.accent : .primary.opacity(0.85))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHighlighted ? SnapTheme.accent.opacity(0.12) : SnapTheme.fclashInnerBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(
                    isHighlighted ? SnapTheme.accent.opacity(0.45) : Color.primary.opacity(0.10),
                    lineWidth: 0.8
                )
        )
    }
}

// MARK: - 状态绿点 / 连通性指示器

struct StatusIndicatorDot: View {
    let isActive: Bool
    var label: String? = nil
    var activeColor: Color = SnapTheme.successGreen
    var inactiveColor: Color = SnapTheme.warningAmber
    
    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill((isActive ? activeColor : inactiveColor).opacity(0.25))
                    .frame(width: 11, height: 11)
                Circle()
                    .fill(isActive ? activeColor : inactiveColor)
                    .frame(width: 7, height: 7)
            }
            
            if let label = label {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(isActive ? activeColor : inactiveColor)
            }
        }
    }
}

// MARK: - 柔光玻璃卡片容器 (GlassCardView - 升级为 FClash 纯净 Bento 卡片风格)

struct GlassCardView<Content: View>: View {
    var cornerRadius: CGFloat = 16
    var padding: CGFloat = 15
    var isSelected: Bool = false
    @ViewBuilder let content: () -> Content
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(padding)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(isSelected ? SnapTheme.accentSoft : SnapTheme.fclashCardBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(
                    isSelected ? SnapTheme.focusBorder : Color.primary.opacity(0.05),
                    lineWidth: isSelected ? 1.5 : 0.8
                )
        )
        .shadow(color: Color.black.opacity(isSelected ? 0.06 : 0.03), radius: isSelected ? 10 : 7, x: 0, y: 3)
    }
}

// MARK: - 现代分段选择胶囊 (Segmented Capsule Picker - FClash 蓝底胶囊风格)

struct ModernSegmentedControl<T: Hashable>: View {
    let items: [(tag: T, label: String, icon: String?)]
    @Binding var selection: T
    
    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.tag) { item in
                let isSelected = selection == item.tag
                Button(action: {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                        selection = item.tag
                    }
                }) {
                    HStack(spacing: 6) {
                        if let icon = item.icon {
                            Image(systemName: icon)
                                .font(.system(size: 11.5, weight: isSelected ? .bold : .medium))
                        }
                        Text(item.label)
                            .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .foregroundColor(isSelected ? .white : .primary.opacity(0.8))
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? SnapTheme.accent : SnapTheme.fclashInnerBg)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

import Cocoa
import SwiftUI
import ApplicationServices

// MARK: - 首次启动权限引导 ViewModel (支持一键或自动清理旧版残留 TCC 权限)

@MainActor
final class OnboardingPermissionViewModel: ObservableObject {
    @Published var hasScreenRecording: Bool = CaptureManager.hasScreenCaptureAccess()
    @Published var hasAccessibility: Bool = AccessibilityManager.isAccessibilityTrusted()
    @Published var resetNotice: String? = nil
    
    private var timer: Timer?
    var onClose: (() -> Void)?
    
    var bothGranted: Bool {
        hasScreenRecording && hasAccessibility
    }
    
    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
        refresh()
        startPolling()
    }
    
    func refresh() {
        let screen = CaptureManager.hasScreenCaptureAccess()
        let ax = AccessibilityManager.isAccessibilityTrusted()
        
        if ax && !hasAccessibility {
            GlobalSelectionManager.shared.refreshMonitorsIfTrusted()
        }
        
        self.hasScreenRecording = screen
        self.hasAccessibility = ax
    }
    
    func startPolling() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }
    
    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
    
    func openScreenSettings() {
        CaptureManager.requestScreenCaptureAccess()
    }
    
    func openScreenDragHUD() {
        PermissionDragHUDPanel.shared.show(for: .screenRecording)
    }
    
    func openAccessibilitySettings() {
        AccessibilityManager.requestAccessibilityAccess()
    }
    
    func openAccessibilityDragHUD() {
        PermissionDragHUDPanel.shared.show(for: .accessibility)
    }
    
    /// 一键清除旧版本的失效 TCC 权限记录并刷新状态
    func resetOldPermissions() {
        CaptureManager.resetTCCPermissionsForCurrentBundle()
        refresh()
        withAnimation {
            resetNotice = "已自动清除旧版本残留的权限记录，现在可直接点击下方按钮重新授权"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            withAnimation {
                self?.resetNotice = nil
            }
        }
    }
    
    func finishOnboarding() {
        stopPolling()
        UserDefaults.standard.set(true, forKey: "SnapLite_HasCompletedOnboarding")
        onClose?()
    }
    
    deinit {
        timer?.invalidate()
    }
}

// MARK: - 首次启动权限引导视图 (舒适字重与行距、真实权限检测、支持自动清理旧版残留权限)

struct OnboardingPermissionView: View {
    @ObservedObject var vm: OnboardingPermissionViewModel
    
    var body: some View {
        VStack(spacing: 14) {
            // 1. 顶部欢迎卡片
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(SnapTheme.fclashCardBg)
                
                FClashHeroWaveShape()
                    .fill(SnapTheme.fclashHeroWave)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(SnapTheme.accent)
                            .frame(width: 54, height: 54)
                            .shadow(color: SnapTheme.accent.opacity(0.25), radius: 8, x: 0, y: 4)
                        
                        Image(systemName: "viewfinder")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .onDrag {
                        NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                    }
                    .help("按住此图标，可直接拖入系统设置列表中完成授权")
                    
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("欢迎使用 简映")
                                .font(.system(size: 19, weight: .semibold))
                                .tracking(0.3)
                                .foregroundColor(.primary)
                            
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(vm.bothGranted ? SnapTheme.fclashRunningGreenText : Color.white)
                                    .frame(width: 5, height: 5)
                                Text(vm.bothGranted ? "权限已生效" : "待授权")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(vm.bothGranted ? SnapTheme.fclashRunningGreenText : .white)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(vm.bothGranted ? SnapTheme.fclashRunningGreenBg : SnapTheme.warningAmber))
                            
                            Spacer()
                            
                            Button(action: {
                                vm.resetOldPermissions()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.counterclockwise")
                                    Text("重置旧版残留权限")
                                }
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(SnapTheme.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(SnapTheme.fclashCardBg)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("若系统设置中已有旧版本权限导致开关不生效，点击即可一键清除旧记录")
                        }
                        
                        Text("为使用截屏翻译、本地 Vision ANE 识别与全局划词提问，请开启以下两项系统权限。升级新版本时已自动为您清理旧版失效授权记录。")
                            .font(.system(size: 12.5, weight: .regular))
                            .tracking(0.2)
                            .lineSpacing(4)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(18)
            }
            .shadow(color: Color.black.opacity(0.03), radius: 8, x: 0, y: 3)
            
            if let notice = vm.resetNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(SnapTheme.successGreen)
                    Text(notice)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(SnapTheme.fclashCardBg)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            
            // 2. 权限卡片 1：屏幕录制权限
            permissionCard(
                title: "屏幕录制权限 (Screen Recording)",
                subtitle: "核心必需 · 截屏框选与本地离线 OCR 文字识别",
                desc: "用于捕获屏幕选区，通过 Apple Neural Engine 进行毫秒级离线文字识别与原位翻译。",
                icon: "viewfinder",
                isGranted: vm.hasScreenRecording,
                target: .screenRecording,
                onOpenSettings: { vm.openScreenSettings() },
                onOpenHUD: { vm.openScreenDragHUD() },
                onResetAndOpen: {
                    CaptureManager.resetAndRequestScreenCaptureAccess()
                }
            )
            
            // 3. 权限卡片 2：辅助功能权限
            permissionCard(
                title: "辅助功能权限 (Accessibility)",
                subtitle: "智能交互 · 全局鼠标划词翻译与 AI 快捷胶囊",
                desc: "用于在任意应用中只读感知鼠标选词动作，在光标旁即时弹出翻译与 AI 提问胶囊（零剪贴板触碰）。",
                icon: "hand.tap.fill",
                isGranted: vm.hasAccessibility,
                target: .accessibility,
                onOpenSettings: { vm.openAccessibilitySettings() },
                onOpenHUD: { vm.openAccessibilityDragHUD() },
                onResetAndOpen: {
                    AccessibilityManager.resetAndRequestAccessibilityAccess()
                }
            )
            
            // 4. 物理拖拽说明卡 (已去除“独家”描述)
            FClashBentoCard(cornerRadius: 16, padding: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "hand.draw.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                    Text("物理拖拽授权提示：若系统设置列表中未显示 简映，可直接按住上方蓝色图标拖入系统设置列表，或点击「呼出拖拽浮窗」。")
                        .font(.system(size: 12, weight: .regular))
                        .tracking(0.15)
                        .lineSpacing(3)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
            
            Spacer(minLength: 0)
            
            // 5. 底部操作栏
            HStack(spacing: 14) {
                if vm.bothGranted {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(SnapTheme.successGreen)
                        Text("两项核心权限均已真实生效！")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(SnapTheme.successGreen)
                    }
                } else {
                    Button(action: {
                        vm.finishOnboarding()
                    }) {
                        Text("跳过并进入控制台")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(SnapTheme.fclashCardBg)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                
                Spacer()
                
                Button(action: {
                    vm.finishOnboarding()
                }) {
                    HStack(spacing: 8) {
                        Text(vm.bothGranted ? "开始使用 简映" : "进入 简映")
                            .font(.system(size: 13.5, weight: .medium))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(
                        Capsule(style: .continuous)
                            .fill(SnapTheme.accent)
                    )
                    .shadow(color: SnapTheme.accent.opacity(0.25), radius: 6, x: 0, y: 3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(22)
        .frame(width: 620, height: 620)
        .background(SnapTheme.fclashCanvasBg)
    }
    
    private func permissionCard(
        title: String,
        subtitle: String,
        desc: String,
        icon: String,
        isGranted: Bool,
        target: PermissionTarget,
        onOpenSettings: @escaping () -> Void,
        onOpenHUD: @escaping () -> Void,
        onResetAndOpen: @escaping () -> Void
    ) -> some View {
        FClashBentoCard(cornerRadius: 18, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(SnapTheme.accent)
                            .frame(width: 40, height: 40)
                        Image(systemName: icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .onDrag {
                        NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                    }
                    .help("按住此图标，可直接拖拽放入系统设置「\(target.title)」列表中")
                    
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                            .foregroundColor(.primary)
                        Text(subtitle)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    HStack(spacing: 4) {
                        Circle()
                            .fill(isGranted ? SnapTheme.fclashRunningGreenText : Color.white)
                            .frame(width: 5, height: 5)
                        Text(isGranted ? "已生效" : "未生效")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(isGranted ? SnapTheme.fclashRunningGreenText : .white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(isGranted ? SnapTheme.fclashRunningGreenBg : SnapTheme.warningAmber))
                }
                
                Text(desc)
                    .font(.system(size: 12.5, weight: .regular))
                    .tracking(0.2)
                    .lineSpacing(4)
                    .foregroundColor(.secondary)
                
                HStack(spacing: 10) {
                    Button(action: onOpenSettings) {
                        HStack(spacing: 5) {
                            Image(systemName: isGranted ? "checkmark" : "gearshape.fill")
                                .font(.system(size: 11))
                            Text(isGranted ? "在设置中查看" : "前往系统设置")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(isGranted ? .primary : .white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(isGranted ? SnapTheme.fclashInnerBg : SnapTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: onOpenHUD) {
                        HStack(spacing: 5) {
                            Image(systemName: "macwindow.on.rectangle")
                                .font(.system(size: 11))
                            Text("呼出拖拽浮窗")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(SnapTheme.accent)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    
                    if !isGranted {
                        Button(action: onResetAndOpen) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10.5))
                                Text("清理旧记录并重授")
                                    .font(.system(size: 11.5, weight: .regular))
                            }
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    
                    Spacer()
                }
            }
        }
    }
}

// MARK: - 首次启动权限引导 Panel 容器

final class OnboardingPermissionPanel: NSPanel {
    static let shared = OnboardingPermissionPanel()
    
    private var viewModel: OnboardingPermissionViewModel?
    
    private init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 620),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        
        self.title = "简映 欢迎与权限向导"
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isMovableByWindowBackground = true
        self.isReleasedWhenClosed = false
        self.hasShadow = true
        self.hidesOnDeactivate = false
    }
    
    override var canBecomeKey: Bool {
        return true
    }
    
    override var canBecomeMain: Bool {
        return true
    }
    
    func show() {
        let vm = OnboardingPermissionViewModel(onClose: { [weak self] in
            self?.close()
        })
        self.viewModel = vm
        
        let hostingView = NSHostingView(rootView: OnboardingPermissionView(vm: vm))
        self.contentView = hostingView
        
        let targetScreen = FloatingHUDPanel.resolveTargetScreen(for: nil)
        let sf = targetScreen.visibleFrame
        let posX = sf.midX - self.frame.width / 2
        let posY = sf.midY - self.frame.height / 2
        self.setFrameOrigin(NSPoint(x: posX, y: posY))
        self.makeKeyAndOrderFront(nil)
        self.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }
    
    override func close() {
        viewModel?.stopPolling()
        viewModel = nil
        self.contentView = nil
        super.close()
    }
}

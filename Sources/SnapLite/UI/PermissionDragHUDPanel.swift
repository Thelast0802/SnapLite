import Cocoa
import SwiftUI

// MARK: - 权限目标类型

enum PermissionTarget {
    case screenRecording
    case accessibility
    
    var title: String {
        switch self {
        case .screenRecording: return "屏幕与系统音频录制"
        case .accessibility: return "辅助功能"
        }
    }
    
    var iconName: String {
        switch self {
        case .screenRecording: return "viewfinder"
        case .accessibility: return "hand.tap.fill"
        }
    }
    
    func checkGranted() -> Bool {
        switch self {
        case .screenRecording: return CaptureManager.hasScreenCaptureAccess()
        case .accessibility: return AccessibilityManager.isAccessibilityTrusted()
        }
    }
    
    func requestAccess() {
        switch self {
        case .screenRecording: CaptureManager.requestScreenCaptureAccess()
        case .accessibility: AccessibilityManager.requestAccessibilityAccess()
        }
    }
}

// MARK: - 权限拖拽悬浮窗 ViewModel

@MainActor
final class PermissionHUDViewModel: ObservableObject {
    let target: PermissionTarget
    @Published var hasPermission: Bool
    @Published var isSuccessNotice: Bool = false
    private var timer: Timer?
    var onClose: (() -> Void)?
    
    init(target: PermissionTarget = .screenRecording, onClose: (() -> Void)?) {
        self.target = target
        self.hasPermission = target.checkGranted()
        self.onClose = onClose
        
        self.timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.target.checkGranted() {
                    self.hasPermission = true
                    self.isSuccessNotice = true
                    self.timer?.invalidate()
                    self.timer = nil
                    
                    if self.target == .accessibility {
                        GlobalSelectionManager.shared.refreshMonitorsIfTrusted()
                    }
                    
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        self.onClose?()
                    }
                }
            }
        }
    }
    
    deinit {
        timer?.invalidate()
    }
}

// MARK: - 权限拖拽悬浮窗视图 (无直角残影、舒适字重与行距)

struct PermissionDragHUDView: View {
    @ObservedObject var vm: PermissionHUDViewModel
    
    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(SnapTheme.accent)
                    .frame(width: 52, height: 52)
                    .shadow(color: SnapTheme.accent.opacity(0.28), radius: 6, x: 0, y: 3)
                
                Image(systemName: vm.target.iconName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(.white)
            }
            .onDrag {
                NSItemProvider(object: Bundle.main.bundleURL as NSURL)
            }
            .help("按住此图标，直接拖拽至系统设置「\(vm.target.title)」列表中")
            
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if vm.isSuccessNotice {
                        Text("授权已生效！")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundColor(SnapTheme.successGreen)
                    } else {
                        Text("拖拽图标快速授权")
                            .font(.system(size: 14.5, weight: .semibold))
                            .tracking(0.2)
                            .foregroundColor(.primary)
                    }
                    
                    Spacer()
                    
                    Button(action: {
                        vm.onClose?()
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(SnapTheme.fclashInnerBg))
                    }
                    .buttonStyle(.plain)
                }
                
                if vm.isSuccessNotice {
                    Text("\(vm.target.title)权限已生效，浮窗即将自动关闭...")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.secondary)
                } else {
                    Text("按住左侧蓝色图标，直接拖入系统设置“\(vm.target.title)”列表并打开开关。")
                        .font(.system(size: 12.5, weight: .regular))
                        .tracking(0.2)
                        .lineSpacing(3)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: 480)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(SnapTheme.fclashCardBg)
                .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        .padding(12)
    }
}

// MARK: - 权限拖拽授权浮窗 Panel

final class PermissionDragHUDPanel: NSPanel {
    static let shared = PermissionDragHUDPanel()
    private var viewModel: PermissionHUDViewModel?
    
    private init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 504, height: 114),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovableByWindowBackground = true
        self.isReleasedWhenClosed = false
    }
    
    func show(for target: PermissionTarget = .screenRecording) {
        target.requestAccess()
        
        let vm = PermissionHUDViewModel(target: target, onClose: { [weak self] in
            self?.close()
        })
        self.viewModel = vm
        
        let hostingView = TransparentHostingView(rootView: PermissionDragHUDView(vm: vm))
        self.contentView = hostingView
        
        let targetScreen = FloatingHUDPanel.resolveTargetScreen(for: nil)
        let screenFrame = targetScreen.visibleFrame
        
        let width: CGFloat = 504
        let height: CGFloat = 114
        let posX = screenFrame.midX - width / 2
        let posY = screenFrame.minY + 32
        
        self.setFrame(NSRect(x: posX, y: posY, width: width, height: height), display: true)
        self.makeKeyAndOrderFront(nil)
        self.orderFrontRegardless()
    }
    
    override func close() {
        self.viewModel = nil
        self.contentView = nil
        super.close()
    }
}

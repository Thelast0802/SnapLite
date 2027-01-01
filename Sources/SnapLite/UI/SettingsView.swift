import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum SettingsTab: String, CaseIterable, Identifiable {
    case dashboard = "dashboard"
    case models = "models"
    case preferences = "preferences"
    case clipboard = "clipboard"
    case finder = "finder"
    case offlineModels = "offlineModels"
    case shortcuts = "shortcuts"
    case about = "about"
    
    var id: String { rawValue }
    
    var sidebarTitle: String {
        switch self {
        case .dashboard: return "仪表盘"
        case .models: return "模型服务"
        case .preferences: return "划词配置"
        case .clipboard: return "剪贴板"
        case .finder: return "访达右键"
        case .offlineModels: return "离线引擎"
        case .shortcuts: return "快捷指令"
        case .about: return "工具与权限"
        }
    }
    
    var pageTitle: String {
        switch self {
        case .dashboard: return "工作台总览"
        case .models: return "云端 AI 服务商"
        case .preferences: return "翻译与划词配置"
        case .clipboard: return "剪贴板历史管理"
        case .finder: return "访达右键助手"
        case .offlineModels: return "本地神经引擎"
        case .shortcuts: return "快捷键设置"
        case .about: return "系统工具与权限"
        }
    }
    
    var icon: String {
        switch self {
        case .dashboard: return "square.grid.2x2.fill"
        case .models: return "globe"
        case .preferences: return "doc.text"
        case .clipboard: return "doc.on.clipboard"
        case .finder: return "cursorarrow.click.2"
        case .offlineModels: return "cpu"
        case .shortcuts: return "keyboard"
        case .about: return "briefcase"
        }
    }
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var activeTab: SettingsTab = .dashboard
    
    // 侧边栏展开与折叠状态
    @Published var isSidebarExpanded: Bool = true
    
    // 侧边栏鼠标悬停项
    @Published var hoveredSidebarTab: SettingsTab? = nil
    
    // 右侧内容区鼠标悬停卡片
    @Published var hoveredPresetId: String? = nil
    @Published var hoveredStyleId: String? = nil
    
    // 系统权限实时状态
    @Published var hasPermission: Bool = CaptureManager.hasScreenCaptureAccess()
    @Published var isAccessibilityTrusted: Bool = AccessibilityManager.isAccessibilityTrusted()
    @Published var isMaccyRunning: Bool = !NSRunningApplication.runningApplications(withBundleIdentifier: "org.p0deje.Maccy").isEmpty
    private var permissionTimer: Timer?
    private var appIconCache: [String: NSImage] = [:]
    
    // API Key 默认隐藏，点击后仅显示 3 秒即自动隐藏
    @Published var showKey: Bool = false
    @Published var keyRevealSecondsRemaining: Int = 0
    private var hideKeyTask: Task<Void, Never>? = nil
    
    @Published var isTesting: Bool = false
    @Published var testResultLatency: Int? = nil
    @Published var testResultError: String? = nil
    @Published var pasteNotice: String? = nil
    
    // 自定义供应商保存
    @Published var newCustomProviderName: String = ""
    @Published var customSaveNotice: String? = nil
    
    // 离线模型自愈与测试
    @Published var isTestingOfflineModels: Bool = false
    @Published var offlineDiagnosticResult: String? = nil
    
    func checkAndRepairOfflineModels() {
        isTestingOfflineModels = true
        offlineDiagnosticResult = nil
        Task { [weak self] in
            let (success, msg) = await VisionOCRService.testAndRepairEngine()
            DispatchQueue.main.async {
                self?.isTestingOfflineModels = false
                self?.offlineDiagnosticResult = success ? "✅ \(msg)" : "⚠️ \(msg)"
                self?.showNotice(success ? "ANE 离线引擎自检通过" : msg)
            }
        }
    }
    
    func resetStalePermissions() {
        CaptureManager.resetTCCPermissionsForCurrentBundle()
        refreshPermissions()
        showNotice("已清理旧版残留权限记录，请重新点击授权")
    }
    
    func openSystemTranslationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        }
    }
    
    func saveCustomProvider(config: AIConfig) {
        let currentSettings = config.settings(for: "custom")
        let preset = config.saveCustomPreset(
            name: newCustomProviderName,
            baseURL: currentSettings.baseURL,
            model: currentSettings.model,
            apiKey: currentSettings.apiKey
        )
        newCustomProviderName = ""
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            customSaveNotice = "已成功保存为新供应商「\(preset.name)」！"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            withAnimation {
                self?.customSaveNotice = nil
            }
        }
    }
    
    func toggleSidebar() {
        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
            isSidebarExpanded.toggle()
        }
    }
    
    func toggleKeyVisibility() {
        if showKey {
            hideKeyTask?.cancel()
            hideKeyTask = nil
            showKey = false
            keyRevealSecondsRemaining = 0
        } else {
            showKey = true
            keyRevealSecondsRemaining = 3
            hideKeyTask?.cancel()
            hideKeyTask = Task { @MainActor in
                for remaining in (1...3).reversed() {
                    self.keyRevealSecondsRemaining = remaining
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                }
                withAnimation {
                    self.showKey = false
                    self.keyRevealSecondsRemaining = 0
                }
            }
        }
    }
    
    func pasteFromClipboard(into config: AIConfig) {
        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
            config.updateSettings(for: config.selectedEditingProviderId, apiKey: clip)
            showNotice("已成功从剪贴板粘贴 API 密钥！")
        } else {
            showNotice("剪贴板中未检测到有效文本")
        }
    }
    
    func showNotice(_ msg: String) {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            pasteNotice = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            withAnimation {
                self?.pasteNotice = nil
            }
        }
    }
    
    func testConnection(config: AIConfig) {
        isTesting = true
        testResultLatency = nil
        testResultError = nil
        
        let targetId = config.selectedEditingProviderId
        let settings = config.settings(for: targetId)
        guard !settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            testResultError = "请先配置 API Key 后再测试云端延迟（离线 OCR 与基础翻译无需配置 Key）"
            isTesting = false
            return
        }
        
        let rawBase = settings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (config.selectedEditingPreset?.defaultURL ?? "")
            : settings.baseURL
        let url: URL
        do {
            url = try OpenAIClient.validatedChatCompletionsURL(from: rawBase)
        } catch {
            testResultError = error.localizedDescription
            isTesting = false
            return
        }
        
        let startTime = CFAbsoluteTimeGetCurrent()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 12
        
        let body: [String: Any] = [
            "model": settings.model,
            "stream": false,
            "messages": [["role": "user", "content": "Hello, please reply with 'OK'."]]
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        
        Task { [weak self] in
            do {
                let (_, response) = try await OpenAIClient.shared.performDataRequest(request)
                let elapsed = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    DispatchQueue.main.async {
                        self?.testResultLatency = max(1, elapsed)
                        self?.isTesting = false
                    }
                } else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    DispatchQueue.main.async {
                        self?.testResultError = "HTTP 状态异常 (\(status))，请检查 Base URL 与 API Key 是否匹配"
                        self?.isTesting = false
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.testResultError = OpenAIClient.sanitizeErrorMessage(error.localizedDescription)
                    self?.isTesting = false
                }
            }
        }
    }
    
    func copyErrorDetails() {
        if let err = testResultError {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(err, forType: .string)
            showNotice("诊断信息已复制到剪贴板")
        }
    }
    
    // 快捷键自定义与录制状态（支持截屏与剪贴板双独立热键录制及冲突保护）
    @Published var hotKeyDisplay: String = HotKeyManager.shared.currentDisplay
    @Published var isRecordingHotKey: Bool = false
    @Published var clipboardHotKeyDisplay: String = HotKeyManager.shared.clipboardHotKeyDisplay
    @Published var isRecordingClipboardHotKey: Bool = false
    private var hotKeyEventMonitor: Any? = nil
    
    func startRecordingHotKey() {
        stopAllHotKeyRecording()
        isRecordingHotKey = true
        HotKeyManager.shared.isRecording = true
        
        hotKeyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.isRecordingHotKey else { return event }
            
            if event.keyCode == 53 {
                self.stopRecordingHotKey()
                return nil
            }
            
            if let parsed = HotKeyManager.shared.parseEvent(event) {
                if HotKeyManager.shared.conflictsWithOtherSlot(
                    keyCode: parsed.keyCode,
                    modifiers: parsed.modifiers,
                    excluding: .capture
                ) {
                    self.showNotice("组合键 \(parsed.display) 已被剪贴板历史占用，请换一个组合")
                    return nil
                }
                HotKeyManager.shared.updateHotKey(
                    keyCode: parsed.keyCode,
                    modifiers: parsed.modifiers,
                    display: parsed.display
                )
                self.hotKeyDisplay = parsed.display
                self.stopRecordingHotKey()
                self.showNotice("截屏快捷键已更新为: \(parsed.display)")
                return nil
            }
            
            return event
        }
    }
    
    func stopRecordingHotKey() {
        isRecordingHotKey = false
        if !isRecordingClipboardHotKey {
            HotKeyManager.shared.isRecording = false
            if let monitor = hotKeyEventMonitor {
                NSEvent.removeMonitor(monitor)
                hotKeyEventMonitor = nil
            }
        }
    }
    
    func startRecordingClipboardHotKey() {
        stopAllHotKeyRecording()
        isRecordingClipboardHotKey = true
        HotKeyManager.shared.isRecording = true
        
        hotKeyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, self.isRecordingClipboardHotKey else { return event }
            
            if event.keyCode == 53 {
                self.stopRecordingClipboardHotKey()
                return nil
            }
            
            if let parsed = HotKeyManager.shared.parseEvent(event) {
                if HotKeyManager.shared.conflictsWithOtherSlot(
                    keyCode: parsed.keyCode,
                    modifiers: parsed.modifiers,
                    excluding: .clipboard
                ) {
                    self.showNotice("组合键 \(parsed.display) 已被全局截屏占用，请换一个组合")
                    return nil
                }
                HotKeyManager.shared.updateClipboardHotKey(
                    keyCode: parsed.keyCode,
                    modifiers: parsed.modifiers,
                    display: parsed.display
                )
                self.clipboardHotKeyDisplay = parsed.display
                self.stopRecordingClipboardHotKey()
                self.showNotice("剪贴板唤醒快捷键已更新为: \(parsed.display)")
                return nil
            }
            
            return event
        }
    }
    
    func stopRecordingClipboardHotKey() {
        isRecordingClipboardHotKey = false
        if !isRecordingHotKey {
            HotKeyManager.shared.isRecording = false
            if let monitor = hotKeyEventMonitor {
                NSEvent.removeMonitor(monitor)
                hotKeyEventMonitor = nil
            }
        }
    }
    
    func stopAllHotKeyRecording() {
        isRecordingHotKey = false
        isRecordingClipboardHotKey = false
        HotKeyManager.shared.isRecording = false
        if let monitor = hotKeyEventMonitor {
            NSEvent.removeMonitor(monitor)
            hotKeyEventMonitor = nil
        }
    }
    
    func applyPresetHotKey(_ preset: HotKeyManager.Preset) {
        stopAllHotKeyRecording()
        if HotKeyManager.shared.conflictsWithOtherSlot(
            keyCode: preset.keyCode,
            modifiers: preset.modifiers,
            excluding: .capture
        ) {
            showNotice("组合键 \(preset.display) 已被剪贴板历史占用，请先修改剪贴板快捷键")
            return
        }
        HotKeyManager.shared.applyPreset(preset)
        self.hotKeyDisplay = preset.display
        showNotice("已切换截屏快捷键为: \(preset.display)")
    }
    
    func applyPresetClipboardHotKey(_ preset: HotKeyManager.Preset) {
        stopAllHotKeyRecording()
        if HotKeyManager.shared.conflictsWithOtherSlot(
            keyCode: preset.keyCode,
            modifiers: preset.modifiers,
            excluding: .clipboard
        ) {
            showNotice("组合键 \(preset.display) 已被全局截屏占用，请先修改截屏快捷键")
            return
        }
        HotKeyManager.shared.applyClipboardPreset(preset)
        self.clipboardHotKeyDisplay = preset.display
        showNotice("已切换剪贴板快捷键为: \(preset.display)")
    }
    
    // 问 AI 快捷常用语编辑状态
    @Published var editingPromptCategoryIsImage: Bool = false // false = 划词文本, true = 截图视觉
    @Published var newQuickPromptTitle: String = ""
    @Published var newQuickPromptBody: String = ""
    @Published var editingQuickPromptId: UUID? = nil
    @Published var editingQuickPromptTitle: String = ""
    @Published var editingQuickPromptBody: String = ""
    
    func addNewQuickPrompt() {
        let t = newQuickPromptTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = newQuickPromptBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !b.isEmpty else {
            showNotice("请填写常用语按钮标题和实际提问内容")
            return
        }
        AIConfig.shared.addQuickPrompt(forImage: editingPromptCategoryIsImage, title: t, prompt: b)
        newQuickPromptTitle = ""
        newQuickPromptBody = ""
        showNotice("已添加快捷常用语「\(t)」")
    }
    
    func beginEditingQuickPrompt(_ item: AIQuickPrompt) {
        editingQuickPromptId = item.id
        editingQuickPromptTitle = item.title
        editingQuickPromptBody = item.prompt
    }
    
    func saveEditingQuickPrompt() {
        guard let id = editingQuickPromptId else { return }
        let t = editingQuickPromptTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = editingQuickPromptBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !b.isEmpty else {
            showNotice("标题和提示词内容不能为空")
            return
        }
        AIConfig.shared.updateQuickPrompt(forImage: editingPromptCategoryIsImage, id: id, title: t, prompt: b)
        editingQuickPromptId = nil
        showNotice("已更新快捷常用语「\(t)」")
    }
    
    func cancelEditingQuickPrompt() {
        editingQuickPromptId = nil
    }
    
    // 剪贴板内存上限手动输入状态
    @Published var customMemoryLimitInput: String = {
        let mb = ClipboardConfig.shared.maxMemoryLimitMB
        if mb >= 1024 && mb % 1024 == 0 {
            return "\(mb / 1024)"
        }
        return "\(mb)"
    }()
    @Published var customMemoryLimitUnitIsGB: Bool = {
        let mb = ClipboardConfig.shared.maxMemoryLimitMB
        return mb >= 1024 && mb % 1024 == 0
    }()
    
    func applyPresetMemoryLimit(mb: Int) {
        ClipboardConfig.shared.maxMemoryLimitMB = mb
        if mb >= 1024 && mb % 1024 == 0 {
            customMemoryLimitUnitIsGB = true
            customMemoryLimitInput = "\(mb / 1024)"
        } else {
            customMemoryLimitUnitIsGB = false
            customMemoryLimitInput = "\(mb)"
        }
        ClipboardManager.shared.refreshMemoryMetrics(triggerAutoClear: true)
        showNotice("自动清理上限已设为 \(ClipboardConfig.shared.formattedMaxMemoryLimit)")
    }
    
    func applyCustomMemoryLimit() {
        let trimmed = customMemoryLimitInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value > 0 else {
            showNotice("请输入有效的数字阈值（如 512 或 2）")
            return
        }
        let targetMB = customMemoryLimitUnitIsGB ? Int(round(value * 1024.0)) : Int(round(value))
        let clamped = min(max(targetMB, 32), 32768)
        ClipboardConfig.shared.maxMemoryLimitMB = clamped
        if clamped != targetMB {
            if customMemoryLimitUnitIsGB {
                customMemoryLimitInput = String(format: "%.1f", Double(clamped) / 1024.0)
            } else {
                customMemoryLimitInput = "\(clamped)"
            }
        }
        ClipboardManager.shared.refreshMemoryMetrics(triggerAutoClear: true)
        showNotice("自动清理上限已更新为 \(ClipboardConfig.shared.formattedMaxMemoryLimit)")
    }
    
    func startPermissionPolling() {
        refreshPermissions()
        if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPermissions()
                }
            }
        }
    }
    
    func stopPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }
    
    func refreshPermissions() {
        let newScreenPerm = CaptureManager.hasScreenCaptureAccess()
        if self.hasPermission != newScreenPerm {
            self.hasPermission = newScreenPerm
        }
        let axTrusted = AccessibilityManager.isAccessibilityTrusted()
        if self.isAccessibilityTrusted != axTrusted {
            self.isAccessibilityTrusted = axTrusted
        }
        let maccyActive = !NSRunningApplication.runningApplications(withBundleIdentifier: "org.p0deje.Maccy").isEmpty
        if self.isMaccyRunning != maccyActive {
            self.isMaccyRunning = maccyActive
        }
        if axTrusted {
            GlobalSelectionManager.shared.refreshMonitorsIfTrusted()
        }
        if activeTab == .clipboard {
            ClipboardManager.shared.refreshMemoryMetrics(triggerAutoClear: true)
        }
    }
    
    func openPermissionHUD() {
        PermissionDragHUDPanel.shared.show(for: .screenRecording)
    }
    
    func openAccessibilityPermissionHUD() {
        AccessibilityManager.requestAccessibilityAccess()
        PermissionDragHUDPanel.shared.show(for: .accessibility)
    }
    
    func getAppIcon(bundleId: String) -> NSImage {
        if let cached = appIconCache[bundleId] {
            return cached
        }
        let icon: NSImage
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            icon = NSWorkspace.shared.icon(for: .application)
        }
        if appIconCache.count >= 128 {
            appIconCache.removeAll(keepingCapacity: true)
        }
        appIconCache[bundleId] = icon
        return icon
    }
    
    func getRunningApps() -> [(bundleId: String, name: String)] {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular &&
            $0.bundleIdentifier != Bundle.main.bundleIdentifier &&
            $0.bundleIdentifier != nil
        }
        var list: [(bundleId: String, name: String)] = []
        for app in apps {
            if let id = app.bundleIdentifier, let name = app.localizedName {
                if !list.contains(where: { $0.bundleId == id }) {
                    list.append((bundleId: id, name: name))
                }
            }
        }
        return list.sorted { $0.name < $1.name }
    }
    
    func chooseAppFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "添加排除"
        panel.title = "选择不需要划词翻译的应用程序"
        
        if panel.runModal() == .OK {
            for url in panel.urls {
                if let bundle = Bundle(url: url),
                   let bundleId = bundle.bundleIdentifier {
                    let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                        ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                        ?? url.deletingPathExtension().lastPathComponent
                    AIConfig.shared.addExcludedApp(bundleId: bundleId, name: name)
                } else {
                    let name = url.deletingPathExtension().lastPathComponent
                    AIConfig.shared.addExcludedApp(bundleId: url.lastPathComponent, name: name)
                }
            }
        }
    }
    func chooseClipboardIgnoredAppFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "添加忽略"
        panel.title = "选择不记录剪贴板历史的应用程序"
        
        if panel.runModal() == .OK {
            for url in panel.urls {
                if let bundle = Bundle(url: url),
                   let bundleId = bundle.bundleIdentifier {
                    let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                        ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                        ?? url.deletingPathExtension().lastPathComponent
                    ClipboardConfig.shared.addIgnoredApp(bundleId: bundleId, name: name)
                } else {
                    let name = url.deletingPathExtension().lastPathComponent
                    ClipboardConfig.shared.addIgnoredApp(bundleId: url.lastPathComponent, name: name)
                }
            }
        }
    }
}

// MARK: - 主设置与工作台总览面板 (专为 SnapLite 定制的高可读性 Bento 布局)

struct SettingsView: View {
    @ObservedObject var config = AIConfig.shared
    @ObservedObject var clipboardConfig = ClipboardConfig.shared
    @ObservedObject var clipboardManager = ClipboardManager.shared
    @ObservedObject var diagnosticLogger = DiagnosticLogger.shared
    @StateObject private var vm = SettingsViewModel()
    
    var body: some View {
        HStack(spacing: 0) {
            // 1. 左侧导航栏
            if vm.isSidebarExpanded {
                fclashSidebar
                    .frame(width: 196)
                    .background(SnapTheme.fclashSidebarBg)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            
            // 2. 右侧主内容区
            VStack(alignment: .leading, spacing: 0) {
                fclashTopHeader
                
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        switch vm.activeTab {
                        case .dashboard:
                            snapLiteDashboardContent
                        case .models:
                            modelsTabContent
                        case .preferences:
                            preferencesTabContent
                        case .clipboard:
                            clipboardTabContent
                        case .finder:
                            FinderSettingsView()
                        case .offlineModels:
                            offlineModelsTabContent
                        case .shortcuts:
                            shortcutsTabContent
                        case .about:
                            aboutTabContent
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SnapTheme.fclashCanvasBg)
        }
        .frame(minWidth: 940, minHeight: 650)
        .onAppear {
            vm.startPermissionPolling()
        }
        .onDisappear {
            vm.stopPermissionPolling()
            vm.stopAllHotKeyRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: .selectSnapLiteSettingsTab)) { note in
            if let raw = note.object as? String, let target = SettingsTab(rawValue: raw) {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                    vm.activeTab = target
                }
            }
        }
    }
    
    // MARK: - 左侧导航栏 (舒展字距与适中字重)
    
    private var fclashSidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer().frame(height: 36)
            
            HStack {
                Button(action: { vm.toggleSidebar() }) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(.primary.opacity(0.68))
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                }
                .buttonStyle(.plain)
                .help("折叠侧边栏")
                
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
            
            VStack(spacing: 6) {
                ForEach(SettingsTab.allCases) { tab in
                    let isSelected = (vm.activeTab == tab)
                    let isHovered = (vm.hoveredSidebarTab == tab)
                    
                    Button(action: {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                            vm.activeTab = tab
                        }
                    }) {
                        HStack(spacing: 12) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 14, weight: isSelected ? .medium : .regular))
                                .foregroundColor(isSelected ? SnapTheme.accent : .primary.opacity(0.65))
                                .frame(width: 20)
                            
                            Text(tab.sidebarTitle)
                                .font(.system(size: 13.5, weight: isSelected ? .medium : .regular))
                                .tracking(0.25)
                                .foregroundColor(isSelected ? .primary : .primary.opacity(0.72))
                                .lineLimit(1)
                            
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(
                                    isSelected
                                    ? SnapTheme.fclashSidebarSelectedBg
                                    : (isHovered ? Color.primary.opacity(0.04) : Color.clear)
                                )
                        )
                        .overlay(alignment: .leading) {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(SnapTheme.accent)
                                    .frame(width: 3.5, height: 16)
                                    .offset(x: -5)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onHover { h in
                        vm.hoveredSidebarTab = h ? tab : nil
                    }
                }
            }
            .padding(.horizontal, 12)
            
            Spacer()
            
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.hasPermission && vm.isAccessibilityTrusted ? SnapTheme.successGreen : SnapTheme.warningOrange)
                        .frame(width: 7, height: 7)
                    Text(vm.hasPermission && vm.isAccessibilityTrusted ? "核心权限已生效" : "部分权限待授权")
                        .font(.system(size: 11.5, weight: .regular))
                        .tracking(0.15)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                Text("简映 · Native Swift 6")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundColor(.secondary.opacity(0.6))
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
    }
    
    // MARK: - 右侧顶栏 Header
    
    private var fclashTopHeader: some View {
        HStack(spacing: 12) {
            if !vm.isSidebarExpanded {
                Spacer().frame(width: 58)
                Button(action: { vm.toggleSidebar() }) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(.primary.opacity(0.75))
                        .frame(width: 30, height: 30)
                        .background(SnapTheme.fclashCardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("展开侧边栏")
            }
            
            Text(vm.activeTab.pageTitle)
                .font(.system(size: 20, weight: .semibold))
                .tracking(0.3)
                .foregroundColor(.primary)
            
            if let notice = vm.pasteNotice {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(SnapTheme.successGreen)
                    Text(notice)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(.primary.opacity(0.85))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(SnapTheme.fclashCardBg)
                .clipShape(Capsule())
                .shadow(color: Color.black.opacity(0.04), radius: 4, x: 0, y: 2)
                .transition(.opacity)
            }
            
            Spacer()
            
            Button(action: {
                AppDelegate.shared?.startCapture()
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 12, weight: .medium))
                    Text("立即截屏 (\(vm.hotKeyDisplay))")
                        .font(.system(size: 12.5, weight: .medium))
                        .tracking(0.2)
                }
                .foregroundColor(SnapTheme.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(SnapTheme.fclashCardBg)
                .clipShape(Capsule())
                .shadow(color: Color.black.opacity(0.03), radius: 4, x: 0, y: 2)
            }
            .buttonStyle(.plain)
            
            Button(action: {
                if vm.hasPermission && vm.isAccessibilityTrusted {
                    vm.checkAndRepairOfflineModels()
                } else {
                    OnboardingPermissionPanel.shared.show()
                }
            }) {
                ZStack {
                    Circle()
                        .fill(
                            (vm.hasPermission && vm.isAccessibilityTrusted)
                            ? SnapTheme.fclashRunningGreenBg
                            : SnapTheme.warningAmber.opacity(0.88)
                        )
                        .frame(width: 32, height: 32)
                    
                    Image(systemName: (vm.hasPermission && vm.isAccessibilityTrusted) ? "checkmark" : "exclamationmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(
                            (vm.hasPermission && vm.isAccessibilityTrusted)
                            ? SnapTheme.fclashRunningGreenText
                            : .white
                        )
                }
            }
            .buttonStyle(.plain)
            .help((vm.hasPermission && vm.isAccessibilityTrusted) ? "所有系统权限与离线引擎均正常" : "点击打开系统权限授权向导")
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
    
    // MARK: - 1. 专为 SnapLite 重新布局的高可读性 Bento 仪表盘 (无任何文字截断、无冗余伪网络组件)
    
    private var snapLiteDashboardContent: some View {
        VStack(spacing: 16) {
            // 第一行：左侧核心工作台状态卡 (56%) + 右侧高频模式开关卡 (44%)
            HStack(spacing: 16) {
                dashboardHeroCard
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                
                dashboardCoreSwitchesCard
                    .frame(width: 320)
                    .frame(maxHeight: .infinity)
            }
            .frame(height: 184)
            
            // 第二行：左侧云端 AI 服务商快捷矩阵 (54%) + 右侧系统权限与自愈诊断卡 (46%)
            HStack(alignment: .top, spacing: 16) {
                dashboardProviderQuickMatrixCard
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                
                dashboardPermissionsAndEngineCard
                    .frame(width: 320)
                    .frame(maxHeight: .infinity)
            }
            
            // 第三行：全宽清爽的快捷键与截屏单键指令速查卡
            dashboardShortcutsOverviewCard
        }
    }
    
    // MARK: - 仪表盘 1.1: 核心工作台卡片 (信息完整舒展，零省略号)
    
    private var dashboardHeroCard: some View {
        let allReady = vm.hasPermission && vm.isAccessibilityTrusted
        let activeName = config.activePreset?.name ?? "小米 MIMO"
        
        return ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(SnapTheme.fclashCardBg)
            
            FClashHeroWaveShape()
                .fill(SnapTheme.fclashHeroWave)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 0) {
                    // 顶行：运行状态胶囊 + 全局热键标识
                    HStack(spacing: 10) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(allReady ? SnapTheme.fclashRunningGreenText : Color.white)
                                .frame(width: 5.5, height: 5.5)
                            Text(allReady ? "服务运行中" : "需开启权限")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(allReady ? SnapTheme.fclashRunningGreenText : .white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(allReady ? SnapTheme.fclashRunningGreenBg : SnapTheme.warningAmber)
                        )
                        
                        Text("快捷键 \(vm.hotKeyDisplay) 常驻监听")
                            .font(.system(size: 12, weight: .regular))
                            .tracking(0.2)
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    // 中行：大标题与清晰功能说明
                    VStack(alignment: .leading, spacing: 6) {
                        Text("简映 视觉提取与翻译")
                            .font(.system(size: 21, weight: .semibold))
                            .tracking(0.3)
                            .foregroundColor(.primary)
                        
                        Text("Apple Neural Engine 本地离线 OCR · 免配置翻译 · 划词 AI 助手")
                            .font(.system(size: 12.5, weight: .regular))
                            .tracking(0.2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    
                    Spacer()
                    
                    // 底行：两栏关键配置摘要 (空间充裕，完整展示)
                    HStack(spacing: 28) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前 AI 协同模型")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(.secondary)
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(config.isConfigured ? SnapTheme.successGreen : SnapTheme.accent)
                                    .frame(width: 6, height: 6)
                                Text("\(activeName) · \(config.isConfigured ? config.activeModel : "免 Key 离线模式")")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                            }
                        }
                        
                        VStack(alignment: .leading, spacing: 3) {
                            Text("默认翻译策略")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(.secondary)
                            Text("译为简体中文（自动保留原文中文）")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                    }
                }
                
                Spacer(minLength: 8)
                
                // 右侧大号截屏触发按钮
                Button(action: {
                    AppDelegate.shared?.startCapture()
                }) {
                    ZStack {
                        FClashScallopShape(lobes: 12, amplitude: 0.07)
                            .fill(SnapTheme.accent)
                            .frame(width: 66, height: 66)
                            .shadow(color: SnapTheme.accent.opacity(0.25), radius: 10, x: 0, y: 4)
                        
                        Image(systemName: "viewfinder")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                    }
                }
                .buttonStyle(.plain)
                .help("点击立即开始屏幕框选截屏 (\(vm.hotKeyDisplay))")
                .padding(.trailing, 8)
            }
            .padding(20)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.045), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.03), radius: 8, x: 0, y: 3)
    }
    
    // MARK: - 仪表盘 1.2: 右上核心交互开关卡 (翻译呈现模式 + 全局划词开关)
    
    private var dashboardCoreSwitchesCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                // 1. 截屏翻译呈现模式切换 (双按钮完整展示，绝不截断)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "rectangle.on.rectangle.angled")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                        Text("截屏翻译呈现方式")
                            .font(.system(size: 12.5, weight: .medium))
                            .tracking(0.2)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    
                    HStack(spacing: 8) {
                        modeSelectButton(
                            title: "屏幕原位覆盖",
                            icon: "rectangle.on.rectangle.angled",
                            isSelected: config.translationStyle == .inPlace
                        ) {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                config.translationStyle = .inPlace
                            }
                        }
                        
                        modeSelectButton(
                            title: "独立悬浮窗口",
                            icon: "macwindow",
                            isSelected: config.translationStyle == .hudWindow
                        ) {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                config.translationStyle = .hudWindow
                            }
                        }
                    }
                }
                
                Divider().opacity(0.4)
                
                // 2. 全局鼠标划词快捷胶囊开关
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(SnapTheme.accent.opacity(0.12))
                            .frame(width: 36, height: 36)
                        Image(systemName: "text.cursor")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                    }
                    
                    VStack(alignment: .leading, spacing: 2) {
                        Text("全局划词快捷条")
                            .font(.system(size: 13.5, weight: .medium))
                            .tracking(0.2)
                            .foregroundColor(.primary)
                        Text(config.isQuickSelectionEnabled ? "鼠标选词自动浮出翻译与 AI" : "已关闭自动划词弹窗")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    
                    Spacer()
                    
                    FClashSwitch(isOn: quickSelectionToggleBinding)
                }
            }
        }
    }
    
    private func modeSelectButton(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(0.15)
                    .lineLimit(1)
            }
            .foregroundColor(isSelected ? .white : .primary.opacity(0.80))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? SnapTheme.accent : SnapTheme.fclashInnerBg)
            )
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - 仪表盘 2.1: 云端 AI 服务商快捷切换矩阵 (宽敞双列，完整显示名称与状态)
    
    private var dashboardProviderQuickMatrixCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                    Text("AI 服务商快捷切换")
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(0.2)
                        .foregroundColor(.primary)
                    
                    Text("点击即设为当前使用")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundColor(.secondary)
                        .padding(.leading, 4)
                    
                    Spacer()
                    
                    Button(action: {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                            vm.activeTab = .models
                        }
                    }) {
                        HStack(spacing: 3) {
                            Text("配置密钥与模型")
                            Image(systemName: "chevron.right")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
                
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(config.allPresets.prefix(6)) { preset in
                        let isActive = (config.activeProviderId == preset.id)
                        let pSettings = config.settings(for: preset.id)
                        let hasKey = !pSettings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let modelName = pSettings.model.isEmpty ? preset.defaultModel : pSettings.model
                        
                        Button(action: {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                config.activateProvider(id: preset.id)
                                config.selectEditingProvider(id: preset.id)
                            }
                        }) {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(isActive ? SnapTheme.accent : SnapTheme.fclashCardBg)
                                        .frame(width: 34, height: 34)
                                    Image(systemName: preset.icon)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(isActive ? .white : .primary.opacity(0.75))
                                }
                                
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(preset.name)
                                            .font(.system(size: 13, weight: .medium))
                                            .tracking(0.15)
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        
                                        Spacer()
                                        
                                        if isActive {
                                            Text("使用中")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundColor(SnapTheme.fclashRunningGreenText)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                                        }
                                    }
                                    
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(hasKey ? SnapTheme.successGreen : Color.secondary.opacity(0.35))
                                            .frame(width: 5.5, height: 5.5)
                                        Text(hasKey ? (modelName.isEmpty ? "已配置密钥" : modelName) : "未配置密钥 (点击切换)")
                                            .font(.system(size: 11, weight: .regular))
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(isActive ? SnapTheme.accent.opacity(0.08) : SnapTheme.fclashInnerBg)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isActive ? SnapTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1.2)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
    
    // MARK: - 仪表盘 2.2: 系统权限与引擎诊断卡片 (内置一键清理旧版失效权限按钮)
    
    private var dashboardPermissionsAndEngineCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                    Text("系统权限与引擎状态")
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(0.2)
                        .foregroundColor(.primary)
                    
                    Spacer()
                    
                    Button(action: {
                        vm.resetStalePermissions()
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10.5))
                            Text("清理旧版权限")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundColor(SnapTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("自动清除旧版本残留的失效系统权限，无需手动去系统设置删除")
                }
                
                // 行 1：屏幕录制权限
                dashboardStatusRow(
                    icon: "viewfinder",
                    title: "屏幕录制权限",
                    status: vm.hasPermission ? "已真实生效" : "未授权 / 需重授",
                    isOk: vm.hasPermission,
                    actionTitle: vm.hasPermission ? "查看" : "去授权"
                ) {
                    if vm.hasPermission {
                        vm.openPermissionHUD()
                    } else {
                        CaptureManager.resetAndRequestScreenCaptureAccess()
                        PermissionDragHUDPanel.shared.show(for: .screenRecording)
                    }
                }
                
                // 行 2：辅助功能权限
                dashboardStatusRow(
                    icon: "hand.tap.fill",
                    title: "辅助功能权限",
                    status: vm.isAccessibilityTrusted ? "已真实生效" : "未授权 / 需重授",
                    isOk: vm.isAccessibilityTrusted,
                    actionTitle: vm.isAccessibilityTrusted ? "查看" : "去授权"
                ) {
                    if vm.isAccessibilityTrusted {
                        vm.openAccessibilityPermissionHUD()
                    } else {
                        AccessibilityManager.resetAndRequestAccessibilityAccess()
                        PermissionDragHUDPanel.shared.show(for: .accessibility)
                    }
                }
                
                // 行 3：Apple Vision ANE 离线引擎
                dashboardStatusRow(
                    icon: "cpu",
                    title: "Vision ANE 离线引擎",
                    status: vm.isTestingOfflineModels ? "正在自检..." : "端侧硬件加速就绪",
                    isOk: true,
                    actionTitle: "自检"
                ) {
                    vm.checkAndRepairOfflineModels()
                }
            }
        }
    }
    
    private func dashboardStatusRow(
        icon: String,
        title: String,
        status: String,
        isOk: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(SnapTheme.fclashCardBg)
                    .frame(width: 30, height: 30)
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(isOk ? SnapTheme.accent : SnapTheme.warningOrange)
            }
            
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.primary)
                HStack(spacing: 5) {
                    Circle()
                        .fill(isOk ? SnapTheme.successGreen : SnapTheme.warningOrange)
                        .frame(width: 5.5, height: 5.5)
                    Text(status)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(isOk ? .secondary : SnapTheme.warningOrange)
                }
            }
            
            Spacer()
            
            Button(action: action) {
                Text(actionTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(isOk ? .primary.opacity(0.75) : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isOk ? SnapTheme.fclashCardBg : SnapTheme.accent)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SnapTheme.fclashInnerBg)
        )
    }
    
    // MARK: - 仪表盘 3.1: 底部全宽快捷键与操作速查卡 (三列网格，清爽易读)
    
    private var dashboardShortcutsOverviewCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "keyboard")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                    Text("全局快捷键与截屏内单键指令")
                        .font(.system(size: 13.5, weight: .semibold))
                        .tracking(0.2)
                        .foregroundColor(.primary)
                    
                    Spacer()
                    
                    Button(action: {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                            vm.activeTab = .shortcuts
                        }
                    }) {
                        HStack(spacing: 4) {
                            Text("自定义录制热键")
                            Image(systemName: "chevron.right")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
                
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 10) {
                    shortcutMiniCard(title: "全局唤起截屏", subtitle: "随时框选或吸附窗口", key: vm.hotKeyDisplay, isHighlighted: true)
                    shortcutMiniCard(title: "复制当前截图", subtitle: "框选后敲击回车即复制", key: "↩ Return", isHighlighted: false)
                    shortcutMiniCard(title: "提取选区文字", subtitle: "Vision ANE 离线识别", key: "O 键", isHighlighted: false)
                    shortcutMiniCard(title: "屏幕翻译", subtitle: "原位覆盖或悬浮窗对照", key: "T 键", isHighlighted: false)
                    shortcutMiniCard(title: "问问 AI", subtitle: "结合截图多模态问答", key: "A 键", isHighlighted: false)
                    shortcutMiniCard(title: "选中悬停窗口", subtitle: "自动识别窗口边界", key: "Space / 单击", isHighlighted: false)
                }
            }
        }
    }
    
    private func shortcutMiniCard(title: String, subtitle: String, key: String, isHighlighted: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(0.15)
                    .foregroundColor(.primary)
                Text(subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            KeycapBadge(key: key, isHighlighted: isHighlighted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(SnapTheme.fclashInnerBg)
        )
    }
    
    // MARK: - Tab 2: 云端 AI 服务商
    
    private var selectedApiKeyBinding: Binding<String> {
        Binding(
            get: { config.settings(for: config.selectedEditingProviderId).apiKey },
            set: { config.updateSettings(for: config.selectedEditingProviderId, apiKey: $0) }
        )
    }
    
    private var selectedBaseURLBinding: Binding<String> {
        Binding(
            get: { config.settings(for: config.selectedEditingProviderId).baseURL },
            set: { config.updateSettings(for: config.selectedEditingProviderId, baseURL: $0) }
        )
    }
    
    private var selectedModelBinding: Binding<String> {
        Binding(
            get: { config.settings(for: config.selectedEditingProviderId).model },
            set: { config.updateSettings(for: config.selectedEditingProviderId, model: $0) }
        )
    }
    
    private var modelsTabContent: some View {
        let selectedPreset = config.selectedEditingPreset ?? config.allPresets[0]
        let isCurrentActive = (config.selectedEditingProviderId == config.activeProviderId)
        let curSettings = config.settings(for: config.selectedEditingProviderId)
        
        return VStack(alignment: .leading, spacing: 16) {
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "square.grid.3x2.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                        Text("选择 AI 服务商 (点击卡片独立配置参数)")
                            .font(.system(size: 13, weight: .semibold))
                            .tracking(0.2)
                            .foregroundColor(.primary)
                        Spacer()
                        HStack(spacing: 5) {
                            Circle().fill(SnapTheme.fclashRunningGreenText).frame(width: 5.5, height: 5.5)
                            Text("当前使用中: \(config.activePreset?.name ?? "未指定")")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(SnapTheme.fclashRunningGreenText)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                    }
                    
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(config.allPresets) { preset in
                            providerCard(preset: preset)
                        }
                    }
                }
            }
            
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("独立参数配置: \(selectedPreset.name)")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .tracking(0.2)
                                    .foregroundColor(.primary)
                                
                                if isCurrentActive {
                                    Text("• 使用中")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundColor(SnapTheme.fclashRunningGreenText)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                                }
                            }
                            Text("每个服务商独立保存参数，API Key 经 AES-256-GCM 加密后仅保存在本机应用支持目录（0600 仅当前用户可读），切换卡片互不覆盖。不填 Key 时默认使用免配置翻译通道。")
                                .font(.system(size: 12, weight: .regular))
                                .tracking(0.15)
                                .foregroundColor(.secondary)
                        }
                        
                        Spacer()
                        
                        if !isCurrentActive {
                            Button(action: {
                                withAnimation {
                                    config.activateProvider(id: config.selectedEditingProviderId)
                                }
                            }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "checkmark.circle.fill")
                                    Text("设为当前使用中")
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(SnapTheme.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    
                    Divider().opacity(0.4)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: "key.fill")
                                .font(.system(size: 11))
                                .foregroundColor(SnapTheme.accent)
                            Text("API 访问密钥 (\(selectedPreset.name))")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        
                        HStack(spacing: 8) {
                            if vm.showKey {
                                TextField("在此输入 \(selectedPreset.name) 的 API Key（可选，留空仍可使用离线 OCR 与基础翻译）", text: selectedApiKeyBinding)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .textFieldStyle(.plain)
                            } else {
                                SecureField("在此输入 \(selectedPreset.name) 的 API Key（可选，留空仍可使用离线 OCR 与基础翻译）", text: selectedApiKeyBinding)
                                    .font(.system(size: 12.5, design: .monospaced))
                                    .textFieldStyle(.plain)
                            }
                            
                            Button(action: { vm.toggleKeyVisibility() }) {
                                HStack(spacing: 3) {
                                    Image(systemName: vm.showKey ? "eye.slash.fill" : "eye")
                                    if vm.showKey && vm.keyRevealSecondsRemaining > 0 {
                                        Text("\(vm.keyRevealSecondsRemaining)s")
                                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    }
                                }
                                .font(.system(size: 11))
                                .foregroundColor(vm.showKey ? SnapTheme.accent : .secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(vm.showKey ? SnapTheme.accent.opacity(0.12) : Color.clear)
                                .cornerRadius(5)
                            }
                            .buttonStyle(.plain)
                            
                            if !curSettings.apiKey.isEmpty {
                                Button(action: {
                                    config.updateSettings(for: config.selectedEditingProviderId, apiKey: "")
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            
                            Divider().frame(height: 14)
                            
                            Button(action: {
                                vm.pasteFromClipboard(into: config)
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.on.clipboard")
                                    Text("从剪贴板粘贴")
                                }
                                .font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(SnapTheme.accent.opacity(0.12))
                                .foregroundColor(SnapTheme.accent)
                                .cornerRadius(7)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("API Base URL")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                            TextField(selectedPreset.defaultURL.isEmpty ? "https://..." : selectedPreset.defaultURL, text: selectedBaseURLBinding)
                                .font(.system(size: 12.5, design: .monospaced))
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        
                        VStack(alignment: .leading, spacing: 5) {
                            Text("模型名称 (Model Identifier)")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                            TextField(selectedPreset.defaultModel.isEmpty ? "model-name" : selectedPreset.defaultModel, text: selectedModelBinding)
                                .font(.system(size: 12.5, design: .monospaced))
                                .textFieldStyle(.plain)
                                .padding(10)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                    
                    if !selectedPreset.commonModels.isEmpty {
                        HStack(spacing: 8) {
                            Text("快捷切换模型:")
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(.secondary)
                            ForEach(selectedPreset.commonModels, id: \.self) { m in
                                Button(action: {
                                    config.updateSettings(for: config.selectedEditingProviderId, model: m)
                                }) {
                                    Text(m)
                                        .font(.system(size: 11, weight: curSettings.model == m ? .medium : .regular, design: .monospaced))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(curSettings.model == m ? SnapTheme.accent : SnapTheme.fclashInnerBg)
                                        .foregroundColor(curSettings.model == m ? .white : .primary.opacity(0.85))
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    
                    if config.selectedEditingProviderId == "custom" {
                        Divider().opacity(0.4)
                        HStack(spacing: 10) {
                            TextField("输入新供应商名称 (如: 私有 Ollama / 反代节点)", text: $vm.newCustomProviderName)
                                .font(.system(size: 12.5))
                                .textFieldStyle(.plain)
                                .padding(9)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            
                            Button(action: {
                                vm.saveCustomProvider(config: config)
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "plus.circle.fill")
                                    Text("保存为新供应商")
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(SnapTheme.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    
                    Divider().opacity(0.4)
                    
                    HStack(spacing: 12) {
                        Button(action: {
                            vm.testConnection(config: config)
                        }) {
                            HStack(spacing: 6) {
                                if vm.isTesting {
                                    ProgressView().controlSize(.small)
                                    Text("正在测试...")
                                } else {
                                    Image(systemName: "bolt.horizontal.circle.fill")
                                    Text("测试连通性与延迟")
                                }
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(curSettings.apiKey.isEmpty ? Color.secondary.opacity(0.25) : SnapTheme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.isTesting || curSettings.apiKey.isEmpty)
                        
                        if let latency = vm.testResultLatency {
                            HStack(spacing: 5) {
                                StatusIndicatorDot(isActive: true)
                                Text("\(latency) ms · 连接畅通")
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .foregroundColor(SnapTheme.successGreen)
                            }
                        } else if let err = vm.testResultError {
                            Text(err)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.red)
                                .lineLimit(1)
                        }
                        
                        Spacer()
                    }
                }
            }
            
            // 问 AI 快捷常用语自定义管理卡片
            aiQuickPromptsCard
        }
    }
    
    private var aiQuickPromptsCard: some View {
        let isImage = vm.editingPromptCategoryIsImage
        let currentPrompts = isImage ? config.imageQuickPrompts : config.textQuickPrompts
        
        return FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(SnapTheme.aiPurple)
                            Text("「问 AI」快捷常用语自定义")
                                .font(.system(size: 14.5, weight: .semibold))
                                .tracking(0.2)
                        }
                        Text("自由编辑、增删「问 AI」浮窗顶部的快捷提问胶囊，区分「划词文本」与「截图视觉」两套常用语，保存后即刻生效。")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    Button(action: {
                        vm.cancelEditingQuickPrompt()
                        config.resetQuickPrompts(forImage: isImage)
                        vm.showNotice("已恢复默认\(isImage ? "截图" : "划词")快捷常用语")
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.counterclockwise")
                            Text("恢复默认")
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                
                // 模式切换胶囊：划词文本常用语 / 截图视觉常用语
                HStack(spacing: 6) {
                    Button(action: {
                        vm.cancelEditingQuickPrompt()
                        vm.editingPromptCategoryIsImage = false
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "text.cursor")
                                .font(.system(size: 11))
                            Text("划词文本常用语 (\(config.textQuickPrompts.count))")
                        }
                        .font(.system(size: 12, weight: !isImage ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(!isImage ? SnapTheme.accent : SnapTheme.fclashInnerBg)
                        .foregroundColor(!isImage ? .white : .primary.opacity(0.8))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: {
                        vm.cancelEditingQuickPrompt()
                        vm.editingPromptCategoryIsImage = true
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 11))
                            Text("截图视觉常用语 (\(config.imageQuickPrompts.count))")
                        }
                        .font(.system(size: 12, weight: isImage ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(isImage ? SnapTheme.accent : SnapTheme.fclashInnerBg)
                        .foregroundColor(isImage ? .white : .primary.opacity(0.8))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    
                    Spacer()
                }
                
                // 现有快捷常用语列表
                if currentPrompts.isEmpty {
                    Text("当前列表为空，可在下方添加自定义快捷常用语，或点击右上角「恢复默认」。")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    VStack(spacing: 8) {
                        ForEach(Array(currentPrompts.enumerated()), id: \.element.id) { idx, item in
                            if vm.editingQuickPromptId == item.id {
                                VStack(alignment: .leading, spacing: 8) {
                                    TextField("按钮标题（如：💡 解释核心含义）", text: $vm.editingQuickPromptTitle)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .padding(8)
                                        .background(SnapTheme.fclashCardBg)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    
                                    TextField("发送给 AI 的实际提示词内容...", text: $vm.editingQuickPromptBody)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 12))
                                        .padding(8)
                                        .background(SnapTheme.fclashCardBg)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    
                                    HStack(spacing: 8) {
                                        Button("保存修改") {
                                            vm.saveEditingQuickPrompt()
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(SnapTheme.accent)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        
                                        Button("取消") {
                                            vm.cancelEditingQuickPrompt()
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(SnapTheme.fclashCardBg)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        
                                        Spacer()
                                    }
                                }
                                .padding(10)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SnapTheme.accent.opacity(0.45), lineWidth: 1)
                                )
                            } else {
                                HStack(alignment: .center, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundColor(.primary)
                                        Text(item.prompt)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                    }
                                    
                                    Spacer()
                                    
                                    HStack(spacing: 4) {
                                        Button(action: {
                                            config.moveQuickPrompt(forImage: isImage, id: item.id, delta: -1)
                                        }) {
                                            Image(systemName: "chevron.up")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(idx == 0 ? .secondary.opacity(0.3) : .secondary)
                                                .frame(width: 24, height: 24)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(idx == 0)
                                        .help("上移")
                                        
                                        Button(action: {
                                            config.moveQuickPrompt(forImage: isImage, id: item.id, delta: 1)
                                        }) {
                                            Image(systemName: "chevron.down")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(idx == currentPrompts.count - 1 ? .secondary.opacity(0.3) : .secondary)
                                                .frame(width: 24, height: 24)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(idx == currentPrompts.count - 1)
                                        .help("下移")
                                        
                                        Button(action: {
                                            vm.beginEditingQuickPrompt(item)
                                        }) {
                                            Image(systemName: "pencil")
                                                .font(.system(size: 11.5))
                                                .foregroundColor(SnapTheme.accent)
                                                .frame(width: 24, height: 24)
                                        }
                                        .buttonStyle(.plain)
                                        .help("编辑此条常用语")
                                        
                                        Button(action: {
                                            withAnimation {
                                                config.deleteQuickPrompt(forImage: isImage, id: item.id)
                                            }
                                        }) {
                                            Image(systemName: "trash")
                                                .font(.system(size: 11.5))
                                                .foregroundColor(.secondary)
                                                .frame(width: 24, height: 24)
                                        }
                                        .buttonStyle(.plain)
                                        .help("删除此条常用语")
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }
                
                Divider().opacity(0.35)
                
                // 新增自定义快捷常用语表单
                VStack(alignment: .leading, spacing: 8) {
                    Text("添加新的\(isImage ? "截图" : "划词")快捷常用语")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.secondary)
                    
                    HStack(spacing: 8) {
                        TextField("按钮名称（如：🌐 翻译并讲解）", text: $vm.newQuickPromptTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(9)
                            .frame(width: 200)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        
                        TextField("实际发送给 AI 的提示词（如：请用中文通俗解释并举例说明）", text: $vm.newQuickPromptBody)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(9)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .onSubmit {
                                vm.addNewQuickPrompt()
                            }
                        
                        Button(action: {
                            vm.addNewQuickPrompt()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                Text("添加")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(SnapTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
    
    // MARK: - Tab 3: 离线模型管理
    
    private var offlineModelsTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SnapTheme.accent)
                            .frame(width: 42, height: 42)
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("本地端侧神经引擎与免 Key 翻译通道")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Text("截屏与 Vision ANE 文字识别 100% 在本地离线完成；免配置翻译在触发时通过无痕在线通道即开即用，无需注册或配置 API Key。")
                            .font(.system(size: 12, weight: .regular))
                            .tracking(0.15)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    
                    Button(action: {
                        vm.checkAndRepairOfflineModels()
                    }) {
                        HStack(spacing: 5) {
                            if vm.isTestingOfflineModels {
                                ProgressView().controlSize(.small)
                                Text("正在自检...")
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text("一键检查与自愈修复")
                            }
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(SnapTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isTestingOfflineModels)
                }
            }
            
            if let result = vm.offlineDiagnosticResult {
                HStack(spacing: 6) {
                    Text(result)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(result.hasPrefix("✅") ? SnapTheme.successGreen : SnapTheme.warningOrange)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SnapTheme.fclashCardBg)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            
            offlineModelCard(
                title: "Apple Vision 离线文字识别引擎 (Vision ANE)",
                tag: "ANE 硬件加速 · 毫秒级响应",
                icon: "text.viewfinder",
                accentColor: SnapTheme.accent,
                statusText: "运行中 · 端侧神经引擎",
                desc: "专为截屏框选与窗口吸附设计的高精度 OCR 识别模型，原生支持简体中文、英文、数字与代码混排提取，内置三级自愈降级保护。",
                primaryButtonTitle: "测试与预热模型",
                primaryAction: { vm.checkAndRepairOfflineModels() }
            )
            
            offlineModelCard(
                title: "免配置智能双语翻译通道 (LocalTranslationBridge)",
                tag: "免 Key 在线通道 · 零配置即用",
                icon: "character.bubble.fill",
                accentColor: SnapTheme.accent,
                statusText: "按需无痕联网 · 默认译为简体中文",
                desc: "完全解耦大模型 API Key 的轻量在线双源翻译通道（Google / MyMemory），仅在你主动触发翻译时通过无痕会话发送待译文本（禁用磁盘缓存与 Cookie），默认严格保留原文中文不变。",
                primaryButtonTitle: "前往翻译与划词配置",
                primaryAction: {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                        vm.activeTab = .preferences
                    }
                }
            )
            
            offlineModelCard(
                title: "Apple NaturalLanguage 语种与字符流分析器",
                tag: "系统内核级",
                icon: "brain",
                accentColor: SnapTheme.aiPurple,
                statusText: "运行中 · 实时语种检测",
                desc: "实时计算每个识别块或选中文本的 Unicode 汉字占比，确保中英混排文档在原位覆盖与浮窗翻译时格式工整、中文不误翻。",
                primaryButtonTitle: "验证运行状态",
                primaryAction: { vm.checkAndRepairOfflineModels() }
            )
        }
    }
    
    private func offlineModelCard(
        title: String,
        tag: String,
        icon: String,
        accentColor: Color,
        statusText: String,
        desc: String,
        primaryButtonTitle: String,
        primaryAction: @escaping () -> Void
    ) -> some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(SnapTheme.fclashInnerBg)
                            .frame(width: 36, height: 36)
                        Image(systemName: icon)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(accentColor)
                    }
                    
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                            .foregroundColor(.primary)
                        Text(tag)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    HStack(spacing: 4) {
                        Circle()
                            .fill(SnapTheme.fclashRunningGreenText)
                            .frame(width: 5.5, height: 5.5)
                        Text(statusText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(SnapTheme.fclashRunningGreenText)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                }
                
                Text(desc)
                    .font(.system(size: 12.5, weight: .regular))
                    .tracking(0.2)
                    .lineSpacing(4.5)
                    .foregroundColor(.secondary)
                
                HStack {
                    Button(action: primaryAction) {
                        Text(primaryButtonTitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(accentColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
        }
    }
    
    // MARK: - Tab 4: 偏好设置
    
    private var preferencesTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("截屏翻译默认呈现方式")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(0.2)
                        .foregroundColor(.primary)
                    
                    HStack(spacing: 12) {
                        ForEach(TranslationPresentationStyle.allCases) { style in
                            translationStyleCard(style: style)
                        }
                    }
                }
            }
            
            // 截屏提取文字 (OCR) 默认行为设置卡片
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("提取文字 (OCR) 默认行为")
                                .font(.system(size: 14, weight: .semibold))
                                .tracking(0.2)
                            Text("决定截屏点击「提取文字」或按 O 键时的默认动作；悬停该按钮会自动滑出二级按钮（或按 ⇧O）随时切换另一种模式。")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    
                    HStack(spacing: 12) {
                        ForEach(OCRDefaultAction.allCases) { mode in
                            let isSelected = (config.ocrDefaultAction == mode)
                            Button(action: {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                                    config.ocrDefaultAction = mode
                                }
                            }) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 7) {
                                        Image(systemName: mode.icon)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundColor(isSelected ? SnapTheme.accent : .secondary)
                                        Text(mode.title)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.primary)
                                        Spacer()
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 13))
                                                .foregroundColor(SnapTheme.accent)
                                        }
                                    }
                                    Text(mode.subtitle)
                                        .font(.system(size: 11.5, weight: .regular))
                                        .lineSpacing(3)
                                        .foregroundColor(.secondary)
                                        .multilineTextAlignment(.leading)
                                }
                                .padding(13)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(isSelected ? SnapTheme.accent.opacity(0.10) : SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(isSelected ? SnapTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1.2)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            
            quickSelectionCard
            excludedAppsCard
        }
    }
    
    private var quickSelectionToggleBinding: Binding<Bool> {
        Binding(
            get: { config.isQuickSelectionEnabled },
            set: { newVal in
                config.isQuickSelectionEnabled = newVal
                if newVal && !AccessibilityManager.isAccessibilityTrusted() {
                    vm.openAccessibilityPermissionHUD()
                }
            }
        )
    }
    
    private var quickSelectionCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(SnapTheme.accent)
                            .frame(width: 38, height: 38)
                        Image(systemName: "text.cursor")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.white)
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text("划词自动弹出快捷胶囊栏 (100% 零剪贴板触碰)")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Text("在任意应用中鼠标选中文字后，通过只读 Accessibility API 感知选区并在光标旁弹出「翻译 | 复制 | 问 AI」胶囊。")
                            .font(.system(size: 12, weight: .regular))
                            .tracking(0.15)
                            .lineSpacing(3)
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    FClashSwitch(isOn: quickSelectionToggleBinding)
                }
                
                if config.isQuickSelectionEnabled {
                    Divider()
                        .opacity(0.45)
                    
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("允许双击 / 三击选词触发")
                                .font(.system(size: 13, weight: .medium))
                            Text("开启后双击单词或三击段落也会弹出胶囊（已内置图片与按钮防误触过滤）；关闭后仅在鼠标拖拽划选时触发。")
                                .font(.system(size: 11.5, weight: .regular))
                                .lineSpacing(2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $config.isQuickSelectionMultiClickEnabled)
                    }
                }
                
                if !vm.isAccessibilityTrusted {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(SnapTheme.warningOrange)
                        Text("划词功能需要系统「辅助功能」权限支持")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(SnapTheme.warningOrange)
                        Spacer()
                        Button("去授权辅助功能") {
                            AccessibilityManager.resetAndRequestAccessibilityAccess()
                            vm.openAccessibilityPermissionHUD()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(SnapTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .padding(12)
                    .background(SnapTheme.fclashInnerBg)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }
    
    private var excludedAppsCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("划词过滤黑名单 (排除指定应用)")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Text("在以下列表中指定的应用内划选文字时，不会弹出划词快捷胶囊。")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    Menu {
                        Button(action: {
                            vm.chooseAppFromDisk()
                        }) {
                            Label("从「应用程序」文件夹选取...", systemImage: "folder.badge.plus")
                        }
                        
                        let running = vm.getRunningApps()
                        if !running.isEmpty {
                            Divider()
                            Text("当前运行中的应用:")
                            ForEach(running, id: \.bundleId) { app in
                                Button(action: {
                                    config.addExcludedApp(bundleId: app.bundleId, name: app.name)
                                }) {
                                    if config.isAppExcluded(bundleId: app.bundleId) {
                                        Text("\(app.name) (已排除)")
                                    } else {
                                        Text(app.name)
                                    }
                                }
                                .disabled(config.isAppExcluded(bundleId: app.bundleId))
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("添加排除应用")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(SnapTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                }
                
                if config.excludedApps.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .foregroundColor(SnapTheme.successGreen)
                        Text("未设置排除名单，全局划词在所有应用程序中生效。")
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .padding(12)
                    .background(SnapTheme.fclashInnerBg)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    VStack(spacing: 6) {
                        ForEach(config.excludedApps) { app in
                            HStack(spacing: 10) {
                                let icon = vm.getAppIcon(bundleId: app.bundleIdentifier)
                                Image(nsImage: icon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 22, height: 22)
                                
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name)
                                        .font(.system(size: 13, weight: .medium))
                                    Text(app.bundleIdentifier)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                                
                                Spacer()
                                
                                Button(action: {
                                    withAnimation {
                                        config.removeExcludedApp(bundleId: app.bundleIdentifier)
                                    }
                                }) {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundColor(.secondary)
                                        .padding(6)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - Tab 4: 剪贴板历史管理（独立板块，完整对标 Maccy 2.x 并融合 SnapLite 多模态能力）
    
    private var clipboardTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. 总开关与唤醒快捷键卡片
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("启用剪贴板历史管理")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .tracking(0.2)
                                Text(clipboardConfig.isEnabled ? (clipboardManager.isPaused ? "• 已暂停记录" : "• 常驻监听中") : "• 已关闭")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(
                                        clipboardConfig.isEnabled && !clipboardManager.isPaused
                                        ? SnapTheme.fclashRunningGreenText
                                        : .white
                                    )
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill(
                                            clipboardConfig.isEnabled && !clipboardManager.isPaused
                                            ? SnapTheme.fclashRunningGreenBg
                                            : SnapTheme.warningAmber
                                        )
                                    )
                            }
                            Text("只读监听系统复制历史（文本、截图、文件），支持模糊搜索、图片 OCR 搜字、置顶与一键粘贴。")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                        }
                        
                        Spacer()
                        
                        Button(action: {
                            AppDelegate.shared?.showClipboardHistory(forceStatusBarAnchor: false)
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "macwindow.on.rectangle")
                                Text("立即呼出面板")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.accent.opacity(0.12))
                            .foregroundColor(SnapTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!clipboardConfig.isEnabled)
                        
                        FClashSwitch(isOn: $clipboardConfig.isEnabled)
                    }
                    
                    Divider().opacity(0.4)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("全局唤醒快捷键")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("在任意应用中按下此组合键立即弹出剪贴板历史，再次按下或按 ESC 收起。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        KeycapBadge(key: vm.clipboardHotKeyDisplay, isHighlighted: true)
                    }
                    
                    HStack(spacing: 10) {
                        Button(action: {
                            if vm.isRecordingClipboardHotKey {
                                vm.stopRecordingClipboardHotKey()
                            } else {
                                vm.startRecordingClipboardHotKey()
                            }
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: vm.isRecordingClipboardHotKey ? "stop.circle.fill" : "record.circle")
                                Text(vm.isRecordingClipboardHotKey ? "正在监听键盘... (按 ESC 取消)" : "录制剪贴板快捷键")
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(vm.isRecordingClipboardHotKey ? Color.red : SnapTheme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        
                        ForEach(HotKeyManager.clipboardPresets) { preset in
                            let isCurrent = (vm.clipboardHotKeyDisplay == preset.display)
                            Button(action: {
                                vm.applyPresetClipboardHotKey(preset)
                            }) {
                                Text(preset.display)
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isCurrent ? SnapTheme.accent.opacity(0.15) : SnapTheme.fclashInnerBg)
                                    .foregroundColor(isCurrent ? SnapTheme.accent : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    
                    if vm.isMaccyRunning {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundColor(SnapTheme.warningOrange)
                            Text("检测到 Maccy 正在运行。若与简映共用同一快捷键（如 ⌃⌘V），会导致呼出时闪烁切换，建议更换其中一方快捷键或退出 Maccy。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            
            // 2. 交互习惯、菜单栏点击方式与弹出位置
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("交互行为与展开位置")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(0.2)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("选中条目后自动粘贴 (⌘V)")
                                .font(.system(size: 13, weight: .medium))
                            Text("开启后点击或按回车将内容直接粘贴回原输入框；关闭则仅写入系统剪贴板（也可临时按 ⌥↵ 仅复制）。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $clipboardConfig.autoPaste)
                    }
                    
                    if clipboardConfig.autoPaste && !vm.isAccessibilityTrusted {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(SnapTheme.warningOrange)
                            Text("自动粘贴需要系统「辅助功能」权限，未授权时将自动降级为仅写入剪贴板。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("去授权") {
                                vm.openAccessibilityPermissionHUD()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(SnapTheme.accent)
                            .clipShape(Capsule())
                        }
                        .padding(10)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    
                    Divider().opacity(0.35)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("默认展开右侧详情预览区")
                                .font(.system(size: 13, weight: .medium))
                            Text("可查看长文本全文、高清原图及一键触发 OCR / 翻译 / 问 AI（面板内随时可按 Tab 切换）。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $clipboardConfig.showPreviewPane)
                    }
                    
                    Divider().opacity(0.35)
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text("快捷键唤出时的默认弹出位置")
                            .font(.system(size: 13, weight: .medium))
                        
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(ClipboardPopupPosition.allCases) { pos in
                                let selected = clipboardConfig.popupPosition == pos
                                Button(action: {
                                    clipboardConfig.popupPosition = pos
                                }) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Image(systemName: pos.icon)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundColor(selected ? SnapTheme.accent : .secondary)
                                            Text(pos.title)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundColor(.primary)
                                            Spacer()
                                            if selected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 12))
                                                    .foregroundColor(SnapTheme.accent)
                                            }
                                        }
                                        Text(pos.subtitle)
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(11)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected ? SnapTheme.accent.opacity(0.10) : SnapTheme.fclashInnerBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .stroke(selected ? SnapTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1.2)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    
                    Divider().opacity(0.35)
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text("顶部菜单栏图标点击行为")
                            .font(.system(size: 13, weight: .medium))
                        
                        HStack(spacing: 10) {
                            ForEach(StatusBarClickBehavior.allCases) { behavior in
                                let selected = clipboardConfig.statusBarClickBehavior == behavior
                                Button(action: {
                                    clipboardConfig.statusBarClickBehavior = behavior
                                }) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(behavior.title)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundColor(.primary)
                                            Spacer()
                                            if selected {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 12))
                                                    .foregroundColor(SnapTheme.accent)
                                            }
                                        }
                                        Text(behavior.subtitle)
                                            .font(.system(size: 11))
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(11)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected ? SnapTheme.accent.opacity(0.10) : SnapTheme.fclashInnerBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .stroke(selected ? SnapTheme.accent.opacity(0.55) : Color.clear, lineWidth: 1.2)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            
            // 3. 实时内存监控、阈值自动清理与退出清理
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        HStack(spacing: 8) {
                            Text("实时内存监控与自动清理")
                                .font(.system(size: 14, weight: .semibold))
                                .tracking(0.2)
                            Text("• 实时监测中")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(SnapTheme.fclashRunningGreenText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                        }
                        Spacer()
                        Button(action: {
                            clipboardManager.refreshMemoryMetrics(triggerAutoClear: true)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                Text("刷新")
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    
                    // 双实时占用监测小仪表卡
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: "memorychip")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(SnapTheme.accent)
                                Text("简映实时物理内存")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.secondary)
                            }
                            Text(clipboardManager.formattedProcessMemory)
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .foregroundColor(.primary)
                            Text("与系统活动监视器物理内存一致")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary.opacity(0.8))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Image(systemName: "internaldrive")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundColor(SnapTheme.aiPurple)
                                Text("剪贴板历史占用")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.secondary)
                            }
                            Text(clipboardManager.formattedClipboardStorage)
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .foregroundColor(.primary)
                            Text("共 \(clipboardManager.items.count) 条 · 置顶 \(clipboardManager.pinnedCount) 条（含图片与文本）")
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary.opacity(0.8))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    
                    // 阈值占用水位进度条
                    if clipboardConfig.autoClearOnMemoryLimit {
                        let ratio = clipboardManager.memoryLimitProgress
                        let barColor: Color = ratio > 0.9 ? SnapTheme.dangerRed : (ratio > 0.7 ? SnapTheme.warningOrange : SnapTheme.accent)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("当前峰值水位")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("\(ClipboardStore.formatBytes(clipboardManager.monitoredFootprintBytes)) / \(clipboardConfig.formattedMaxMemoryLimit)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(barColor)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.08))
                                    Capsule()
                                        .fill(barColor)
                                        .frame(width: max(6, geo.size.width * CGFloat(ratio)))
                                }
                            }
                            .frame(height: 6)
                        }
                    }
                    
                    if let autoNotice = clipboardManager.lastAutoClearNotice {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.shield.fill")
                                .foregroundColor(SnapTheme.successGreen)
                            Text(autoNotice)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    
                    Divider().opacity(0.35)
                    
                    // 1. 最大占用阈值自动清理（预设 + 手动输入 MB/GB）
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("超过最大占用阈值时自动清理剪贴板")
                                .font(.system(size: 13, weight: .medium))
                            Text("当复制大量图片或文本导致内存/历史占用超过上限时，自动清理旧历史并清空全部缩略图缓存。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $clipboardConfig.autoClearOnMemoryLimit)
                    }
                    
                    if clipboardConfig.autoClearOnMemoryLimit {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("快捷阈值:")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.secondary)
                                
                                ForEach([(256, "256 MB"), (512, "512 MB"), (1024, "1 GB"), (2048, "2 GB")], id: \.0) { preset in
                                    let isCurrent = clipboardConfig.maxMemoryLimitMB == preset.0
                                    Button(action: {
                                        vm.applyPresetMemoryLimit(mb: preset.0)
                                    }) {
                                        Text(preset.1)
                                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(isCurrent ? SnapTheme.accent : SnapTheme.fclashInnerBg)
                                            .foregroundColor(isCurrent ? .white : .primary)
                                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                                
                                Spacer()
                            }
                            
                            HStack(spacing: 8) {
                                Text("自定义上限:")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.secondary)
                                
                                TextField("例如 2", text: $vm.customMemoryLimitInput)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .frame(width: 86)
                                    .background(SnapTheme.fclashInnerBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(Color.primary.opacity(0.10), lineWidth: 0.8)
                                    )
                                    .onSubmit {
                                        vm.applyCustomMemoryLimit()
                                    }
                                
                                HStack(spacing: 2) {
                                    Button(action: { vm.customMemoryLimitUnitIsGB = false }) {
                                        Text("MB")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(!vm.customMemoryLimitUnitIsGB ? SnapTheme.accent : Color.clear)
                                            .foregroundColor(!vm.customMemoryLimitUnitIsGB ? .white : .secondary)
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    
                                    Button(action: { vm.customMemoryLimitUnitIsGB = true }) {
                                        Text("GB")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(vm.customMemoryLimitUnitIsGB ? SnapTheme.accent : Color.clear)
                                            .foregroundColor(vm.customMemoryLimitUnitIsGB ? .white : .secondary)
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(2)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                
                                Button(action: {
                                    vm.applyCustomMemoryLimit()
                                }) {
                                    Text("应用阈值")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5.5)
                                        .background(SnapTheme.accent)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                
                                Text("范围 32 MB ~ 32 GB")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary.opacity(0.75))
                                
                                Spacer()
                            }
                        }
                        .padding(11)
                        .background(SnapTheme.fclashCanvasBg.opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    
                    Divider().opacity(0.35)
                    
                    // 2. 退出软件自动清理剪贴板
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("退出「简映」时自动清理剪贴板")
                                .font(.system(size: 13, weight: .medium))
                            Text("退出应用前同步清理剪贴板历史文件并清空缩略图缓存，彻底释放占用空间。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $clipboardConfig.clearOnQuit)
                    }
                    
                    if clipboardConfig.clearOnQuit {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("退出清理时保留已置顶条目")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("开启后仅清理普通历史；关闭则在退出软件时连同置顶条目一并彻底清空。")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            FClashSwitch(isOn: $clipboardConfig.clearOnQuitKeepPinned)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    
                    Divider().opacity(0.35)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("未置顶历史最大保留条数")
                                .font(.system(size: 13, weight: .medium))
                            Text("超出上限后自动淘汰最旧记录；已置顶（Pin）的重要条目永久保留不被清理。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            ForEach([50, 100, 200, 500], id: \.self) { count in
                                let isCurrent = clipboardConfig.maxHistoryCount == count
                                Button(action: {
                                    clipboardConfig.maxHistoryCount = count
                                    clipboardManager.enforceHistoryLimit()
                                }) {
                                    Text("\(count)")
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(isCurrent ? SnapTheme.accent : SnapTheme.fclashInnerBg)
                                        .foregroundColor(isCurrent ? .white : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    
                    Divider().opacity(0.35)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("记录复制的图片与截图")
                                .font(.system(size: 13, weight: .medium))
                            Text("自动生成缩略图并按需懒加载原图，支持在剪贴板中对历史图片直接 OCR / 翻译 / 问 AI。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $clipboardConfig.recordImages)
                    }
                    
                    Divider().opacity(0.35)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("支持搜索截图里的文字")
                                    .font(.system(size: 13, weight: .medium))
                                Text("本地离线")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(SnapTheme.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(SnapTheme.accent.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            Text("复制图片或截图后自动在本地后台识别图中文字（不联网、零费用），在剪贴板搜索框输入图中关键词即可秒搜历史截图。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $clipboardConfig.enableImageOCRIndex)
                    }
                    .opacity(clipboardConfig.recordImages ? 1.0 : 0.45)
                    .disabled(!clipboardConfig.recordImages)
                    
                    Divider().opacity(0.35)
                    
                    HStack(spacing: 10) {
                        Button(action: {
                            clipboardManager.clearUnpinnedHistory()
                            vm.showNotice("已清除全部未置顶历史并清空缩略图缓存")
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "trash")
                                Text("清除未置顶历史 (\(clipboardManager.unpinnedCount))")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.fclashInnerBg)
                            .foregroundColor(.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(clipboardManager.unpinnedCount == 0)
                        
                        Button(action: {
                            clipboardManager.clearAllHistoryIncludingPinned()
                            vm.showNotice("已彻底清空全部剪贴板历史与缩略图缓存")
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "trash.slash")
                                Text("全部清空（含置顶）")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.dangerRed.opacity(0.12))
                            .foregroundColor(SnapTheme.dangerRed)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(clipboardManager.items.isEmpty)
                        
                        Spacer()
                    }
                }
            }
            
            // 4. 隐私保护与忽略应用（对齐 Maccy 隐私规范）
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("自动忽略密码与敏感内容")
                                .font(.system(size: 14, weight: .semibold))
                                .tracking(0.2)
                            Text("自动跳过 1Password、Bitwarden、Apple 密码、钥匙串以及带有 Concealed / Transient 隐私标记的复制内容。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        FClashSwitch(isOn: $clipboardConfig.ignoreSensitiveContent)
                    }
                    
                    Divider().opacity(0.35)
                    
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("自定义忽略应用名单")
                                .font(.system(size: 13.5, weight: .semibold))
                            Text("从以下应用复制的内容将不会被记录到剪贴板历史中。")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        
                        Menu {
                            Button(action: {
                                vm.chooseClipboardIgnoredAppFromDisk()
                            }) {
                                Label("从「应用程序」文件夹选取...", systemImage: "folder.badge.plus")
                            }
                            
                            let running = vm.getRunningApps()
                            if !running.isEmpty {
                                Divider()
                                Text("当前运行中的应用:")
                                ForEach(running, id: \.bundleId) { app in
                                    Button(action: {
                                        clipboardConfig.addIgnoredApp(bundleId: app.bundleId, name: app.name)
                                    }) {
                                        if clipboardConfig.isAppIgnored(bundleId: app.bundleId) {
                                            Text("\(app.name) (已忽略)")
                                        } else {
                                            Text(app.name)
                                        }
                                    }
                                    .disabled(clipboardConfig.isAppIgnored(bundleId: app.bundleId))
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text("添加忽略应用")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .menuStyle(.borderlessButton)
                    }
                    
                    if clipboardConfig.ignoredApps.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.shield.fill")
                                .foregroundColor(SnapTheme.successGreen)
                            Text("未添加额外忽略应用（已内置保护主流密码管理器与系统隐私剪贴板类型）。")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .padding(12)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        VStack(spacing: 6) {
                            ForEach(clipboardConfig.ignoredApps) { app in
                                HStack(spacing: 10) {
                                    let icon = vm.getAppIcon(bundleId: app.bundleIdentifier)
                                    Image(nsImage: icon)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(width: 22, height: 22)
                                    
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.name)
                                            .font(.system(size: 13, weight: .medium))
                                        Text(app.bundleIdentifier)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Button(action: {
                                        withAnimation {
                                            clipboardConfig.removeIgnoredApp(bundleId: app.bundleIdentifier)
                                        }
                                    }) {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                            .foregroundColor(.secondary)
                                            .padding(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - Tab 5: 快捷键设置
    
    private var shortcutsTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("全局截屏唤醒快捷键")
                                    .font(.system(size: 14, weight: .semibold))
                                    .tracking(0.2)
                                Text("• 常驻监听中")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(SnapTheme.fclashRunningGreenText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                            }
                            Text("在任意前台软件、全屏桌面或游戏中按下此组合键，立即唤醒屏幕框选与智能窗口吸附。")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        KeycapBadge(key: vm.hotKeyDisplay, isHighlighted: true)
                    }
                    
                    Divider().opacity(0.4)
                    
                    HStack(spacing: 10) {
                        Button(action: {
                            if vm.isRecordingHotKey {
                                vm.stopRecordingHotKey()
                            } else {
                                vm.startRecordingHotKey()
                            }
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: vm.isRecordingHotKey ? "stop.circle.fill" : "record.circle")
                                Text(vm.isRecordingHotKey ? "正在监听键盘... (按 ESC 取消)" : "录制自定义快捷键")
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(vm.isRecordingHotKey ? Color.red : SnapTheme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        
                        ForEach(HotKeyManager.popularPresets) { preset in
                            let isCurrent = (vm.hotKeyDisplay == preset.display)
                            Button(action: {
                                vm.applyPresetHotKey(preset)
                            }) {
                                Text(preset.display)
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isCurrent ? SnapTheme.accent.opacity(0.15) : SnapTheme.fclashInnerBg)
                                    .foregroundColor(isCurrent ? SnapTheme.accent : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            
            // 剪贴板历史唤醒快捷键卡片
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text("剪贴板历史唤醒快捷键")
                                    .font(.system(size: 14, weight: .semibold))
                                    .tracking(0.2)
                                Text(clipboardConfig.isEnabled ? "• 已启用" : "• 已关闭")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(clipboardConfig.isEnabled ? SnapTheme.fclashRunningGreenText : .white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(clipboardConfig.isEnabled ? SnapTheme.fclashRunningGreenBg : SnapTheme.warningAmber))
                            }
                            Text("一键呼出 Maccy 风格剪贴板历史浮窗，支持实时模糊搜索、置顶、自动粘贴及图片 OCR/翻译联动。")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        KeycapBadge(key: vm.clipboardHotKeyDisplay, isHighlighted: true)
                    }
                    
                    Divider().opacity(0.4)
                    
                    HStack(spacing: 10) {
                        Button(action: {
                            if vm.isRecordingClipboardHotKey {
                                vm.stopRecordingClipboardHotKey()
                            } else {
                                vm.startRecordingClipboardHotKey()
                            }
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: vm.isRecordingClipboardHotKey ? "stop.circle.fill" : "record.circle")
                                Text(vm.isRecordingClipboardHotKey ? "正在监听键盘... (按 ESC 取消)" : "录制剪贴板快捷键")
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(vm.isRecordingClipboardHotKey ? Color.red : SnapTheme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        
                        ForEach(HotKeyManager.clipboardPresets) { preset in
                            let isCurrent = (vm.clipboardHotKeyDisplay == preset.display)
                            Button(action: {
                                vm.applyPresetClipboardHotKey(preset)
                            }) {
                                Text(preset.display)
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isCurrent ? SnapTheme.accent.opacity(0.15) : SnapTheme.fclashInnerBg)
                                    .foregroundColor(isCurrent ? SnapTheme.accent : .primary)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("截屏选区状态下的单键指令")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(0.2)
                        .padding(.bottom, 2)
                    
                    shortcutRow(title: "复制当前选区图片并退出", desc: "框选或标注完毕后直接敲击回车，将高清截图写入剪贴板", key: "↩ Return", isFeatured: true)
                    Divider().opacity(0.35)
                    shortcutRow(title: "保存当前选区图片到本地", desc: "悬停「复制」按钮点击「保存」或按 S / ⌘S，将高清截图（含标注）保存为 PNG / JPEG", key: "S / ⌘S")
                    Divider().opacity(0.35)
                    shortcutRow(title: "开启 / 关闭截图轻量标注", desc: "默认矩形框(5)，支持画笔(1)、荧光笔(2)、箭头(3)、直线(4) 及 ⌘Z 撤销", key: "D")
                    Divider().opacity(0.35)
                    shortcutRow(title: "智能吸附当前悬停窗口", desc: "移动鼠标悬停在任意窗口上，单击或按空格一键选中整窗", key: "Space / 单击")
                    Divider().opacity(0.35)
                    shortcutRow(title: "离线提取文字 (Vision OCR)", desc: "按 O 执行默认提取模式；按 ⇧O（或悬停按钮）切换「直接复制」与「展开浮窗」", key: "O / ⇧O")
                    Divider().opacity(0.35)
                    shortcutRow(title: "屏幕就地翻译 / 悬浮翻译", desc: "默认翻译外文为简体中文，中英混杂自动保留中文", key: "T")
                    Divider().opacity(0.35)
                    shortcutRow(title: "多模态视觉提问 (问问 AI)", desc: "基于选区画面（含标注圈注）向当前激活的云端大模型流式提问", key: "A")
                    Divider().opacity(0.35)
                    shortcutRow(title: "取消截屏并恢复桌面", desc: "按 ESC 或鼠标右键随时退出截屏状态", key: "⎋ ESC")
                }
            }
            
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("剪贴板面板键盘指令")
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(0.2)
                        .padding(.bottom, 2)
                    
                    shortcutRow(title: "粘贴选中条目 / 纯文本粘贴 / 仅复制", desc: "回车自动粘贴，按住 Shift 去格式纯文本粘贴，按住 Option 仅写回剪贴板", key: "↵ / ⇧↵ / ⌥↵", isFeatured: true)
                    Divider().opacity(0.35)
                    shortcutRow(title: "数字快捷键直达前 9 条", desc: "无需移动光标，直接选定并粘贴第 1 至第 9 条历史记录", key: "⇧⌘1 ~ ⇧⌘9")
                    Divider().opacity(0.35)
                    shortcutRow(title: "展开 / 折叠右侧详情预览", desc: "查看全文/原图并一键触发 OCR、翻译与问 AI", key: "Tab")
                    Divider().opacity(0.35)
                    shortcutRow(title: "置顶 / 删除当前选中条目", desc: "置顶条目永驻顶部且受清除保护", key: "⌥P / ⌥⌫")
                    Divider().opacity(0.35)
                    shortcutRow(title: "清除未置顶历史", desc: "一键清空普通历史记录，保留已置顶条目", key: "⌥⇧⌘⌫")
                }
            }
        }
    }
    
    private func shortcutRow(title: String, desc: String, key: String, isFeatured: Bool = false) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .tracking(0.15)
                    if isFeatured {
                        Text("高频")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(SnapTheme.accent.opacity(0.12))
                            .clipShape(Capsule())
                    }
                }
                Text(desc)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundColor(.secondary)
            }
            Spacer()
            KeycapBadge(key: key, isHighlighted: isFeatured)
        }
        .padding(.vertical, 3)
    }
    
    // MARK: - Tab 6: 工具与系统权限管理
    
    private var aboutTabContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 顶部一键重置旧版权限卡片
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(SnapTheme.accent.opacity(0.12))
                            .frame(width: 40, height: 40)
                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text("旧版本权限残留自动修复")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Text("如果您曾安装过旧版本导致系统设置中开关已开但权限未生效，点击右侧按钮即可自动移除旧记录，无需手动删除。")
                            .font(.system(size: 12, weight: .regular))
                            .tracking(0.15)
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    Button(action: {
                        vm.resetStalePermissions()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise")
                            Text("一键清除旧授权记录")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(SnapTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            
            permissionRowCard(
                title: "屏幕录制权限 (Screen Recording)",
                desc: "用于捕获屏幕选区进行本地 Vision ANE 文字识别与屏幕翻译。可将左侧蓝色图标直接拖入系统设置列表中。",
                buttonTitle: "去授权屏幕录制",
                iconName: "viewfinder",
                isTrusted: vm.hasPermission,
                onAuthorize: { vm.openPermissionHUD() },
                onResetAndAuthorize: {
                    CaptureManager.resetAndRequestScreenCaptureAccess()
                    PermissionDragHUDPanel.shared.show(for: .screenRecording)
                }
            )
            
            permissionRowCard(
                title: "辅助功能权限 (Accessibility)",
                desc: "用于全局鼠标划词感知与快捷胶囊弹出（100% 只读无感提取，绝不污染系统剪贴板）。可将左侧图标直接拖入系统设置。",
                buttonTitle: "去授权辅助功能",
                iconName: "hand.tap.fill",
                isTrusted: vm.isAccessibilityTrusted,
                onAuthorize: { vm.openAccessibilityPermissionHUD() },
                onResetAndAuthorize: {
                    AccessibilityManager.resetAndRequestAccessibilityAccess()
                    PermissionDragHUDPanel.shared.show(for: .accessibility)
                }
            )
            
            FClashBentoCard(cornerRadius: 18, padding: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("欢迎与拖拽授权向导")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Text("如果在 macOS 系统设置列表中找不到 简映，可呼出独立拖拽授权向导或屏幕底部拖拽浮窗。")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: {
                        OnboardingPermissionPanel.shared.show()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "macwindow.on.rectangle")
                            Text("打开完整权限向导")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(SnapTheme.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(SnapTheme.fclashInnerBg)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            
            diagnosticLogCard
        }
    }
    
    private var diagnosticLogCard: some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(diagnosticLogger.isEnabled ? SnapTheme.accent.opacity(0.14) : SnapTheme.fclashInnerBg)
                            .frame(width: 40, height: 40)
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(diagnosticLogger.isEnabled ? SnapTheme.accent : .secondary)
                    }
                    
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("本地错误诊断日志")
                                .font(.system(size: 14, weight: .semibold))
                                .tracking(0.2)
                            Text(diagnosticLogger.isEnabled ? "记录中 · \(diagnosticLogger.logSizeDescription)" : "默认关闭")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(diagnosticLogger.isEnabled ? SnapTheme.accent : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(diagnosticLogger.isEnabled ? SnapTheme.accent.opacity(0.12) : SnapTheme.fclashInnerBg)
                                )
                        }
                        Text("开启后可以向开发者提供错误日志信息（默认关闭，不产生磁盘写入；仅记录快捷键、截屏状态与异常堆栈，绝不记录剪贴板、OCR 文本或 API 密钥，上限 512 KB 自动轮转）。")
                            .font(.system(size: 12, weight: .regular))
                            .tracking(0.15)
                            .lineSpacing(3)
                            .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                    
                    FClashSwitch(isOn: $diagnosticLogger.isEnabled)
                }
                
                if diagnosticLogger.isEnabled || diagnosticLogger.hasExistingLogFile {
                    Divider()
                        .opacity(0.45)
                    
                    HStack(spacing: 10) {
                        Button(action: {
                            diagnosticLogger.openLogDirectory()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "folder")
                                Text("打开日志目录")
                            }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        
                        Button(action: {
                            diagnosticLogger.openSystemCrashReportsDirectory()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "exclamationmark.bubble")
                                Text("查看系统崩溃报告")
                            }
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(.primary.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.fclashInnerBg)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        
                        Spacer()
                        
                        if diagnosticLogger.hasExistingLogFile {
                            Button(action: {
                                diagnosticLogger.clearLogs()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "trash")
                                    Text("清空日志 (\(diagnosticLogger.logSizeDescription))")
                                }
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(SnapTheme.fclashInnerBg)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
    
    private func permissionRowCard(
        title: String,
        desc: String,
        buttonTitle: String,
        iconName: String,
        isTrusted: Bool,
        onAuthorize: @escaping () -> Void,
        onResetAndAuthorize: @escaping () -> Void
    ) -> some View {
        FClashBentoCard(cornerRadius: 18, padding: 18) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(SnapTheme.accent)
                        .frame(width: 52, height: 52)
                        .shadow(color: SnapTheme.accent.opacity(0.22), radius: 6, x: 0, y: 3)
                    
                    Image(systemName: iconName)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                }
                .onDrag {
                    NSItemProvider(object: Bundle.main.bundleURL as NSURL)
                }
                .help("按住此图标，直接拖拽到 macOS 系统设置列表中")
                
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Spacer()
                        HStack(spacing: 4) {
                            Circle()
                                .fill(isTrusted ? SnapTheme.fclashRunningGreenText : Color.white)
                                .frame(width: 5.5, height: 5.5)
                            Text(isTrusted ? "已生效" : "未生效")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(isTrusted ? SnapTheme.fclashRunningGreenText : .white)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(isTrusted ? SnapTheme.fclashRunningGreenBg : SnapTheme.warningAmber))
                    }
                    
                    Text(desc)
                        .font(.system(size: 12, weight: .regular))
                        .tracking(0.15)
                        .lineSpacing(3.5)
                        .foregroundColor(.secondary)
                    
                    HStack(spacing: 10) {
                        Button(action: onAuthorize) {
                            HStack(spacing: 4) {
                                Image(systemName: "gearshape.fill")
                                Text(buttonTitle)
                            }
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.accent)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        
                        Button(action: onResetAndAuthorize) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.counterclockwise")
                                Text("清理旧记录并重授")
                            }
                            .font(.system(size: 12, weight: .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SnapTheme.fclashInnerBg)
                            .foregroundColor(.primary.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        
                        Button(action: {
                            vm.refreshPermissions()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                Text("刷新状态")
                            }
                            .font(.system(size: 12, weight: .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(SnapTheme.fclashInnerBg)
                            .foregroundColor(.secondary)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
    
    // MARK: - 可交互子卡片组件
    
    private func providerCard(preset: AIConfig.Preset) -> some View {
        let isSelectedForEditing = (config.selectedEditingProviderId == preset.id)
        let isActive = (config.activeProviderId == preset.id)
        let isHovered = (vm.hoveredPresetId == preset.id)
        
        return Button(action: {
            withAnimation(.easeInOut(duration: 0.15)) {
                config.selectEditingProvider(id: preset.id)
            }
        }) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isActive ? SnapTheme.accent.opacity(0.18) : SnapTheme.fclashCardBg)
                            .frame(width: 26, height: 26)
                        Image(systemName: preset.icon)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(isActive ? SnapTheme.accent : .primary)
                    }
                    
                    Spacer()
                    
                    if isActive {
                        Text("• 使用中")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(SnapTheme.fclashRunningGreenText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                    } else if let tag = preset.tag {
                        Text(tag)
                            .font(.system(size: 9.5, weight: .regular))
                            .foregroundColor(isSelectedForEditing ? SnapTheme.accent : .secondary)
                            .lineLimit(1)
                    }
                    
                    if preset.isCustom {
                        Button(action: {
                            withAnimation {
                                config.deleteCustomPreset(id: preset.id)
                            }
                        }) {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                HStack(spacing: 4) {
                    Text(preset.name)
                        .font(.system(size: 13, weight: .medium))
                        .tracking(0.15)
                        .foregroundColor(.primary)
                    if isSelectedForEditing && !isActive {
                        Text("(编辑中)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                    }
                }
                
                Text(preset.desc)
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelectedForEditing ? SnapTheme.accent.opacity(0.08) : SnapTheme.fclashInnerBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(
                        isActive ? SnapTheme.successGreen : (isSelectedForEditing ? SnapTheme.accent : (isHovered ? SnapTheme.accent.opacity(0.4) : Color.clear)),
                        lineWidth: 1.4
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { h in
            vm.hoveredPresetId = h ? preset.id : nil
        }
    }
    
    private func translationStyleCard(style: TranslationPresentationStyle) -> some View {
        let isSelected = (config.translationStyle == style)
        
        return Button(action: {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.8)) {
                config.translationStyle = style
            }
        }) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? SnapTheme.accent : SnapTheme.fclashCardBg)
                            .frame(width: 30, height: 30)
                        Image(systemName: style.icon)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(isSelected ? .white : .primary)
                    }
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundColor(isSelected ? SnapTheme.accent : .secondary.opacity(0.4))
                }
                
                Text(style.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .tracking(0.2)
                    .foregroundColor(.primary)
                
                Text(style.subtitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .tracking(0.15)
                    .lineSpacing(3)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? SnapTheme.accent.opacity(0.08) : SnapTheme.fclashInnerBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isSelected ? SnapTheme.accent : Color.clear, lineWidth: 1.4)
            )
        }
        .buttonStyle(.plain)
    }
}

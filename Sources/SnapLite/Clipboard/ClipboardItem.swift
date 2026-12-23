import Foundation
import AppKit

// MARK: - 剪贴板条目类型与数据模型

enum ClipboardItemKind: String, Codable, Sendable {
    case text
    case image
    case fileURL
}

struct ClipboardItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: ClipboardItemKind
    let contentHash: String
    
    /// 文本内容（`.text` 时为完整正文，`.fileURL` 时为文件名摘要）
    var text: String?
    /// 文件路径列表（`.fileURL` 时有效）
    var filePaths: [String]?
    /// 图片原图与缩略图文件名（存于 ClipboardStore/blobs/）
    var imageFileName: String?
    var thumbFileName: String?
    var imageWidth: Int?
    var imageHeight: Int?
    /// 可选富文本 RTF 文件名（用于正常粘贴保留格式、⇧↵ 去格式纯文本粘贴）
    var rtfFileName: String?
    /// 本地 Vision ANE 后台提取的图片文字索引（支持搜索历史截图内的文字）
    var ocrText: String?
    
    var sourceAppName: String?
    var sourceAppBundleId: String?
    var isPinned: Bool
    var createdAt: Date
    var lastUsedAt: Date
    var useCount: Int
    
    /// 单行紧凑显示标题（去除多行换行与冗余空白，配合 SwiftUI `.truncationMode(.middle)` 实现 Maccy 同款头尾可读省略）
    var singleLineDisplayTitle: String {
        switch kind {
        case .text:
            let raw = (text ?? "")
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // 折叠连续多空格
            let collapsed = raw.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
            if collapsed.isEmpty { return "(空白文本)" }
            if collapsed.count > 160 {
                let prefix = collapsed.prefix(80)
                let suffix = collapsed.suffix(60)
                return "\(prefix)…\(suffix)"
            }
            return collapsed
            
        case .image:
            if let ocr = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines), !ocr.isEmpty {
                let firstLine = ocr.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? ""
                if !firstLine.isEmpty {
                    return firstLine.count > 44 ? String(firstLine.prefix(44)) + "…" : firstLine
                }
            }
            if let w = imageWidth, let h = imageHeight {
                return "图片 \(w) × \(h)"
            }
            return "剪贴板图片"
            
        case .fileURL:
            if let paths = filePaths, !paths.isEmpty {
                let first = URL(fileURLWithPath: paths[0]).lastPathComponent
                if paths.count == 1 {
                    return first
                }
                return "\(first) 等 \(paths.count) 个文件"
            }
            return text ?? "文件"
        }
    }
    
    /// 简明类型与元信息副标题
    var metadataSummary: String {
        var parts: [String] = []
        switch kind {
        case .text:
            let count = (text ?? "").count
            parts.append("\(count) 字符")
            if rtfFileName != nil {
                parts.append("含格式")
            }
        case .image:
            if let w = imageWidth, let h = imageHeight {
                parts.append("\(w) × \(h) px")
            } else {
                parts.append("图片")
            }
        case .fileURL:
            let count = filePaths?.count ?? 1
            parts.append("\(count) 个文件")
        }
        if let app = sourceAppName, !app.isEmpty {
            parts.append(app)
        }
        return parts.joined(separator: " · ")
    }
    
    var relativeTimeString: String {
        let interval = max(0, Date().timeIntervalSince(lastUsedAt))
        if interval < 15 { return "刚刚" }
        if interval < 60 { return "\(Int(interval)) 秒前" }
        if interval < 3600 { return "\(Int(interval / 60)) 分钟前" }
        if interval < 86400 { return "\(Int(interval / 3600)) 小时前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df.string(from: lastUsedAt)
    }
}

// MARK: - 剪贴板弹出位置与菜单栏点击偏好

enum ClipboardPopupPosition: String, CaseIterable, Identifiable {
    case cursor = "cursor"
    case caret = "caret"
    case center = "center"
    case statusBar = "statusBar"
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .cursor: return "跟随鼠标指针"
        case .caret: return "输入光标优先"
        case .center: return "当前屏幕居中"
        case .statusBar: return "菜单栏图标下方"
        }
    }
    
    var subtitle: String {
        switch self {
        case .cursor: return "快捷键唤出时精准弹在当前鼠标所在屏幕与指针旁（推荐）"
        case .caret: return "优先贴近同屏文本输入光标，不可用或跨屏时回退鼠标位置"
        case .center: return "在当前鼠标所在显示器正中央展示"
        case .statusBar: return "固定从顶部菜单栏 简映 图标正下方展开"
        }
    }
    
    var icon: String {
        switch self {
        case .cursor: return "cursorarrow.click.2"
        case .caret: return "text.cursor"
        case .center: return "macwindow"
        case .statusBar: return "menubar.arrow.up.rectangle"
        }
    }
}

enum StatusBarClickBehavior: String, CaseIterable, Identifiable {
    case clipboardOnLeftClick = "clipboardOnLeftClick"
    case menuOnLeftClick = "menuOnLeftClick"
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .clipboardOnLeftClick: return "左键剪贴板 · 右键菜单"
        case .menuOnLeftClick: return "左键精简菜单"
        }
    }
    
    var subtitle: String {
        switch self {
        case .clipboardOnLeftClick: return "左键图标直接展开剪贴板历史，右键弹出截屏/设置等完整菜单（推荐）"
        case .menuOnLeftClick: return "左键图标弹出包含截屏 OCR 与剪贴板入口的精简菜单"
        }
    }
}

struct ClipboardIgnoredApp: Codable, Identifiable, Equatable {
    var id: String { bundleIdentifier }
    let bundleIdentifier: String
    let name: String
}

// MARK: - 剪贴板设置中心（持久化至 UserDefaults，与控制台独立板块双向绑定）

@MainActor
final class ClipboardConfig: ObservableObject {
    static let shared = ClipboardConfig()
    
    private let defaults = UserDefaults.standard
    
    private let kEnabled = "SnapLite_Clipboard_Enabled"
    private let kAutoPaste = "SnapLite_Clipboard_AutoPaste"
    private let kPopupPosition = "SnapLite_Clipboard_PopupPosition"
    private let kStatusBarBehavior = "SnapLite_Clipboard_StatusBarBehavior"
    private let kMaxHistoryCount = "SnapLite_Clipboard_MaxHistoryCount"
    private let kRecordImages = "SnapLite_Clipboard_RecordImages"
    private let kImageOCRIndex = "SnapLite_Clipboard_ImageOCRIndex"
    private let kShowPreviewPane = "SnapLite_Clipboard_ShowPreviewPane"
    private let kIgnoreSensitive = "SnapLite_Clipboard_IgnoreSensitive"
    private let kIgnoredApps = "SnapLite_Clipboard_IgnoredApps"
    private let kAutoClearOnMemoryLimit = "SnapLite_Clipboard_AutoClearOnMemoryLimit"
    private let kMaxMemoryLimitMB = "SnapLite_Clipboard_MaxMemoryLimitMB"
    private let kClearOnQuit = "SnapLite_Clipboard_ClearOnQuit"
    private let kClearOnQuitKeepPinned = "SnapLite_Clipboard_ClearOnQuitKeepPinned"
    
    /// 是否启用剪贴板历史管理（总开关）
    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: kEnabled) }
    }
    
    /// 选中历史条目后是否自动粘贴 (模拟 ⌘V，复刻 Maccy Auto-Paste)
    @Published var autoPaste: Bool {
        didSet { defaults.set(autoPaste, forKey: kAutoPaste) }
    }
    
    /// 快捷键唤醒剪贴板时的默认弹出位置
    @Published var popupPosition: ClipboardPopupPosition {
        didSet { defaults.set(popupPosition.rawValue, forKey: kPopupPosition) }
    }
    
    /// 点击菜单栏图标时的默认行为
    @Published var statusBarClickBehavior: StatusBarClickBehavior {
        didSet { defaults.set(statusBarClickBehavior.rawValue, forKey: kStatusBarBehavior) }
    }
    
    /// 未置顶历史的最大保存条数（50 / 100 / 200 / 500）
    @Published var maxHistoryCount: Int {
        didSet { defaults.set(maxHistoryCount, forKey: kMaxHistoryCount) }
    }
    
    /// 是否记录复制的图片/截图
    @Published var recordImages: Bool {
        didSet { defaults.set(recordImages, forKey: kRecordImages) }
    }
    
    /// 是否在后台静默使用本地 Vision ANE 为剪贴板图片建立可搜索文字索引
    @Published var enableImageOCRIndex: Bool {
        didSet { defaults.set(enableImageOCRIndex, forKey: kImageOCRIndex) }
    }
    
    /// 是否展开右侧预览侧边栏（对应 Maccy 右上角预览切换按钮，实时记忆）
    @Published var showPreviewPane: Bool {
        didSet { defaults.set(showPreviewPane, forKey: kShowPreviewPane) }
    }
    
    /// 是否自动忽略密码管理器及系统 Concealed / Transient 敏感内容
    @Published var ignoreSensitiveContent: Bool {
        didSet { defaults.set(ignoreSensitiveContent, forKey: kIgnoreSensitive) }
    }
    
    /// 用户自定义忽略的应用列表
    @Published var ignoredApps: [ClipboardIgnoredApp] {
        didSet {
            if let data = try? JSONEncoder().encode(ignoredApps) {
                defaults.set(data, forKey: kIgnoredApps)
            }
        }
    }
    
    /// 超过最大内存/空间阈值时是否自动清理剪贴板
    @Published var autoClearOnMemoryLimit: Bool {
        didSet { defaults.set(autoClearOnMemoryLimit, forKey: kAutoClearOnMemoryLimit) }
    }
    
    /// 自动清理最大阈值（单位：MB，默认 2048 MB = 2 GB，范围 32 MB ~ 32768 MB）
    @Published var maxMemoryLimitMB: Int {
        didSet {
            let clamped = min(max(maxMemoryLimitMB, 32), 32768)
            if clamped != maxMemoryLimitMB {
                maxMemoryLimitMB = clamped
                return
            }
            defaults.set(maxMemoryLimitMB, forKey: kMaxMemoryLimitMB)
        }
    }
    
    /// 退出软件时是否自动清理剪贴板
    @Published var clearOnQuit: Bool {
        didSet { defaults.set(clearOnQuit, forKey: kClearOnQuit) }
    }
    
    /// 退出软件自动清理时是否保留已置顶条目
    @Published var clearOnQuitKeepPinned: Bool {
        didSet { defaults.set(clearOnQuitKeepPinned, forKey: kClearOnQuitKeepPinned) }
    }
    
    var maxMemoryLimitBytes: UInt64 {
        UInt64(max(32, maxMemoryLimitMB)) * 1024 * 1024
    }
    
    var formattedMaxMemoryLimit: String {
        if maxMemoryLimitMB >= 1024 && maxMemoryLimitMB % 1024 == 0 {
            return "\(maxMemoryLimitMB / 1024) GB"
        } else if maxMemoryLimitMB >= 1024 {
            return String(format: "%.1f GB", Double(maxMemoryLimitMB) / 1024.0)
        }
        return "\(maxMemoryLimitMB) MB"
    }
    
    /// 对齐 Maccy 最新版内置的敏感剪贴板类型标记
    static let builtInSensitivePasteboardTypes: Set<String> = [
        "org.nspasteboard.TransientType",
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
        "com.typeit4me.clipping",
        "net.antelle.keeweb",
        "PasswordPboardType"
    ]
    
    /// 内置常见密码管理器 Bundle ID
    static let builtInPasswordManagerBundleIds: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx",
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "org.keepassxc.keepassxc",
        "in.sinew.Enpass-Desktop",
        "com.dashlane.Dashlane",
        "com.lastpass.LastPass",
        "com.nordpass.macos.NordPass"
    ]
    
    private init() {
        self.isEnabled = defaults.object(forKey: kEnabled) as? Bool ?? true
        self.autoPaste = defaults.object(forKey: kAutoPaste) as? Bool ?? true
        
        let rawPos = defaults.string(forKey: kPopupPosition) ?? ClipboardPopupPosition.cursor.rawValue
        self.popupPosition = ClipboardPopupPosition(rawValue: rawPos) ?? .cursor
        
        let rawSB = defaults.string(forKey: kStatusBarBehavior) ?? StatusBarClickBehavior.clipboardOnLeftClick.rawValue
        self.statusBarClickBehavior = StatusBarClickBehavior(rawValue: rawSB) ?? .clipboardOnLeftClick
        
        let savedMax = defaults.integer(forKey: kMaxHistoryCount)
        self.maxHistoryCount = savedMax > 0 ? savedMax : 200
        
        self.recordImages = defaults.object(forKey: kRecordImages) as? Bool ?? true
        self.enableImageOCRIndex = defaults.object(forKey: kImageOCRIndex) as? Bool ?? true
        self.showPreviewPane = defaults.object(forKey: kShowPreviewPane) as? Bool ?? false
        self.ignoreSensitiveContent = defaults.object(forKey: kIgnoreSensitive) as? Bool ?? true
        
        if let data = defaults.data(forKey: kIgnoredApps),
           let list = try? JSONDecoder().decode([ClipboardIgnoredApp].self, from: data) {
            self.ignoredApps = list
        } else {
            self.ignoredApps = []
        }
        
        self.autoClearOnMemoryLimit = defaults.object(forKey: kAutoClearOnMemoryLimit) as? Bool ?? true
        let savedLimitMB = defaults.integer(forKey: kMaxMemoryLimitMB)
        self.maxMemoryLimitMB = savedLimitMB >= 32 ? min(savedLimitMB, 32768) : 2048
        self.clearOnQuit = defaults.object(forKey: kClearOnQuit) as? Bool ?? true
        self.clearOnQuitKeepPinned = defaults.object(forKey: kClearOnQuitKeepPinned) as? Bool ?? true
    }
    
    func isAppIgnored(bundleId: String?) -> Bool {
        guard let bundleId = bundleId, !bundleId.isEmpty else { return false }
        if ignoreSensitiveContent {
            if Self.builtInPasswordManagerBundleIds.contains(where: { $0.caseInsensitiveCompare(bundleId) == .orderedSame }) {
                return true
            }
        }
        return ignoredApps.contains { $0.bundleIdentifier.caseInsensitiveCompare(bundleId) == .orderedSame }
    }
    
    func addIgnoredApp(bundleId: String, name: String) {
        let clean = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !ignoredApps.contains(where: { $0.bundleIdentifier.caseInsensitiveCompare(clean) == .orderedSame }) {
            ignoredApps.append(ClipboardIgnoredApp(bundleIdentifier: clean, name: name))
        }
    }
    
    func removeIgnoredApp(bundleId: String) {
        ignoredApps.removeAll { $0.bundleIdentifier.caseInsensitiveCompare(bundleId) == .orderedSame }
    }
}

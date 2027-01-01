import AppKit
import Darwin
import Foundation

// MARK: - 内置新建文件模板

public enum FinderBuiltinTemplate: String, Codable, CaseIterable, Identifiable, Sendable {
    case txt
    case md
    case json
    case docx
    case xlsx

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .txt: return "纯文本"
        case .md: return "Markdown"
        case .json: return "JSON"
        case .docx: return "Word 文档"
        case .xlsx: return "Excel 表格"
        }
    }

    public var symbolName: String {
        switch self {
        case .txt: return "doc.plaintext"
        case .md: return "doc.richtext"
        case .json: return "curlybraces"
        case .docx: return "doc.text"
        case .xlsx: return "tablecells"
        }
    }
}

public struct FinderCustomTemplate: Codable, Identifiable, Equatable, Sendable {
    public var id: String { fileName }
    public let displayName: String
    public let fileName: String
    public let fileExtension: String

    public init(displayName: String, fileName: String, fileExtension: String) {
        self.displayName = displayName
        self.fileName = fileName
        self.fileExtension = fileExtension
    }
}

// MARK: - 快捷打开应用 / 终端

public struct FinderQuickApp: Codable, Identifiable, Equatable, Sendable {
    public let id: String          // Bundle Identifier
    public var name: String
    public var path: String
    public var isTerminal: Bool
    public var pinned: Bool

    public init(id: String, name: String, path: String, isTerminal: Bool = false, pinned: Bool = true) {
        self.id = id
        self.name = name
        self.path = path
        self.isTerminal = isTerminal
        self.pinned = pinned
    }

    public init?(url: URL, isTerminal: Bool = false, pinned: Bool = false) {
        guard url.isFileURL,
              url.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: url),
              let identifier = bundle.bundleIdentifier else { return nil }
        self.id = identifier
        self.path = url.path
        let display = FileManager.default.displayName(atPath: url.path)
        self.name = display.lowercased().hasSuffix(".app") ? String(display.dropLast(4)) : display
        self.isTerminal = isTerminal
        self.pinned = pinned
    }

    public var resolvedURL: URL? {
        let original = URL(fileURLWithPath: path, isDirectory: true)
        if FileManager.default.fileExists(atPath: path),
           Bundle(url: original)?.bundleIdentifier == id {
            return original
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }

    public static let knownTerminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm"
    ]
}

// MARK: - 图片转换 / 压缩预设

public enum FinderImageConvertPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case toPNG
    case toJPEGHigh
    case compressJPEG
    case toHEIC
    case toAVIF
    case toPDF
    case customPanel

    public var id: String { rawValue }

    public var menuTitle: String {
        switch self {
        case .toPNG: return "转为 PNG（无损）"
        case .toJPEGHigh: return "转为 JPEG（高质量 90%）"
        case .compressJPEG: return "压缩体积（JPEG 72% 智能缩放）"
        case .toHEIC: return "转为 HEIC（高压缩）"
        case .toAVIF: return "转为 AVIF（极限体积）"
        case .toPDF: return "转为 PDF"
        case .customPanel: return "自定义格式与压缩…"
        }
    }

    public var symbolName: String {
        switch self {
        case .toPNG, .toJPEGHigh, .toHEIC, .toAVIF: return "photo"
        case .compressJPEG: return "arrow.down.right.and.arrow.up.left"
        case .toPDF: return "doc.richtext"
        case .customPanel: return "slider.horizontal.3"
        }
    }
}

// MARK: - 分享与打包模式

public enum FinderShareMode: String, Codable, Equatable, Sendable {
    case systemShare          // 文件直接系统共享，文件夹自动打包临时 ZIP 后系统共享
    case packZipAndReveal     // 同级打包 ZIP 并在访达选中（供小米互传/微信输入法/AirDrop 立即发送）
    case packZipAndShare      // 同级打包 ZIP 并直接唤起系统共享面板
}

// MARK: - 访达右键偏好配置

public struct FinderPreferences: Codable, Equatable, Sendable {
    public var enabled: Bool = true
    public var copyPath: Bool = true
    public var copyExtras: Bool = true
    public var newFile: Bool = true
    public var builtinTemplates: Set<FinderBuiltinTemplate> = Set(FinderBuiltinTemplate.allCases)
    public var customTemplates: [FinderCustomTemplate] = []
    public var quickOpen: Bool = true
    public var quickApps: [FinderQuickApp] = []
    public var toggleHiddenFiles: Bool = true
    public var showingHiddenFiles: Bool = false
    public var snapLiteAILinks: Bool = true
    public var imageConvert: Bool = true
    public var folderShare: Bool = true
    public var enableWeTypeBridge: Bool = true
    public var enableXiaomiShareBridge: Bool = true
    public var weTypeInstalled: Bool = false
    public var xiaomiShareInstalled: Bool = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, copyPath, copyExtras, newFile, builtinTemplates, customTemplates
        case quickOpen, quickApps, toggleHiddenFiles, showingHiddenFiles
        case snapLiteAILinks, imageConvert, folderShare
        case enableWeTypeBridge, enableXiaomiShareBridge, weTypeInstalled, xiaomiShareInstalled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        copyPath = try c.decodeIfPresent(Bool.self, forKey: .copyPath) ?? true
        copyExtras = try c.decodeIfPresent(Bool.self, forKey: .copyExtras) ?? true
        newFile = try c.decodeIfPresent(Bool.self, forKey: .newFile) ?? true
        builtinTemplates = try c.decodeIfPresent(Set<FinderBuiltinTemplate>.self, forKey: .builtinTemplates) ?? Set(FinderBuiltinTemplate.allCases)
        customTemplates = try c.decodeIfPresent([FinderCustomTemplate].self, forKey: .customTemplates) ?? []
        quickOpen = try c.decodeIfPresent(Bool.self, forKey: .quickOpen) ?? true
        quickApps = try c.decodeIfPresent([FinderQuickApp].self, forKey: .quickApps) ?? []
        toggleHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .toggleHiddenFiles) ?? true
        showingHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .showingHiddenFiles) ?? false
        snapLiteAILinks = try c.decodeIfPresent(Bool.self, forKey: .snapLiteAILinks) ?? true
        imageConvert = try c.decodeIfPresent(Bool.self, forKey: .imageConvert) ?? true
        folderShare = try c.decodeIfPresent(Bool.self, forKey: .folderShare) ?? true
        enableWeTypeBridge = try c.decodeIfPresent(Bool.self, forKey: .enableWeTypeBridge) ?? true
        enableXiaomiShareBridge = try c.decodeIfPresent(Bool.self, forKey: .enableXiaomiShareBridge) ?? true
        weTypeInstalled = try c.decodeIfPresent(Bool.self, forKey: .weTypeInstalled) ?? false
        xiaomiShareInstalled = try c.decodeIfPresent(Bool.self, forKey: .xiaomiShareInstalled) ?? false
    }

    public static func makeDefault() -> FinderPreferences {
        var prefs = FinderPreferences()
        let candidates: [(bundleID: String, isTerminal: Bool, pinned: Bool)] = [
            ("com.apple.Terminal", true, true),
            ("com.googlecode.iterm2", true, false),
            ("dev.warp.Warp-Stable", true, false),
            ("com.mitchellh.ghostty", true, false),
            ("com.microsoft.VSCode", false, true),
            ("com.trae.app", false, false),
            ("com.todesktop.230313mzl4w4u92", false, false), // Cursor
            ("com.google.antigravity", false, false)
        ]
        var detected: [FinderQuickApp] = []
        var pinnedCount = 0
        for item in candidates {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID),
               let app = FinderQuickApp(url: url, isTerminal: item.isTerminal, pinned: item.pinned && pinnedCount < 2) {
                if app.pinned { pinnedCount += 1 }
                detected.append(app)
            }
        }
        prefs.quickApps = detected
        prefs.showingHiddenFiles = currentSystemShowsHiddenFiles()
        return prefs
    }

    public static func currentSystemShowsHiddenFiles() -> Bool {
        if let finderDefaults = UserDefaults(suiteName: "com.apple.finder"),
           let raw = finderDefaults.object(forKey: "AppleShowAllFiles") {
            if let b = raw as? Bool { return b }
            if let s = raw as? String {
                let lower = s.lowercased()
                return lower == "true" || lower == "yes" || lower == "1"
            }
            if let n = raw as? NSNumber { return n.boolValue }
        }
        return false
    }
}

// MARK: - 访达当前选区模型

public struct FinderSelection: Codable, Equatable, Sendable {
    public let urls: [URL]
    public let isContainer: Bool

    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "avif",
        "tif", "tiff", "bmp", "gif", "icns"
    ]

    public static let textCodeExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "jsonl", "yaml", "yml", "toml", "xml", "plist",
        "csv", "tsv", "log", "ini", "conf", "cfg", "env",
        "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp",
        "py", "rb", "go", "rs", "java", "kt", "kts", "scala", "cs", "php",
        "js", "mjs", "cjs", "jsx", "ts", "tsx", "vue", "svelte",
        "html", "htm", "css", "scss", "less", "sql", "graphql",
        "sh", "zsh", "bash", "fish", "ps1", "bat", "dockerfile", "makefile", "gradle"
    ]

    public init?(items: [URL], target: URL?, isContainer: Bool) {
        let raw = (isContainer || items.isEmpty) ? [target].compactMap { $0 } : items
        guard !raw.isEmpty, raw.allSatisfy(\.isFileURL) else { return nil }
        var seen = Set<String>()
        var dedup: [URL] = []
        dedup.reserveCapacity(raw.count)
        for url in raw {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                dedup.append(url)
            }
        }
        guard !dedup.isEmpty else { return nil }
        self.urls = dedup
        self.isContainer = isContainer
    }

    public func resolved(liveItems: [URL]) -> FinderSelection {
        guard !isContainer,
              let refreshed = FinderSelection(items: liveItems, target: nil, isContainer: false) else {
            return self
        }
        return refreshed
    }

    public func menuSignature(menuKind: Int) -> String {
        let normalized = urls.map { $0.standardizedFileURL.path }.sorted().joined(separator: "\0")
        return "\(menuKind)|\(isContainer ? 1 : 0)|\(normalized)"
    }

    public var copiedPaths: String {
        urls.map(\.path).joined(separator: "\n")
    }

    public var copiedNames: String {
        urls.map(\.lastPathComponent).joined(separator: "\n")
    }

    public var copiedMarkdownLinks: String {
        urls.map { url in
            let name = url.lastPathComponent
            let escapedURL = url.absoluteString
            return "[\(name)](\(escapedURL))"
        }.joined(separator: "\n")
    }

    private static let knownPackageExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "kext", "plugin", "pkg", "mpkg", "xpc",
        "rtfd", "pages", "key", "numbers", "xcodeproj", "xcworkspace", "playground",
        "photoslibrary", "fcpbundle", "imovielibrary", "logicx", "band", "sketch"
    ]

    /// 高速目录判断：优先使用单次 POSIX `lstat`（不触发 LaunchServices），仅对真正的目录才检查是否为包目录
    public static func isDirectoryNotPackage(_ url: URL) -> Bool {
        var st = stat()
        let path = url.path
        guard !path.isEmpty, lstat(path, &st) == 0 else {
            return url.hasDirectoryPath
        }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        guard isDir else { return false }

        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty {
            if knownPackageExtensions.contains(ext) {
                return false
            }
            if let isPkg = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage {
                return !isPkg
            }
        }
        return true
    }

    /// 单次扫描汇总选区属性，避免右键构菜单时对同一批 URL 重复执行多次文件系统 stat
    public struct MenuAnalysis: Sendable {
        public let imageCount: Int
        public let hasTextOrCodeSingleFile: Bool
        public let containsFolder: Bool
        public let hasCreationDirectory: Bool
        public let isOnExternalVolume: Bool
    }

    public func analyzeForMenu() -> MenuAnalysis {
        let onExternal = urls.contains { $0.standardizedFileURL.path.hasPrefix("/Volumes/") }
        if isContainer {
            return MenuAnalysis(
                imageCount: 0,
                hasTextOrCodeSingleFile: false,
                containsFolder: true,
                hasCreationDirectory: !urls.isEmpty,
                isOnExternalVolume: onExternal
            )
        }

        var imgCount = 0
        var hasFolder = false
        var dirCache: [Int: Bool] = [:]
        dirCache.reserveCapacity(min(urls.count, 16))

        func isDirAt(_ index: Int) -> Bool {
            if let cached = dirCache[index] { return cached }
            let val = Self.isDirectoryNotPackage(urls[index])
            dirCache[index] = val
            return val
        }

        // 先按扩展名过滤图片，只有扩展名命中才做 lstat，非图片文件零额外开销
        for (idx, url) in urls.enumerated() {
            let ext = url.pathExtension.lowercased()
            if !ext.isEmpty, Self.imageExtensions.contains(ext) {
                if !isDirAt(idx) {
                    imgCount += 1
                }
            } else if !hasFolder {
                if isDirAt(idx) {
                    hasFolder = true
                }
            }
        }

        let hasText: Bool = {
            guard imgCount == 0, urls.count == 1, let first = urls.first else { return false }
            let ext = first.pathExtension.lowercased()
            let lowerName = first.lastPathComponent.lowercased()
            let matchesName = Self.textCodeExtensions.contains(ext) ||
                ["makefile", "dockerfile", "podfile", "gemfile", "readme", "license", ".gitignore", ".zshrc", ".bashrc"].contains(lowerName)
            guard matchesName else { return false }
            return !isDirAt(0)
        }()

        return MenuAnalysis(
            imageCount: imgCount,
            hasTextOrCodeSingleFile: hasText,
            containsFolder: hasFolder,
            hasCreationDirectory: !urls.isEmpty,
            isOnExternalVolume: onExternal
        )
    }

    public var creationDirectory: URL? {
        guard let first = urls.first else { return nil }
        if isContainer { return first }
        if urls.count == 1, Self.isDirectoryNotPackage(first) {
            return first
        }
        let parent = first.deletingLastPathComponent()
        let sameParent = urls.allSatisfy {
            $0.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL
        }
        return sameParent ? parent : first.deletingLastPathComponent()
    }

    public var targetFolderForTerminal: URL? {
        guard let first = urls.first else { return nil }
        if isContainer || Self.isDirectoryNotPackage(first) {
            return first
        }
        return first.deletingLastPathComponent()
    }

    public var imageURLs: [URL] {
        guard !isContainer else { return [] }
        return urls.filter { url in
            let ext = url.pathExtension.lowercased()
            guard !ext.isEmpty, Self.imageExtensions.contains(ext) else { return false }
            return !Self.isDirectoryNotPackage(url)
        }
    }

    public var firstTextOrCodeURL: URL? {
        guard !isContainer, urls.count == 1, let first = urls.first else { return nil }
        let ext = first.pathExtension.lowercased()
        let lowerName = first.lastPathComponent.lowercased()
        let matches = Self.textCodeExtensions.contains(ext) ||
            ["makefile", "dockerfile", "podfile", "gemfile", "readme", "license", ".gitignore", ".zshrc", ".bashrc"].contains(lowerName)
        guard matches, !Self.isDirectoryNotPackage(first) else { return nil }
        return first
    }

    public var containsFolder: Bool {
        guard !isContainer else { return true }
        return urls.contains { Self.isDirectoryNotPackage($0) }
    }

    public var isOnExternalVolume: Bool {
        urls.contains { $0.standardizedFileURL.path.hasPrefix("/Volumes/") }
    }
}

// MARK: - 跨进程命令与动作

public enum FinderCommand: Codable, Equatable, Sendable {
    case createBuiltin(FinderBuiltinTemplate)
    case createCustomTemplate(String)
    case openTemplatesFolder
    case openWithApp(String)
    case openInTerminal(String)
    case chooseApplication
    case toggleHiddenFiles
    case snapLiteOCR
    case snapLiteTranslateImage
    case snapLiteAskAIImage
    case snapLiteAskAIText
    case convertImage(FinderImageConvertPreset)
    case share(FinderShareMode)
    case sendToWeType
    case sendToXiaomiShare
    case openSettings
}

public enum FinderMenuAction: Equatable, Sendable {
    case copyPaths
    case copyNames
    case copyMarkdownLinks
    case perform(FinderCommand)
}

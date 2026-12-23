import CryptoKit
import Foundation
import SwiftUI

enum TranslationPresentationStyle: String, CaseIterable, Identifiable {
    case inPlace = "inPlace"       // 屏幕原位直接呈现
    case hudWindow = "hudWindow"   // 独立悬浮窗呈现
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .inPlace:
            return "屏幕原位直接呈现"
        case .hudWindow:
            return "独立悬浮窗呈现"
        }
    }
    
    var subtitle: String {
        switch self {
        case .inPlace:
            return "在原截图区域就地覆盖译文（极致沉浸，推荐）"
        case .hudWindow:
            return "弹出独立毛玻璃卡片，支持长文排版、语音朗读与追问"
        }
    }
    
    var icon: String {
        switch self {
        case .inPlace:
            return "rectangle.on.rectangle.angled"
        case .hudWindow:
            return "macwindow"
        }
    }
}

enum OCRDefaultAction: String, CaseIterable, Identifiable {
    case expandWindow = "expandWindow"   // 提取文字并展开浮窗（默认）
    case copyDirectly = "copyDirectly"   // 直接提取并复制文本，不展开浮窗
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .expandWindow: return "提取并展开浮窗"
        case .copyDirectly: return "直接提取并复制文本"
        }
    }
    
    var subtitle: String {
        switch self {
        case .expandWindow: return "识别后弹出浮窗查看、编辑或二次 AI 结构化提取（悬停按钮可随时直接复制）"
        case .copyDirectly: return "静默离线识别并直接写入剪贴板，选区旁轻提示后退场（悬停按钮可随时展开浮窗）"
        }
    }
    
    var icon: String {
        switch self {
        case .expandWindow: return "macwindow"
        case .copyDirectly: return "doc.on.doc"
        }
    }
}

// MARK: - 问 AI 快捷常用语数据模型

struct AIQuickPrompt: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var prompt: String
    
    init(id: UUID = UUID(), title: String, prompt: String) {
        self.id = id
        self.title = title
        self.prompt = prompt
    }
    
    static let defaultImagePrompts: [AIQuickPrompt] = [
        AIQuickPrompt(title: "💡 解释画面核心内容", prompt: "请分析并概括这张截图中的核心内容与关键信息。"),
        AIQuickPrompt(title: "🐞 诊断代码或报错", prompt: "请检查图中的代码或报错信息，指出原因并给出具体的修复建议。"),
        AIQuickPrompt(title: "📊 提取为结构化数据", prompt: "请将图片中的信息或表格梳理并提取为清晰的 Markdown 格式。")
    ]
    
    static let defaultTextPrompts: [AIQuickPrompt] = [
        AIQuickPrompt(title: "💡 解释核心含义", prompt: "请用清晰易懂的语言解释这段选中文本的核心含义、背景与关键点。"),
        AIQuickPrompt(title: "📝 总结与提炼要点", prompt: "请总结并提炼这段选中文本的核心要点。"),
        AIQuickPrompt(title: "✨ 润色与优化表达", prompt: "请帮我润色这段文字，使其表达更加自然、准确、流畅。")
    ]
}

// MARK: - 划词过滤应用数据模型

struct ExcludedApp: Codable, Identifiable, Equatable {
    var id: String { bundleIdentifier }
    let bundleIdentifier: String
    let name: String
}

// MARK: - 本地 AES-256-GCM 加密密钥存储层（0700/0600 仅当前用户可读，彻底避免 Ad-hoc 签名触发 macOS 钥匙串密码弹窗）

private enum LocalEncryptedSecretStore {
    private static let secretsDirName = "Secrets"
    private static let keyFileName = ".vault.key"
    private static let dataFileName = "provider_api_keys.enc"
    
    private static func secretsDirectoryURL() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupport
            .appendingPathComponent("SnapLite", isDirectory: true)
            .appendingPathComponent(secretsDirName, isDirectory: true)
    }
    
    private static func ensureSecureDirectory() -> URL? {
        guard let dir = secretsDirectoryURL() else { return nil }
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path) {
            do {
                try fm.createDirectory(
                    at: dir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                return nil
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(resourceValues)
        return dir
    }
    
    private static func writePrivateFile(_ data: Data, to destinationURL: URL, in directory: URL) -> Bool {
        let fm = FileManager.default
        let tempURL = directory.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        guard fm.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            return false
        }
        
        do {
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destinationURL)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
            return true
        } catch {
            try? fm.removeItem(at: tempURL)
            return false
        }
    }
    
    private static func loadOrCreateSymmetricKey(in directory: URL) -> SymmetricKey? {
        let keyURL = directory.appendingPathComponent(keyFileName, isDirectory: false)
        if let existingData = try? Data(contentsOf: keyURL), existingData.count == 32 {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            return SymmetricKey(data: existingData)
        }
        let newKey = SymmetricKey(size: .bits256)
        let rawKeyData = newKey.withUnsafeBytes { Data($0) }
        guard writePrivateFile(rawKeyData, to: keyURL, in: directory) else {
            return nil
        }
        return newKey
    }
    
    private static func loadExistingSymmetricKey(in directory: URL) -> SymmetricKey? {
        let keyURL = directory.appendingPathComponent(keyFileName, isDirectory: false)
        guard let existingData = try? Data(contentsOf: keyURL), existingData.count == 32 else {
            return nil
        }
        return SymmetricKey(data: existingData)
    }
    
    static func loadApiKeys() -> [String: String] {
        guard let dir = secretsDirectoryURL() else { return [:] }
        let dataURL = dir.appendingPathComponent(dataFileName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: dataURL.path),
              let key = loadExistingSymmetricKey(in: dir),
              let encryptedData = try? Data(contentsOf: dataURL),
              let sealedBox = try? AES.GCM.SealedBox(combined: encryptedData),
              let plaintext = try? AES.GCM.open(sealedBox, using: key),
              let dict = try? JSONDecoder().decode([String: String].self, from: plaintext) else {
            return [:]
        }
        return dict
    }
    
    @discardableResult
    static func saveApiKeys(_ keys: [String: String]) -> Bool {
        let filtered = keys.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let dir = ensureSecureDirectory() else { return false }
        let dataURL = dir.appendingPathComponent(dataFileName, isDirectory: false)
        
        if filtered.isEmpty {
            if FileManager.default.fileExists(atPath: dataURL.path) {
                try? FileManager.default.removeItem(at: dataURL)
            }
            return true
        }
        
        guard let key = loadOrCreateSymmetricKey(in: dir),
              let plaintext = try? JSONEncoder().encode(filtered),
              let sealedBox = try? AES.GCM.seal(plaintext, using: key),
              let combined = sealedBox.combined else {
            return false
        }
        return writePrivateFile(combined, to: dataURL, in: dir)
    }
}

// MARK: - 服务商独立参数模型 (每个 AI 服务商独立保存自己的 API Key、Base URL 与 Model)

struct ProviderSettings: Codable, Equatable {
    var apiKey: String = ""
    var baseURL: String = ""
    var model: String = ""
}

final class AIConfig: ObservableObject {
    static let shared = AIConfig()
    
    private let defaults = UserDefaults.standard
    
    // 持久化 Key
    private let keyActiveProviderId = "SnapLite_ActiveProviderId"
    private let keySelectedEditingProviderId = "SnapLite_SelectedEditingProviderId"
    private let keyProviderSettingsDict = "SnapLite_ProviderSettingsDict_v4"
    private let keyCustomPresets = "SnapLite_CustomPresets"
    private let keyTranslationStyle = "SnapLite_TranslationStyle"
    private let keyOCRDefaultAction = "SnapLite_OCRDefaultAction"
    private let keyImageQuickPrompts = "SnapLite_ImageQuickPrompts_v1"
    private let keyTextQuickPrompts = "SnapLite_TextQuickPrompts_v1"
    private let keyQuickSelectionEnabled = "SnapLite_QuickSelectionEnabled"
    private let keyQuickSelectionMultiClickEnabled = "SnapLite_QuickSelectionMultiClickEnabled"
    private let keyExcludedApps = "SnapLite_ExcludedApps"
    
    // 遗留 Key (用于版本平滑迁移)
    private let keyLegacyApiKey = "SnapLite_APIKey"
    private let keyLegacyBaseURL = "SnapLite_BaseURL"
    private let keyLegacyModel = "SnapLite_Model"
    
    /// 当前生效并「使用中」的 AI 服务商 ID (问 AI 和翻译均由此服务商执行)
    @Published var activeProviderId: String {
        didSet {
            defaults.set(activeProviderId, forKey: keyActiveProviderId)
        }
    }
    
    /// 当前在设置面板中被选定用于「查看/编辑参数」的 AI 服务商 ID
    @Published var selectedEditingProviderId: String {
        didSet {
            defaults.set(selectedEditingProviderId, forKey: keySelectedEditingProviderId)
        }
    }
    
    /// 所有服务商的独立配置字典 [ProviderID: ProviderSettings]
    /// 内存中保留完整字段以供 UI 绑定；落盘时 API Key 仅通过本地 AES-256-GCM 加密落盘，UserDefaults 内置空脱敏
    @Published var providerSettings: [String: ProviderSettings] {
        didSet {
            Self.persistProviderSettings(providerSettings, to: defaults, defaultsKey: keyProviderSettingsDict)
        }
    }
    
    private static func persistProviderSettings(
        _ dict: [String: ProviderSettings],
        to defaults: UserDefaults,
        defaultsKey: String
    ) {
        let keyMap = dict.mapValues { $0.apiKey }
        let savedToVault = LocalEncryptedSecretStore.saveApiKeys(keyMap)
        if savedToVault {
            let redacted = dict.mapValues { item in
                ProviderSettings(apiKey: "", baseURL: item.baseURL, model: item.model)
            }
            if let data = try? JSONEncoder().encode(redacted) {
                defaults.set(data, forKey: defaultsKey)
            }
        } else if let data = try? JSONEncoder().encode(dict) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
    
    @Published var customPresets: [Preset] {
        didSet {
            if let data = try? JSONEncoder().encode(customPresets) {
                defaults.set(data, forKey: keyCustomPresets)
            }
        }
    }
    
    @Published var translationStyle: TranslationPresentationStyle {
        didSet {
            defaults.set(translationStyle.rawValue, forKey: keyTranslationStyle)
        }
    }
    
    @Published var ocrDefaultAction: OCRDefaultAction {
        didSet {
            defaults.set(ocrDefaultAction.rawValue, forKey: keyOCRDefaultAction)
        }
    }
    
    @Published var imageQuickPrompts: [AIQuickPrompt] {
        didSet {
            if let data = try? JSONEncoder().encode(imageQuickPrompts) {
                defaults.set(data, forKey: keyImageQuickPrompts)
            }
        }
    }
    
    @Published var textQuickPrompts: [AIQuickPrompt] {
        didSet {
            if let data = try? JSONEncoder().encode(textQuickPrompts) {
                defaults.set(data, forKey: keyTextQuickPrompts)
            }
        }
    }
    
    @Published var isQuickSelectionEnabled: Bool {
        didSet {
            defaults.set(isQuickSelectionEnabled, forKey: keyQuickSelectionEnabled)
        }
    }
    
    @Published var isQuickSelectionMultiClickEnabled: Bool {
        didSet {
            defaults.set(isQuickSelectionMultiClickEnabled, forKey: keyQuickSelectionMultiClickEnabled)
        }
    }
    
    @Published var excludedApps: [ExcludedApp] {
        didSet {
            if let data = try? JSONEncoder().encode(excludedApps) {
                defaults.set(data, forKey: keyExcludedApps)
            }
        }
    }
    
    private init() {
        let savedActive = defaults.string(forKey: keyActiveProviderId) ?? "mimo"
        self.activeProviderId = savedActive
        self.selectedEditingProviderId = defaults.string(forKey: keySelectedEditingProviderId) ?? savedActive
        
        let rawStyle = defaults.string(forKey: keyTranslationStyle) ?? TranslationPresentationStyle.inPlace.rawValue
        self.translationStyle = TranslationPresentationStyle(rawValue: rawStyle) ?? .inPlace
        
        let rawOCRAction = defaults.string(forKey: keyOCRDefaultAction) ?? OCRDefaultAction.expandWindow.rawValue
        self.ocrDefaultAction = OCRDefaultAction(rawValue: rawOCRAction) ?? .expandWindow
        
        if let data = defaults.data(forKey: keyImageQuickPrompts),
           let list = try? JSONDecoder().decode([AIQuickPrompt].self, from: data),
           !list.isEmpty {
            self.imageQuickPrompts = list
        } else {
            self.imageQuickPrompts = AIQuickPrompt.defaultImagePrompts
        }
        
        if let data = defaults.data(forKey: keyTextQuickPrompts),
           let list = try? JSONDecoder().decode([AIQuickPrompt].self, from: data),
           !list.isEmpty {
            self.textQuickPrompts = list
        } else {
            self.textQuickPrompts = AIQuickPrompt.defaultTextPrompts
        }
        
        // 加载自定义供应商列表
        if let data = defaults.data(forKey: keyCustomPresets),
           let list = try? JSONDecoder().decode([Preset].self, from: data) {
            self.customPresets = list
        } else {
            self.customPresets = []
        }
        
        // 加载所有服务商的独立配置（BaseURL / Model 来自 UserDefaults，API Key 来自系统 Keychain）
        var settingsDict: [String: ProviderSettings] = [:]
        var hadPlaintextKeyInDefaults = false
        if let data = defaults.data(forKey: keyProviderSettingsDict),
           let dict = try? JSONDecoder().decode([String: ProviderSettings].self, from: data) {
            settingsDict = dict
            hadPlaintextKeyInDefaults = dict.values.contains { !$0.apiKey.isEmpty }
        }
        
        // 迁移遗留单一 key（若首次升级）
        let hasLegacyKey = defaults.object(forKey: keyLegacyApiKey) != nil
        if settingsDict.isEmpty {
            let legacyKey = defaults.string(forKey: keyLegacyApiKey) ?? ""
            let legacyURL = defaults.string(forKey: keyLegacyBaseURL) ?? ""
            let legacyModel = defaults.string(forKey: keyLegacyModel) ?? ""
            if !legacyKey.isEmpty || !legacyURL.isEmpty {
                settingsDict[savedActive] = ProviderSettings(
                    apiKey: legacyKey,
                    baseURL: legacyURL.isEmpty ? "https://api.xiaomimimo.com/v1" : legacyURL,
                    model: legacyModel.isEmpty ? "mimo-v2.6-flash" : legacyModel
                )
                if !legacyKey.isEmpty {
                    hadPlaintextKeyInDefaults = true
                }
            }
        }
        
        // 合并本地 AES-256-GCM 加密文件中的所有 API Key（不触碰系统 Keychain，启动零弹窗）
        let storedKeys = LocalEncryptedSecretStore.loadApiKeys()
        for (providerId, secKey) in storedKeys where !secKey.isEmpty {
            var entry = settingsDict[providerId] ?? ProviderSettings()
            entry.apiKey = secKey
            settingsDict[providerId] = entry
        }
        
        self.providerSettings = settingsDict
        
        // 若检测到旧版 UserDefaults 中存在明文 Key，立即迁入本地加密存储并擦除 plist 明文残留
        if hadPlaintextKeyInDefaults || hasLegacyKey {
            Self.persistProviderSettings(settingsDict, to: defaults, defaultsKey: keyProviderSettingsDict)
            defaults.removeObject(forKey: keyLegacyApiKey)
        }
        self.isQuickSelectionEnabled = defaults.object(forKey: keyQuickSelectionEnabled) as? Bool ?? true
        self.isQuickSelectionMultiClickEnabled = defaults.object(forKey: keyQuickSelectionMultiClickEnabled) as? Bool ?? true
        
        if let data = defaults.data(forKey: keyExcludedApps),
           let list = try? JSONDecoder().decode([ExcludedApp].self, from: data) {
            self.excludedApps = list
        } else {
            self.excludedApps = []
        }
    }
    
    // MARK: - 独立服务商配置存取
    
    /// 获取指定服务商的独立参数，若无则使用预设初始值
    func settings(for providerId: String) -> ProviderSettings {
        if let saved = providerSettings[providerId] {
            return saved
        }
        // 查找预设默认值
        if let preset = allPresets.first(where: { $0.id == providerId }) {
            let initial = ProviderSettings(apiKey: "", baseURL: preset.defaultURL, model: preset.defaultModel)
            return initial
        }
        return ProviderSettings()
    }
    
    /// 更新并持久化特定服务商的参数（独立保存，绝对不覆盖其他服务商）
    func updateSettings(for providerId: String, apiKey: String? = nil, baseURL: String? = nil, model: String? = nil) {
        var current = settings(for: providerId)
        if let k = apiKey { current.apiKey = k }
        if let u = baseURL { current.baseURL = u }
        if let m = model { current.model = m }
        providerSettings[providerId] = current
        objectWillChange.send()
    }
    
    /// 将指定服务商激活为当前「使用中」
    func activateProvider(id: String) {
        self.activeProviderId = id
        objectWillChange.send()
    }
    
    /// 选择当前在设置界面中编辑的服务商
    func selectEditingProvider(id: String) {
        self.selectedEditingProviderId = id
        objectWillChange.send()
    }
    
    // MARK: - 当前生效（使用中）服务商的计算属性
    
    var activeSettings: ProviderSettings {
        settings(for: activeProviderId)
    }
    
    var activeApiKey: String {
        activeSettings.apiKey
    }
    
    var activeBaseURL: String {
        activeSettings.baseURL.isEmpty ? (activePreset?.defaultURL ?? "") : activeSettings.baseURL
    }
    
    var activeModel: String {
        activeSettings.model.isEmpty ? (activePreset?.defaultModel ?? "") : activeSettings.model
    }
    
    var cleanApiKey: String {
        activeApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    var isConfigured: Bool {
        return !cleanApiKey.isEmpty
    }
    
    var activePreset: Preset? {
        allPresets.first { $0.id == activeProviderId }
    }
    
    var selectedEditingPreset: Preset? {
        allPresets.first { $0.id == selectedEditingProviderId } ?? activePreset
    }
    
    // MARK: - 兼容旧调用属性
    
    var apiKey: String {
        get { activeApiKey }
        set { updateSettings(for: activeProviderId, apiKey: newValue) }
    }
    
    var baseURL: String {
        get { activeBaseURL }
        set { updateSettings(for: activeProviderId, baseURL: newValue) }
    }
    
    var model: String {
        get { activeModel }
        set { updateSettings(for: activeProviderId, model: newValue) }
    }
    
    // MARK: - 服务商预设列表
    
    struct Preset: Identifiable, Equatable, Codable {
        let id: String
        let name: String
        let tag: String?
        let icon: String
        let desc: String
        let defaultURL: String
        let defaultModel: String
        let commonModels: [String]
        var isCustom: Bool = false
        
        static func == (lhs: Preset, rhs: Preset) -> Bool {
            return lhs.id == rhs.id
        }
    }
    
    static let builtInPresets: [Preset] = [
        Preset(
            id: "mimo",
            name: "小米 MIMO",
            tag: "官方推荐 · 极速多模态",
            icon: "bolt.horizontal.fill",
            desc: "MiMo 高速多模态与推理旗舰",
            defaultURL: "https://api.xiaomimimo.com/v1",
            defaultModel: "mimo-v2.6-flash",
            commonModels: ["mimo-v2.6-flash", "mimo-v2.6-pro", "mimo-v2.5-pro"]
        ),
        Preset(
            id: "zhipu",
            name: "智谱清言",
            tag: "国内极速 · 官方直连",
            icon: "sparkles",
            desc: "GLM-4 旗舰多模态，超高性价比",
            defaultURL: "https://open.bigmodel.cn/api/paas/v4",
            defaultModel: "glm-4-flash",
            commonModels: ["glm-4-flash", "glm-4-plus", "glm-4-air", "glm-4v-flash"]
        ),
        Preset(
            id: "deepseek",
            name: "DeepSeek",
            tag: "超高性价比 · 深度推理",
            icon: "sparkle",
            desc: "推理卓越，速度极快",
            defaultURL: "https://api.deepseek.com",
            defaultModel: "deepseek-chat",
            commonModels: ["deepseek-chat", "deepseek-reasoner"]
        ),
        Preset(
            id: "openai",
            name: "OpenAI",
            tag: "全球旗舰 · 顶尖视觉",
            icon: "globe",
            desc: "GPT-4o 顶尖多模态视觉",
            defaultURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            commonModels: ["gpt-4o-mini", "gpt-4o"]
        ),
        Preset(
            id: "doubao",
            name: "火山方舟 豆包",
            tag: "字节跳动 · 视觉端到端",
            icon: "flame.fill",
            desc: "原生视觉端到端模型",
            defaultURL: "https://ark.cn-beijing.volces.com/api/v3",
            defaultModel: "doubao-1.5-vision-pro-32k",
            commonModels: ["doubao-1.5-vision-pro-32k", "doubao-1.5-pro-32k"]
        )
    ]
    
    static let customOption = Preset(
        id: "custom",
        name: "自定义 / 反代",
        tag: "兼容 OpenAI 规范",
        icon: "gearshape.2",
        desc: "可配置任意私有或代理接口",
        defaultURL: "",
        defaultModel: "",
        commonModels: []
    )
    
    var allPresets: [Preset] {
        return AIConfig.builtInPresets + customPresets + [AIConfig.customOption]
    }
    
    @discardableResult
    func saveCustomPreset(name: String, baseURL: String, model: String, apiKey: String) -> Preset {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = cleanName.isEmpty ? "自定义服务商 \(customPresets.count + 1)" : cleanName
        let newId = "custom_\(UUID().uuidString.prefix(6))"
        let preset = Preset(
            id: newId,
            name: finalName,
            tag: "自定义",
            icon: "server.rack",
            desc: "已保存的自定义 OpenAI 兼容接口",
            defaultURL: baseURL,
            defaultModel: model,
            commonModels: model.isEmpty ? [] : [model],
            isCustom: true
        )
        customPresets.append(preset)
        updateSettings(for: newId, apiKey: apiKey, baseURL: baseURL, model: model)
        self.selectedEditingProviderId = newId
        self.activeProviderId = newId
        return preset
    }
    
    func deleteCustomPreset(id: String) {
        customPresets.removeAll { $0.id == id }
        providerSettings.removeValue(forKey: id)
        if activeProviderId == id {
            activateProvider(id: AIConfig.builtInPresets[0].id)
        }
        if selectedEditingProviderId == id {
            selectEditingProvider(id: activeProviderId)
        }
    }
    
    // MARK: - 划词排除应用过滤
    
    func isAppExcluded(bundleId: String?) -> Bool {
        guard let bundleId = bundleId, !bundleId.isEmpty else { return false }
        return excludedApps.contains(where: { $0.bundleIdentifier.caseInsensitiveCompare(bundleId) == .orderedSame })
    }
    
    func addExcludedApp(bundleId: String, name: String) {
        let cleanId = bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        if !excludedApps.contains(where: { $0.bundleIdentifier.caseInsensitiveCompare(cleanId) == .orderedSame }) {
            excludedApps.append(ExcludedApp(bundleIdentifier: cleanId, name: name))
        }
    }
    
    func removeExcludedApp(bundleId: String) {
        excludedApps.removeAll(where: { $0.bundleIdentifier.caseInsensitiveCompare(bundleId) == .orderedSame })
    }
    
    // MARK: - 问 AI 快捷常用语增删改与重置
    
    func addQuickPrompt(forImage: Bool, title: String, prompt: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanPrompt.isEmpty else { return }
        let item = AIQuickPrompt(title: cleanTitle, prompt: cleanPrompt)
        if forImage {
            imageQuickPrompts.append(item)
        } else {
            textQuickPrompts.append(item)
        }
    }
    
    func updateQuickPrompt(forImage: Bool, id: UUID, title: String, prompt: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanPrompt.isEmpty else { return }
        if forImage {
            if let idx = imageQuickPrompts.firstIndex(where: { $0.id == id }) {
                imageQuickPrompts[idx].title = cleanTitle
                imageQuickPrompts[idx].prompt = cleanPrompt
            }
        } else {
            if let idx = textQuickPrompts.firstIndex(where: { $0.id == id }) {
                textQuickPrompts[idx].title = cleanTitle
                textQuickPrompts[idx].prompt = cleanPrompt
            }
        }
    }
    
    func deleteQuickPrompt(forImage: Bool, id: UUID) {
        if forImage {
            imageQuickPrompts.removeAll { $0.id == id }
        } else {
            textQuickPrompts.removeAll { $0.id == id }
        }
    }
    
    func moveQuickPrompt(forImage: Bool, id: UUID, delta: Int) {
        if forImage {
            guard let idx = imageQuickPrompts.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + delta
            guard target >= 0 && target < imageQuickPrompts.count else { return }
            imageQuickPrompts.swapAt(idx, target)
        } else {
            guard let idx = textQuickPrompts.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + delta
            guard target >= 0 && target < textQuickPrompts.count else { return }
            textQuickPrompts.swapAt(idx, target)
        }
    }
    
    func resetQuickPrompts(forImage: Bool) {
        if forImage {
            imageQuickPrompts = AIQuickPrompt.defaultImagePrompts
        } else {
            textQuickPrompts = AIQuickPrompt.defaultTextPrompts
        }
    }
}

import SwiftUI
import CoreGraphics
import AppKit
import AVFoundation

// MARK: - 语音朗读服务

@MainActor
final class SpeechService: NSObject, AVSpeechSynthesizerDelegate, ObservableObject {
    static let shared = SpeechService()
    private let synth = AVSpeechSynthesizer()
    
    @Published var isSpeaking: Bool = false
    
    override init() {
        super.init()
        synth.delegate = self
    }
    
    func toggle(text: String, targetLang: String) {
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
            isSpeaking = false
            return
        }
        
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        let langCode: String
        switch targetLang {
        case "英语", "en": langCode = "en-US"
        case "日语", "ja": langCode = "ja-JP"
        case "韩语", "ko": langCode = "ko-KR"
        case "中文（繁体）", "zh-TW": langCode = "zh-TW"
        case "法语", "fr": langCode = "fr-FR"
        case "德语", "de": langCode = "de-DE"
        case "西班牙语", "es": langCode = "es-ES"
        case "俄语", "ru": langCode = "ru-RU"
        default: langCode = "zh-CN"
        }
        
        utterance.voice = AVSpeechSynthesisVoice(language: langCode) ?? AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = 0.5
        isSpeaking = true
        synth.speak(utterance)
    }
    
    func stop() {
        if synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }
    
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            SpeechService.shared.isSpeaking = false
        }
    }
}

// MARK: - 翻译视图模型 (严格遵守红线 1、3、4、5)

@MainActor
final class TranslateViewModel: ObservableObject {
    let image: CGImage?
    let sourceContext: SelectionSourceContext?
    var onClose: () -> Void
    
    @Published var originalText: String = ""
    @Published var translatedText: String = ""
    
    @Published var isLoading: Bool = true
    @Published var isTranslating: Bool = false
    @Published var isReplacing: Bool = false
    @Published var errorMessage: String? = nil
    @Published var copiedNotice: String? = nil
    @Published var showComparison: Bool = false
    
    @Published var selectedSourceLang: String = "自动检测"
    @Published var selectedTargetLang: String = "中文（简体）"
    
    let sourceLanguages = ["自动检测", "英语", "中文", "日语", "韩语", "法语", "德语", "俄语"]
    let targetLanguages = ["中文（简体）", "英语", "日语", "韩语", "中文（繁体）", "法语", "德语", "西班牙语", "俄语"]
    
    private var hasStarted: Bool = false
    
    /// 是否来源于可编辑输入框（满足条件时启用「替换原文」功能）
    var canReplaceSource: Bool {
        sourceContext?.isEditable == true
    }
    
    /// 严格遵守红线 4（默认目标语言始终为简体中文）：
    /// 当输入框原文主要是中文导致译文原样保留时，提供一键显式切换「译为英语」的快捷入口
    var showQuickSwitchToEnglishHint: Bool {
        guard canReplaceSource, !isLoading, !isTranslating else { return false }
        guard selectedTargetLang == "中文（简体）" else { return false }
        let trimmedOrig = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOrig.isEmpty else { return false }
        let chineseCount = trimmedOrig.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        let totalCount = trimmedOrig.filter { !$0.isWhitespace }.count
        let ratio = totalCount > 0 ? Double(chineseCount) / Double(totalCount) : 0
        return ratio > 0.25 && translatedText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedOrig
    }
    
    init(image: CGImage, onClose: @escaping () -> Void) {
        self.image = image
        self.sourceContext = nil
        self.onClose = onClose
    }
    
    init(text: String, sourceContext: SelectionSourceContext? = nil, onClose: @escaping () -> Void) {
        self.image = nil
        self.sourceContext = sourceContext
        self.originalText = text
        self.onClose = onClose
    }
    
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        Task { [weak self] in
            if let img = self?.image {
                await self?.performWorkflow(with: img)
            } else if let txt = self?.originalText, !txt.isEmpty {
                await self?.setupAndTranslate(text: txt)
            } else {
                self?.isLoading = false
            }
        }
    }
    
    func swapLanguages() {
        if selectedTargetLang == "中文（简体）" {
            selectedSourceLang = "中文"
            selectedTargetLang = "英语"
        } else {
            selectedSourceLang = "自动检测"
            selectedTargetLang = "中文（简体）"
        }
        Task { [weak self] in
            await self?.executeTranslation(refine: false)
        }
    }
    
    func switchToEnglishAndTranslate() {
        selectedSourceLang = "中文"
        selectedTargetLang = "英语"
        Task { [weak self] in
            await self?.executeTranslation(refine: false)
        }
    }
    
    /// 将当前译文直接覆盖替换到原输入框中（全程零剪贴板触碰，严格遵守红线 1）
    func replaceSourceText() {
        guard let ctx = sourceContext, ctx.isEditable else { return }
        let finalText = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty, !isReplacing else { return }
        
        isReplacing = true
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let result = await AppDelegate.shared?.performReplaceInSourceInput(
                context: ctx,
                replacementText: self.translatedText
            ) ?? .focusLostOrUnsupported("无法连接原应用输入框，请点击「复制译文」手动粘贴")
            self.isReplacing = false
            
            switch result {
            case .success:
                if HUDState.shared.isPinned {
                    self.showCopied("已将译文替换至原输入框")
                }
            case .appNotRunning:
                self.showCopied("来源应用已关闭，请点击「复制译文」手动粘贴")
            case .focusLostOrUnsupported(let msg):
                self.showCopied(msg)
            }
        }
    }
    
    private func setupAndTranslate(text: String) async {
        isLoading = true
        errorMessage = nil
        self.selectedSourceLang = "自动检测"
        if self.selectedTargetLang.isEmpty {
            self.selectedTargetLang = "中文（简体）"
        }
        await executeTranslation(refine: false)
    }
    
    private func performWorkflow(with img: CGImage) async {
        isLoading = true
        errorMessage = nil
        
        do {
            let blocks = try await VisionOCRService.recognize(cgImage: img)
            let original = VisionOCRService.mergeText(from: blocks)
            
            if original.isEmpty {
                self.errorMessage = "选区内未检测到清晰文字"
                self.isLoading = false
                return
            }
            
            self.originalText = original
            await setupAndTranslate(text: original)
        } catch {
            self.isLoading = false
            self.errorMessage = "文字提取失败: \(error.localizedDescription)"
        }
    }
    
    func executeTranslation(refine: Bool = false) async {
        guard !originalText.isEmpty else {
            isLoading = false
            isTranslating = false
            return
        }
        isTranslating = true
        errorMessage = nil
        if !refine {
            translatedText = ""
        }
        
        if AIConfig.shared.isConfigured {
            let isTargetChinese = selectedTargetLang.contains("中文") || selectedTargetLang.contains("zh")
            let isTargetEnglish = selectedTargetLang.contains("英语") || selectedTargetLang.contains("en")
            
            let systemPrompt: String
            if refine {
                if isTargetChinese {
                    systemPrompt = "你是一位精通多语言的高级翻译专家。请将以下内容深度精翻为中文：若已有中文内容，保持中文原样不变，仅深度精翻其中的外文部分；使词句地道、典雅、专业，严格保留分段与排版，直接输出结果，不要输出多余解释。"
                } else if isTargetEnglish {
                    systemPrompt = "你是一位精通多语言的高级翻译专家。请将以下内容中的中文深度精翻为地道流畅的英文，英文部分保持原样，严格保留分段与排版，直接输出结果，不要输出多余解释。"
                } else {
                    systemPrompt = "你是一位精通多语言文学与技术翻译的资深专家。请将以下内容深度精翻为\(selectedTargetLang)，使词句地道、典雅、专业，严格保留原有的分段与格式，直接输出精翻结果。"
                }
            } else {
                if isTargetChinese {
                    systemPrompt = "你是一个高精度的屏幕阅读翻译引擎。请将以下内容中的外文精准流畅地翻译为中文。【核心规则】：若已有中文内容（如中文标题或中文段落），请保持中文原样不变，只翻译外文，保留分段换行，直接输出最终译文。"
                } else if isTargetEnglish {
                    systemPrompt = "你是一个高精度的屏幕阅读翻译引擎。请将以下内容中的中文精准流畅地翻译为英文，英文部分保持原样不变，保留分段换行，直接输出最终译文。"
                } else {
                    systemPrompt = "你是一个专业的高精度翻译引擎。请将以下内容精准流畅地翻译为\(selectedTargetLang)，保留原有的段落换行结构，直接输出最终译文。"
                }
            }
            
            let systemMsg = ChatMessage(role: "system", content: .text(systemPrompt))
            let userMsg = ChatMessage(role: "user", content: .text(originalText))
            
            if refine {
                translatedText = ""
            }
            
            do {
                _ = try await OpenAIClient.shared.streamChat(messages: [systemMsg, userMsg]) { [weak self] token in
                    DispatchQueue.main.async {
                        self?.translatedText += token
                    }
                }
                self.isLoading = false
                self.isTranslating = false
                return
            } catch {
                // 云端异常时平滑降级至免配置引擎
            }
        } else if refine {
            showCopied("未配置云端 API Key，已使用内置高精翻译引擎刷新")
        }
        
        do {
            let isTargetChinese = selectedTargetLang.contains("中文") || selectedTargetLang.contains("zh")
            let lines = originalText.components(separatedBy: .newlines)
            var translatedLines: [String] = []
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    translatedLines.append("")
                    continue
                }
                let chineseCount = trimmed.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
                let totalCount = trimmed.filter { !$0.isWhitespace }.count
                let chineseRatio = totalCount > 0 ? (Double(chineseCount) / Double(totalCount)) : 0.0
                if isTargetChinese && chineseRatio > 0.25 {
                    translatedLines.append(line)
                } else {
                    let trans = try await LocalTranslationBridge.translateFree(text: trimmed, targetLang: selectedTargetLang)
                    translatedLines.append(trans)
                }
            }
            let result = translatedLines.joined(separator: "\n")
            DispatchQueue.main.async {
                self.translatedText = result
                self.isLoading = false
                self.isTranslating = false
            }
        } catch {
            DispatchQueue.main.async {
                self.errorMessage = "翻译失败: \(error.localizedDescription)"
                self.isLoading = false
                self.isTranslating = false
            }
        }
    }
    
    func copyTranslation() {
        guard !translatedText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(translatedText, forType: .string)
        showCopied("已复制全部译文到剪贴板")
    }
    
    func copyOriginal() {
        guard !originalText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(originalText, forType: .string)
        showCopied("已复制原文到剪贴板")
    }
    
    func toggleComparison() {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.8)) {
            showComparison.toggle()
        }
    }
    
    func triggerDeepRefine() {
        Task { [weak self] in
            await self?.executeTranslation(refine: true)
        }
    }
    
    private func showCopied(_ msg: String) {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
            copiedNotice = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            withAnimation {
                self?.copiedNotice = nil
            }
        }
    }
}

// MARK: - 双模翻译视图 (消除底部直角残影，精调字体粗细、字距与行高)

struct TranslateView: View {
    @StateObject private var vm: TranslateViewModel
    @ObservedObject private var speech = SpeechService.shared
    @ObservedObject private var hudState = HUDState.shared
    
    init(image: CGImage, onClose: @escaping () -> Void) {
        _vm = StateObject(wrappedValue: TranslateViewModel(image: image, onClose: onClose))
    }
    
    init(text: String, sourceContext: SelectionSourceContext? = nil, onClose: @escaping () -> Void) {
        _vm = StateObject(wrappedValue: TranslateViewModel(text: text, sourceContext: sourceContext, onClose: onClose))
    }
    
    var body: some View {
        VStack(spacing: 12) {
            // 1. 顶部 Header + 语言切换胶囊
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SnapTheme.accent)
                        .frame(width: 28, height: 28)
                    Image(systemName: "character.bubble.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                }
                
                Text("屏幕翻译")
                    .font(.system(size: 14.5, weight: .semibold))
                    .tracking(0.2)
                    .foregroundColor(.primary)
                
                HStack(spacing: 4) {
                    Menu {
                        ForEach(vm.sourceLanguages, id: \.self) { lang in
                            Button(lang) {
                                vm.selectedSourceLang = lang
                            }
                        }
                    } label: {
                        Text(vm.selectedSourceLang)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    
                    Button(action: vm.swapLanguages) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.plain)
                    .help("一键互换翻译方向")
                    
                    Menu {
                        ForEach(vm.targetLanguages, id: \.self) { lang in
                            Button(action: {
                                vm.selectedTargetLang = lang
                                Task { await vm.executeTranslation(refine: false) }
                            }) {
                                HStack {
                                    Text(lang)
                                    if vm.selectedTargetLang == lang {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(vm.selectedTargetLang)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(SnapTheme.accent)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundColor(SnapTheme.accent)
                        }
                    }
                    .menuStyle(.borderlessButton)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(SnapTheme.fclashCardBg)
                .clipShape(Capsule())
                
                Spacer()
                
                Button(action: {
                    hudState.isPinned.toggle()
                }) {
                    Image(systemName: hudState.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(hudState.isPinned ? .white : .secondary)
                        .rotationEffect(.degrees(hudState.isPinned ? 0 : 45))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(hudState.isPinned ? SnapTheme.accent : SnapTheme.fclashCardBg))
                }
                .buttonStyle(.plain)
                
                Button(action: {
                    speech.stop()
                    vm.onClose()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(SnapTheme.fclashCardBg))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            
            // 2. 中部内容区
            ZStack {
                if vm.isLoading {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(SnapTheme.fclashCardBg)
                        .overlay(
                            VStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.regular)
                                Text("正在识别并翻译为 \(vm.selectedTargetLang)...")
                                    .font(.system(size: 12.5, weight: .regular))
                                    .tracking(0.2)
                                    .foregroundColor(.secondary)
                            }
                        )
                } else if vm.showComparison {
                    VStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("原文")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button(action: vm.copyOriginal) {
                                    Text("复制原文")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(SnapTheme.accent)
                                }
                                .buttonStyle(.plain)
                            }
                            ScrollView {
                                Text(vm.originalText)
                                    .font(.system(size: 13, weight: .regular))
                                    .tracking(0.2)
                                    .lineSpacing(5)
                                    .foregroundColor(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(12)
                        .frame(maxHeight: 115)
                        .background(SnapTheme.fclashCardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("译文 (\(vm.selectedTargetLang))")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(SnapTheme.accent)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.top, 10)
                            
                            TextEditor(text: $vm.translatedText)
                                .font(.system(size: 13.5, weight: .regular))
                                .lineSpacing(6)
                                .scrollContentBackground(.hidden)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 8)
                        }
                        .background(SnapTheme.fclashCardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                } else {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(SnapTheme.fclashCardBg)
                        .overlay(
                            TextEditor(text: $vm.translatedText)
                                .font(.system(size: 13.5, weight: .regular))
                                .lineSpacing(6)
                                .scrollContentBackground(.hidden)
                                .padding(14)
                        )
                }
                
                if vm.showQuickSwitchToEnglishHint && vm.copiedNotice == nil {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "text.cursor")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(SnapTheme.accent)
                            Text("检测到输入框中文原文")
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(.secondary)
                            Button(action: vm.switchToEnglishAndTranslate) {
                                HStack(spacing: 3) {
                                    Text("译为英语")
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 9.5, weight: .bold))
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(SnapTheme.accent)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(SnapTheme.fclashCanvasBg)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(SnapTheme.accent.opacity(0.22), lineWidth: 0.8)
                        )
                        .shadow(color: Color.black.opacity(0.06), radius: 5, x: 0, y: 2)
                        .padding(.bottom, 10)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                
                if let notice = vm.copiedNotice {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(SnapTheme.successGreen)
                            Text(notice)
                                .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(SnapTheme.fclashCardBg)
                        .clipShape(Capsule())
                        .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
                        .padding(.bottom, 12)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 220)
            
            // 3. 底部控制区
            HStack(spacing: 7) {
                if vm.canReplaceSource {
                    Button(action: vm.replaceSourceText) {
                        HStack(spacing: 5) {
                            if vm.isReplacing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text("替换原文")
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .tracking(0.2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(SnapTheme.successGreen)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("用当前译文直接覆盖替换原输入框中的选中内容（不触碰剪贴板）")
                    .disabled(vm.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.isLoading || vm.isTranslating || vm.isReplacing)
                }
                
                Button(action: vm.copyTranslation) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                        Text(vm.canReplaceSource ? "复制" : "复制译文")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(0.2)
                    .padding(.horizontal, vm.canReplaceSource ? 10 : 14)
                    .padding(.vertical, 7)
                    .background(vm.canReplaceSource ? SnapTheme.accent.opacity(0.14) : SnapTheme.accent)
                    .foregroundColor(vm.canReplaceSource ? SnapTheme.accent : .white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.translatedText.isEmpty || vm.isLoading)
                
                Button(action: vm.toggleComparison) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.left.arrow.right")
                        Text(vm.showComparison ? "单栏译文" : "对比原文")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 12.5, weight: .regular))
                    .tracking(0.2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(vm.showComparison ? SnapTheme.accent.opacity(0.14) : SnapTheme.fclashCardBg)
                    .foregroundColor(vm.showComparison ? SnapTheme.accent : .primary.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.originalText.isEmpty || vm.isLoading)
                
                Button(action: {
                    speech.toggle(text: vm.translatedText, targetLang: vm.selectedTargetLang)
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: speech.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2")
                        Text(speech.isSpeaking ? "停止" : "朗读")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 12.5, weight: .regular))
                    .tracking(0.2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(speech.isSpeaking ? SnapTheme.accent.opacity(0.14) : SnapTheme.fclashCardBg)
                    .foregroundColor(speech.isSpeaking ? SnapTheme.accent : .primary.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.translatedText.isEmpty || vm.isLoading)
                
                Spacer(minLength: 4)
                
                Button(action: vm.triggerDeepRefine) {
                    HStack(spacing: 4) {
                        if vm.isTranslating && !vm.translatedText.isEmpty {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(vm.canReplaceSource ? "AI 精翻" : "AI 深度精翻")
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(0.2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(SnapTheme.aiPurple.opacity(0.12))
                    .foregroundColor(SnapTheme.aiPurple)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.isLoading || vm.isTranslating)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(SnapTheme.fclashCanvasBg)
                .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
        // 外围留出 12pt 纯透明阴影呼吸边距，彻底根除直角底边残影
        .padding(12)
        .onAppear {
            vm.start()
        }
        .onDisappear {
            speech.stop()
        }
    }
}

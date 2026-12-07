import SwiftUI
import CoreGraphics
import AppKit

// MARK: - 对话消息模型 (回归清爽自然的 Agent 连续对话流，不再强行切碎为多块卡片)

struct AskMessage: Identifiable {
    let id = UUID()
    let role: String // "user" or "assistant"
    var content: String
}

// MARK: - 视图模型

@MainActor
final class AskAIViewModel: ObservableObject {
    let image: CGImage?
    let contextText: String?
    var onClose: () -> Void
    
    @Published var messages: [AskMessage] = []
    @Published var inputText: String = ""
    @Published var isStreaming: Bool = false
    @Published var errorMessage: String? = nil
    @Published var copiedIndex: UUID? = nil
    @Published var activeProviderName: String = ""
    
    private var base64Image: String?
    
    init(image: CGImage, onClose: @escaping () -> Void) {
        self.image = image
        self.contextText = nil
        self.onClose = onClose
        self.activeProviderName = AIConfig.shared.activePreset?.name ?? "AI 服务商"
    }
    
    init(text: String, onClose: @escaping () -> Void) {
        self.image = nil
        self.contextText = text
        self.onClose = onClose
        self.activeProviderName = AIConfig.shared.activePreset?.name ?? "AI 服务商"
    }
    
    func start() {
        self.activeProviderName = AIConfig.shared.activePreset?.name ?? "AI 服务商"
        if let img = image, base64Image == nil {
            base64Image = ImageEncoder.encodeToBase64URL(image: img)
        }
    }
    
    func sendInput() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        inputText = ""
        sendPrompt(text)
    }
    
    func sendPrompt(_ prompt: String) {
        guard !isStreaming else { return }
        errorMessage = nil
        
        guard AIConfig.shared.isConfigured else {
            errorMessage = "请在「主控制台 -> 模型服务」中配置当前服务商的 API Key"
            return
        }
        
        self.activeProviderName = AIConfig.shared.activePreset?.name ?? "AI 服务商"
        
        let userMsg = AskMessage(role: "user", content: prompt)
        messages.append(userMsg)
        
        let aiMsg = AskMessage(role: "assistant", content: "")
        messages.append(aiMsg)
        
        isStreaming = true
        
        // 自然流畅的 Agent Markdown 回复提示词（不再返回生硬割裂的 JSON 块）
        let systemPrompt = """
你是一位专业、简洁、透彻的 AI 助手。
请直接结合用户提供的上下文（屏幕截图或划选文本）回答问题。
使用自然、清晰的 Markdown 排版（如简明的段落、要点列表、加粗关键词或代码块），开门见山给出解答，不要输出多余的客套开场白，也不要返回 JSON 格式。
"""
        
        var apiMessages: [ChatMessage] = []
        apiMessages.append(ChatMessage(role: "system", content: .text(systemPrompt)))
        
        if let context = contextText, !context.isEmpty {
            // 核心修复：严禁发送第二条 role="system" 消息（AWS Bedrock / Claude / Gemini 及多数 OpenAI 兼容网关会静默丢弃第二条 system 消息）！
            // 与多模态截图模式保持一致，将划选原文直接随第一条 user 消息一并发送，确保全平台模型 100% 可见且支持多轮追问。
            for (idx, msg) in messages.dropLast().enumerated() {
                if idx == 0 && msg.role == "user" {
                    let combined = """
以下是用户当前划选的文本内容：
\"\"\"
\(context)
\"\"\"

用户的提问：\(msg.content)
"""
                    apiMessages.append(ChatMessage(role: "user", content: .text(combined)))
                } else {
                    apiMessages.append(ChatMessage(role: msg.role, content: .text(msg.content)))
                }
            }
        } else if let img = image {
            let base64 = base64Image ?? ImageEncoder.encodeToBase64URL(image: img) ?? ""
            for (idx, msg) in messages.dropLast().enumerated() {
                if idx == 0 && msg.role == "user" {
                    let parts: [ChatMessage.ChatContent.Part] = [
                        .init(type: "text", text: msg.content, image_url: nil),
                        .init(type: "image_url", text: nil, image_url: .init(url: base64))
                    ]
                    apiMessages.append(ChatMessage(role: "user", content: .multimodal(parts)))
                } else {
                    apiMessages.append(ChatMessage(role: msg.role, content: .text(msg.content)))
                }
            }
        } else {
            for msg in messages.dropLast() {
                apiMessages.append(ChatMessage(role: msg.role, content: .text(msg.content)))
            }
        }
        
        Task { [weak self] in
            do {
                _ = try await OpenAIClient.shared.streamChat(messages: apiMessages) { token in
                    DispatchQueue.main.async {
                        guard let self = self, let lastIdx = self.messages.indices.last else { return }
                        self.messages[lastIdx].content += token
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.errorMessage = error.localizedDescription
                }
            }
            DispatchQueue.main.async {
                self?.isStreaming = false
            }
        }
    }
    
    func copyMessage(_ msg: AskMessage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(msg.content.trimmingCharacters(in: .whitespacesAndNewlines), forType: .string)
        withAnimation {
            copiedIndex = msg.id
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            withAnimation {
                self?.copiedIndex = nil
            }
        }
    }
}

// MARK: - 深度 AI 提问视图 (自然连贯的 Agent 对话流排版)

struct AskAIView: View {
    @StateObject private var vm: AskAIViewModel
    @ObservedObject private var hudState = HUDState.shared
    @ObservedObject private var config = AIConfig.shared
    
    init(image: CGImage, onClose: @escaping () -> Void) {
        _vm = StateObject(wrappedValue: AskAIViewModel(image: image, onClose: onClose))
    }
    
    init(text: String, onClose: @escaping () -> Void) {
        _vm = StateObject(wrappedValue: AskAIViewModel(text: text, onClose: onClose))
    }
    
    var body: some View {
        VStack(spacing: 10) {
            // 1. 顶部 Header
            HStack(spacing: 10) {
                if let img = vm.image {
                    let nsImg = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
                    Image(nsImage: nsImg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 38, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 0.8))
                    
                    VStack(alignment: .leading, spacing: 1) {
                        Text("多模态视觉提问")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Text("\(img.width) × \(img.height) px 截图已挂载")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                } else if let ctx = vm.contextText {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(SnapTheme.aiPurple)
                            .frame(width: 28, height: 28)
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    
                    VStack(alignment: .leading, spacing: 1) {
                        Text("全局划词 AI 提问")
                            .font(.system(size: 14, weight: .semibold))
                            .tracking(0.2)
                        Text("已选中 \(ctx.count) 字符：\(ctx.replacingOccurrences(of: "\n", with: " "))")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: 180, alignment: .leading)
                    }
                }
                
                HStack(spacing: 4) {
                    Circle()
                        .fill(SnapTheme.fclashRunningGreenText)
                        .frame(width: 5, height: 5)
                    Text("\(config.activePreset?.name ?? "AI 服务商") · 使用中")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(SnapTheme.fclashRunningGreenText)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                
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
                
                Button(action: vm.onClose) {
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
            
            // 2. 快捷提示词胶囊流 (读取用户自定义常用语，按“截图模式”或“划词文本模式”自动切换)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    let prompts = (vm.image != nil) ? config.imageQuickPrompts : config.textQuickPrompts
                    ForEach(prompts) { item in
                        pillButton(title: item.title, prompt: item.prompt)
                    }
                    
                    Button(action: {
                        AppDelegate.shared?.openAIQuickPromptsSettings()
                    }) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(width: 26, height: 26)
                            .background(SnapTheme.fclashCardBg)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("自定义快捷常用语")
                }
                .padding(.horizontal, 16)
            }
            
            // 3. 自然连贯的 Agent 对话流区域
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if vm.messages.isEmpty {
                            VStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .fill(SnapTheme.accent.opacity(0.10))
                                        .frame(width: 44, height: 44)
                                    Image(systemName: "bubble.left.and.bubble.right.fill")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundColor(SnapTheme.accent)
                                }
                                Text("点击上方快捷胶囊，或在下方输入问题向「\(config.activePreset?.name ?? "AI")」提问")
                                    .font(.system(size: 12.5, weight: .regular))
                                    .tracking(0.2)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                        } else {
                            ForEach(vm.messages) { msg in
                                messageRow(msg)
                            }
                        }
                        
                        if let error = vm.errorMessage {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(SnapTheme.warningOrange)
                                Text(error)
                                    .font(.system(size: 12.5, weight: .regular))
                                    .foregroundColor(.primary)
                                Spacer()
                                Button("去配置 Key") {
                                    NotificationCenter.default.post(name: .openSnapLiteSettings, object: nil)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(SnapTheme.accent)
                                .clipShape(Capsule())
                            }
                            .padding(12)
                            .background(SnapTheme.fclashCardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }
                .onChange(of: vm.messages.count) {
                    if let last = vm.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            
            // 4. 底部圆角提问框
            HStack(spacing: 8) {
                TextField("基于当前上下文提问（回车发送）...", text: $vm.inputText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .regular))
                    .onSubmit {
                        vm.sendInput()
                    }
                    .disabled(vm.isStreaming)
                
                if vm.isStreaming {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.horizontal, 4)
                } else {
                    Button(action: vm.sendInput) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 26, height: 26)
                            .background(
                                Circle()
                                    .fill(vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.25) : SnapTheme.accent)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(SnapTheme.fclashCardBg)
            .clipShape(Capsule())
            .padding(.horizontal, 14)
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
        // 外围留出 12pt 纯透明阴影边距，彻底消除直角边框残影
        .padding(12)
        .onAppear {
            vm.start()
        }
    }
    
    private func pillButton(title: String, prompt: String) -> some View {
        Button(action: {
            vm.sendPrompt(prompt)
        }) {
            Text(title)
                .font(.system(size: 12, weight: .regular))
                .tracking(0.15)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(SnapTheme.fclashCardBg)
                .clipShape(Capsule())
                .foregroundColor(.primary.opacity(0.86))
        }
        .buttonStyle(.plain)
        .disabled(vm.isStreaming)
    }
    
    // MARK: - 单一连贯的 Agent 回复卡片（不再切碎成多个灰底小块）
    
    private func messageRow(_ msg: AskMessage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if msg.role == "user" {
                Spacer(minLength: 48)
                Text(msg.content)
                    .font(.system(size: 13, weight: .regular))
                    .tracking(0.2)
                    .lineSpacing(4)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(SnapTheme.accent)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    // 简洁头部：模型名称 + 复制按钮
                    HStack {
                        Image(systemName: "sparkles")
                            .foregroundColor(SnapTheme.aiPurple)
                            .font(.system(size: 11.5, weight: .medium))
                        Text(config.activePreset?.name ?? "AI 助手")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                        
                        Spacer()
                        
                        if !msg.content.isEmpty {
                            Button(action: { vm.copyMessage(msg) }) {
                                HStack(spacing: 3) {
                                    Image(systemName: vm.copiedIndex == msg.id ? "checkmark" : "doc.on.doc")
                                    Text(vm.copiedIndex == msg.id ? "已复制" : "复制回答")
                                }
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    
                    Divider().opacity(0.35)
                    
                    if msg.content.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在思考并生成回答...")
                                .font(.system(size: 13, weight: .regular))
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        MarkdownRichTextView(rawText: msg.content)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(SnapTheme.fclashCardBg)
                )
            }
        }
        .id(msg.id)
    }
}

// MARK: - 原生舒适 Markdown 渲染组件 (自然段落流、适度字距与行高、代码块高亮)

struct MarkdownLineItem: Identifiable {
    let id = UUID()
    let type: LineType
    let text: String
    
    enum LineType {
        case heading(level: Int)
        case bullet
        case numbered(num: String)
        case codeBlock(code: String, language: String)
        case quote
        case paragraph
    }
}

struct MarkdownRichTextView: View {
    let rawText: String
    
    private var items: [MarkdownLineItem] {
        var result: [MarkdownLineItem] = []
        let lines = rawText.components(separatedBy: .newlines)
        var inCode = false
        var codeBuf: [String] = []
        var codeLang = ""
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    result.append(MarkdownLineItem(type: .codeBlock(code: codeBuf.joined(separator: "\n"), language: codeLang), text: ""))
                    codeBuf = []
                    codeLang = ""
                    inCode = false
                } else {
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            
            if inCode {
                codeBuf.append(line)
                continue
            }
            
            guard !trimmed.isEmpty else { continue }
            
            if trimmed.hasPrefix("#### ") {
                result.append(MarkdownLineItem(type: .heading(level: 4), text: String(trimmed.dropFirst(5))))
            } else if trimmed.hasPrefix("### ") {
                result.append(MarkdownLineItem(type: .heading(level: 3), text: String(trimmed.dropFirst(4))))
            } else if trimmed.hasPrefix("## ") {
                result.append(MarkdownLineItem(type: .heading(level: 2), text: String(trimmed.dropFirst(3))))
            } else if trimmed.hasPrefix("# ") {
                result.append(MarkdownLineItem(type: .heading(level: 1), text: String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("> ") {
                result.append(MarkdownLineItem(type: .quote, text: String(trimmed.dropFirst(2))))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                result.append(MarkdownLineItem(type: .bullet, text: String(trimmed.dropFirst(2))))
            } else if let match = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                let numStr = String(trimmed[match]).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".", with: "")
                let body = String(trimmed[match.upperBound...])
                result.append(MarkdownLineItem(type: .numbered(num: numStr), text: body))
            } else {
                result.append(MarkdownLineItem(type: .paragraph, text: trimmed))
            }
        }
        
        if inCode && !codeBuf.isEmpty {
            result.append(MarkdownLineItem(type: .codeBlock(code: codeBuf.joined(separator: "\n"), language: codeLang), text: ""))
        }
        
        return result
    }
    
    private func renderInlineMarkdown(_ raw: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: raw, options: options) {
            return Text(attributed)
        }
        return Text(raw)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(items) { item in
                switch item.type {
                case .heading(let level):
                    renderInlineMarkdown(item.text)
                        .font(.system(size: level <= 2 ? 14.5 : 13.5, weight: .semibold))
                        .tracking(0.25)
                        .foregroundColor(.primary)
                        .padding(.top, 4)
                        .textSelection(.enabled)
                    
                case .bullet:
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(SnapTheme.accent.opacity(0.75))
                            .frame(width: 5, height: 5)
                            .padding(.top, 7)
                        renderInlineMarkdown(item.text)
                            .font(.system(size: 13.5, weight: .regular))
                            .tracking(0.25)
                            .lineSpacing(5.5)
                            .foregroundColor(.primary.opacity(0.88))
                            .textSelection(.enabled)
                    }
                    .padding(.leading, 2)
                    
                case .numbered(let num):
                    HStack(alignment: .top, spacing: 7) {
                        Text("\(num).")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(SnapTheme.accent)
                            .frame(minWidth: 18, alignment: .trailing)
                        renderInlineMarkdown(item.text)
                            .font(.system(size: 13.5, weight: .regular))
                            .tracking(0.25)
                            .lineSpacing(5.5)
                            .foregroundColor(.primary.opacity(0.88))
                            .textSelection(.enabled)
                    }
                    
                case .codeBlock(let code, let language):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language.isEmpty ? "code" : language)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(.white.opacity(0.75))
                            Spacer()
                            Button(action: {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.on.doc")
                                    Text("复制代码")
                                }
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(.white.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.07))
                        
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(code)
                                .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                                .lineSpacing(4)
                                .foregroundColor(.white.opacity(0.94))
                                .padding(12)
                                .textSelection(.enabled)
                        }
                    }
                    .background(Color(red: 0.12, green: 0.13, blue: 0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.vertical, 2)
                    
                case .quote:
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(SnapTheme.accent.opacity(0.6))
                            .frame(width: 3)
                        renderInlineMarkdown(item.text)
                            .font(.system(size: 13, weight: .regular))
                            .tracking(0.2)
                            .lineSpacing(5)
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                    
                case .paragraph:
                    renderInlineMarkdown(item.text)
                        .font(.system(size: 13.5, weight: .regular))
                        .tracking(0.25)
                        .lineSpacing(6)
                        .foregroundColor(.primary.opacity(0.88))
                        .textSelection(.enabled)
                }
            }
        }
        // 安全拦截：仅允许标准 http/https 网页链接，拒绝 file:// / shortcuts:// / ssh:// 等本地系统协议注入
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"),
                  let host = url.host, !host.isEmpty else {
                return .discarded
            }
            return .systemAction
        })
    }
}

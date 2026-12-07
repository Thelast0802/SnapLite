import SwiftUI
import CoreGraphics
import AppKit

@MainActor
final class OCRViewModel: ObservableObject {
    let image: CGImage
    var onClose: () -> Void
    
    @Published var ocrText: String = ""
    @Published var isLoading: Bool = true
    @Published var isAIStreaming: Bool = false
    @Published var errorMessage: String? = nil
    @Published var copiedNotice: String? = nil
    
    private var hasStarted: Bool = false
    
    init(image: CGImage, onClose: @escaping () -> Void) {
        self.image = image
        self.onClose = onClose
    }
    
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        Task { [weak self] in
            await self?.performOfflineOCR()
        }
    }
    
    func performOfflineOCR() async {
        isLoading = true
        errorMessage = nil
        do {
            let blocks = try await VisionOCRService.recognize(cgImage: self.image)
            let merged = VisionOCRService.mergeText(from: blocks)
            if merged.isEmpty {
                self.ocrText = "选区内未检测到清晰文字"
            } else {
                self.ocrText = merged
            }
        } catch {
            self.errorMessage = "离线识别失败: \(error.localizedDescription)"
        }
        isLoading = false
    }
    
    func copyAll() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ocrText, forType: .string)
        showCopied("已复制全部文本到剪贴板")
    }
    
    func copySingleLine() {
        let single = ocrText.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(single, forType: .string)
        showCopied("已转换并复制为连续单行")
    }
    
    private func showCopied(_ msg: String) {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
            copiedNotice = msg
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            withAnimation {
                self?.copiedNotice = nil
            }
        }
    }
    
    func triggerAIOCR() {
        guard AIConfig.shared.isConfigured else {
            showCopied("未配置云端 Key，已保持本地 ANE 识别结果")
            return
        }
        
        guard let base64URL = ImageEncoder.encodeToBase64URL(image: image) else {
            errorMessage = "图像编码失败"
            return
        }
        
        isAIStreaming = true
        ocrText = ""
        
        let systemMsg = ChatMessage(
            role: "system",
            content: .text("你是一个高精度 OCR 引擎。请完整提取图片中的所有文字。如果包含表格、代码或公式，请直接输出对应的 Markdown 或 LaTeX 格式，不要输出任何额外解释。")
        )
        
        let userMsg = ChatMessage(
            role: "user",
            content: .multimodal([
                .init(type: "text", text: "请精准提取图中的文字与排版内容：", image_url: nil),
                .init(type: "image_url", text: nil, image_url: .init(url: base64URL))
            ])
        )
        
        Task { [weak self] in
            do {
                _ = try await OpenAIClient.shared.streamChat(messages: [systemMsg, userMsg]) { token in
                    DispatchQueue.main.async {
                        self?.ocrText += token
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.errorMessage = error.localizedDescription
                }
            }
            DispatchQueue.main.async {
                self?.isAIStreaming = false
            }
        }
    }
}

// MARK: - OCR 视图 (FClash Bento 纯净圆角卡片，消除底部直角阴影，优化字重与行距)

struct OCRResultView: View {
    @StateObject private var vm: OCRViewModel
    @ObservedObject private var hudState = HUDState.shared
    
    init(image: CGImage, onClose: @escaping () -> Void) {
        _vm = StateObject(wrappedValue: OCRViewModel(image: image, onClose: onClose))
    }
    
    var body: some View {
        VStack(spacing: 12) {
            // 1. 顶部 Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SnapTheme.accent)
                        .frame(width: 28, height: 28)
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                }
                
                Text("离线文字识别")
                    .font(.system(size: 14.5, weight: .semibold))
                    .tracking(0.2)
                    .foregroundColor(.primary)
                
                HStack(spacing: 4) {
                    Circle()
                        .fill(SnapTheme.fclashRunningGreenText)
                        .frame(width: 5, height: 5)
                    Text("Vision ANE")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(SnapTheme.fclashRunningGreenText)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(SnapTheme.fclashRunningGreenBg))
                
                Spacer()
                
                if !vm.ocrText.isEmpty {
                    Text("\(vm.ocrText.count) 字符")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(SnapTheme.fclashCardBg)
                        .clipShape(Capsule())
                }
                
                Button(action: {
                    hudState.isPinned.toggle()
                }) {
                    Image(systemName: hudState.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(hudState.isPinned ? .white : .secondary)
                        .rotationEffect(.degrees(hudState.isPinned ? 0 : 45))
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(hudState.isPinned ? SnapTheme.accent : SnapTheme.fclashCardBg)
                        )
                }
                .buttonStyle(.plain)
                .help(hudState.isPinned ? "已固定常驻" : "锁定常驻（防止点击外部关闭）")
                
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
            
            // 2. 中部纯白 Bento 文本卡片
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SnapTheme.fclashCardBg)
                
                if vm.isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在调用 Apple Neural Engine 本地提取文字...")
                            .font(.system(size: 12.5, weight: .regular))
                            .tracking(0.2)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error = vm.errorMessage, vm.ocrText.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 22))
                            .foregroundColor(SnapTheme.warningAmber)
                        Text(error)
                            .font(.system(size: 12.5))
                            .lineSpacing(4)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TextEditor(text: $vm.ocrText)
                        .font(.system(size: 13.5, weight: .regular))
                        .lineSpacing(6)
                        .scrollContentBackground(.hidden)
                        .padding(14)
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
            
            // 3. 底部胶囊控制栏
            HStack(spacing: 8) {
                Button(action: vm.copyAll) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                        Text("复制全部")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(0.2)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(SnapTheme.accent)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.ocrText.isEmpty || vm.isLoading)
                
                Button(action: vm.copySingleLine) {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.compress.vertical")
                        Text("复制单行")
                    }
                    .font(.system(size: 12.5, weight: .regular))
                    .tracking(0.2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(SnapTheme.fclashCardBg)
                    .foregroundColor(.primary.opacity(0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.ocrText.isEmpty || vm.isLoading)
                
                Spacer()
                
                Button(action: vm.triggerAIOCR) {
                    HStack(spacing: 5) {
                        if vm.isAIStreaming {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text("AI 结构化提取")
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .tracking(0.2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(SnapTheme.aiPurple.opacity(0.12))
                    .foregroundColor(SnapTheme.aiPurple)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.isLoading || vm.isAIStreaming)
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
        // 外围留出 12pt 纯透明阴影呼吸边距，彻底杜绝任何矩形底边裁切伪影
        .padding(12)
        .onAppear {
            vm.start()
        }
    }
}

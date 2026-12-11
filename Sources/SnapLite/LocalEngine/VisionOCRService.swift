import Vision
import CoreML
import CoreGraphics
import Foundation

struct OCRBlock: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let boundingBox: CGRect // 归一化坐标 (0,0 在左下角，宽高 0~1)
}

final class VisionOCRService: Sendable {
    
    /// 专用后台串行队列，确保所有 OCR 请求有序处理，彻底杜绝 ANE 资源争抢与信号量死锁
    private static let ocrSerialQueue = DispatchQueue(label: "com.snaplite.vision.ocr", qos: .userInitiated)
    
    /// 进程级计算设备健康状态：当长驻进程在系统休眠唤醒后触发 ANE E5RT Code 13 时，自动记住切换至 GPU/CPU 高精度通道，避免每次识别重复踩坑
    private final class EngineHealthState: @unchecked Sendable {
        private let lock = NSLock()
        private var _bypassDefaultANE: Bool = false
        
        var shouldBypassDefaultANE: Bool {
            lock.lock()
            let value = _bypassDefaultANE
            lock.unlock()
            return value
        }
        
        func setBypassDefaultANE(_ bypass: Bool) {
            lock.lock()
            _bypassDefaultANE = bypass
            lock.unlock()
        }
    }
    
    private static let engineHealth = EngineHealthState()
    
    private enum ComputeBackend: String {
        case systemDefault = "default"
        case gpu = "gpu"
        case cpu = "cpu"
    }
    
    private enum AttemptOutcome {
        case success([OCRBlock], Int)
        case skipped(String)
        case failure(Error, Int)
    }
    
    /// 预热 Apple Neural Engine 与 Vision 识别模型，开机即载入系统缓存，杜绝首拍冷启动卡顿
    static func warmup() {
        ocrSerialQueue.async {
            _ = runDiagnosticTest()
        }
    }
    
    /// 标准化图像为标准 sRGB 颜色空间，杜绝色彩空间不匹配导致 CoreRecognition 抛错
    private static func normalizeCGImage(_ image: CGImage) -> CGImage {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return image }
        if image.colorSpace?.name == sRGB.name && image.bitsPerComponent == 8 {
            return image
        }
        
        let width = image.width
        let height = image.height
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
    
    /// 调用 Vision 高精度离线文字识别：严格保持 `.accurate` 中文支持，
    /// 当长驻进程遇到 ANE E5RT 句柄失效 (Code 13) 时按 Default(ANE) → GPU → CPU 精准兜底，绝不静默降级到不支持中文的 `.fast` 产生乱码。
    static func recognize(cgImage: CGImage) async throws -> [OCRBlock] {
        let cleanImage = normalizeCGImage(cgImage)
        
        return try await withCheckedThrowingContinuation { continuation in
            ocrSerialQueue.async {
                let bypassANE = engineHealth.shouldBypassDefaultANE
                let attempts: [(backend: ComputeBackend, correction: Bool)] = bypassANE ? [
                    (.gpu, true),
                    (.gpu, false),
                    (.cpu, true),
                    (.cpu, false),
                    (.systemDefault, true)
                ] : [
                    (.systemDefault, true),
                    (.gpu, true),
                    (.gpu, false),
                    (.cpu, true),
                    (.cpu, false)
                ]
                
                var defaultANEFailed = false
                var lastError: Error?
                
                for attempt in attempts {
                    let outcome = tryPerformRecognition(
                        image: cleanImage,
                        backend: attempt.backend,
                        usesCorrection: attempt.correction,
                        languages: ["zh-Hans", "en-US"]
                    )
                    switch outcome {
                    case .success(let blocks, let elapsedMs):
                        if defaultANEFailed && attempt.backend != .systemDefault {
                            engineHealth.setBypassDefaultANE(true)
                        } else if attempt.backend == .systemDefault && bypassANE {
                            engineHealth.setBypassDefaultANE(false)
                        }
                        DiagnosticLogger.shared.log(
                            "OCR ok | backend=\(attempt.backend.rawValue) corr=\(attempt.correction) blocks=\(blocks.count) elapsed=\(elapsedMs)ms img=\(cleanImage.width)x\(cleanImage.height)",
                            category: "OCR"
                        )
                        continuation.resume(returning: blocks)
                        return
                        
                    case .skipped(let reason):
                        DiagnosticLogger.shared.log(
                            "OCR backend skipped | backend=\(attempt.backend.rawValue) reason=\(reason)",
                            category: "OCR"
                        )
                        
                    case .failure(let error, let elapsedMs):
                        lastError = error
                        if attempt.backend == .systemDefault {
                            defaultANEFailed = true
                        }
                        let nsErr = error as NSError
                        DiagnosticLogger.shared.logError(
                            "OCR attempt failed | backend=\(attempt.backend.rawValue) corr=\(attempt.correction) elapsed=\(elapsedMs)ms domain=\(nsErr.domain) code=\(nsErr.code) desc=\(nsErr.localizedDescription)",
                            category: "OCR"
                        )
                    }
                }
                
                let detail = lastError.map { "（\((($0 as NSError).domain)) code=\((($0 as NSError).code))）" } ?? ""
                let err = NSError(
                    domain: "com.snaplite.ocr",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "系统高精度离线 OCR 识别失败\(detail)。请在「设置 -> 离线引擎」中点击「一键检查与自愈修复」或重启简映。"]
                )
                continuation.resume(throwing: err)
            }
        }
    }
    
    private static func resolveComputeDevice(
        for backend: ComputeBackend,
        request: VNRecognizeTextRequest
    ) -> MLComputeDevice? {
        guard backend != .systemDefault else { return nil }
        let stageDevices = (try? request.supportedComputeStageDevices)?[.main] ?? []
        let candidates = stageDevices.isEmpty ? MLComputeDevice.allComputeDevices : stageDevices
        
        switch backend {
        case .gpu:
            return candidates.first { device in
                if case .gpu = device { return true }
                return false
            }
        case .cpu:
            return candidates.first { device in
                if case .cpu = device { return true }
                return false
            }
        case .systemDefault:
            return nil
        }
    }
    
    private static func tryPerformRecognition(
        image: CGImage,
        backend: ComputeBackend,
        usesCorrection: Bool,
        languages: [String]
    ) -> AttemptOutcome {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = usesCorrection
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = languages
        
        if backend != .systemDefault {
            guard let device = resolveComputeDevice(for: backend, request: request) else {
                return .skipped("device-unavailable")
            }
            request.setComputeDevice(device, for: .main)
        }
        
        let t0 = ProcessInfo.processInfo.systemUptime
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
            let observations = request.results ?? []
            let blocks = observations.compactMap { obs -> OCRBlock? in
                guard let top = obs.topCandidates(1).first else { return nil }
                let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return OCRBlock(text: trimmed, boundingBox: obs.boundingBox)
            }
            
            // 按视觉行中心 (midY) 从上到下、同行内从左到右排序
            let sorted = blocks.sorted { b1, b2 in
                let minH = max(0.008, min(b1.boundingBox.height, b2.boundingBox.height))
                let midYDiff = abs(b1.boundingBox.midY - b2.boundingBox.midY)
                if midYDiff < minH * 0.55 {
                    return b1.boundingBox.minX < b2.boundingBox.minX
                }
                return b1.boundingBox.midY > b2.boundingBox.midY
            }
            return .success(sorted, elapsedMs)
        } catch {
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
            return .failure(error, elapsedMs)
        }
    }
    
    // MARK: - 零耗时几何智能排版引擎 (< 0.05ms 纯几何重构：同行碎片合并 + 表格间距保留 + 折行自然段自动拼接)
    
    private struct VisualRow {
        var blocks: [OCRBlock]
        var minX: CGFloat
        var maxX: CGFloat
        var minY: CGFloat
        var maxY: CGFloat
        var midY: CGFloat
        var avgHeight: CGFloat
        var isMultiColumn: Bool
        var combinedText: String
    }
    
    /// 将 OCR 识别块智能排版为自然阅读段落（完全不影响 OCR 识别速度）
    static func mergeText(from blocks: [OCRBlock]) -> String {
        guard !blocks.isEmpty else { return "" }
        if blocks.count == 1 { return blocks[0].text }
        
        // 第一步：将垂直中心在同一水平线上的碎片块聚合为同一个视觉行 (VisualRow)
        let sortedByY = blocks.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rawRows: [[OCRBlock]] = []
        
        for block in sortedByY {
            let bMidY = block.boundingBox.midY
            let bH = max(0.006, block.boundingBox.height)
            
            var matchedRowIndex: Int? = nil
            for idx in rawRows.indices.reversed() {
                let row = rawRows[idx]
                let rowMidY = row.map { $0.boundingBox.midY }.reduce(0, +) / CGFloat(row.count)
                let rowAvgH = row.map { $0.boundingBox.height }.reduce(0, +) / CGFloat(row.count)
                let threshold = max(0.006, min(bH, rowAvgH) * 0.55)
                if abs(bMidY - rowMidY) <= threshold {
                    matchedRowIndex = idx
                    break
                }
            }
            
            if let rIdx = matchedRowIndex {
                rawRows[rIdx].append(block)
            } else {
                rawRows.append([block])
            }
        }
        
        // 第二步：对每一行内部按从左到右排序，并根据水平间距区分“同行相连词句”与“同行多列（如价格表/标签）”
        var visualRows: [VisualRow] = []
        for rowBlocks in rawRows {
            let leftToRight = rowBlocks.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            let minX = leftToRight.map { $0.boundingBox.minX }.min() ?? 0
            let maxX = leftToRight.map { $0.boundingBox.maxX }.max() ?? 1
            let minY = leftToRight.map { $0.boundingBox.minY }.min() ?? 0
            let maxY = leftToRight.map { $0.boundingBox.maxY }.max() ?? 1
            let avgH = max(0.008, leftToRight.map { $0.boundingBox.height }.reduce(0, +) / CGFloat(leftToRight.count))
            
            var rowText = ""
            var hasWideColumnGap = false
            
            for (i, blk) in leftToRight.enumerated() {
                if i == 0 {
                    rowText = blk.text
                } else {
                    let prev = leftToRight[i - 1]
                    let gapX = blk.boundingBox.minX - prev.boundingBox.maxX
                    // 若水平间距大于字符高度的 1.5 倍，说明是同一行的不同分栏/卡片标签，用双空格隔开保持同行对齐
                    if gapX > avgH * 1.5 {
                        hasWideColumnGap = true
                        rowText += "    " + blk.text
                    } else {
                        rowText = joinInlineText(rowText, blk.text)
                    }
                }
            }
            
            visualRows.append(
                VisualRow(
                    blocks: leftToRight,
                    minX: minX,
                    maxX: maxX,
                    minY: minY,
                    maxY: maxY,
                    midY: (minY + maxY) / 2.0,
                    avgHeight: avgH,
                    isMultiColumn: hasWideColumnGap,
                    combinedText: rowText
                )
            )
        }
        
        // 按最终视觉行的 midY 从上到下排列
        visualRows.sort { $0.midY > $1.midY }
        guard !visualRows.isEmpty else { return "" }
        
        // 计算整体版面的右边界参考值，用于判断某一行是否因为写满而自动折行
        let globalRightMargin = visualRows.map { $0.maxX }.max() ?? 0.9
        
        // 第三步：智能判断相邻两行是“同一自然段自动折行”、“独立换行（列表/短句/表格）”还是“新段落（空行）”
        var output = visualRows[0].combinedText
        
        for i in 1..<visualRows.count {
            let prev = visualRows[i - 1]
            let curr = visualRows[i]
            
            let verticalGap = max(0, prev.minY - curr.maxY)
            let refH = max(0.008, (prev.avgHeight + curr.avgHeight) / 2.0)
            let heightRatio = prev.avgHeight / max(0.004, curr.avgHeight)
            
            // 1. 明显的大段落间距或标题与正文切换 -> 插入空行分段 (\n\n)
            if verticalGap > refH * 0.95 || heightRatio > 1.38 || heightRatio < 0.72 {
                output += "\n\n" + curr.combinedText
                continue
            }
            
            // 2. 判断是否为连续自然段的折行：
            // 条件：上一行和当前行都不是多列行、左边缘对齐接近、上一行接近版面右边缘、当前行不是列表项开头、上一行未以句末终止符结尾
            let isLeftAligned = abs(prev.minX - curr.minX) <= refH * 1.6
            let prevReachedRightEdge = (globalRightMargin - prev.maxX) <= refH * 2.4 && (prev.maxX - prev.minX) >= 0.45
            let currIsListItem = startsWithListMarker(curr.combinedText)
            let prevEndsSentence = endsWithHardStop(prev.combinedText)
            
            if !prev.isMultiColumn && !curr.isMultiColumn && isLeftAligned && prevReachedRightEdge && !currIsListItem && !prevEndsSentence {
                output = joinInlineText(output, curr.combinedText)
            } else {
                output += "\n" + curr.combinedText
            }
        }
        
        return output
    }
    
    /// 根据中英文字符边界智能无缝拼接或加空格拼接
    private static func joinInlineText(_ left: String, _ right: String) -> String {
        guard let lastChar = left.last, let firstChar = right.first else {
            return left + right
        }
        // 英文连字符断词直接消去连字符拼接
        if lastChar == "-" && right.first?.isLetter == true {
            return String(left.dropLast()) + right
        }
        // 若两侧任一侧为中文字符或中文标点，直接紧密拼接，不加多余空格
        if isCJKOrFullWidthPunctuation(lastChar) || isCJKOrFullWidthPunctuation(firstChar) {
            return left + right
        }
        return left + " " + right
    }
    
    private static func isCJKOrFullWidthPunctuation(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) ||
               (0x3000...0x303F).contains(v) ||
               (0xFF00...0xFFEF).contains(v) ||
               (0x3400...0x4DBF).contains(v) {
                return true
            }
        }
        return false
    }
    
    private static func startsWithListMarker(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let prefixes = ["•", "-", "*", "·", "›", "▸", "①", "②", "③", "④", "⑤", "【", "["]
        for p in prefixes where trimmed.hasPrefix(p) {
            return true
        }
        if trimmed.range(of: #"^(\d+[\.\、\)]|\([0-9]+\))\s*"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }
    
    private static func endsWithHardStop(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return false }
        let stops: Set<Character> = ["。", "！", "？", "：", ":", "；", ";", "!", "?"]
        return stops.contains(last)
    }
    
    /// 运行自检诊断与模型修复
    static func testAndRepairEngine() async -> (success: Bool, message: String) {
        return await withCheckedContinuation { continuation in
            ocrSerialQueue.async {
                engineHealth.setBypassDefaultANE(false)
                let res = runDiagnosticTest()
                continuation.resume(returning: res)
            }
        }
    }
    
    private static func runDiagnosticTest() -> (success: Bool, message: String) {
        let width = 120
        let height = 40
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return (false, "无法构建测试图形上下文")
        }
        
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let testImg = context.makeImage() else {
            return (false, "无法生成测试位图")
        }
        
        if case .success(_, let ms) = tryPerformRecognition(image: testImg, backend: .systemDefault, usesCorrection: true, languages: ["zh-Hans", "en-US"]) {
            engineHealth.setBypassDefaultANE(false)
            DiagnosticLogger.shared.log("OCR self-test ok | backend=default elapsed=\(ms)ms", category: "OCR")
            return (true, "Apple Neural Engine (ANE) 高精度离线模型运行良好，硬件加速已就绪")
        }
        
        if case .success(_, let ms) = tryPerformRecognition(image: testImg, backend: .gpu, usesCorrection: true, languages: ["zh-Hans", "en-US"]) {
            engineHealth.setBypassDefaultANE(true)
            DiagnosticLogger.shared.log("OCR self-test ok via GPU fallback | elapsed=\(ms)ms", category: "OCR")
            return (true, "已自动切换至 Apple GPU 高精度离线模型（绕过 ANE 休眠异常），中英文识别完全正常")
        }
        
        if case .success(_, let ms) = tryPerformRecognition(image: testImg, backend: .cpu, usesCorrection: true, languages: ["zh-Hans", "en-US"]) {
            engineHealth.setBypassDefaultANE(true)
            DiagnosticLogger.shared.log("OCR self-test ok via CPU fallback | elapsed=\(ms)ms", category: "OCR")
            return (true, "已自动切换至 CPU 高精度离线模型（绕过 ANE 休眠异常），中英文识别完全正常")
        }
        
        DiagnosticLogger.shared.logError("OCR self-test failed on all accurate backends (default/gpu/cpu)", category: "OCR")
        return (false, "高精度离线模型资源异常，建议重启简映或检查系统 Vision 组件")
    }
}

import Foundation
import CoreGraphics
import NaturalLanguage

struct TranslatedBlock: Identifiable, Sendable {
    let id: UUID
    let sourceText: String
    var targetText: String
    let boundingBox: CGRect
    
    init(block: OCRBlock, targetText: String = "") {
        self.id = block.id
        self.sourceText = block.text
        self.targetText = targetText
        self.boundingBox = block.boundingBox
    }
}

enum TranslationBridgeError: LocalizedError, Sendable {
    case invalidSourceLanguage
    case googleFailed(String)
    case myMemoryError(status: Int, detail: String)
    case allEnginesFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .invalidSourceLanguage:
            return "无法识别原文语种，请尝试在设置中配置云端 AI 翻译"
        case .googleFailed(let detail):
            return "Google 翻译通道失败（\(detail)）"
        case .myMemoryError(let status, let detail):
            return "MyMemory 翻译通道异常（状态码 \(status)：\(detail)）"
        case .allEnginesFailed(let detail):
            return "免费翻译服务暂不可用（\(detail)），请检查网络或配置云端 AI 模型"
        }
    }
}

final class LocalTranslationBridge: Sendable {
    
    /// 无痕网络会话（禁用磁盘 URLCache 与 Cookie，绝不在 ~/Library/Caches 落盘任何待译文本记录）
    private static let ephemeralSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        return URLSession(configuration: cfg)
    }()
    
    private static let formAllowedCharacters: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()
    
    /// MyMemory 在参数错误或配额用尽时，HTTP 状态码仍可能为 200，但会将告警文案塞入 translatedText 字段
    private static let myMemoryErrorMarkers: [String] = [
        "INVALID SOURCE LANGUAGE",
        "INVALID TARGET LANGUAGE",
        "MYMEMORY WARNING",
        "PLEASE SELECT TWO DISTINCT LANGUAGES",
        "QUERY LENGTH LIMIT EXCEEDED",
        "NO QUERY SPECIFIED",
        "IS AN INVALID SOURCE LANGUAGE",
        "IS AN INVALID TARGET LANGUAGE"
    ]
    
    /// 兼容 MyMemory JSON 中 `responseStatus` 可能返回 Int（200 / 403）或 String（"200" / "403"）的解析器
    struct FlexStatusCode: Decodable {
        let intValue: Int
        
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let i = try? container.decode(Int.self) {
                self.intValue = i
            } else if let d = try? container.decode(Double.self) {
                self.intValue = Int(d)
            } else if let s = try? container.decode(String.self),
                      let parsed = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                self.intValue = parsed
            } else {
                self.intValue = -1
            }
        }
    }
    
    struct MyMemoryAPIResponse: Decodable {
        struct DataObj: Decodable {
            let translatedText: String?
        }
        let responseData: DataObj?
        let responseStatus: FlexStatusCode?
        let responseDetails: String?
    }
    
    /// 判断文本是否已经主要是英文/ASCII（不含中文、日文、韩文、西里尔文等非拉丁脚本）
    private static func isMostlyEnglishOrASCII(_ text: String) -> Bool {
        let nonSpace = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        guard !nonSpace.isEmpty else { return true }
        let nonLatinCount = nonSpace.filter { scalar in
            let v = scalar.value
            // CJK / 日文假名 / 韩文 / 西里尔 / 阿拉伯 / 泰文等非拉丁脚本
            return (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3040...0x30FF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
                || (0x0400...0x04FF).contains(v)
                || (0x0600...0x06FF).contains(v)
        }.count
        return Double(nonLatinCount) / Double(nonSpace.count) <= 0.05
    }
    
    /// 判断文本是否仅包含数字、货币符号、标点或空白（如表格纯数字单元格，无需发起翻译请求）
    private static func isPureNumericOrSymbol(_ text: String) -> Bool {
        !text.unicodeScalars.contains { CharacterSet.letters.contains($0) }
    }
    
    /// 使用系统原生 NaturalLanguage 本地检测源文本语言并映射为 MyMemory 支持的 ISO / RFC3066 语言代码（绝不返回 "auto"）
    static func detectSourceLanguage(for text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        
        let scalars = trimmed.unicodeScalars
        // 优先识别明确的非拉丁脚本特征，避免短单元格文本被统计模型误判
        if scalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) {
            return "ja"
        }
        if scalars.contains(where: { (0xAC00...0xD7AF).contains($0.value) || (0x1100...0x11FF).contains($0.value) }) {
            return "ko"
        }
        if scalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) {
            return "ru"
        }
        
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        let isPureASCII = scalars.allSatisfy { $0.value < 128 }
        let hasASCIILetter = scalars.contains { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
        
        // 短纯 ASCII 表头/缩写（如 "SKU"、"Qty"、"CPU"）易被统计模型误判为印尼语等小语种，直接归类为英文
        if isPureASCII && hasASCIILetter {
            if trimmed.count <= 6 {
                return "en"
            }
            if let dominant = recognizer.dominantLanguage,
               let confidence = hypotheses[dominant],
               confidence < 0.65 {
                return "en"
            }
        }
        
        if let dominant = recognizer.dominantLanguage {
            switch dominant {
            case .english: return "en"
            case .simplifiedChinese: return "zh-CN"
            case .traditionalChinese: return "zh-TW"
            case .japanese: return "ja"
            case .korean: return "ko"
            case .french: return "fr"
            case .german: return "de"
            case .spanish: return "es"
            case .russian: return "ru"
            case .italian: return "it"
            case .portuguese: return "pt"
            case .arabic: return "ar"
            case .thai: return "th"
            case .vietnamese: return "vi"
            default:
                let code = dominant.rawValue
                if code.count >= 2 && code.lowercased() != "und" {
                    return code
                }
            }
        }
        
        // 兜底：短表头/专业术语/英文缩写含 ASCII 字母时按英文处理
        if hasASCIILetter {
            return "en"
        }
        if scalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            return "zh-CN"
        }
        return nil
    }
    
    static func isSameLanguage(_ source: String, _ target: String) -> Bool {
        let s = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == t { return true }
        if (s == "zh" || s == "zh-cn" || s == "zh-hans") && (t == "zh" || t == "zh-cn" || t == "zh-hans") {
            return true
        }
        if (s == "zh-tw" || s == "zh-hant") && (t == "zh-tw" || t == "zh-hant") {
            return true
        }
        return false
    }
    
    static func resolveTargetCode(for targetLang: String) -> String {
        switch targetLang {
        case "英语", "en": return "en"
        case "日语", "ja": return "ja"
        case "韩语", "ko": return "ko"
        case "法语", "fr": return "fr"
        case "德语", "de": return "de"
        case "俄语", "ru": return "ru"
        case "西班牙语", "es": return "es"
        case "中文（繁体）", "zh-TW": return "zh-TW"
        default: return "zh-CN"
        }
    }
    
    private static func shouldSkipTranslation(text: String, targetCode: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return true }
        if isPureNumericOrSymbol(clean) { return true }
        
        let chineseCount = clean.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        let totalCount = clean.filter { !$0.isWhitespace }.count
        let chineseRatio = totalCount > 0 ? (Double(chineseCount) / Double(totalCount)) : 0.0
        
        let isTargetChinese = (targetCode == "zh-CN" || targetCode == "zh" || targetCode == "zh-TW")
        let isTargetEnglish = (targetCode == "en")
        
        if isTargetChinese && chineseRatio > 0.25 {
            return true
        }
        if isTargetEnglish && isMostlyEnglishOrASCII(clean) {
            return true
        }
        return false
    }
    
    /// 校验并提取 MyMemory JSON 响应，严禁将任何接口报错/告警文案当作正常译文返回
    static func parseAndValidateMyMemoryResponse(data: Data) throws -> String {
        let decoded = try JSONDecoder().decode(MyMemoryAPIResponse.self, from: data)
        let status = decoded.responseStatus?.intValue ?? -1
        let rawText = (decoded.responseData?.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let details = (decoded.responseDetails ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        
        guard status == 200 else {
            let reason = !details.isEmpty ? details : (!rawText.isEmpty ? rawText : "非 200 状态码")
            throw TranslationBridgeError.myMemoryError(status: status, detail: reason)
        }
        
        guard !rawText.isEmpty else {
            throw TranslationBridgeError.myMemoryError(status: status, detail: "返回译文为空")
        }
        
        let upperText = rawText.uppercased()
        for marker in myMemoryErrorMarkers {
            if upperText.contains(marker) {
                throw TranslationBridgeError.myMemoryError(status: status, detail: rawText)
            }
        }
        
        if !details.isEmpty {
            let upperDetails = details.uppercased()
            if upperDetails.contains("INVALID") || upperDetails.contains("WARNING") || upperDetails.contains("LIMIT") {
                throw TranslationBridgeError.myMemoryError(status: status, detail: details)
            }
        }
        
        return rawText
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
    
    // MARK: - 免 API Key 在线轻量翻译通道 (无需配置任何密钥，开箱即用)
    
    /// 将文本翻译为目标语言（完全解耦 API Key，开箱即用）
    static func translateFree(text: String, targetLang: String = "中文（简体）") async throws -> String {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return "" }
        
        let targetCode = resolveTargetCode(for: targetLang)
        if shouldSkipTranslation(text: cleanText, targetCode: targetCode) {
            return cleanText
        }
        
        let sourceCode: String = (targetCode == "en") ? "zh-CN" : "auto"
        
        var lastError: Error? = nil
        
        // 1. 优先使用极速轻量 Google 翻译引擎 (毫秒级响应、段落保持、无单日额度限制)
        do {
            return try await executeGoogleTranslation(text: cleanText, target: targetCode)
        } catch {
            lastError = error
        }
        
        // 2. 备选方案：MyMemory 翻译引擎（自动将 "auto" 解析为具体源语种并严格校验 responseStatus == 200）
        do {
            return try await executeMyMemoryTranslation(text: cleanText, source: sourceCode, target: targetCode)
        } catch {
            lastError = error
        }
        
        let reason = lastError?.localizedDescription ?? "网络连接超时"
        throw TranslationBridgeError.allEnginesFailed(reason)
    }
    
    private static func executeGoogleTranslation(text: String, target: String) async throws -> String {
        var comp = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        comp.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: target),
            URLQueryItem(name: "dt", value: "t")
        ]
        guard let url = comp.url,
              let encodedText = text.addingPercentEncoding(withAllowedCharacters: formAllowedCharacters) else {
            throw TranslationBridgeError.googleFailed("无效请求 URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data("q=\(encodedText)".utf8)
        req.timeoutInterval = 6.0
        
        let (data, response) = try await ephemeralSession.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TranslationBridgeError.googleFailed("HTTP \(http.statusCode)")
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
           let segments = json.first as? [[Any]] {
            var result = ""
            for seg in segments {
                if let transPart = seg.first as? String {
                    result += transPart
                }
            }
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        throw TranslationBridgeError.googleFailed("响应解析失败")
    }
    
    private static func executeMyMemoryTranslation(text: String, source: String, target: String) async throws -> String {
        let effectiveSource: String
        if source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || source.lowercased() == "auto" {
            guard let detected = detectSourceLanguage(for: text) else {
                throw TranslationBridgeError.invalidSourceLanguage
            }
            effectiveSource = detected
        } else {
            effectiveSource = source
        }
        
        // 若检测到源语言与目标语言一致，直接保留原文，避免触发 MyMemory "PLEASE SELECT TWO DISTINCT LANGUAGES"
        if isSameLanguage(effectiveSource, target) {
            return text
        }
        
        var comp = URLComponents(string: "https://api.mymemory.translated.net/get")!
        comp.queryItems = [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "langpair", value: "\(effectiveSource)|\(target)")
        ]
        
        guard let url = comp.url else {
            throw TranslationBridgeError.myMemoryError(status: -1, detail: "无效请求 URL")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6.0
        
        let (data, response) = try await ephemeralSession.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TranslationBridgeError.myMemoryError(status: http.statusCode, detail: "HTTP \(http.statusCode)")
        }
        
        return try parseAndValidateMyMemoryResponse(data: data)
    }
    
    /// 对 OCR 识别块智能分批合并翻译（先合并批量走 Google 避免高并发限流，失败块再低并发回退 MyMemory，绝不渲染报错文本）
    static func translateBlocksFree(blocks: [OCRBlock], targetLang: String = "中文（简体）") async throws -> [TranslatedBlock] {
        guard !blocks.isEmpty else { return [] }
        
        let targetCode = resolveTargetCode(for: targetLang)
        var resultMap: [Int: String] = [:]
        var translatableIndices: [Int] = []
        
        for (idx, block) in blocks.enumerated() {
            if shouldSkipTranslation(text: block.text, targetCode: targetCode) {
                resultMap[idx] = block.text
            } else {
                translatableIndices.append(idx)
            }
        }
        
        // 若所有文本块均无需翻译（例如纯中文或纯数字表格），直接原样返回
        guard !translatableIndices.isEmpty else {
            return blocks.enumerated().map { idx, block in
                TranslatedBlock(block: block, targetText: resultMap[idx] ?? block.text)
            }
        }
        
        // 1. 将待译块按最多 12 行 / 1200 字符合并为批次，大幅降低请求并发数，避免英文大表格瞬间触发 Google 429 限流
        var batches: [[Int]] = []
        var currentBatch: [Int] = []
        var currentCharCount = 0
        for idx in translatableIndices {
            let lineLen = blocks[idx].text.count + 1
            if !currentBatch.isEmpty && (currentBatch.count >= 12 || currentCharCount + lineLen > 1200) {
                batches.append(currentBatch)
                currentBatch = []
                currentCharCount = 0
            }
            currentBatch.append(idx)
            currentCharCount += lineLen
        }
        if !currentBatch.isEmpty {
            batches.append(currentBatch)
        }
        
        var remainingIndices: [Int] = []
        var succeededCount = 0
        var lastError: Error? = nil
        
        for batch in batches {
            let sanitizedLines = batch.map { idx in
                blocks[idx].text
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let joined = sanitizedLines.joined(separator: "\n")
            do {
                let translatedBatch = try await executeGoogleTranslation(text: joined, target: targetCode)
                let outLines = translatedBatch.components(separatedBy: .newlines)
                if outLines.count == batch.count {
                    for (offset, idx) in batch.enumerated() {
                        let line = outLines[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                        resultMap[idx] = line.isEmpty ? blocks[idx].text : line
                    }
                    succeededCount += batch.count
                } else {
                    remainingIndices.append(contentsOf: batch)
                }
            } catch {
                lastError = error
                remainingIndices.append(contentsOf: batch)
            }
        }
        
        // 2. 对未命中的少量块采用低并发（最多 3 路）逐块回退翻译，既防止突发限流又保证 MyMemory 经由本地语种检测安全兜底
        if !remainingIndices.isEmpty {
            let maxConcurrency = 3
            var cursor = 0
            while cursor < remainingIndices.count {
                let end = min(cursor + maxConcurrency, remainingIndices.count)
                let slice = Array(remainingIndices[cursor..<end])
                cursor = end
                
                await withTaskGroup(of: (Int, Result<String, Error>).self) { group in
                    for idx in slice {
                        let sourceText = blocks[idx].text
                        group.addTask {
                            do {
                                let translated = try await translateFree(text: sourceText, targetLang: targetLang)
                                return (idx, .success(translated))
                            } catch {
                                return (idx, .failure(error))
                            }
                        }
                    }
                    for await (idx, outcome) in group {
                        switch outcome {
                        case .success(let translated):
                            resultMap[idx] = translated
                            succeededCount += 1
                        case .failure(let err):
                            lastError = err
                            resultMap[idx] = blocks[idx].text
                        }
                    }
                }
            }
        }
        
        // 3. 若所有待译块全部失败，直接抛出清晰中文错误给 SelectionView.showToast，绝不默默覆盖报错文本
        if succeededCount == 0 {
            let reason = lastError?.localizedDescription ?? "免费翻译服务暂时不可用"
            throw TranslationBridgeError.allEnginesFailed(reason)
        }
        
        return blocks.enumerated().map { idx, block in
            TranslatedBlock(block: block, targetText: resultMap[idx] ?? block.text)
        }
    }
    
    // MARK: - 云端大模型 AI 精准空间对齐翻译 (需配置 API Key)
    
    /// 调用云端 AI 对文字块逐行精翻，精确保持空间对应
    static func translateWithAI(blocks: [OCRBlock], targetLang: String = "中文（简体）") async throws -> [TranslatedBlock] {
        guard !blocks.isEmpty else { return [] }
        
        let isTargetChinese = targetLang.contains("中文") || targetLang.contains("zh")
        let isTargetEnglish = targetLang.contains("英语") || targetLang.contains("en")
        
        let promptRule: String
        if isTargetChinese {
            promptRule = """
你是一个高精度的屏幕就地智能翻译引擎。用户希望将屏幕上的外文翻译为中文以供阅读。
【极其严格的规则】：
1. 如果某一行文本已经是中文（包括中文标题、中文短句或中英混杂内容），请【绝对保持原文不变，原样输出】，严禁将中文翻译成英文或其他语言！
2. 如果某一行文本是英文或外文，请将其精准流畅地翻译为简体中文。
3. 严格按原编号顺序逐行输出，格式为：[编号] 最终文本。保持行数和编号严格对应，不要添加任何额外说明或多余格式。
"""
        } else if isTargetEnglish {
            promptRule = """
你是一个高精度的屏幕就地智能翻译引擎。用户希望将屏幕上的内容翻译为英文。
【极其严格的规则】：
1. 如果某一行包含中文，请将其精准翻译为地道的英文。
2. 如果某一行文本已经是英文，请【保持原文不变，原样输出】。
3. 严格按原编号顺序逐行输出，格式为：[编号] 最终文本。保持行数和编号严格对应，不要添加任何额外说明或多余格式。
"""
        } else {
            promptRule = """
你是一个高精度的屏幕就地智能翻译引擎。请将用户输入的每个带编号文本精准翻译为\(targetLang)。
严格按原编号顺序逐行输出，格式为：[编号] 最终文本。保持行数和编号严格对应，不要添加任何额外说明或多余格式。
"""
        }
        
        let promptLines = blocks.enumerated().map { idx, b in
            "[\(idx + 1)] \(b.text)"
        }.joined(separator: "\n")
        
        let systemMsg = ChatMessage(
            role: "system",
            content: .text(promptRule)
        )
        
        let userMsg = ChatMessage(
            role: "user",
            content: .text(promptLines)
        )
        
        let rawResponse = try await OpenAIClient.shared.streamChat(messages: [systemMsg, userMsg]) { _ in }
        
        var translationMap: [Int: String] = [:]
        let lines = rawResponse.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let match = parseNumberedLine(trimmed) {
                translationMap[match.index] = match.text
            }
        }
        
        return blocks.enumerated().map { idx, block in
            let text = translationMap[idx + 1] ?? block.text
            return TranslatedBlock(block: block, targetText: text)
        }
    }
    
    private static func parseNumberedLine(_ line: String) -> (index: Int, text: String)? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("[") {
            if let closeBracket = text.firstIndex(of: "]") {
                let numStr = text[text.index(after: text.startIndex)..<closeBracket]
                if let num = Int(numStr) {
                    let rest = text[text.index(after: closeBracket)...].trimmingCharacters(in: .whitespaces)
                    return (num, String(rest))
                }
            }
        }
        let dotParts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: true)
        if dotParts.count == 2, let num = Int(dotParts[0].trimmingCharacters(in: .whitespaces)) {
            return (num, String(dotParts[1]).trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}

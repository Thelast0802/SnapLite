import Foundation
import CoreGraphics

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
    
    // MARK: - 免 API Key 在线轻量翻译通道 (无需配置任何密钥，开箱即用)
    
    /// 将文本翻译为目标语言（完全解耦 API Key，开箱即用）
    static func translateFree(text: String, targetLang: String = "中文（简体）") async throws -> String {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return "" }
        
        // 严格计算中文字符占比与语种特征
        let chineseCount = cleanText.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        let totalCount = cleanText.filter { !$0.isWhitespace }.count
        let chineseRatio = totalCount > 0 ? (Double(chineseCount) / Double(totalCount)) : 0.0
        
        let targetCode: String
        switch targetLang {
        case "英语", "en": targetCode = "en"
        case "日语", "ja": targetCode = "ja"
        case "韩语", "ko": targetCode = "ko"
        case "法语", "fr": targetCode = "fr"
        case "德语", "de": targetCode = "de"
        case "俄语", "ru": targetCode = "ru"
        case "西班牙语", "es": targetCode = "es"
        case "中文（繁体）", "zh-TW": targetCode = "zh-TW"
        default: targetCode = "zh-CN"
        }
        
        let isTargetChinese = (targetCode == "zh-CN" || targetCode == "zh" || targetCode == "zh-TW")
        let isTargetEnglish = (targetCode == "en")
        
        // 核心智能逻辑：
        // 1. 如果目标是中文（默认模式）：中英混杂时仅翻译英文，原文中的中文保持原貌，绝对不翻译成英文！
        if isTargetChinese && chineseRatio > 0.25 {
            return cleanText
        }
        
        // 2. 如果目标是英文（用户手动选择）：原文已是纯英文/ASCII 时无需翻译，直接保留
        if isTargetEnglish && isMostlyEnglishOrASCII(cleanText) {
            return cleanText
        }
        
        let finalTarget: String
        let sourceCode: String
        if isTargetChinese {
            sourceCode = "auto"
            finalTarget = "zh-CN"
        } else if isTargetEnglish {
            sourceCode = "zh-CN"
            finalTarget = "en"
        } else {
            sourceCode = "auto"
            finalTarget = targetCode
        }
        
        // 1. 优先使用极速轻量 Google 翻译引擎 (毫秒级响应、段落保持、无单日额度限制)
        if let gRes = try? await executeGoogleTranslation(text: cleanText, target: finalTarget) {
            return gRes
        }
        
        // 2. 备选方案：MyMemory 翻译引擎
        if let mRes = try? await executeMyMemoryTranslation(text: cleanText, source: sourceCode, target: finalTarget) {
            return mRes
        }
        
        return cleanText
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
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("q=\(encodedText)".utf8)
        req.timeoutInterval = 6.0
        
        let (data, _) = try await ephemeralSession.data(for: req)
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
        throw NSError(domain: "GoogleTrans", code: -1, userInfo: nil)
    }
    
    private static func executeMyMemoryTranslation(text: String, source: String, target: String) async throws -> String {
        var comp = URLComponents(string: "https://api.mymemory.translated.net/get")!
        comp.queryItems = [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "langpair", value: "\(source)|\(target)")
        ]
        
        guard let url = comp.url else { return text }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6.0
        
        let (data, _) = try await ephemeralSession.data(for: req)
        struct Resp: Decodable {
            struct DataObj: Decodable {
                let translatedText: String
            }
            let responseData: DataObj
        }
        
        let decoded = try JSONDecoder().decode(Resp.self, from: data)
        var result = decoded.responseData.translatedText
        result = result.replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        return result
    }
    
    /// 对 OCR 识别块并发批量就地翻译（免配置 API Key）
    static func translateBlocksFree(blocks: [OCRBlock], targetLang: String = "中文（简体）") async throws -> [TranslatedBlock] {
        guard !blocks.isEmpty else { return [] }
        
        let isTargetChinese = targetLang.contains("中文") || targetLang.contains("zh")
        let isTargetEnglish = targetLang.contains("英语") || targetLang.contains("en")
        
        return try await withThrowingTaskGroup(of: (Int, String).self) { group in
            for (idx, block) in blocks.enumerated() {
                group.addTask {
                    let clean = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let chineseCount = clean.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
                    let totalCount = clean.filter { !$0.isWhitespace }.count
                    let chineseRatio = totalCount > 0 ? (Double(chineseCount) / Double(totalCount)) : 0.0
                    
                    // 中英混杂智能逻辑：默认只翻译英文，原文中的中文保持不动
                    if isTargetChinese && chineseRatio > 0.25 {
                        return (idx, block.text)
                    }
                    if isTargetEnglish && isMostlyEnglishOrASCII(clean) {
                        return (idx, block.text)
                    }
                    
                    let trans = (try? await translateFree(text: block.text, targetLang: targetLang)) ?? block.text
                    return (idx, trans)
                }
            }
            
            var resultMap: [Int: String] = [:]
            for try await (idx, trans) in group {
                resultMap[idx] = trans
            }
            
            return blocks.enumerated().map { idx, block in
                TranslatedBlock(block: block, targetText: resultMap[idx] ?? block.text)
            }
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

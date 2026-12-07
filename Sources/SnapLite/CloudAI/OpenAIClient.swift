import Foundation

struct ChatMessage: Codable, Sendable {
    let role: String
    let content: ChatContent
    
    enum ChatContent: Codable, Sendable {
        case text(String)
        case multimodal([Part])
        
        struct Part: Codable, Sendable {
            let type: String
            let text: String?
            let image_url: ImageURL?
            
            struct ImageURL: Codable, Sendable {
                let url: String
            }
        }
        
        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let str):
                try container.encode(str)
            case .multimodal(let parts):
                try container.encode(parts)
            }
        }
        
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                self = .text(text)
            } else if let parts = try? container.decode([Part].self) {
                self = .multimodal(parts)
            } else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid chat content")
            }
        }
    }
}

enum OpenAIError: LocalizedError {
    case unconfigured
    case invalidURL
    case insecureURL
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    
    var errorDescription: String? {
        switch self {
        case .unconfigured:
            return "未配置 API Key，请在设置中配置云端 API。"
        case .invalidURL:
            return "API 地址格式无效（请填写标准 https:// 服务地址，不含查询参数）。"
        case .insecureURL:
            return "安全保护已拦截明文 HTTP 地址：远程 API 必须使用 https://（仅本机 localhost / 127.0.0.1 允许使用 http://）。"
        case .httpError(let code, let msg):
            return "请求失败 (\(code)): \(msg)"
        case .emptyResponse:
            return "服务未返回任何内容。"
        }
    }
}

/// 跨源重定向安全守卫：禁止降级至非本地明文 HTTP，且跨域重定向时自动剥离 Authorization 头防止密钥外泄
private final class SafeRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url,
              let scheme = targetURL.scheme?.lowercased(),
              let targetHost = targetURL.host?.lowercased() else {
            completionHandler(nil)
            return
        }
        
        let isLoopback = OpenAIClient.isLoopbackHost(targetHost)
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            completionHandler(nil)
            return
        }
        
        var safeRequest = request
        let originalHost = task.originalRequest?.url?.host?.lowercased()
        if originalHost != targetHost {
            safeRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(safeRequest)
    }
}

final class OpenAIClient: Sendable {
    static let shared = OpenAIClient()
    
    private static let maxErrorBodyCharacters = 2048
    private let session: URLSession
    
    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        self.session = URLSession(configuration: cfg, delegate: SafeRedirectSessionDelegate(), delegateQueue: nil)
    }
    
    static func isLoopbackHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "[::1]"
    }
    
    /// 严格校验并构造 `/chat/completions` 接口 URL（拒绝明文远程 HTTP、URL 内嵌凭据及查询串污染）
    static func validatedChatCompletionsURL(from rawBaseURL: String) throws -> URL {
        var base = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") {
            base.removeLast()
        }
        guard !base.isEmpty, var comp = URLComponents(string: base) else {
            throw OpenAIError.invalidURL
        }
        guard comp.user == nil, comp.password == nil, comp.query == nil, comp.fragment == nil,
              let scheme = comp.scheme?.lowercased(),
              let host = comp.host, !host.isEmpty else {
            throw OpenAIError.invalidURL
        }
        
        if scheme == "https" {
            // 允许加密 HTTPS
        } else if scheme == "http" {
            guard isLoopbackHost(host) else {
                throw OpenAIError.insecureURL
            }
        } else {
            throw OpenAIError.invalidURL
        }
        
        var cleanPath = comp.path
        while cleanPath.hasSuffix("/") {
            cleanPath.removeLast()
        }
        if !cleanPath.hasSuffix("/chat/completions") {
            comp.path = cleanPath + "/chat/completions"
        } else {
            comp.path = cleanPath
        }
        
        guard let url = comp.url else {
            throw OpenAIError.invalidURL
        }
        return url
    }
    
    /// 对上游返回的错误消息做长度裁剪与敏感 Token 脱敏，防止服务端回显 API Key 暴露在界面或剪贴板
    static func sanitizeErrorMessage(_ raw: String) -> String {
        let clipped = raw.count > maxErrorBodyCharacters
            ? String(raw.prefix(maxErrorBodyCharacters)) + "…(truncated)"
            : raw
        var redacted = clipped.replacingOccurrences(
            of: #"sk-[A-Za-z0-9_-]{6,}"#,
            with: "sk-***",
            options: .regularExpression
        )
        redacted = redacted.replacingOccurrences(
            of: #"Bearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
            with: "Bearer ***",
            options: [.regularExpression, .caseInsensitive]
        )
        return redacted
    }
    
    func performDataRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
    
    /// 流式请求兼容 OpenAI 格式的 Chat Completion 接口
    func streamChat(
        messages: [ChatMessage],
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let config = AIConfig.shared
        guard config.isConfigured else {
            throw OpenAIError.unconfigured
        }
        
        let url = try Self.validatedChatCompletionsURL(from: config.baseURL)
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(config.cleanApiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        
        struct RequestBody: Encodable {
            let model: String
            let stream: Bool
            let messages: [ChatMessage]
        }
        
        let body = RequestBody(model: config.model, stream: true, messages: messages)
        request.httpBody = try JSONEncoder().encode(body)
        
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenAIError.emptyResponse
        }
        
        guard (200...299).contains(httpResponse.statusCode) else {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
                if errorBody.count >= Self.maxErrorBodyCharacters {
                    break
                }
            }
            throw OpenAIError.httpError(
                statusCode: httpResponse.statusCode,
                message: Self.sanitizeErrorMessage(errorBody)
            )
        }
        
        struct StreamChoiceDelta: Decodable {
            let content: String?
        }
        struct StreamChoice: Decodable {
            let delta: StreamChoiceDelta
        }
        struct StreamChunk: Decodable {
            let choices: [StreamChoice]?
        }
        
        var accumulated = ""
        for try await line in bytes.lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            
            let dataContent = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if dataContent == "[DONE]" {
                break
            }
            
            guard let jsonData = dataContent.data(using: .utf8) else { continue }
            if let chunk = try? JSONDecoder().decode(StreamChunk.self, from: jsonData),
               let token = chunk.choices?.first?.delta.content, !token.isEmpty {
                accumulated += token
                onToken(token)
            }
        }
        
        return accumulated
    }
}

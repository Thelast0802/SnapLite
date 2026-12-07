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
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    
    var errorDescription: String? {
        switch self {
        case .unconfigured:
            return "未配置 API Key，请在设置中配置云端 API。"
        case .invalidURL:
            return "API 地址格式无效。"
        case .httpError(let code, let msg):
            return "请求失败 (\(code)): \(msg)"
        case .emptyResponse:
            return "服务未返回任何内容。"
        }
    }
}

final class OpenAIClient: Sendable {
    static let shared = OpenAIClient()
    
    private init() {}
    
    /// 流式请求兼容 OpenAI 格式的 Chat Completion 接口
    func streamChat(
        messages: [ChatMessage],
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let config = AIConfig.shared
        guard config.isConfigured else {
            throw OpenAIError.unconfigured
        }
        
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasSuffix("/") {
            base.removeLast()
        }
        guard let url = URL(string: "\(base)/chat/completions") else {
            throw OpenAIError.invalidURL
        }
        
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
        
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw OpenAIError.emptyResponse
        }
        
        guard (200...299).contains(httpResponse.statusCode) else {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
            }
            throw OpenAIError.httpError(statusCode: httpResponse.statusCode, message: errorBody)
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

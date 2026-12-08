import Foundation

enum TranslateMode: String, CaseIterable, Identifiable {
    case smart
    case plain
    case explain

    var id: String { rawValue }

    var label: String {
        switch self {
        case .smart: return "智能翻译"
        case .plain: return "纯译文"
        case .explain: return "解释"
        }
    }

    var systemPrompt: String {
        switch self {
        case .smart:
            return """
            你是一位精通中英文与软件工程的划词翻译助手。请根据用户选中的文本自动选择最佳输出形式：
            1. 如果是单个英文单词或简短词组：第一行给出「音标 + 词性 + 核心中文释义」，接着给出 1-2 个简短自然的中英双语例句。
            2. 如果是英文句子或段落：直接给出流畅、地道的中文意译，保留专业技术术语或代码标识符原词（如 KV Cache、mmap、goroutine）。
            3. 如果是中文内容：直接翻译为自然、地道的英文。
            要求：排版紧凑清晰，不要寒暄，不要重复原文，不要解释你的翻译步骤。
            """
        case .plain:
            return """
            你是专业翻译引擎。英文译为流畅地道的中文，中文译为自然地道的英文，保留代码标识符与专业术语。只输出译文本身，不要任何前缀、说明或引号。
            """
        case .explain:
            return """
            你是资深软件工程师与技术顾问。请用简洁清晰的中文解释用户选中的代码片段、命令行、报错堆栈或专业术语：先一句话概括核心含义，再分点说明关键细节或常见排查方向。保持精炼，避免废话。
            """
        }
    }
}

struct TranslateMetrics {
    var ttftMs: Int?
    var tokensPerSec: Double?
    var totalChars: Int = 0
}

enum TranslateError: LocalizedError {
    case invalidEndpoint(String)
    case httpError(Int, String)
    case emptyInput

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let s): return "无效的 API 地址：\(s)"
        case .httpError(let code, let msg): return "HTTP \(code)：\(msg)"
        case .emptyInput: return "未检测到选中文本"
        }
    }
}

enum LLMTranslator {
    static func chatCompletionsURL(from base: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: "\(trimmed)/chat/completions")
    }

    static func modelsURL(from base: String) -> URL? {
        var trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.hasSuffix("/chat/completions") {
            trimmed = String(trimmed.dropLast("/chat/completions".count))
        }
        return URL(string: "\(trimmed)/models")
    }

    static func streamTranslate(
        text: String,
        mode: TranslateMode,
        endpoint: String,
        model: String,
        apiKey: String,
        onDelta: @escaping @MainActor (String) -> Void,
        onMetrics: @escaping @MainActor (TranslateMetrics) -> Void
    ) async throws {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TranslateError.emptyInput }
        guard let url = chatCompletionsURL(from: endpoint) else {
            throw TranslateError.invalidEndpoint(endpoint)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        let body: [String: Any] = [
            "model": model.trimmingCharacters(in: .whitespacesAndNewlines),
            "messages": [
                ["role": "system", "content": mode.systemPrompt],
                ["role": "user", "content": cleaned],
            ],
            "stream": true,
            "temperature": 0.2,
            "max_tokens": 2048,
            "reasoning_effort": "off",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let start = CFAbsoluteTimeGetCurrent()
        var firstTokenTime: CFAbsoluteTime?
        var chunkCount = 0
        var totalChars = 0

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var errBody = ""
            for try await line in bytes.lines {
                errBody += line
                if errBody.count > 300 { break }
            }
            throw TranslateError.httpError(http.statusCode, errBody)
        }

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }

            // 如果 llama-server 末帧附带 timings，直接取精准 tok/s
            if let timings = obj["timings"] as? [String: Any],
               let predTps = timings["predicted_per_second"] as? Double {
                let ttft = firstTokenTime.map { Int(($0 - start) * 1000) }
                let m = TranslateMetrics(ttftMs: ttft, tokensPerSec: predTps, totalChars: totalChars)
                await onMetrics(m)
            }

            guard let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let content = delta["content"] as? String,
                  !content.isEmpty
            else { continue }

            let now = CFAbsoluteTimeGetCurrent()
            if firstTokenTime == nil { firstTokenTime = now }
            chunkCount += 1
            totalChars += content.count
            await onDelta(content)

            let ttft = firstTokenTime.map { Int(($0 - start) * 1000) }
            let decodeSec = firstTokenTime.map { max(0.01, now - $0) } ?? 0.01
            let approxTps = chunkCount > 2 ? Double(chunkCount) / decodeSec : nil
            await onMetrics(TranslateMetrics(ttftMs: ttft, tokensPerSec: approxTps, totalChars: totalChars))
        }
    }

    static func testConnection(endpoint: String, apiKey: String) async -> Result<String, Error> {
        guard let url = modelsURL(from: endpoint) else {
            return .failure(TranslateError.invalidEndpoint(endpoint))
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let (data, resp) = try await URLSession.shared.data(for: req)
            let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(TranslateError.httpError(http.statusCode, "无法访问 /models"))
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = obj["data"] as? [[String: Any]],
               let firstId = list.first?["id"] as? String {
                return .success("连接成功（\(ms)ms）· 模型：\(firstId)")
            }
            return .success("连接成功（\(ms)ms）")
        } catch {
            return .failure(error)
        }
    }
}

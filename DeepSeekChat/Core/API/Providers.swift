import Foundation

/// Which wire format an endpoint speaks. The app's own types follow the DeepSeek format; the other two are
/// translated to and from it here, so stores and views stay the same.
enum APIKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepSeek, anthropic, openAI

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .deepSeek: "DeepSeek"
        case .anthropic: "Claude"
        case .openAI: "OpenAI"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .deepSeek: "https://api.deepseek.com"
        case .anthropic: "https://api.anthropic.com"
        case .openAI: "https://api.openai.com/v1"
        }
    }

    /// For profiles saved before the type could be chosen.
    static func detect(_ baseURL: String) -> APIKind {
        let value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let host = URL(string: value.contains("://") ? value : "https://" + value)?.host
        switch host {
        case "api.anthropic.com": return .anthropic
        case "api.openai.com": return .openAI
        default: return .deepSeek
        }
    }

    /// An uploaded file's id works only with the kind of service that issued it.
    func canUse(fileId: String) -> Bool {
        switch self {
        case .deepSeek: !fileId.hasPrefix("inline:") && !fileId.hasPrefix(ClaudeFormat.idPrefix)
        case .anthropic: fileId.hasPrefix(ClaudeFormat.idPrefix)
        case .openAI: true
        }
    }

    var supportsThinking: Bool { self != .openAI }
    var supportsSearch: Bool { self != .openAI }
    var supportsSpeech: Bool { self != .anthropic }
    var supportsBalance: Bool { self == .deepSeek }
}

/// A local original sent inside the request, for endpoints without a file store.
struct InlineFile: Hashable, Sendable {
    var name: String
    var mimeType: String
    var data: Data
}

// MARK: - Shared helpers

/// The request as plain JSON, as the DeepSeek format would send it.
private func jsonObject(_ body: CreateMessageRequest) throws -> [String: Any] {
    let data = try JSONEncoder().encode(body)
    return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
}

/// Blocks of a message whose content may be a plain string.
private func blocks(_ content: Any?) -> [[String: Any]] {
    if let text = content as? String { return text.isEmpty ? [] : [["type": "text", "text": text]] }
    return content as? [[String: Any]] ?? []
}

private let continueInstruction = "Continue your previous reply from exactly where it stopped."

// MARK: - Claude

enum ClaudeFormat {
    static let version = "2026-10-21"
    /// Marks a file id as Claude's, so it is never sent to another service.
    static let idPrefix = "claude:"

    /// Claude reads PDFs, plain text and four image formats. Any other text goes up as plain text.
    static func uploadType(filename: String, mimeType: String, data: Data) throws -> String {
        if ["image/jpeg", "image/png", "image/gif", "image/webp", "application/pdf"].contains(mimeType) { return mimeType }
        if !mimeType.hasPrefix("image/"), String(data: data, encoding: .utf8) != nil { return "text/plain" }
        throw APIError(kind: .protocolError, message: "\(filename): Claude can't read this file type")
    }

    /// Models from before adaptive thinking take a token budget instead.
    static func usesThinkingBudget(_ model: String) -> Bool {
        ["claude-3", "claude-haiku-4", "claude-sonnet-4-0", "claude-sonnet-4-2", "claude-sonnet-4-5",
         "claude-opus-4-0", "claude-opus-4-1", "claude-opus-4-2", "claude-opus-4-5"].contains { model.hasPrefix($0) }
    }

    static func requestBody(_ body: CreateMessageRequest) throws -> [String: Any] {
        let source = try jsonObject(body)
        var messages: [[String: Any]] = []
        var reminder: String?

        func append(_ role: String, _ content: [[String: Any]]) {
            guard !content.isEmpty else { return }
            if let last = messages.last, last["role"] as? String == role {
                messages[messages.count - 1]["content"] = (last["content"] as? [[String: Any]] ?? []) + content
            } else {
                messages.append(["role": role, "content": content])
            }
        }

        for message in source["messages"] as? [[String: Any]] ?? [] {
            switch message["role"] as? String {
            case "latest_reminder":
                reminder = message["content"] as? String
            case "user":
                var content = blocks(message["content"]).map { block -> [String: Any] in
                    var block = block
                    if var file = block["source"] as? [String: Any], let id = file["file_id"] as? String,
                       id.hasPrefix(idPrefix) {
                        file["file_id"] = String(id.dropFirst(idPrefix.count))
                        block["source"] = file
                    }
                    return block
                }
                if let reminder {
                    content.insert(["type": "text", "text": "(Context: \(reminder))"], at: 0)
                }
                reminder = nil
                append("user", content)
            case "assistant":
                // Tool records and signatures belong to the service that wrote them; only the words go back.
                append("assistant", blocks(message["content"]).filter { $0["type"] as? String == "text" })
            default:
                break
            }
        }
        // No prefill here: ask for the continuation in words.
        if messages.last?["role"] as? String == "assistant" {
            append("user", [["type": "text", "text": continueInstruction]])
        }

        let model = body.model
        var result: [String: Any] = ["model": model, "max_tokens": 32000, "messages": messages, "stream": true]
        if let system = source["system"] as? String, !system.isEmpty { result["system"] = system }
        if body.thinking.type == "enabled" {
            if usesThinkingBudget(model) {
                result["thinking"] = ["type": "enabled", "budget_tokens": 16000]
            } else {
                result["thinking"] = ["type": "adaptive", "display": "summarized"]
                if let effort = body.outputConfig?.effort { result["output_config"] = ["effort": effort] }
            }
        }
        else if !usesThinkingBudget(model) {
            result["output_config"] = ["effort": "low"]
        }
        // The app's search switch declares the search tool; reading links comes with it.
        if body.tools.contains(.webSearch) {
            result["tools"] = [
                ["type": "web_search_20250305", "name": "web_search", "max_uses": 5],
                ["type": "web_fetch_20250910", "name": "web_fetch", "max_uses": 5],
            ]
        }
        return result
    }

    /// Turns Claude's stream into the app's events. Search queries arrive in pieces, so a tool call is held
    /// until its block ends.
    struct StreamTranslator {
        private var tools: [Int: (id: String, name: String, input: String)] = [:]
        private var kinds: [String: ServerToolKind] = [:]

        mutating func events(from data: Data) -> [MessageStreamEvent] {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = object["type"] as? String else { return [] }
            let index = object["index"] as? Int ?? 0
            let delta = object["delta"] as? [String: Any] ?? [:]
            switch type {
            case "message_start":
                return [.messageStart(id: (object["message"] as? [String: Any])?["id"] as? String, usage: nil)]
            case "content_block_start":
                return start(index, object["content_block"] as? [String: Any] ?? [:])
            case "content_block_delta":
                switch delta["type"] as? String {
                case "text_delta":
                    return [.contentBlockDelta(index: index, delta: .text(delta["text"] as? String ?? ""))]
                case "thinking_delta":
                    return [.contentBlockDelta(index: index, delta: .thinking(delta["thinking"] as? String ?? ""))]
                case "citations_delta":
                    let citation = delta["citation"] as? [String: Any] ?? [:]
                    guard let url = citation["url"] as? String else { return [] }
                    return [.contentBlockDelta(index: index, delta: .citation(
                        TextCitation(url: url, title: citation["title"] as? String)))]
                case "input_json_delta":
                    tools[index]?.input += delta["partial_json"] as? String ?? ""
                    return []
                default:
                    return []
                }
            case "content_block_stop":
                guard let tool = tools.removeValue(forKey: index) else { return [.contentBlockStop(index: index)] }
                let input = (try? JSONSerialization.jsonObject(with: Data(tool.input.utf8))) as? [String: Any] ?? [:]
                let block: ServerToolUseBlock
                if tool.name == "web_search" {
                    let query = input["query"] as? String ?? ""
                    block = ServerToolUseBlock(id: tool.id, name: "deepseek_web_search",
                                               input: .search(query: query, queries: [query]), kind: .search)
                } else {
                    block = ServerToolUseBlock(id: tool.id, name: "deepseek_read_url",
                                               input: .readLink(url: input["url"] as? String ?? ""), kind: .readLink)
                }
                kinds[tool.id] = block.kind
                return [.contentBlockStart(index: index, block: .serverToolUse(block)), .contentBlockStop(index: index)]
            case "message_delta":
                let reason: StopReason = switch delta["stop_reason"] as? String {
                case "max_tokens", "pause_turn", "model_context_window_exceeded": .maxTokens
                case "refusal": .refusal
                default: .endTurn
                }
                return [.messageDelta(stopReason: reason, title: nil, usage: nil)]
            case "message_stop":
                return [.messageStop]
            default:
                return []
            }
        }

        private mutating func start(_ index: Int, _ block: [String: Any]) -> [MessageStreamEvent] {
            switch block["type"] as? String {
            case "text":
                return [.contentBlockStart(index: index, block: .text(block["text"] as? String ?? "", citations: nil))]
            case "thinking":
                return [.contentBlockStart(index: index, block: .thinking(block["thinking"] as? String ?? "", signature: nil))]
            case "server_tool_use":
                let name = block["name"] as? String ?? ""
                guard name == "web_search" || name == "web_fetch", let id = block["id"] as? String else { return [] }
                tools[index] = (id, name, "")
                return []
            case "web_search_tool_result":
                guard let id = block["tool_use_id"] as? String else { return [] }
                let items: [WebSearchResultItem]
                if let list = block["content"] as? [[String: Any]] {
                    items = list.compactMap { item in
                        guard let url = item["url"] as? String else { return nil }
                        return .result(WebSearchResult(title: item["title"] as? String ?? url, url: url,
                                                       pageAge: nil))
                    }
                } else {
                    let code = (block["content"] as? [String: Any])?["error_code"] as? String
                    items = [.error(code: code ?? "unavailable")]
                }
                return [.contentBlockStart(index: index, block: .webSearchToolResult(
                    WebSearchToolResultBlock(toolUseId: id, content: items, kind: kinds[id] ?? .search))),
                        .contentBlockStop(index: index)]
            case "web_fetch_tool_result":
                guard let id = block["tool_use_id"] as? String else { return [] }
                let content = block["content"] as? [String: Any] ?? [:]
                let fetched: WebFetchContent
                if let url = content["url"] as? String {
                    let title = (content["content"] as? [String: Any])?["title"] as? String
                    fetched = .result(WebFetchResult(url: url, title: title, publishedAt: nil))
                } else {
                    fetched = .error(code: content["error_code"] as? String ?? "unavailable")
                }
                return [.contentBlockStart(index: index, block: .webFetchToolResult(
                    WebFetchToolResultBlock(toolUseId: id, content: fetched, kind: .readLink, signature: nil))),
                        .contentBlockStop(index: index)]
            default:
                return []
            }
        }
    }
}

// MARK: - OpenAI-compatible

enum OpenAIFormat {
    static let transcribeModel = "whisper-1"
    static let speechModel = "tts-1"

    static func requestBody(_ body: CreateMessageRequest) throws -> [String: Any] {
        let source = try jsonObject(body)
        var messages: [[String: Any]] = []
        if let system = source["system"] as? String, !system.isEmpty {
            messages.append(["role": "system", "content": system])
        }
        var reminder: String?
        let all = source["messages"] as? [[String: Any]] ?? []
        let question = all.lastIndex { $0["role"] as? String == "user" }
        for (index, message) in all.enumerated() {
            switch message["role"] as? String {
            case "latest_reminder":
                reminder = message["content"] as? String
            case "user":
                var parts: [[String: Any]] = []
                if let reminder { parts.append(["type": "text", "text": "(Context: \(reminder))"]) }
                reminder = nil
                for block in blocks(message["content"]) {
                    if let text = block["text"] as? String {
                        parts.append(["type": "text", "text": text])
                        continue
                    }
                    let id = (block["source"] as? [String: Any])?["file_id"] as? String ?? ""
                    parts.append(try part(body.inlineFiles[id], current: index == question))
                }
                let onlyText = parts.allSatisfy { $0["type"] as? String == "text" }
                // Many compatible servers accept only a string unless there is a picture.
                let content: Any = onlyText ? parts.compactMap { $0["text"] as? String }.joined(separator: "\n\n") : parts
                messages.append(["role": "user", "content": content])
            case "assistant":
                let text = blocks(message["content"]).compactMap { $0["text"] as? String }.joined(separator: "\n\n")
                if !text.isEmpty { messages.append(["role": "assistant", "content": text]) }
            default:
                break
            }
        }
        if messages.last?["role"] as? String == "assistant" {
            messages.append(["role": "user", "content": continueInstruction])
        }
        return ["model": body.model, "messages": messages, "stream": true]
    }

    private static func part(_ file: InlineFile?, current: Bool) throws -> [String: Any] {
        guard let file else {
            return ["type": "text", "text": "[An attachment is no longer available.]"]
        }
        if file.mimeType.hasPrefix("image/") {
            return ["type": "image_url",
                    "image_url": ["url": "data:\(file.mimeType);base64,\(file.data.base64EncodedString())"]]
        }
        let isPDF = file.data.starts(with: Data("%PDF".utf8))
        guard !isPDF, let text = String(data: file.data, encoding: .utf8) else {
            if !current { return ["type": "text", "text": "[\(file.name) was attached here; it can't be read now.]"] }
            throw APIError(kind: .protocolError,
                           message: "\(file.name): this endpoint takes only images and plain-text files")
        }
        return ["type": "text", "text": "File \(file.name):\n\(text)"]
    }

    struct StreamTranslator {
        private var started = false
        private var thinkingOpen = false
        private var textOpen = false
        private var finished = false
        private var stop = StopReason.endTurn

        /// `data` is one SSE payload; "[DONE]" ends the reply.
        mutating func events(from payload: String) -> [MessageStreamEvent] {
            var events: [MessageStreamEvent] = []
            if !started {
                started = true
                events.append(.messageStart(id: nil, usage: nil))
            }
            if payload == "[DONE]" { return events + finish() }
            guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                  let choice = (object["choices"] as? [[String: Any]])?.first else { return events }
            let delta = choice["delta"] as? [String: Any] ?? [:]
            if let thought = (delta["reasoning_content"] ?? delta["reasoning"]) as? String, !thought.isEmpty, !textOpen {
                if !thinkingOpen {
                    thinkingOpen = true
                    events.append(.contentBlockStart(index: 0, block: .thinking("", signature: nil)))
                }
                events.append(.contentBlockDelta(index: 0, delta: .thinking(thought)))
            }
            if let text = delta["content"] as? String, !text.isEmpty {
                if thinkingOpen {
                    thinkingOpen = false
                    events.append(.contentBlockStop(index: 0))
                }
                if !textOpen {
                    textOpen = true
                    events.append(.contentBlockStart(index: 1, block: .text("", citations: nil)))
                }
                events.append(.contentBlockDelta(index: 1, delta: .text(text)))
            }
            if let reason = choice["finish_reason"] as? String {
                stop = reason == "length" ? .maxTokens : reason == "content_filter" ? .refusal : .endTurn
                // Some servers close the connection without "[DONE]".
                events += finish()
            }
            return events
        }

        private mutating func finish() -> [MessageStreamEvent] {
            guard !finished else { return [] }
            finished = true
            var events: [MessageStreamEvent] = []
            if thinkingOpen { events.append(.contentBlockStop(index: 0)) }
            if textOpen { events.append(.contentBlockStop(index: 1)) }
            return events + [.messageDelta(stopReason: stop, title: nil, usage: nil), .messageStop]
        }
    }
}

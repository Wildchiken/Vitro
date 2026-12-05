import Foundation

// Messages API (Anthropic-compatible) protocol types — only the parts this app uses.
// Docs: https://api-docs.deepseek.com/zh-cn/api/create-message
// Declaring deepseek_web_search / deepseek_read_url or safety_check.level = high enables extended mode.
// All types use explicit snake_case CodingKeys so the same Codable works for the API and for local storage.

enum ChatModel {
    /// DeepSeek-V4.1-Flash: thinking and non-thinking modes, image input.
    static let flash = "deepseek-flash"
    /// DeepSeek-V4-Pro: stronger reasoning, text only.
    static let pro = "deepseek-v4-pro"
    static let `default` = flash
    /// The only ids the Messages API documents.
    static let presets = [flash, pro]

    /// Ids saved by older app versions or retired by DeepSeek; the Messages API serves them as Flash (or not at all).
    private static let legacyFlashAliases: Set<String> = [
        "deepseek-chat", "deepseek-reasoner", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp"
    ]

    /// Maps a stored model id to the id sent to the API. Custom ids pass through unchanged.
    static func canonical(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return `default` }
        return legacyFlashAliases.contains(trimmed) ? flash : trimmed
    }

    static func supportsImages(_ id: String) -> Bool {
        canonical(id) != pro
    }
}

/// Thinking strength sent as `output_config.effort` when DeepThink is on.
enum ThinkingEffort: String, CaseIterable, Codable, Sendable {
    case low, high, max

    static let `default` = ThinkingEffort.high
}

// MARK: - Response content blocks

/// Citation attached to a text block: the server resolves the model's citation markers to sources.
struct TextCitation: Codable, Hashable, Sendable {
    var type: String = "web_search_result_location"
    var url: String
    /// nil when no title is known.
    var title: String?
    var citedText: String?
    var encryptedIndex: String?

    enum CodingKeys: String, CodingKey {
        case type, url, title
        case citedText = "cited_text"
        case encryptedIndex = "encrypted_index"
    }

    init(url: String, title: String?) {
        self.url = url
        self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "web_search_result_location"
        guard type == "web_search_result_location" else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown citation type")
        }
        url = try c.decode(String.self, forKey: .url)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        citedText = try c.decodeIfPresent(String.self, forKey: .citedText)
        encryptedIndex = try c.decodeIfPresent(String.self, forKey: .encryptedIndex)
    }
}

/// The server-side capability a tool call belongs to: text search, image search, search-while-thinking, read link.
enum ServerToolKind: String, Codable, Hashable, Sendable {
    case search
    case deepSearch = "deep_search"
    case readLink = "read_link"
    case imageSearch = "image_search"
    case deepImageSearch = "deep_image_search"

    var isDeepSearch: Bool { self == .deepSearch || self == .deepImageSearch }
    var isImageSearch: Bool { self == .imageSearch || self == .deepImageSearch }
}

/// The four server_tool_use actions; the input shape depends on `action`.
enum ServerToolInput: Codable, Hashable, Sendable {
    case search(query: String?, queries: [String])
    case openPage(url: String)
    /// `url` is an empty string when no related page was found.
    case findInPage(url: String, pattern: String)
    case readLink(url: String)

    private enum CodingKeys: String, CodingKey { case action, query, queries, url, pattern }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .action) {
        case "search":
            self = .search(query: try c.decodeIfPresent(String.self, forKey: .query),
                           queries: try c.decode([String].self, forKey: .queries))
        case "open_page":
            self = .openPage(url: try c.decode(String.self, forKey: .url))
        case "find_in_page":
            self = .findInPage(url: try c.decode(String.self, forKey: .url),
                               pattern: try c.decode(String.self, forKey: .pattern))
        case "read_link":
            self = .readLink(url: try c.decode(String.self, forKey: .url))
        default:
            throw DecodingError.dataCorruptedError(forKey: .action, in: c, debugDescription: "Unknown action")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .search(query, queries):
            try c.encode("search", forKey: .action)
            try c.encodeIfPresent(query, forKey: .query)
            try c.encode(queries, forKey: .queries)
        case let .openPage(url):
            try c.encode("open_page", forKey: .action)
            try c.encode(url, forKey: .url)
        case let .findInPage(url, pattern):
            try c.encode("find_in_page", forKey: .action)
            try c.encode(url, forKey: .url)
            try c.encode(pattern, forKey: .pattern)
        case let .readLink(url):
            try c.encode("read_link", forKey: .action)
            try c.encode(url, forKey: .url)
        }
    }

    var url: String? {
        switch self {
        case .search: nil
        case let .openPage(url), let .readLink(url), let .findInPage(url, _): url
        }
    }
}

/// Server tool call block, delivered atomically: content_block_start already carries the full input.
struct ServerToolUseBlock: Codable, Hashable, Sendable {
    var type: String = "server_tool_use"
    /// srvtoolu_{s|ds|rl|is|dis}_{seq}_{32 hex}
    var id: String
    /// deepseek_web_search for text and image search; deepseek_read_url for read_link.
    var name: String
    var input: ServerToolInput
    var kind: ServerToolKind

    enum CodingKeys: String, CodingKey { case type, id, name, input, kind }

    init(id: String, name: String, input: ServerToolInput, kind: ServerToolKind) {
        self.id = id
        self.name = name
        self.input = input
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        guard name == "deepseek_web_search" || name == "deepseek_read_url" else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: c, debugDescription: "Unknown tool")
        }
        input = try c.decode(ServerToolInput.self, forKey: .input)
        kind = try c.decode(ServerToolKind.self, forKey: .kind)
    }
}

struct WebSearchResult: Codable, Hashable, Sendable {
    var type: String = "web_search_result"
    var title: String
    var url: String
    /// Original image URL for image search results; stored only.
    var imageUrl: String?
    /// Display-ready snippet.
    var snippet: String?
    var siteIcon: String?
    var siteName: String?
    /// AES-256-GCM encrypted summary; the client cannot decrypt it.
    var encryptedContent: String?
    /// RFC 3339 UTC; nil when unknown.
    var pageAge: String?

    enum CodingKeys: String, CodingKey {
        case type, title, url, snippet
        case imageUrl = "image_url"
        case siteIcon = "site_icon"
        case siteName = "site_name"
        case encryptedContent = "encrypted_content"
        case pageAge = "page_age"
    }

    init(title: String, url: String, snippet: String? = nil, siteIcon: String? = nil,
         siteName: String? = nil, pageAge: String? = nil) {
        self.title = title
        self.url = url
        self.snippet = snippet
        self.siteIcon = siteIcon
        self.siteName = siteName
        self.pageAge = pageAge
    }
}

/// An item inside web_search_tool_result.content: either a result or (on failure) a single error.
enum WebSearchResultItem: Codable, Hashable, Sendable {
    case result(WebSearchResult)
    case error(code: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case errorCode = "error_code"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "web_search_tool_result_error":
            self = .error(code: try c.decode(String.self, forKey: .errorCode))
        case "web_search_result":
            self = .result(try WebSearchResult(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown item")
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .result(result):
            try result.encode(to: encoder)
        case let .error(code):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode("web_search_tool_result_error", forKey: .type)
            try c.encode(code, forKey: .errorCode)
        }
    }
}

struct WebSearchToolResultBlock: Codable, Hashable, Sendable {
    var type: String = "web_search_tool_result"
    var toolUseId: String
    /// [] when succeeded with no visible results; a single error item on failure.
    var content: [WebSearchResultItem]
    var kind: ServerToolKind

    enum CodingKeys: String, CodingKey {
        case type, content, kind
        case toolUseId = "tool_use_id"
    }

    init(toolUseId: String, content: [WebSearchResultItem], kind: ServerToolKind) {
        self.toolUseId = toolUseId
        self.content = content
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolUseId = try c.decode(String.self, forKey: .toolUseId)
        kind = try c.decode(ServerToolKind.self, forKey: .kind)
        // Drop items that cannot be decoded instead of discarding the whole block.
        content = try c.decode([LossyDecodable<WebSearchResultItem>].self, forKey: .content).compactMap(\.value)
    }

    var results: [WebSearchResult] {
        content.compactMap { if case let .result(r) = $0 { r } else { nil } }
    }

    var hasError: Bool {
        content.contains { if case .error = $0 { true } else { false } }
    }
}

struct WebFetchDocument: Codable, Hashable, Sendable {
    struct Source: Codable, Hashable, Sendable {
        var type: String = "text"
        var mediaType: String = "text/plain"
        var data: String = ""

        enum CodingKeys: String, CodingKey {
            case type, data
            case mediaType = "media_type"
        }
    }

    var type: String = "document"
    /// Empty for read_link / deep_search; the read page is encrypted in the result block's signature.
    var source: Source = Source()
    var title: String?
}

struct WebFetchResult: Codable, Hashable, Sendable {
    var type: String = "web_fetch_result"
    var url: String
    var content: WebFetchDocument
    /// read_link: raw date string parsed from the page; deep_search: RFC 3339.
    var publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case type, url, content
        case publishedAt = "published_at"
    }

    init(url: String, title: String?, publishedAt: String?) {
        self.url = url
        self.content = WebFetchDocument(title: title)
        self.publishedAt = publishedAt
    }
}

enum WebFetchContent: Codable, Hashable, Sendable {
    case result(WebFetchResult)
    /// url_not_accessible / url_not_allowed / unavailable
    case error(code: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case errorCode = "error_code"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "web_fetch_tool_result_error":
            self = .error(code: try c.decode(String.self, forKey: .errorCode))
        case "web_fetch_result":
            self = .result(try WebFetchResult(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown content")
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .result(result):
            try result.encode(to: encoder)
        case let .error(code):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode("web_fetch_tool_result_error", forKey: .type)
            try c.encode(code, forKey: .errorCode)
        }
    }

    var result: WebFetchResult? {
        if case let .result(r) = self { r } else { nil }
    }
}

struct WebFetchToolResultBlock: Codable, Hashable, Sendable {
    var type: String = "web_fetch_tool_result"
    var toolUseId: String
    var content: WebFetchContent
    var kind: ServerToolKind
    /// Encrypted page, only for successful read_link; must be sent back verbatim in later requests.
    var signature: String?

    enum CodingKeys: String, CodingKey {
        case type, content, kind, signature
        case toolUseId = "tool_use_id"
    }

    init(toolUseId: String, content: WebFetchContent, kind: ServerToolKind, signature: String?) {
        self.toolUseId = toolUseId
        self.content = content
        self.kind = kind
        self.signature = signature
    }
}

// MARK: - Request

/// File block referencing a Files API upload: images use `image`, everything else `document`.
struct UserBlockParam: Encodable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case text(String)
        case image(fileId: String)
        case document(fileId: String)
    }

    var kind: Kind

    private enum CodingKeys: String, CodingKey { case type, text, source }
    private struct FileSource: Encodable {
        var type = "file"
        var fileId: String
        enum CodingKeys: String, CodingKey {
            case type
            case fileId = "file_id"
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch kind {
        case let .text(text):
            try c.encode("text", forKey: .type)
            try c.encode(text, forKey: .text)
        case let .image(fileId):
            try c.encode("image", forKey: .type)
            try c.encode(FileSource(fileId: fileId), forKey: .source)
        case let .document(fileId):
            try c.encode("document", forKey: .type)
            try c.encode(FileSource(fileId: fileId), forKey: .source)
        }
    }

    var isFile: Bool {
        if case .text = kind { false } else { true }
    }
}

enum AssistantBlockParam: Encodable, Hashable, Sendable {
    case text(String)
    case thinking(thinking: String, signature: String)
    case serverToolUse(ServerToolUseBlock)
    case webFetchToolResult(WebFetchToolResultBlock)

    private enum CodingKeys: String, CodingKey { case type, text, thinking, signature }

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .text(text):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode("text", forKey: .type)
            try c.encode(text, forKey: .text)
        case let .thinking(thinking, signature):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode("thinking", forKey: .type)
            try c.encode(thinking, forKey: .thinking)
            try c.encode(signature, forKey: .signature)
        case let .serverToolUse(block):
            try block.encode(to: encoder)
        case let .webFetchToolResult(block):
            try block.encode(to: encoder)
        }
    }
}

/// A trailing assistant message automatically triggers continuation (prefill); no `prefix` field needed.
enum MessageParam: Encodable, Hashable, Sendable {
    /// Chat Engine extension role placed before the matching user turn.
    case latestReminder(String)
    case userText(String)
    case userBlocks([UserBlockParam])
    case assistant([AssistantBlockParam])

    private enum CodingKeys: String, CodingKey { case role, content }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .latestReminder(text):
            try c.encode("latest_reminder", forKey: .role)
            try c.encode(text, forKey: .content)
        case let .userText(text):
            try c.encode("user", forKey: .role)
            try c.encode(text, forKey: .content)
        case let .userBlocks(blocks):
            try c.encode("user", forKey: .role)
            try c.encode(blocks, forKey: .content)
        case let .assistant(blocks):
            try c.encode("assistant", forKey: .role)
            try c.encode(blocks, forKey: .content)
        }
    }

    var hasFile: Bool {
        if case let .userBlocks(blocks) = self { return blocks.contains(where: \.isFile) }
        return false
    }
}

struct ServerToolParam: Encodable, Hashable, Sendable {
    var type: String
    var name: String

    static let webSearch = ServerToolParam(type: "deepseek_web_search", name: "deepseek_web_search")
    static let readURL = ServerToolParam(type: "deepseek_read_url", name: "deepseek_read_url")
}

struct CreateMessageRequest: Encodable, Sendable {
    struct Thinking: Encodable, Sendable { var type: String }
    struct SafetyCheck: Encodable, Sendable { var level = "high" }
    struct Title: Encodable, Sendable { var enabled: Bool }
    struct OutputConfig: Encodable, Sendable { var effort: String }

    var model: String
    var system: String
    var messages: [MessageParam]
    var thinking: Thinking
    /// Only sent with thinking enabled; an explicit `thinking.type` wins over effort for the on/off choice.
    var outputConfig: OutputConfig?
    var tools: [ServerToolParam]
    var safetyCheck = SafetyCheck()
    var title: Title?
    var stream = true
    /// Originals for endpoints without a file store, by server id. Never encoded.
    var inlineFiles: [String: InlineFile] = [:]

    enum CodingKeys: String, CodingKey {
        case model, system, messages, thinking, tools, title, stream
        case outputConfig = "output_config"
        case safetyCheck = "safety_check"
    }

    init(model: String, system: String, messages: [MessageParam], thinking enabled: Bool,
         effort: ThinkingEffort = .default, tools: [ServerToolParam], title: Title?) {
        self.model = ChatModel.canonical(model)
        self.system = system
        self.messages = messages
        self.thinking = Thinking(type: enabled ? "enabled" : "disabled")
        self.outputConfig = enabled ? OutputConfig(effort: effort.rawValue) : nil
        self.tools = tools
        self.title = title
    }

    var hasFile: Bool { messages.contains(where: \.hasFile) }
}

// MARK: - Streaming events

enum StopReason: String, Codable, Hashable, Sendable {
    case endTurn = "end_turn"
    case maxTokens = "max_tokens"
    case toolUse = "tool_use"
    case refusal
}

struct MessageUsage: Codable, Hashable, Sendable {
    struct ServerToolUse: Codable, Hashable, Sendable {
        var webSearchRequests: Int?
        var toolSearch: Int?
        enum CodingKeys: String, CodingKey {
            case webSearchRequests = "web_search_requests"
            case toolSearch = "tool_search"
        }
    }

    struct OutputTokensDetails: Codable, Hashable, Sendable {
        var safetyTokens: Int?
        enum CodingKeys: String, CodingKey {
            case safetyTokens = "safety_tokens"
        }
    }

    /// Input tokens that missed the cache.
    var inputTokens: Int
    var cacheCreationInputTokens: Int
    var cacheReadInputTokens: Int
    /// 0 in message_start; cumulative in message_delta.
    var outputTokens: Int
    var serverToolUse: ServerToolUse?
    var outputTokensDetails: OutputTokensDetails?

    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case outputTokens = "output_tokens"
        case serverToolUse = "server_tool_use"
        case outputTokensDetails = "output_tokens_details"
    }
}

/// Initial block carried by content_block_start; tool blocks are already complete.
enum OutputBlock: Decodable, Hashable, Sendable {
    case text(String, citations: [TextCitation]?)
    case thinking(String, signature: String?)
    case serverToolUse(ServerToolUseBlock)
    case webSearchToolResult(WebSearchToolResultBlock)
    case webFetchToolResult(WebFetchToolResultBlock)
    /// Client tool call — not displayed; disables continuation of this reply.
    case toolUse

    private enum CodingKeys: String, CodingKey { case type, text, citations, thinking, signature }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "text":
            let citations = try? c.decodeIfPresent([LossyDecodable<TextCitation>].self, forKey: .citations)
            self = .text(try c.decode(String.self, forKey: .text),
                         citations: citations.map { $0.compactMap(\.value) })
        case "thinking":
            self = .thinking(try c.decode(String.self, forKey: .thinking),
                             signature: try? c.decodeIfPresent(String.self, forKey: .signature))
        case "server_tool_use":
            self = .serverToolUse(try ServerToolUseBlock(from: decoder))
        case "web_search_tool_result":
            self = .webSearchToolResult(try WebSearchToolResultBlock(from: decoder))
        case "web_fetch_tool_result":
            self = .webFetchToolResult(try WebFetchToolResultBlock(from: decoder))
        case "tool_use":
            self = .toolUse
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown block")
        }
    }
}

enum ContentBlockDelta: Decodable, Hashable, Sendable {
    case text(String)
    case thinking(String)
    case signature(String)
    case citation(TextCitation)

    private enum CodingKeys: String, CodingKey { case type, text, thinking, signature, citation }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "text_delta": self = .text(try c.decode(String.self, forKey: .text))
        case "thinking_delta": self = .thinking(try c.decode(String.self, forKey: .thinking))
        case "signature_delta": self = .signature(try c.decode(String.self, forKey: .signature))
        case "citations_delta": self = .citation(try c.decode(TextCitation.self, forKey: .citation))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown delta")
        }
    }
}

/// Streaming event: the SSE event name equals the JSON `type`. Ends with message_stop, no [DONE].
enum MessageStreamEvent: Hashable, Sendable {
    /// `id` is a UUID without the msg_ prefix (equals the x-ds-request-id header).
    case messageStart(id: String?, usage: MessageUsage?)
    case contentBlockStart(index: Int, block: OutputBlock)
    case contentBlockDelta(index: Int, delta: ContentBlockDelta)
    case contentBlockStop(index: Int)
    /// `title` only when titles are enabled and generation succeeded.
    case messageDelta(stopReason: StopReason, title: String?, usage: MessageUsage?)
    case messageStop

    private struct Raw: Decodable {
        struct Message: Decodable {
            var id: String?
            var usage: MessageUsage?
            enum CodingKeys: String, CodingKey { case id, usage }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try? c.decodeIfPresent(String.self, forKey: .id)
                usage = try? c.decodeIfPresent(MessageUsage.self, forKey: .usage)
            }
        }

        struct Delta: Decodable {
            var stopReason: StopReason
            var title: String?
            enum CodingKeys: String, CodingKey {
                case title
                case stopReason = "stop_reason"
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                stopReason = try c.decode(StopReason.self, forKey: .stopReason)
                title = try? c.decodeIfPresent(String.self, forKey: .title)
            }
        }

        var type: String
    }

    private enum Keys: String, CodingKey {
        case type, index, message, delta, usage
        case contentBlock = "content_block"
    }

    /// Parses one SSE data payload. Unrecognised or unsafe events return nil and are silently dropped.
    static func parse(_ data: Data) -> MessageStreamEvent? {
        try? JSONDecoder().decode(EventBox.self, from: data).event
    }

    private struct EventBox: Decodable {
        var event: MessageStreamEvent?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            let index = try? c.decode(Int.self, forKey: .index)
            switch try c.decode(String.self, forKey: .type) {
            case "message_start":
                let message = try c.decode(Raw.Message.self, forKey: .message)
                event = .messageStart(id: message.id, usage: message.usage)
            case "content_block_start":
                guard let index, index >= 0,
                      let block = try? c.decode(OutputBlock.self, forKey: .contentBlock) else { return }
                event = .contentBlockStart(index: index, block: block)
            case "content_block_delta":
                guard let index, index >= 0,
                      let delta = try? c.decode(ContentBlockDelta.self, forKey: .delta) else { return }
                event = .contentBlockDelta(index: index, delta: delta)
            case "content_block_stop":
                guard let index, index >= 0 else { return }
                event = .contentBlockStop(index: index)
            case "message_delta":
                guard let delta = try? c.decode(Raw.Delta.self, forKey: .delta) else { return }
                event = .messageDelta(stopReason: delta.stopReason, title: delta.title,
                                      usage: try? c.decodeIfPresent(MessageUsage.self, forKey: .usage))
            case "message_stop":
                event = .messageStop
            default:
                event = nil
            }
        }
    }
}

// MARK: - Files

/// purpose for POST /anthropic/v1/files: PDF / Word / PPT need layout recognition; plain text,
/// code, spreadsheets and e-books use user_data. Images send no purpose.
enum FilePurpose: String, Sendable {
    case richLayoutRecognition = "rich_layout_recognition"
    case userData = "user_data"
}

struct FileObject: Decodable, Sendable {
    var id: String
    var sizeBytes: Int?
    var filename: String?
    var mimeType: String?

    enum CodingKeys: String, CodingKey {
        case id, filename
        case sizeBytes = "size_bytes"
        case mimeType = "mime_type"
    }
}

/// Non-2xx body; an error-only data frame inside the stream is parsed the same way.
struct APIErrorBody: Decodable {
    struct Inner: Decodable {
        var message: String
        var type: String?
    }
    var error: Inner
}

struct BalanceInfo: Codable, Hashable, Sendable {
    var currency: String
    var totalBalance: String
    var grantedBalance: String?
    var toppedUpBalance: String?

    enum CodingKeys: String, CodingKey {
        case currency
        case totalBalance = "total_balance"
        case grantedBalance = "granted_balance"
        case toppedUpBalance = "topped_up_balance"
    }
}

struct AccountBalance: Codable, Hashable, Sendable {
    var isAvailable: Bool
    var balanceInfos: [BalanceInfo]

    enum CodingKeys: String, CodingKey {
        case isAvailable = "is_available"
        case balanceInfos = "balance_infos"
    }

    var formattedDisplay: String? {
        guard !balanceInfos.isEmpty else { return nil }
        let preferred = balanceInfos.first(where: { $0.currency.uppercased() == "CNY" }) ?? balanceInfos[0]
        let trimmed = preferred.totalBalance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let formattedAmount: String = if let value = Double(trimmed) {
            String(format: "%.2f", value)
        } else {
            trimmed
        }
        switch preferred.currency.uppercased() {
        case "CNY": return "¥\(formattedAmount)"
        case "USD": return "$\(formattedAmount)"
        default: return "\(preferred.currency) \(formattedAmount)"
        }
    }
}

// MARK: - Helpers

/// Decodes an element if possible, otherwise yields nil (used for lossy arrays).
struct LossyDecodable<T: Decodable>: Decodable {
    var value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

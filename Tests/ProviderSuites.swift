import Foundation

// Claude's and OpenAI-compatible formats, translated to and from the app's own.

private func sampleRequest(model: String, thinking: Bool, search: Bool) -> CreateMessageRequest {
    var reply = makeAssistant(id: "a1", text: "Earlier answer.", parentId: "u1")
    reply.latestReminder = "2026-12-05,Saturday,,Web,en-US"
    let history: [Message] = [.user(makeUser(id: "u1", content: "First")), .assistant(reply)]
    let messages = ReplyLogic.requestMessages(history: history, question: makeUser(id: "u2", content: "Second"),
                                              thinking: thinking, latestReminder: "2026-12-05,Saturday,,Web,en-US")
    return CreateMessageRequest(model: model, system: "Be brief.", messages: messages, thinking: thinking,
                                tools: ReplyLogic.serverTools(search: search), title: .init(enabled: true))
}

private func json(_ object: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}

private func replay(_ events: [MessageStreamEvent]) -> AssistantMessage {
    var reply = makeAssistant(id: "r", status: .streaming, stopReason: nil)
    var indexes: [Int: Int] = [:]
    for event in events { ReplyLogic.apply(event, to: &reply, now: Date(), blockIndexes: &indexes) }
    return reply
}

func testProviderAddresses() throws {
    try checkEqual(APIKind.detect("https://api.anthropic.com/v1"), .anthropic)
    try checkEqual(APIKind.detect("api.openai.com"), .openAI)
    try checkEqual(APIKind.detect("https://gateway.example.com"), .deepSeek)
    func openAI(_ value: String) -> String { APIConfig(baseURL: value, apiKey: "k", kind: .openAI).openAIBase }
    try checkEqual(openAI("api.openai.com"), "https://api.openai.com/v1")
    try checkEqual(openAI("https://x.example.com/compatible-mode/v1/"), "https://x.example.com/compatible-mode/v1")
    try checkEqual(openAI("https://x.example.com/api/paas/v4/chat/completions"), "https://x.example.com/api/paas/v4")
    try checkEqual(APIConfig(baseURL: "https://api.anthropic.com/v1", apiKey: "k", kind: .anthropic).modelsURL,
                   "https://api.anthropic.com/v1/models?limit=100")
}

func testClaudeRequestAndStream() throws {
    let body = try ClaudeFormat.requestBody(sampleRequest(model: "claude-opus-5-5", thinking: true, search: true))
    let text = try json(body)
    for absent in ["safety_check", "title", "latest_reminder", "deepseek_", "\"enabled\""] {
        try check(!text.contains(absent), "Claude must not receive \(absent): \(text)")
    }
    for present in ["\"max_tokens\"", "adaptive", "web_search_20250305", "web_fetch_20250910", "Context: 2026-12-05"] {
        try check(text.contains(present), "missing \(present): \(text)")
    }
    let roles = (body["messages"] as? [[String: Any]])?.compactMap { $0["role"] as? String }
    try checkEqual(roles, ["user", "assistant", "user"])
    let plain = try json(try ClaudeFormat.requestBody(sampleRequest(model: "claude-haiku-4-5", thinking: true, search: false)))
    try check(plain.contains("budget_tokens") && !plain.contains("\"tools\""), "older model: \(plain)")

    var translator = ClaudeFormat.StreamTranslator()
    let lines = [
        #"{"type":"message_start","message":{"id":"msg_1","usage":{"input_tokens":3}}}"#,
        #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Look it up."}}"#,
        #"{"type":"content_block_stop","index":0}"#,
        #"{"type":"content_block_start","index":1,"content_block":{"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{}}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"wea"}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"ther\"}"}}"#,
        #"{"type":"content_block_stop","index":1}"#,
        #"{"type":"content_block_start","index":2,"content_block":{"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","url":"https://example.com","title":"Example","encrypted_content":"x"}]}}"#,
        #"{"type":"content_block_stop","index":2}"#,
        #"{"type":"content_block_start","index":3,"content_block":{"type":"text","text":""}}"#,
        #"{"type":"content_block_delta","index":3,"delta":{"type":"text_delta","text":"Sunny."}}"#,
        #"{"type":"content_block_stop","index":3}"#,
        #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":9}}"#,
        #"{"type":"message_stop"}"#,
    ]
    let events = lines.flatMap { translator.events(from: Data($0.utf8)) }
    try checkEqual(events.last, .messageStop)
    let reply = replay(events)
    try checkEqual(reply.blocks.count, 4, "thinking, search, result, text: \(reply.blocks)")
    let shown = String(describing: reply.blocks)
    for part in ["Look it up.", "weather", "https://example.com", "Sunny."] {
        try check(shown.contains(part), "missing \(part)")
    }
    try checkEqual(reply.stopReason, .endTurn)
}

func testOpenAIRequestAndStream() throws {
    var request = sampleRequest(model: "some-model", thinking: false, search: false)
    let body = try OpenAIFormat.requestBody(request)
    let roles = (body["messages"] as? [[String: Any]])?.compactMap { $0["role"] as? String }
    try checkEqual(roles, ["system", "user", "assistant", "user"])
    let text = try json(body)
    for absent in ["safety_check", "thinking", "tools", "latest_reminder"] {
        try check(!text.contains(absent), "unexpected \(absent): \(text)")
    }

    let image = FileAttachment(id: "f", serverId: "inline:1", name: "a.png", size: 1, isImage: true, mimeType: "image/png")
    let messages = ReplyLogic.requestMessages(history: [], question: makeUser(id: "u", content: "look", files: [image]),
                                              thinking: false, latestReminder: nil)
    request = CreateMessageRequest(model: "m", system: "", messages: messages, thinking: false, tools: [], title: nil)
    request.inlineFiles = ["inline:1": InlineFile(name: "a.png", mimeType: "image/png", data: Data([1, 2, 3]))]
    let withImage = try json(try OpenAIFormat.requestBody(request))
    try check(withImage.contains("base64,AQID"), "image goes inline: \(withImage)")
    let encoded = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
    try check(!encoded.contains("AQID"), "originals are never encoded into the DeepSeek body")

    var translator = OpenAIFormat.StreamTranslator()
    let payloads = [
        #"{"choices":[{"delta":{"reasoning_content":"Hmm."}}]}"#,
        #"{"choices":[{"delta":{"content":"Hel"}}]}"#,
        #"{"choices":[{"delta":{"content":"lo"},"finish_reason":"stop"}]}"#,
        "[DONE]",
    ]
    let events = payloads.flatMap { translator.events(from: $0) }
    try checkEqual(events.filter { $0 == .messageStop }.count, 1, "one end only")
    let reply = replay(events)
    let shown = String(describing: reply.blocks)
    try check(shown.contains("Hmm.") && shown.contains("Hello"), "blocks: \(shown)")
}

func testKeysAndFilesStayWithTheirService() throws {
    try checkEqual(APIConfig(baseURL: "", apiKey: "k", kind: .anthropic).origin, "https://api.anthropic.com")
    try checkEqual(APIConfig(baseURL: " ", apiKey: "k", kind: .openAI).openAIBase, "https://api.openai.com/v1")
    try check(!APIKind.anthropic.canUse(fileId: "file-api-1"), "DeepSeek id not sent to Claude")
    try check(!APIKind.deepSeek.canUse(fileId: "claude:file_1"), "Claude id not sent to DeepSeek")
    try check(APIKind.anthropic.canUse(fileId: "claude:file_1"), "own id")
    try checkEqual(try ClaudeFormat.uploadType(filename: "a.py", mimeType: "text/x-python", data: Data("x".utf8)), "text/plain")
    try checkEqual(ReplyLogic.composedSystemPrompt(custom: "", kind: .anthropic), "")
}

@MainActor
func testSwitchingTypeAndSpeechModels() throws {
    let suite = "io.github.wildchiken.vitro.kindtests.\(UUID().uuidString)"
    let defaults = try checkNotNil(UserDefaults(suiteName: suite), "defaults suite")
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore())
    settings.setActiveKind(.anthropic)
    try checkEqual(settings.apiConfig.origin, "https://api.anthropic.com")
    try checkEqual(settings.resolvedModel, "claude-opus-5-5")
    settings.setActiveKind(.openAI)
    try checkEqual(settings.apiConfig.openAIBase, "https://api.openai.com/v1")
    settings.setSpeechModels(profileId: settings.activeProfileId, transcribe: " my-asr ", speech: "")
    try checkEqual(settings.voiceAPIConfig.transcribeModel, "my-asr")
    try check(settings.voiceAPIConfig.speechModel == nil, "empty means default")
}

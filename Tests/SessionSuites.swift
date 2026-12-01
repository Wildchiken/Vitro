import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func testDraftPersistenceRoundTripAndCleanup() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-draft-persist-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let draftsURL = tempDir.appendingPathComponent("drafts.json")
    let persistence = DraftPersistence(fileURL: draftsURL)

    // 1. Empty directory loads as empty dictionary
    try check(persistence.load().isEmpty, "Missing drafts.json must return empty map")

    // 2. Saving non-empty and blank entries trims blank entries automatically
    persistence.save([
        "__new__": "未发送的新对话长文草稿",
        "session-42": "继续补充 Swift 单元测试",
        "blank-entry": "   \n\t  "
    ])
    try check(FileManager.default.fileExists(atPath: draftsURL.path), "Non-empty drafts must create drafts.json")
    let reloaded = persistence.load()
    try checkEqual(reloaded["__new__"], "未发送的新对话长文草稿")
    try checkEqual(reloaded["session-42"], "继续补充 Swift 单元测试")
    try check(reloaded["blank-entry"] == nil, "Blank draft entries must not persist")

    // 3. Clearing all drafts removes drafts.json cleanly
    persistence.save([:])
    try check(!FileManager.default.fileExists(atPath: draftsURL.path), "Saving empty map must delete drafts.json")
}

@MainActor
func testSessionSystemPromptOverrideAndExportBuilder() async throws {
    // 1. Legacy Session JSON without `systemPrompt` decodes cleanly as nil
    let u = makeUser(id: "sp-o-u1", content: "Explain A* vs Dijkstra")
    let a = makeAssistant(id: "sp-o-a1", text: "Here is `#include <vector>` & **A***.\n\n```swift\nlet x = 1 < 2\n```", parentId: u.id)
    var linkedU = u
    linkedU.selectedChildId = a.id
    let rawSession = Session(
        id: "sp-override-session",
        title: "Path/Finding: 2026 <Guide>",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(linkedU), .assistant(a)],
        rootMessageId: linkedU.id,
        pinned: false,
        systemPrompt: nil
    )
    let encodedObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rawSession)) as? [String: Any]
    var stripped = encodedObj ?? [:]
    stripped.removeValue(forKey: "systemPrompt")
    let legacyData = try JSONSerialization.data(withJSONObject: stripped)
    let legacyDecoded = try JSONDecoder().decode(Session.self, from: legacyData)
    try check(legacyDecoded.systemPrompt == nil, "Legacy Session JSON without systemPrompt key must decode as nil")

    // 2. Per-session systemPrompt overrides global customSystemPrompt in ChatStore requests (including "" to suppress global)
    let suite = "io.github.wildchiken.vitro.sessionprompt.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.customSystemPrompt = "Global Prompt Marker"

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-sessionprompt-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let repo = SessionRepository(root: tempDir)
    try await repo.save(rawSession, files: [])

    final class SystemCapture: @unchecked Sendable { var systems: [String] = [] }
    let captured = SystemCapture()
    let client = MockDeepSeekClient { body in
        captured.systems.append(body.system)
        return AsyncThrowingStream { c in
            c.yield(.messageStart(id: "sp-m", usage: nil))
            c.yield(.contentBlockStart(index: 0, block: .text("OK", citations: nil)))
            c.yield(.contentBlockStop(index: 0))
            c.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
            c.yield(.messageStop)
            c.finish()
        }
    }
    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    store.select(rawSession.id)
    try await Task.sleep(for: .milliseconds(50))

    // Override with session-specific prompt
    store.setSessionSystemPrompt(rawSession.id, prompt: "Session Local Persona")
    drafts.queued[rawSession.id] = PreparedDraft(text: "Turn 2", files: [])
    try check(store.send(from: rawSession.id), "send with session override must start stream")
    try await Task.sleep(for: .milliseconds(60))
    try check(captured.systems.last?.contains("Session Local Persona") == true,
              "Session override system prompt must be sent in CreateMessageRequest.system")
    try check(captured.systems.last?.contains("Global Prompt Marker") == false,
              "Session override must replace global customSystemPrompt")

    // Empty-string override explicitly suppresses global prompt
    store.setSessionSystemPrompt(rawSession.id, prompt: "")
    drafts.queued[rawSession.id] = PreparedDraft(text: "Turn 3", files: [])
    try check(store.send(from: rawSession.id), "send with empty-string session override must start stream")
    try await Task.sleep(for: .milliseconds(60))
    try checkEqual(captured.systems.last, ReplyLogic.systemPrompt,
                   "Empty-string session override must suppress global custom prompt cleanly")

    // 3. ConversationExportBuilder filename sanitization, Markdown export, and HTML escaping
    let filename = ConversationExportBuilder.sanitizedFilename(title: rawSession.title, ext: "pdf")
    try check(!filename.contains("/") && !filename.contains(":") && !filename.contains("<") && filename.hasSuffix(".pdf"),
              "Sanitized export filename must strip unsafe path characters")
    let md = ConversationExportBuilder.markdownDocument(for: rawSession, locale: .zhCN)
    try check(md?.contains("# Path/Finding: 2026 <Guide>") == true && md?.contains("## 用户") == true,
              "Markdown export must preserve title and localized role heading")
    let html = ConversationExportBuilder.editorialHTML(for: rawSession, locale: .enUS)
    try check(html?.contains("let x = 1 &lt; 2") == true && html?.contains("&lt;Guide&gt;") == true,
              "Editorial HTML export must escape HTML special characters safely")
}

func testDeepLinkParsing() throws {
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://new")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: false)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "Vitro://new?voice=1")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: true)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://share?id=handoff-v1")!),
        .share(handoffId: "handoff-v1")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://session/abc-123?message=msg-9")!),
        .openSession(id: "abc-123", messageId: "msg-9")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://settings")!),
        .openSettings
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://new")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: false)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://new?voice=1")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: true)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "DeepSeekChat://new?prompt=Hello%20World&thinking=true&search=0")!),
        .newChat(prompt: "Hello World", thinking: true, search: false, startVoice: false)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://share?id=handoff-1")!),
        .share(handoffId: "handoff-1")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://share/handoff-2")!),
        .share(handoffId: "handoff-2")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://session/abc-123?message=msg-9")!),
        .openSession(id: "abc-123", messageId: "msg-9")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://session/abc-123")!),
        .openSession(id: "abc-123", messageId: nil)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://settings")!),
        .openSettings
    )
    try check(DeepLink.parse(URL(string: "https://deepseek.com/new")!) == nil,
              "Non-supported URL schemes must be rejected")
    try check(DeepLink.parse(URL(string: "vitro://session/")!) == nil,
              "Session deep link without an id must return nil")
    try check(DeepLink.parse(URL(string: "vitro://unknown")!) == nil,
              "Unknown hosts must return nil")
}

func testSessionRepositorySpotlightHooks() async throws {
    actor SpySpotlight: SpotlightIndexing {
        enum Event: Equatable {
            case indexed(String)
            case renamed(String, String)
            case removed(String)
            case reindexed([String])
        }
        var events: [Event] = []
        func index(_ session: Session) async { events.append(.indexed(session.id)) }
        func updateTitle(sessionId: String, title: String) async { events.append(.renamed(sessionId, title)) }
        func remove(sessionId: String) async { events.append(.removed(sessionId)) }
        func reindexAll(_ sessions: [Session]) async { events.append(.reindexed(sessions.map(\.id))) }
    }

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-spotlight-hooks-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let spy = SpySpotlight()
    let repo = SessionRepository(root: tempDir, spotlight: spy)
    let session = Session(
        id: "spot-1",
        title: "Spotlight Title",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(makeUser(id: "sp-u1", content: "Hello Spotlight"))],
        rootMessageId: "sp-u1"
    )
    try await repo.save(session, files: [])
    try await repo.rename("spot-1", title: "Renamed Spotlight")
    try await repo.delete("spot-1")
    _ = try await repo.replaceAll(sessions: [session], files: [])

    let recorded = await spy.events
    try checkEqual(recorded, [
        .indexed("spot-1"),
        .renamed("spot-1", "Renamed Spotlight"),
        .removed("spot-1"),
        .reindexed(["spot-1"])
    ], "SessionRepository must mirror save/rename/delete/replaceAll to SpotlightIndexing")
}

@MainActor
func testSoftDeleteDuringStreamingAndUndoPreservesContent() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-softdelete-stream-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let suite = "ds-sd-stream-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let drafts = MockDrafts()
    drafts.queued[nil] = PreparedDraft(text: "Keep streamed reply on undo", files: [])

    let client = MockDeepSeekClient { _ in
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "sd-msg-1", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .text("First chunk ", citations: nil)))
                try? await Task.sleep(for: .milliseconds(20))
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("and unflushed delta")))
                // Hold stream open so the session is actively streaming when softDelete runs.
                try? await Task.sleep(for: .seconds(10))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()

    try check(store.send(from: nil), "send(from: nil) must start streaming session")
    let sid: String = try checkNotNil(store.lastActiveSessionId)
    try await Task.sleep(for: .milliseconds(45))
    try check(store.isStreaming(sid), "Session must be actively streaming before softDelete")

    store.softDelete(sid, commitDelay: .seconds(5))
    try check(!store.sessions.contains(where: { $0.id == sid }), "softDelete must hide session immediately")
    try check(!store.isStreaming(sid), "softDelete must stop active stream indicator")

    store.undoDelete()
    await store.flushAllForBackground()

    try check(store.sessions.contains(where: { $0.id == sid }), "undoDelete must restore deleted session")
    try checkEqual(store.lastActiveSessionId, sid)
    try check(!store.isStreaming(sid), "Restored session must be settled, not streaming")

    let cached: Session = try checkNotNil(store.session(sid))
    let cachedReply = Branches.visibleMessages(cached).compactMap(\.assistant).last
    try checkEqual(cachedReply?.status, .stopped, "Restored streaming reply must settle to .stopped")
    try checkEqual(cachedReply?.replyText, "First chunk and unflushed delta",
                   "In-memory restored session must preserve streamed deltas before softDelete")

    let persisted = try await repo.loadSession(sid)
    let persistedReply = persisted.flatMap { Branches.visibleMessages($0).compactMap(\.assistant).last }
    try checkEqual(persistedReply?.replyText, "First chunk and unflushed delta",
                   "On-disk restored session must persist salvaged streamed deltas")
}

@MainActor
func testPerSessionModelThinkingSearchIsolationAndRetryOverride() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-persession-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let suite = "ds-persession-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.model = "deepseek-flash"
    settings.thinking = false
    settings.search = false

    final class RequestLogBox: @unchecked Sendable {
        private let lock = NSLock()
        var requests: [CreateMessageRequest] = []
        func append(_ req: CreateMessageRequest) {
            lock.lock(); defer { lock.unlock() }
            requests.append(req)
        }
    }
    let requestLog = RequestLogBox()
    let client = MockDeepSeekClient { body in
        requestLog.append(body)
        return AsyncThrowingStream<MessageStreamEvent, Error> { continuation in
            continuation.yield(.messageStart(id: "ps-\(UUID().uuidString)", usage: nil))
            continuation.yield(.contentBlockStart(index: 0, block: .text("Reply with \(body.model)", citations: nil)))
            continuation.yield(.contentBlockStop(index: 0))
            continuation.yield(.messageDelta(stopReason: .endTurn, title: "Session", usage: nil))
            continuation.yield(.messageStop)
            continuation.finish()
        }
    }

    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()

    // 1. Create Session A and Session B inheriting global defaults
    drafts.queued[nil] = PreparedDraft(text: "Hello A", files: [])
    try check(store.send(from: nil), "send Session A")
    let sidA: String = try checkNotNil(store.lastActiveSessionId)
    try await Task.sleep(for: .milliseconds(50))

    store.newChat()
    drafts.queued[nil] = PreparedDraft(text: "Hello B", files: [])
    try check(store.send(from: nil), "send Session B")
    let sidB: String = try checkNotNil(store.lastActiveSessionId)
    try await Task.sleep(for: .milliseconds(50))

    // 2. Mutate Session A model/thinking/search; Session B and global settings must stay untouched
    store.setSessionModel(sidA, model: "deepseek-v4-pro")
    store.setSessionThinking(sidA, enabled: true)
    store.setSessionSearch(sidA, enabled: true)

    try checkEqual(store.resolvedModel(for: sidA), "deepseek-v4-pro")
    try checkEqual(store.resolvedThinking(for: sidA), true)
    try checkEqual(store.resolvedSearch(for: sidA), true)
    try checkEqual(store.resolvedModel(for: sidB), "deepseek-flash")
    try checkEqual(store.resolvedThinking(for: sidB), false)
    try checkEqual(store.resolvedSearch(for: sidB), false)
    try checkEqual(settings.resolvedModel, "deepseek-flash")
    try checkEqual(settings.thinking, false)
    try checkEqual(settings.search, false)

    // 3. Follow-up turn in Session A uses Session A's overrides
    drafts.queued[sidA] = PreparedDraft(text: "Follow-up A", files: [])
    try check(store.send(from: sidA), "send follow-up A")
    try await Task.sleep(for: .milliseconds(50))

    try checkEqual(requestLog.requests.count, 3)
    try checkEqual(requestLog.requests[2].model, "deepseek-v4-pro")
    try checkEqual(requestLog.requests[2].thinking.type, "enabled")
    try check(requestLog.requests[2].tools.contains { $0.name == "deepseek_web_search" },
              "Session A search override must include web search tool")

    // 4. Retry with another model overrides only that reply without mutating Session A's model
    let lastAssistantId: String = try checkNotNil(Branches.visibleMessages(store.session(sidA)!).last?.id)
    store.regenerate(sidA, messageId: lastAssistantId, overrideModel: "deepseek-flash")
    try await Task.sleep(for: .milliseconds(50))

    try checkEqual(requestLog.requests.count, 4)
    try checkEqual(requestLog.requests[3].model, "deepseek-flash")
    try checkEqual(store.resolvedModel(for: sidA), "deepseek-v4-pro",
                   "Temporary overrideModel retry must not overwrite session default model")

    await store.flushAllForBackground()
    let reloadedA = try await repo.loadSession(sidA)
    try checkEqual(reloadedA?.model, "deepseek-v4-pro")
    try checkEqual(reloadedA?.thinking, true)
    try checkEqual(reloadedA?.search, true)
}

@MainActor
func testLegacySessionSwitchesFallbackAndOverride() async throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-legacy-switches-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Decode legacy JSON without session-level model/thinking/search fields.
    let legacyJSON = """
    {
      "id": "legacy-s1",
      "title": "旧对话",
      "createdAt": 1700000000000,
      "updatedAt": 1700000100000,
      "rootMessageId": "u-1",
      "messages": [
        {
          "user": {
            "_0": {
              "id": "u-1",
              "content": "旧问题",
              "files": [],
              "createdAt": 1700000000000,
              "selectedChildId": "a-1"
            }
          }
        },
        {
          "assistant": {
            "_0": {
              "id": "a-1",
              "createdAt": 1700000010000,
              "model": "deepseek-reasoner",
              "thinking": true,
              "search": true,
              "prefix": true,
              "status": "done",
              "blocks": [],
              "parentId": "u-1"
            }
          }
        }
      ]
    }
    """
    let legacySession = try JSONDecoder().decode(Session.self, from: Data(legacyJSON.utf8))
    try checkEqual(legacySession.model, nil)
    try checkEqual(legacySession.thinking, nil)
    try checkEqual(legacySession.search, nil)

    // Block-only legacy session (no thinking/search booleans recorded, inferred from blocks)
    let blockOnlySession = Session(
        id: "legacy-s2",
        title: "仅块推断",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_050),
        messages: [
            .user(UserMessage(id: "bu-1", content: "Q", files: [], createdAt: Date(timeIntervalSince1970: 1_700_000_000), parentId: nil, selectedChildId: "ba-1")),
            .assistant(AssistantMessage(
                id: "ba-1",
                createdAt: Date(timeIntervalSince1970: 1_700_000_005),
                model: nil,
                thinking: nil,
                search: nil,
                prefix: true,
                status: .done,
                blocks: [
                    .thinking(ThinkingPart(thinking: "推演")),
                    .serverToolUse(ServerToolUseBlock(id: "tool-1", name: "deepseek_web_search", input: .search(query: "q", queries: ["q"]), kind: .search)),
                    .text(TextPart(text: "A"))
                ],
                stopReason: .endTurn,
                parentId: "bu-1"
            ))
        ],
        rootMessageId: "bu-1"
    )
    try await repo.save(legacySession)
    try await repo.save(blockOnlySession)

    let suite = "deepseek.test.legacy.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.model = "deepseek-flash"
    settings.thinking = false
    settings.search = false

    final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        var bodies: [CreateMessageRequest] = []
        func push(_ body: CreateMessageRequest) { lock.lock(); defer { lock.unlock() }; bodies.append(body) }
    }
    let log = RequestLog()
    let client = MockDeepSeekClient { body in
        log.push(body)
        return AsyncThrowingStream<MessageStreamEvent, Error> { continuation in
            continuation.yield(.messageStart(id: "m-\(UUID().uuidString)", usage: nil))
            continuation.yield(.contentBlockStart(index: 0, block: .text("OK", citations: nil)))
            continuation.yield(.contentBlockStop(index: 0))
            continuation.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
            continuation.yield(.messageStop)
            continuation.finish()
        }
    }
    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    store.select("legacy-s1")
    for _ in 0..<25 where store.session("legacy-s1") == nil {
        try await Task.sleep(for: .milliseconds(20))
    }

    try checkEqual(store.resolvedModel(for: "legacy-s1"), "deepseek-flash", "Legacy deepseek-reasoner sessions continue on deepseek-flash")
    try checkEqual(store.resolvedThinking(for: "legacy-s1"), true)
    try checkEqual(store.resolvedSearch(for: "legacy-s1"), true)

    store.select("legacy-s2")
    for _ in 0..<25 where store.session("legacy-s2") == nil {
        try await Task.sleep(for: .milliseconds(20))
    }
    try checkEqual(store.resolvedThinking(for: "legacy-s2"), true)
    try checkEqual(store.resolvedSearch(for: "legacy-s2"), true)

    // 2. Follow-up question inherits legacy thinking/search switches automatically.
    drafts.queued["legacy-s1"] = PreparedDraft(text: "继续分析", files: [])
    try check(store.sendReturningSessionId(from: "legacy-s1") == "legacy-s1", "send follow-up in legacy session")
    try await Task.sleep(for: .milliseconds(60))

    try checkEqual(log.bodies.count, 1)
    try checkEqual(log.bodies[0].model, "deepseek-flash")
    try checkEqual(log.bodies[0].thinking.type, "enabled")
    try checkEqual(log.bodies[0].outputConfig?.effort, "high", "DeepThink requests carry the default effort")
    try check(log.bodies[0].tools.contains { $0.name == "deepseek_web_search" }, "legacy search switch must persist into request tools")

    // 3. Explicit toggle off overrides fallback without leaking into other chats.
    store.setSessionThinking("legacy-s1", enabled: false)
    try checkEqual(store.resolvedThinking(for: "legacy-s1"), false)
    try checkEqual(store.resolvedThinking(for: "legacy-s2"), true)
}

func testTableColumnSizing() throws {
    // Everything fits on one line: columns grow in proportion and fill the width.
    let roomy = TableColumnSizing.widths(minimum: [50, 50], ideal: [60, 120], available: 360)
    try checkEqual(roomy, [120, 240])

    // A long column wraps; the short one keeps its single line and the total matches the screen.
    let squeezed = TableColumnSizing.widths(minimum: [83, 83, 83], ideal: [76, 114, 300], available: 370)
    try checkEqual(squeezed[0], 76, "A column narrower than the floor is never squeezed")
    try check(abs(squeezed.reduce(0, +) - 370) < 0.001, "Widths must add up to the available width, got \(squeezed)")
    try check(squeezed[1] > 83 && squeezed[2] > squeezed[1], "Spare room goes to the squeezed columns, got \(squeezed)")

    // Too many columns: the minimums come back and the caller scrolls.
    let wide = TableColumnSizing.widths(minimum: Array(repeating: 83, count: 6), ideal: Array(repeating: 120, count: 6), available: 370)
    try checkEqual(wide, Array(repeating: 83, count: 6))

    // A still picture cannot scroll, so the same columns are all shrunk into the width.
    let still = TableColumnSizing.widths(
        minimum: Array(repeating: 83, count: 6), ideal: Array(repeating: 120, count: 6),
        available: 342, shrinksToFit: true
    )
    try check(abs(still.reduce(0, +) - 342) < 0.001, "Every column stays inside the picture, got \(still)")
    try checkEqual(still, Array(repeating: 57, count: 6))

    try checkEqual(TableColumnSizing.widths(minimum: [83], ideal: [200], available: .infinity), [200])

    let text = "Swift 缓存 → fast"
    try checkEqual(TableColumnSizing.unbreakableRuns(in: text).map { String(text[$0]) }, ["Swift", "缓", "存", "→", "fast"])
}

func testTypographyMetricsMathPlaceholderAndCitationPunctuation() throws {
    let emc2 = MathPlaceholderMetrics.inlineFootprint(latex: "E = mc^2", fontSize: 16.5)
    try check(emc2.width >= 62.0, "E = mc^2 placeholder width should match/slightly exceed KaTeX width (~65pt), got \(emc2.width)")
    try check(emc2.height >= 20.0, "E = mc^2 placeholder height should fit body inline line height")

    let frac = MathPlaceholderMetrics.inlineFootprint(latex: "\\frac{a+b}{c+d}", fontSize: 16.5)
    let single = MathPlaceholderMetrics.inlineFootprint(latex: "c", fontSize: 16.5)
    try check(frac.width > single.width, "Fraction placeholder should be wider than single symbol")

    let ax3 = MathPlaceholderMetrics.inlineFootprint(latex: "E = mc^2", fontSize: 32.0)
    try check(ax3.width > emc2.width * 1.4, "Placeholder must scale proportionally with Dynamic Type font size")

    // Tight CJK & Western punctuation right after citation badges must receive zero extra space
    for punct in ["，其中", "。下一句", "、第二点", "；另外", "：说明", "）结束", ", next", ". Next"] {
        try check(!CitationTypography.needsTrailingSpace(before: punct), "Should NOT insert space before '\(punct)'")
    }
    try check(!CitationTypography.needsTrailingSpace(before: " 已有空格"), "Should NOT double space when text starts with whitespace")
    try check(CitationTypography.needsTrailingSpace(before: "其中"), "Should separate citation pill from following character")
    try check(CitationTypography.needsTrailingSpace(before: "where"), "Should separate citation pill from following word")
}

@MainActor
final class MockBackgroundCoordinator: BackgroundGenerationCoordinating {
    var isApplicationActive = true
    var begun: [String] = []
    var ended: [String] = []
    var handlers: [String: @MainActor () -> Void] = [:]
    var completed: [(sessionId: String, title: String, preview: String)] = []
    var interrupted: [(sessionId: String, title: String)] = []

    func beginGeneration(sessionId: String, onExpire: @escaping @MainActor () -> Void) {
        begun.append(sessionId)
        handlers[sessionId] = onExpire
    }

    func endGeneration(sessionId: String) {
        ended.append(sessionId)
        handlers.removeValue(forKey: sessionId)
    }

    func notifyGenerationCompleted(sessionId: String, sessionTitle: String, preview: String) {
        completed.append((sessionId, sessionTitle, preview))
    }

    func notifyGenerationInterrupted(sessionId: String, sessionTitle: String) {
        interrupted.append((sessionId, sessionTitle))
    }

    func triggerExpiration(for sessionId: String) {
        handlers[sessionId]?()
    }
}

@MainActor
func testBackgroundGenerationNotificationAndInterruptionContinue() async throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-bg-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Seed legacy index.json entry lacking lastPreview to verify lazy backfill + Markdown stripping.
    var bgUser = makeUser(id: "bg-u1", content: "测试问题")
    bgUser.selectedChildId = "bg-a1"
    let backfilledSession = Session(
        id: "bg-legacy",
        title: "Markdown 摘要回填",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [
            .user(bgUser),
            .assistant(makeAssistant(
                id: "bg-a1",
                text: "## 结论\n参考 **公式** `Actor` [citation:1] 与 [链接](https://deepseek.com)。",
                parentId: "bg-u1"
            ))
        ],
        rootMessageId: "bg-u1"
    )
    try await repo.save(backfilledSession)
    let indexURL = dir.appendingPathComponent("index.json")
    let rawIndexJSON = """
    [{"fileIds":[],"summary":{"createdAt":1700000000000,"id":"bg-legacy","pinned":false,"title":"Markdown 摘要回填","updatedAt":1700000100000}}]
    """
    try Data(rawIndexJSON.utf8).write(to: indexURL, options: .atomic)
    let freshRepo = SessionRepository(root: dir)
    let loadedSummaries = try await freshRepo.loadSummaries()
    try checkEqual(loadedSummaries.count, 1)
    let previewText: String = try checkNotNil(loadedSummaries.first?.lastPreview)
    try check(previewText.contains("结论") && previewText.contains("Actor") && !previewText.contains("[citation:1]") && !previewText.contains("**"),
              "Summary preview must backfill and strip Markdown/citations cleanly, got: '\(previewText)'")

    let suite = "deepseek.test.bg.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))

    final class PhaseBox: @unchecked Sendable {
        private let lock = NSLock()
        var mode: Int = 0 // 0 = finish in background, 1 = hang until expired, 2 = continue cleanly
        func set(_ v: Int) { lock.lock(); defer { lock.unlock() }; mode = v }
        func get() -> Int { lock.lock(); defer { lock.unlock() }; return mode }
    }
    let phase = PhaseBox()
    let bgCoordinator = MockBackgroundCoordinator()
    let client = MockDeepSeekClient { _ in
        let currentMode = phase.get()
        return AsyncThrowingStream<MessageStreamEvent, Error> { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "bg-msg-\(UUID().uuidString)", usage: nil))
                if currentMode == 0 {
                    continuation.yield(.contentBlockStart(index: 0, block: .text("后台已完成回复", citations: nil)))
                    continuation.yield(.contentBlockStop(index: 0))
                    continuation.yield(.messageDelta(stopReason: .endTurn, title: "后台会话", usage: nil))
                    continuation.yield(.messageStop)
                    continuation.finish()
                } else if currentMode == 1 {
                    continuation.yield(.contentBlockStart(index: 0, block: .text("部分内容", citations: nil)))
                    try? await Task.sleep(for: .seconds(10))
                } else {
                    continuation.yield(.contentBlockStart(index: 0, block: .text("已经补全。", citations: nil)))
                    continuation.yield(.contentBlockStop(index: 0))
                    continuation.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
                    continuation.yield(.messageStop)
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: freshRepo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast(),
        backgroundCoordinator: bgCoordinator
    )
    await store.initialize()

    // 2. Background completion fires local notification with title + preview
    bgCoordinator.isApplicationActive = false
    drafts.queued[nil] = PreparedDraft(text: "后台提问", files: [])
    let sid1: String = try checkNotNil(store.sendReturningSessionId(from: nil))
    try await Task.sleep(for: .milliseconds(80))

    try checkEqual(bgCoordinator.completed.count, 1)
    try checkEqual(bgCoordinator.completed[0].sessionId, sid1)
    try checkEqual(bgCoordinator.completed[0].title, "后台会话")
    try checkEqual(bgCoordinator.completed[0].preview, "后台已完成回复")
    try check(bgCoordinator.ended.contains(sid1), "Background task must end cleanly")

    // 3. Background expiration sets interruptedByBackground = true + notifies + one-tap continue completes reply
    phase.set(1)
    store.newChat()
    drafts.queued[nil] = PreparedDraft(text: "长推理", files: [])
    let sid2: String = try checkNotNil(store.sendReturningSessionId(from: nil))
    try await Task.sleep(for: .milliseconds(80))
    bgCoordinator.triggerExpiration(for: sid2)
    try await Task.sleep(for: .milliseconds(80))

    try checkEqual(bgCoordinator.interrupted.count, 1)
    try checkEqual(bgCoordinator.interrupted[0].sessionId, sid2)
    let partialReply = Branches.visibleMessages(store.session(sid2)!).last!.assistant!
    try checkEqual(partialReply.status, .stopped)
    try checkEqual(partialReply.interruptedByBackground, true)
    try checkEqual(partialReply.replyText, "部分内容")

    bgCoordinator.isApplicationActive = true
    phase.set(2)
    store.continueReply(sid2, messageId: partialReply.id)
    try await Task.sleep(for: .milliseconds(80))

    let completedReply = Branches.visibleMessages(store.session(sid2)!).last!.assistant!
    try checkEqual(completedReply.status, .done)
    try checkEqual(completedReply.interruptedByBackground, nil)
    try checkEqual(completedReply.replyText, "部分内容已经补全。")
}

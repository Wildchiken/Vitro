import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Lightweight Test Harness

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) throws {
    if !condition() {
        throw TestFailure(description: "Assertion failed (line \(line)): \(message)")
    }
}

func checkEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "", line: Int = #line) throws {
    if lhs != rhs {
        let label = message.isEmpty ? "" : "\(message) — "
        throw TestFailure(description: "Equality failed (line \(line)): \(label)got \(lhs), expected \(rhs)")
    }
}

func makeUser(id: String, content: String, files: [FileAttachment] = [], parentId: String? = nil) -> UserMessage {
    UserMessage(id: id, content: content, files: files, createdAt: Date(timeIntervalSince1970: 1_700_000_000), parentId: parentId)
}

func makeAssistant(
    id: String,
    text: String = "",
    status: ReplyStatus = .done,
    stopReason: StopReason? = .endTurn,
    parentId: String? = nil
) -> AssistantMessage {
    let blocks: [ReplyBlock] = text.isEmpty ? [] : [.text(TextPart(text: text, citations: nil, isTemplate: nil))]
    return AssistantMessage(
        id: id,
        createdAt: Date(timeIntervalSince1970: 1_700_000_001),
        model: ChatModel.default,
        thinking: false,
        search: false,
        prefix: true,
        status: status,
        blocks: blocks,
        stopReason: stopReason,
        parentId: parentId
    )
}

// MARK: - Test Doubles

final class MockDeepSeekClient: DeepSeekClientProtocol, @unchecked Sendable {
    private let handler: @Sendable (CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error>

    init(handler: @escaping @Sendable (CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error>) {
        self.handler = handler
    }

    func verifyAPIKey(_ config: APIConfig) async throws -> [String] { ["deepseek-flash"] }

    func fetchBalance(_ config: APIConfig) async throws -> AccountBalance {
        AccountBalance(isAvailable: true, balanceInfos: [
            BalanceInfo(currency: "CNY", totalBalance: "28.40", grantedBalance: "0.00", toppedUpBalance: "28.40")
        ])
    }

    func uploadFile(_ config: APIConfig, data: Data, filename: String, mimeType: String, purpose: FilePurpose?) async throws -> FileObject {
        FileObject(id: "srv-\(filename)", sizeBytes: data.count, filename: filename, mimeType: mimeType)
    }

    func deleteFile(_ config: APIConfig, fileId: String) async throws {}

    func streamMessage(_ config: APIConfig, body: CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error> {
        handler(body)
    }

    func transcribe(_ config: APIConfig, audio: Data, filename: String, mimeType: String) async throws -> String { "" }

    func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

@MainActor
final class MockDrafts: DraftPreparing {
    var queued: [String?: PreparedDraft] = [:]
    var clearedSent: [String?] = []

    func prepareDraft(_ sessionId: String?) -> PreparedDraft? { queued[sessionId] }
    func clearSent(_ sessionId: String?) {
        clearedSent.append(sessionId)
        queued[sessionId] = nil
    }
    func clear(_ sessionId: String?) { queued[sessionId] = nil }
    func clearAll() { queued.removeAll() }
}

@MainActor
final class MockUploads: FileUploading {
    func serverId(for id: String) -> String? { nil }
    func upload(id: String, data: Data, name: String, isImage: Bool, mimeType: String) async throws -> String { "srv-\(id)" }
    func cancel(_ id: String) {}
    func cancelAll() {}
}

@MainActor
final class MockReadAloud: ReadAloudControlling {
    var stopCount = 0
    func stop() { stopCount += 1 }
}

@MainActor
final class MockToast: ToastPresenting {
    var shown: [(String, AppNoticeStyle)] = []
    var lastAction: ToastAction?
    var lifetime: Duration = .seconds(8)
    var retracted: [UUID] = []
    var actionLifetime: Duration { lifetime }
    func retract(actionID: UUID) { retracted.append(actionID) }
    func show(_ text: String, style: AppNoticeStyle, link: URL?, linkTitle: String?, action: ToastAction?) {
        shown.append((text, style))
        lastAction = action
    }
}

actor ControlledSessionRepository: SessionPersisting {
    let base: SessionRepository
    var saveDelayMs: UInt64 = 0
    var failRename = false
    var failSetPinned = false

    init(root: URL) {
        self.base = SessionRepository(root: root)
    }

    func setBehavior(saveDelayMs: UInt64? = nil, failRename: Bool? = nil, failSetPinned: Bool? = nil) {
        if let saveDelayMs { self.saveDelayMs = saveDelayMs }
        if let failRename { self.failRename = failRename }
        if let failSetPinned { self.failSetPinned = failSetPinned }
    }

    func loadSummaries() async throws -> [SessionSummary] {
        try await base.loadSummaries()
    }

    func loadSession(_ id: String) async throws -> Session? {
        try await base.loadSession(id)
    }

    func save(_ session: Session, files: [StoredFile]) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        try await base.save(session, files: files)
    }

    func rename(_ id: String, title: String) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        if failRename { throw CocoaError(.fileWriteUnknown) }
        try await base.rename(id, title: title)
    }

    func setPinned(_ id: String, pinned: Bool) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        if failSetPinned { throw CocoaError(.fileWriteUnknown) }
        try await base.setPinned(id, pinned: pinned)
    }

    func delete(_ id: String) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        try await base.delete(id)
    }

    func loadFile(_ id: String) async -> Data? {
        await base.loadFile(id)
    }

    nonisolated func loadFileSync(_ id: String) -> Data? {
        base.loadFileSync(id)
    }

    func loadAllSessions() async throws -> [Session] {
        try await base.loadAllSessions()
    }

    func replaceAll(sessions: [Session], files: [StoredFile]) async throws -> [SessionSummary] {
        try await base.replaceAll(sessions: sessions, files: files)
    }

    func searchSessions(query: String) async throws -> [SessionSearchHit] {
        try await base.searchSessions(query: query)
    }
}


func checkNotNil<T>(_ value: T?, _ message: String = "Expected non-nil value", line: Int = #line) throws -> T {
    guard let value else {
        throw TestFailure(description: "Assertion failed (line \(line)): \(message)")
    }
    return value
}

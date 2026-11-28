#if DEBUG
import Foundation
import SwiftUI
import WebKit

/// Thread-safe synchronous file backing store shared with `PreviewSessionRepository.loadFileSync`.
final class LockedPreviewFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func set(_ data: Data?, forKey id: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[id] = data
    }

    func get(_ id: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[id]
    }

    func replaceAll(with files: [StoredFile]) {
        lock.lock()
        defer { lock.unlock() }
        storage = Dictionary(files.map { ($0.id, $0.data) }, uniquingKeysWith: { _, last in last })
    }
}

/// Pure in-memory `SessionPersisting` implementation for Xcode Previews and UI harnesses.
actor PreviewSessionRepository: SessionPersisting {
    private var sessions: [String: Session]
    private let files: LockedPreviewFiles

    init(sessions: [Session] = [], files: [StoredFile] = []) {
        self.sessions = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let mirror = LockedPreviewFiles()
        mirror.replaceAll(with: files)
        self.files = mirror
    }

    func loadSummaries() async throws -> [SessionSummary] {
        sessions.values.map(\.summary).sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func loadSession(_ id: String) async throws -> Session? {
        sessions[id]
    }

    func save(_ session: Session, files newFiles: [StoredFile]) async throws {
        sessions[session.id] = session
        for file in newFiles {
            files.set(file.data, forKey: file.id)
        }
    }

    func rename(_ id: String, title: String) async throws {
        guard var session = sessions[id] else { return }
        session.title = title
        sessions[id] = session
    }

    func setPinned(_ id: String, pinned: Bool) async throws {
        guard var session = sessions[id] else { return }
        session.pinned = pinned
        sessions[id] = session
    }

    func delete(_ id: String) async throws {
        sessions.removeValue(forKey: id)
    }

    func loadFile(_ id: String) async -> Data? {
        files.get(id)
    }

    nonisolated func loadFileSync(_ id: String) -> Data? {
        files.get(id)
    }

    func loadAllSessions() async throws -> [Session] {
        sessions.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    func replaceAll(sessions newSessions: [Session], files newFiles: [StoredFile]) async throws -> [SessionSummary] {
        sessions = Dictionary(newSessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        files.replaceAll(with: newFiles)
        return newSessions.map(\.summary).sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func searchSessions(query: String) async throws -> [SessionSearchHit] {
        SessionSearchIndex.searchInMemory(sessions: Array(sessions.values), query: query)
    }
}

/// Deterministic SSE client double for interactive previews without network access.
struct PreviewDeepSeekClient: DeepSeekClientProtocol, Sendable {
    var replayDelayMs: UInt64 = 45
    var includeBalance: Bool = true

    func verifyAPIKey(_ config: APIConfig) async throws -> [String] {
        await AppSettings.presetModels
    }

    func fetchBalance(_ config: APIConfig) async throws -> AccountBalance {
        guard includeBalance else {
            return AccountBalance(isAvailable: false, balanceInfos: [])
        }
        return AccountBalance(isAvailable: true, balanceInfos: [
            BalanceInfo(currency: "CNY", totalBalance: "28.40", grantedBalance: "0.00", toppedUpBalance: "28.40")
        ])
    }

    func uploadFile(
        _ config: APIConfig,
        data: Data,
        filename: String,
        mimeType: String,
        purpose: FilePurpose?
    ) async throws -> FileObject {
        FileObject(id: "preview-\(UUID().uuidString.prefix(8))", sizeBytes: data.count, filename: filename, mimeType: mimeType)
    }

    func deleteFile(_ config: APIConfig, fileId: String) async throws {}

    func streamMessage(_ config: APIConfig, body: CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error> {
        let delay = replayDelayMs
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(
                    id: "preview-msg-\(UUID().uuidString.prefix(6))",
                    usage: MessageUsage(inputTokens: 48, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 0)
                ))
                continuation.yield(.contentBlockStart(index: 0, block: .thinking("", signature: nil)))
                let thoughts = [
                    "先梳理问题的核心假设，",
                    "再给出代码与复杂度对比。"
                ]
                for chunk in thoughts {
                    try? await Task.sleep(for: .milliseconds(delay))
                    continuation.yield(.contentBlockDelta(index: 0, delta: .thinking(chunk)))
                }
                continuation.yield(.contentBlockStop(index: 0))
                continuation.yield(.contentBlockStart(index: 1, block: .text("", citations: nil)))
                let chunks = [
                    "在狭义相对论中，静质量与能量的关系由经典方程 ",
                    "$E = mc^2$",
                    " 给出。\n\n```swift\nfunc energy(massKg: Double) -> Double {\n    let c = 299_792_458.0\n    return massKg * c * c\n}\n```\n\n",
                    "- 计算时间复杂度为 `O(1)`。\n- 保持所有物理量使用国际单位制。"
                ]
                for chunk in chunks {
                    try? await Task.sleep(for: .milliseconds(delay))
                    continuation.yield(.contentBlockDelta(index: 1, delta: .text(chunk)))
                }
                continuation.yield(.contentBlockStop(index: 1))
                continuation.yield(.messageDelta(
                    stopReason: .endTurn,
                    title: body.title?.enabled == true ? "Preview Reply" : nil,
                    usage: MessageUsage(inputTokens: 48, cacheCreationInputTokens: 0, cacheReadInputTokens: 24, outputTokens: 96)
                ))
                continuation.yield(.messageStop)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func transcribe(_ config: APIConfig, audio: Data, filename: String, mimeType: String) async throws -> String {
        "Preview transcription"
    }

    func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
#endif

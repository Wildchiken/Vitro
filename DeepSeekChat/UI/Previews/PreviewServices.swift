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
                if ProcessInfo.processInfo.arguments.contains("-previewStreamDemo") {
                    // A search, then a longer answer in uneven small pieces, as a real network delivers it.
                    // Each cited part is its own text block that ends with its citation, as the server sends them.
                    let toolId = "preview-demo-search"
                    continuation.yield(.contentBlockStart(index: 1, block: .serverToolUse(ServerToolUseBlock(
                        id: toolId,
                        name: "deepseek_web_search",
                        input: .search(query: "autumn leaves best week", queries: ["autumn leaves best week"]),
                        kind: .search
                    ))))
                    continuation.yield(.contentBlockStop(index: 1))
                    try? await Task.sleep(for: .milliseconds(900))
                    continuation.yield(.contentBlockStart(index: 2, block: .webSearchToolResult(WebSearchToolResultBlock(
                        toolUseId: toolId,
                        content: Self.streamDemoSources.map { .result($0) },
                        kind: .search
                    ))))
                    continuation.yield(.contentBlockStop(index: 2))
                    var generator = SystemRandomNumberGenerator()
                    for (offset, part) in Self.streamDemoParts.enumerated() {
                        let index = 3 + offset
                        continuation.yield(.contentBlockStart(index: index, block: .text("", citations: nil)))
                        var rest = Substring(part.text)
                        while !rest.isEmpty {
                            let size = Int.random(in: 2...14, using: &generator)
                            let piece = rest.prefix(size)
                            rest = rest.dropFirst(piece.count)
                            try? await Task.sleep(for: .milliseconds(Int.random(in: 25...140, using: &generator)))
                            continuation.yield(.contentBlockDelta(index: index, delta: .text(String(piece))))
                        }
                        if let cited = part.cites {
                            let source = Self.streamDemoSources[cited]
                            continuation.yield(.contentBlockDelta(
                                index: index,
                                delta: .citation(TextCitation(url: source.url, title: source.title))
                            ))
                        }
                        continuation.yield(.contentBlockStop(index: index))
                    }
                    continuation.yield(.messageDelta(
                        stopReason: .endTurn,
                        title: nil,
                        usage: MessageUsage(inputTokens: 48, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 320)
                    ))
                    continuation.yield(.messageStop)
                    continuation.finish()
                    return
                }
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

    /// `-previewStreamDemo`: a mixed English and Chinese answer for checking the streaming reveal and
    /// citation chips. `cites` is an index into `streamDemoSources`.
    static let streamDemoParts: [(text: String, cites: Int?)] = [
        ("Autumn colour in the hills usually peaks a week or two before the city centre.", 0),
        (" Higher valleys cool faster at night, so the maples there turn first. In town, the best week tends to fall in late November, and the famous gardens get very busy on weekends.", 1),
        ("\n\n如果想避开人流，可以选工作日的清晨出发。山里的寺庙七点左右就开门，光线也更柔和。住宿最好提前两周预订，旺季的周末房价会明显上涨。", 2),
        ("\n\n- Bring a **light jacket**: mornings are cold, afternoons are mild. Search `koyo forecast` on [the weather service](https://www.jma.go.jp/) a week ahead.\n- 夜间点灯活动一般持续到**十二月初**，开放时间以官方公告为准。", 1),
        ("\n\n```swift\nstruct LeafForecast {\n    let city: String\n    let peak: DateComponents\n\n    func isPeak(on day: Date) -> Bool {\n        let calendar = Calendar.current\n        return calendar.date(day, matchesComponents: peak)\n    }\n}\n```", nil)
    ]

    static let streamDemoSources: [WebSearchResult] = [
        WebSearchResult(
            title: "Autumn leaf color",
            url: "https://en.wikipedia.org/wiki/Autumn_leaf_color",
            snippet: "Why leaves change colour, and how temperature and altitude affect the timing.",
            siteName: "Wikipedia"
        ),
        WebSearchResult(
            title: "Autumn leaves forecast",
            url: "https://www.japan-guide.com/e/e2014.html",
            snippet: "Typical best viewing times by region.",
            siteName: "japan-guide.com"
        ),
        WebSearchResult(
            title: "Seasonal travel tips",
            url: "https://www.japan.travel/en/",
            snippet: "Planning around busy seasons and holidays.",
            siteName: "japan.travel"
        )
    ]

    func transcribe(_ config: APIConfig, audio: Data, filename: String, mimeType: String) async throws -> String {
        "Preview transcription"
    }

    func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error> {
        guard ProcessInfo.processInfo.arguments.contains("-previewStreamDemo") else {
            return AsyncThrowingStream { $0.finish() }
        }
        // A stand-in voice for checking read-along: a quiet hum per sentence, 20% slower than the
        // estimate, with a pause after each, streamed faster than real time like the real service.
        let rate = DeepSeekAPI.ttsSampleRate
        var samples: [Int16] = Array(repeating: 0, count: Int(rate * 0.2))
        for sentence in ReadAlong.sentences(text) {
            let length = Int(ReadAlong.estimatedSeconds(sentence) * 1.2 * rate)
            for index in 0..<length {
                let t = Double(index) / rate
                let syllables = 0.65 + 0.35 * sin(2 * .pi * 4.5 * t)
                samples.append(Int16(sin(2 * .pi * 180 * t) * syllables * 1600))
            }
            samples.append(contentsOf: repeatElement(0, count: Int(rate * 0.35)))
        }
        let bytes = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                let chunk = Int(rate * 0.5) * 2
                var offset = 0
                while offset < bytes.count, !Task.isCancelled {
                    let end = min(bytes.count, offset + chunk)
                    continuation.yield(bytes.subdata(in: offset..<end))
                    offset = end
                    try? await Task.sleep(for: .milliseconds(120))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif

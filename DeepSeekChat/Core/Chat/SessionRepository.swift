import Foundation

/// Guards for names that come from outside the app (imported archives, attachment metadata) before they become part
/// of a path.
enum SafePath {
    /// True when `name` can be used as one path component exactly as it is.
    static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 200
            && !name.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0 == "\0" }
    }

    /// `name` when it is safe, else a stand-in derived from it: the same input always gives the same result.
    static func component(for name: String) -> String {
        guard !isComponent(name) else { return name }
        // FNV-1a: stable across launches, unlike `hashValue`.
        let hash = name.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return "imported-" + String(hash, radix: 16)
    }

    /// A display name turned into a safe file name; separators become `_` and the extension is kept.
    static func fileName(_ name: String) -> String {
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map {
            $0 == "/" || $0 == "\\" || $0 == "\0" ? "_" : $0
        }))
        if cleaned.utf8.count > 200 {
            let ext = (cleaned as NSString).pathExtension.prefix(16)
            var stem = (cleaned as NSString).deletingPathExtension
            while stem.utf8.count > 160 { stem.removeLast() }
            cleaned = ext.isEmpty ? stem : "\(stem).\(ext)"
        }
        return isComponent(cleaned) ? cleaned : "file"
    }
}

/// File-based persistence (the iOS counterpart of chat-demo's IndexedDB `db.ts`).
///
/// Layout under Application Support/ChatData:
/// - `index.json`            list metadata + the attachment ids each session references
/// - `sessions/{id}.json`    one document per session with its full message tree
/// - `files/{fileId}`        attachment originals, shared by every message referencing the id
///
/// All I/O runs on this actor, off the main thread; writes are atomic.
actor SessionRepository: SessionPersisting {

    struct IndexEntry: Codable, Sendable {
        var summary: SessionSummary
        var fileIds: [String]
    }

    private let root: URL
    private var sessionsDir: URL { root.appendingPathComponent("sessions", isDirectory: true) }
    private var filesDir: URL { root.appendingPathComponent("files", isDirectory: true) }
    private var indexURL: URL { root.appendingPathComponent("index.json") }
    private var index: [String: IndexEntry]?
    private let searchIndex: SessionSearchIndex
    private var searchIndexReady = false
    private let spotlight: any SpotlightIndexing
    private var spotlightSynced = false

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()

    init(root: URL? = nil, spotlight: any SpotlightIndexing = NoopSpotlightIndexer()) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ChatData", isDirectory: true)
        self.root = base
        self.searchIndex = SessionSearchIndex(root: base)
        self.spotlight = spotlight
    }

    /// Populates CoreSpotlight once per launch with stored conversations (no-op in tests/previews).
    func syncSpotlightIfNeeded() async {
        guard !spotlightSynced else { return }
        spotlightSynced = true
        let all = (try? loadAllSessions()) ?? []
        await spotlight.reindexAll(all)
    }

    private func ensureSearchIndexPopulated() async {
        if searchIndexReady { return }
        if await searchIndex.isPopulated() {
            searchIndexReady = true
            return
        }
        let all = (try? loadAllSessions()) ?? []
        await searchIndex.rebuild(sessions: all)
        searchIndexReady = true
    }

    private func shouldSyncSearchIndex() async -> Bool {
        if searchIndexReady { return true }
        let populated = await searchIndex.isPopulated()
        if populated { searchIndexReady = true }
        return populated
    }

    private func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: filesDir, withIntermediateDirectories: true)
    }

    private func loadIndex() throws -> [String: IndexEntry] {
        if let index { return index }
        try ensureDirectories()
        var loaded: [String: IndexEntry] = [:]
        if let data = try? Data(contentsOf: indexURL) {
            let entries = try decoder.decode([IndexEntry].self, from: data)
            loaded = Dictionary(entries.map { ($0.summary.id, $0) }, uniquingKeysWith: { _, last in last })
        }
        index = loaded
        return loaded
    }

    private func writeIndex(_ value: [String: IndexEntry]) throws {
        index = value
        let data = try encoder.encode(Array(value.values))
        try data.write(to: indexURL, options: .atomic)
    }

    private func sessionURL(_ id: String) -> URL { sessionsDir.appendingPathComponent("\(id).json") }
    private func fileURL(_ id: String) -> URL { filesDir.appendingPathComponent(id) }

    private static func fileIds(of session: Session) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for message in session.messages {
            guard case let .user(user) = message else { continue }
            for file in user.files where seen.insert(file.id).inserted { ids.append(file.id) }
        }
        return ids
    }

    // MARK: Sessions

    func loadSummaries() throws -> [SessionSummary] {
        var index = try loadIndex()
        var dirty = false
        for (id, entry) in index where entry.summary.lastPreview == nil {
            if let session = try loadSession(id) {
                var updated = session.summary
                updated.title = entry.summary.title
                updated.pinned = entry.summary.pinned
                updated.lastPreview = session.computeLastPreview() ?? ""
                index[id] = IndexEntry(summary: updated, fileIds: entry.fileIds)
                dirty = true
            }
        }
        if dirty {
            try? writeIndex(index)
        }
        return index.values.map(\.summary).sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func loadSession(_ id: String) throws -> Session? {
        guard let data = try? Data(contentsOf: sessionURL(id)) else { return nil }
        return try decoder.decode(Session.self, from: data)
    }

    /// Saves the session and any new attachment originals (written before the session that references them).
    func save(_ session: Session, files: [StoredFile] = []) async throws {
        var index = try loadIndex()
        for file in files where SafePath.isComponent(file.id) && !FileManager.default.fileExists(atPath: fileURL(file.id).path) {
            try file.data.write(to: fileURL(file.id), options: .atomic)
        }
        let data = try encoder.encode(session)
        try data.write(to: sessionURL(session.id), options: .atomic)
        index[session.id] = IndexEntry(summary: session.summary, fileIds: Self.fileIds(of: session))
        try writeIndex(index)
        if await shouldSyncSearchIndex() {
            await searchIndex.upsert(session)
        }
        await spotlight.index(session)
    }

    func rename(_ id: String, title: String) async throws {
        var index = try loadIndex()
        guard var session = try loadSession(id) else { return }
        session.title = title
        try encoder.encode(session).write(to: sessionURL(id), options: .atomic)
        index[id]?.summary.title = title
        try writeIndex(index)
        if await shouldSyncSearchIndex() {
            await searchIndex.updateTitle(sessionId: id, title: title, updatedAt: session.updatedAt)
        }
        await spotlight.updateTitle(sessionId: id, title: title)
    }

    func setPinned(_ id: String, pinned: Bool) throws {
        var index = try loadIndex()
        guard var session = try loadSession(id) else { return }
        session.pinned = pinned
        try encoder.encode(session).write(to: sessionURL(id), options: .atomic)
        index[id]?.summary.pinned = pinned
        try writeIndex(index)
    }

    /// Deletes a session; local originals are removed only when no other session references them.
    /// Remote files are not deleted (they may be shared by several sessions).
    func delete(_ id: String) async throws {
        var index = try loadIndex()
        let removed = index.removeValue(forKey: id)
        try? FileManager.default.removeItem(at: sessionURL(id))
        try writeIndex(index)
        let stillUsed = Set(index.values.flatMap(\.fileIds))
        for fileId in removed?.fileIds ?? [] where SafePath.isComponent(fileId) && !stillUsed.contains(fileId) {
            try? FileManager.default.removeItem(at: fileURL(fileId))
        }
        if await shouldSyncSearchIndex() {
            await searchIndex.delete(sessionId: id)
        }
        await spotlight.remove(sessionId: id)
    }

    func searchSessions(query: String) async throws -> [SessionSearchHit] {
        await ensureSearchIndexPopulated()
        return await searchIndex.search(query: query)
    }

    // MARK: Files

    func loadFile(_ id: String) -> Data? {
        guard SafePath.isComponent(id) else { return nil }
        return try? Data(contentsOf: fileURL(id))
    }

    /// Synchronous file read for export (called from the export task on this actor's behalf).
    nonisolated func loadFileSync(_ id: String) -> Data? {
        guard SafePath.isComponent(id) else { return nil }
        return try? Data(contentsOf: root.appendingPathComponent("files", isDirectory: true).appendingPathComponent(id))
    }

    /// Loads every session (for export). Throws if a listed session can't be read.
    func loadAllSessions() throws -> [Session] {
        try loadIndex().values.sorted { $0.summary.updatedAt > $1.summary.updatedAt }.map { entry in
            guard let session = try loadSession(entry.summary.id) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            return session
        }
    }

    // MARK: Replace all (import / delete all)

    /// Atomically replaces every session and attachment: writes a staging directory first and swaps it in
    /// only on success, so a failed import keeps the existing history. An empty input deletes everything.
    func replaceAll(sessions: [Session], files: [StoredFile]) async throws -> [SessionSummary] {
        let fm = FileManager.default
        let parent = root.deletingLastPathComponent()
        let staging = parent.appendingPathComponent("ChatData.staging", isDirectory: true)
        try? fm.removeItem(at: staging)
        let stagingSessions = staging.appendingPathComponent("sessions", isDirectory: true)
        let stagingFiles = staging.appendingPathComponent("files", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingSessions, withIntermediateDirectories: true)
            try fm.createDirectory(at: stagingFiles, withIntermediateDirectories: true)
            for file in files where SafePath.isComponent(file.id) {
                try file.data.write(to: stagingFiles.appendingPathComponent(file.id), options: .atomic)
            }
            var entries: [IndexEntry] = []
            for session in sessions {
                try encoder.encode(session).write(to: stagingSessions.appendingPathComponent("\(session.id).json"), options: .atomic)
                entries.append(IndexEntry(summary: session.summary, fileIds: Self.fileIds(of: session)))
            }
            try encoder.encode(entries).write(to: staging.appendingPathComponent("index.json"), options: .atomic)

            await searchIndex.close()
            if fm.fileExists(atPath: root.path) {
                _ = try fm.replaceItemAt(root, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: root)
            }
            index = Dictionary(entries.map { ($0.summary.id, $0) }, uniquingKeysWith: { _, last in last })
            await searchIndex.rebuild(sessions: sessions)
            searchIndexReady = true
            await spotlight.reindexAll(sessions)
            spotlightSynced = true
            return entries.map(\.summary).sorted {
                if $0.pinned != $1.pinned { return $0.pinned }
                return $0.updatedAt > $1.updatedAt
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }
}

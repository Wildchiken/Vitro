import Foundation
import SQLite3

/// Ranked search match returned by `SessionSearchIndex` and `SessionPersisting.searchSessions`.
struct SessionSearchHit: Equatable, Hashable, Sendable {
    var sessionId: String
    /// First matching message id when matched inside message content; `nil` for title-only matches.
    var messageId: String?
    /// Compact single-line excerpt around the matched text (`""` for title-only matches).
    var snippet: String
    var isTitleMatch: Bool
    var updatedAt: Date
}

/// On-disk SQLite FTS5 (`trigram`) full-text search index over session titles and message bodies.
///
/// Queries with terms >= 3 characters hit the FTS5 trigram index directly; shorter 1–2 character
/// queries (common in CJK and short tokens) fall back to `LIKE` filtering + Swift localized matching.
actor SessionSearchIndex {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct CandidateRow: Sendable {
        var sessionId: String
        var messageId: String?
        var isTitle: Bool
        var updatedAt: Date
        var content: String
    }

    private let dbURL: URL
    private var db: OpaquePointer?
    private var schemaReady = false

    init(root: URL) {
        self.dbURL = root.appendingPathComponent("search.sqlite")
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    /// Closes any active database handle (call before swapping/replacing the parent directory).
    func close() {
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
        schemaReady = false
    }

    // MARK: - Index Lifecycle

    func isPopulated() -> Bool {
        guard ensureOpen() else { return false }
        let sql = "SELECT value FROM search_meta WHERE key = 'populated' LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) else {
            return false
        }
        return String(cString: ptr) == "1"
    }

    func rebuild(sessions: [Session]) {
        guard ensureOpen() else { return }
        guard executeTransaction({
            guard execute("DELETE FROM search_fts;") else { return false }
            for session in sessions {
                guard insertRows(for: session) else { return false }
            }
            return setPopulatedFlag()
        }) else {
            resetCorruptDatabase()
            return
        }
    }

    func upsert(_ session: Session) {
        guard ensureOpen() else { return }
        let ok = executeTransaction {
            guard deleteRows(sessionId: session.id),
                  insertRows(for: session),
                  setPopulatedFlag() else {
                return false
            }
            return true
        }
        if !ok {
            resetCorruptDatabase()
        }
    }

    func updateTitle(sessionId: String, title: String, updatedAt: Date = Date()) {
        guard ensureOpen() else { return }
        let ok = executeTransaction {
            let deleteSQL = "DELETE FROM search_fts WHERE session_id = ? AND is_title = 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, deleteSQL, -1, &stmt, nil) == SQLITE_OK else { return false }
            sqlite3_bind_text(stmt, 1, sessionId, -1, Self.sqliteTransient)
            let deleted = sqlite3_step(stmt) == SQLITE_DONE
            sqlite3_finalize(stmt)
            guard deleted else { return false }

            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return insertRow(
                    sessionId: sessionId,
                    messageId: "",
                    isTitle: true,
                    updatedAt: updatedAt,
                    content: trimmed
                )
            }
            return true
        }
        if !ok {
            resetCorruptDatabase()
        }
    }

    func delete(sessionId: String) {
        guard ensureOpen() else { return }
        _ = executeTransaction {
            deleteRows(sessionId: sessionId)
        }
    }

    // MARK: - Search

    func search(query: String, limit: Int = 50) -> [SessionSearchHit] {
        let terms = Self.parseTerms(query)
        guard !terms.isEmpty, ensureOpen() else { return [] }

        let trigramTerms = terms.filter { $0.count >= 3 }
        let shortTerms = terms.filter { $0.count < 3 }

        var clauses: [String] = []
        var matchExpr = ""
        if !trigramTerms.isEmpty {
            matchExpr = trigramTerms.map { term in
                let escaped = term.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\""
            }.joined(separator: " ")
            clauses.append("search_fts MATCH ?")
        }

        var likePatterns: [String] = []
        for term in shortTerms {
            let escaped = escapeLike(term)
            likePatterns.append("%\(escaped)%")
            clauses.append("content LIKE ? ESCAPE '\\'")
        }

        let sql = """
        SELECT session_id, message_id, is_title, updated_at, content
        FROM search_fts
        WHERE \(clauses.joined(separator: " AND "))
        ORDER BY is_title DESC, updated_at DESC
        LIMIT 300;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var bindIndex: Int32 = 1
        if !trigramTerms.isEmpty {
            sqlite3_bind_text(stmt, bindIndex, matchExpr, -1, Self.sqliteTransient)
            bindIndex += 1
        }
        for pattern in likePatterns {
            sqlite3_bind_text(stmt, bindIndex, pattern, -1, Self.sqliteTransient)
            bindIndex += 1
        }

        var candidates: [CandidateRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let sidPtr = sqlite3_column_text(stmt, 0),
                  let contentPtr = sqlite3_column_text(stmt, 4) else { continue }
            let sessionId = String(cString: sidPtr)
            let messageIdRaw = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let isTitle = sqlite3_column_int(stmt, 2) != 0
            let updatedSeconds = sqlite3_column_double(stmt, 3)
            let content = String(cString: contentPtr)

            guard terms.allSatisfy({ content.localizedCaseInsensitiveContains($0) }) else { continue }

            candidates.append(CandidateRow(
                sessionId: sessionId,
                messageId: (!isTitle && !messageIdRaw.isEmpty) ? messageIdRaw : nil,
                isTitle: isTitle,
                updatedAt: Date(timeIntervalSince1970: updatedSeconds),
                content: content
            ))
        }

        return Self.aggregate(candidates: candidates, terms: terms, limit: limit)
    }

    // MARK: - Shared Pure-Swift Text, Snippet & In-Memory Helpers

    static func parseTerms(_ query: String) -> [String] {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    static func indexableText(for message: Message) -> String {
        switch message {
        case let .user(user):
            var parts: [String] = []
            let body = user.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { parts.append(body) }
            let fileNames = user.files.map(\.name).filter { !$0.isEmpty }
            if !fileNames.isEmpty { parts.append(fileNames.joined(separator: " ")) }
            return parts.joined(separator: "\n")

        case let .assistant(reply):
            var parts: [String] = []
            for block in reply.blocks {
                switch block {
                case let .text(part):
                    let trimmed = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { parts.append(trimmed) }
                case let .thinking(part):
                    let trimmed = part.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { parts.append(trimmed) }
                case .serverToolUse, .webSearchToolResult, .webFetchToolResult:
                    break
                }
            }
            return parts.joined(separator: "\n")
        }
    }

    static func makeSnippet(from text: String, terms: [String]) -> String {
        let nonEmptyTerms = terms.filter { !$0.isEmpty }
        let cleaned = Session.stripMarkdownForPreview(text)
        let rawCollapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        let normalized: String = {
            if !nonEmptyTerms.isEmpty {
                let contains = { (haystack: String, term: String) in
                    haystack.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
                if !nonEmptyTerms.allSatisfy({ contains(cleaned, $0) }), !rawCollapsed.isEmpty {
                    // Cleaning dropped something searched for (a code language, `__init__`): show the text with
                    // only the loudest markers removed, and the raw text if the search was for a marker itself.
                    let light = lightlyStripped(text)
                    if nonEmptyTerms.allSatisfy({ contains(light, $0) }) { return light }
                    if nonEmptyTerms.contains(where: { contains(rawCollapsed, $0) }) { return rawCollapsed }
                }
            }
            return cleaned.isEmpty ? rawCollapsed : cleaned
        }()
        guard !normalized.isEmpty else { return "" }

        var matchRange: Range<String.Index>?
        for term in nonEmptyTerms {
            if let range = normalized.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                if let current = matchRange {
                    if range.lowerBound < current.lowerBound { matchRange = range }
                } else {
                    matchRange = range
                }
            }
        }

        var start: String.Index
        if let matchRange {
            let candidateStart = normalized.index(matchRange.lowerBound, offsetBy: -22, limitedBy: normalized.startIndex)
                ?? normalized.startIndex
            start = snapStartToWordBoundary(in: normalized, candidate: candidateStart, upperLimit: matchRange.lowerBound)
        } else {
            start = normalized.startIndex
        }

        let minEnd = matchRange?.upperBound ?? start
        let rawEnd = normalized.index(start, offsetBy: 92, limitedBy: normalized.endIndex) ?? normalized.endIndex
        let clampedRawEnd = max(rawEnd, minEnd)
        let end = Session.snapEndToWordBoundary(in: normalized, candidate: clampedRawEnd, lowerLimit: minEnd)

        let trimSet = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·"))
        var slice = String(normalized[start..<end])
        if start > normalized.startIndex {
            slice = trimLeading(slice, charactersIn: trimSet.union(CharacterSet(charactersIn: ".,;:!?) ]")))
        }
        if end < normalized.endIndex {
            slice = trimTrailing(slice, charactersIn: trimSet)
        }
        if slice.isEmpty {
            slice = String(normalized[start..<end]).trimmingCharacters(in: .whitespaces)
        }

        var snippet = slice
        if start > normalized.startIndex { snippet = "…" + snippet }
        if end < normalized.endIndex { snippet += "…" }
        return snippet
    }

    private static func snapStartToWordBoundary(in text: String, candidate: String.Index, upperLimit: String.Index) -> String.Index {
        guard candidate > text.startIndex, candidate < upperLimit else { return candidate }
        var idx = candidate
        let maxForward = text.index(candidate, offsetBy: 24, limitedBy: upperLimit) ?? upperLimit
        let limit = min(maxForward, upperLimit)
        while idx < limit,
              Session.isASCIIWordCharacter(text[text.index(before: idx)]),
              Session.isASCIIWordCharacter(text[idx]) {
            idx = text.index(after: idx)
        }
        while idx < upperLimit,
              let scalar = text[idx].unicodeScalars.first,
              CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·.,;:!?)]")).contains(scalar) {
            idx = text.index(after: idx)
        }
        return idx < upperLimit ? idx : candidate
    }

    /// `text` on one line without code fences, backticks, bold markers and heading hashes. Underscores stay,
    /// so names like `__init__` survive.
    private static func lightlyStripped(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?m)^[ \t]{0,3}#{1,6}[ \t]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "~~~", with: " ")
            .replacingOccurrences(of: "`", with: " ")
            .replacingOccurrences(of: "**", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func trimLeading(_ text: String, charactersIn set: CharacterSet) -> String {
        var idx = text.startIndex
        while idx < text.endIndex,
              text[idx].unicodeScalars.allSatisfy({ set.contains($0) }) {
            idx = text.index(after: idx)
        }
        return String(text[idx...])
    }

    private static func trimTrailing(_ text: String, charactersIn set: CharacterSet) -> String {
        var idx = text.endIndex
        while idx > text.startIndex {
            let prev = text.index(before: idx)
            guard text[prev].unicodeScalars.allSatisfy({ set.contains($0) }) else { break }
            idx = prev
        }
        return String(text[..<idx])
    }

    static func searchInMemory(sessions: [Session], query: String, limit: Int = 50) -> [SessionSearchHit] {
        let terms = parseTerms(query)
        guard !terms.isEmpty else { return [] }

        var candidates: [CandidateRow] = []
        for session in sessions {
            let trimmedTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTitle.isEmpty, terms.allSatisfy({ trimmedTitle.localizedCaseInsensitiveContains($0) }) {
                candidates.append(CandidateRow(
                    sessionId: session.id,
                    messageId: nil,
                    isTitle: true,
                    updatedAt: session.updatedAt,
                    content: trimmedTitle
                ))
            }
            for message in session.messages.reversed() {
                let text = indexableText(for: message)
                guard !text.isEmpty, terms.allSatisfy({ text.localizedCaseInsensitiveContains($0) }) else { continue }
                candidates.append(CandidateRow(
                    sessionId: session.id,
                    messageId: message.id,
                    isTitle: false,
                    updatedAt: session.updatedAt,
                    content: text
                ))
            }
        }

        return aggregate(candidates: candidates, terms: terms, limit: limit)
    }

    // MARK: - Private SQLite Helpers

    private static func aggregate(candidates: [CandidateRow], terms: [String], limit: Int) -> [SessionSearchHit] {
        struct Accumulator {
            var sessionId: String
            var isTitleMatch = false
            var bestBody: CandidateRow?
            var updatedAt: Date
        }

        var bySession: [String: Accumulator] = [:]
        for row in candidates {
            var acc = bySession[row.sessionId] ?? Accumulator(
                sessionId: row.sessionId,
                isTitleMatch: false,
                bestBody: nil,
                updatedAt: row.updatedAt
            )
            if row.updatedAt > acc.updatedAt {
                acc.updatedAt = row.updatedAt
            }
            if row.isTitle {
                acc.isTitleMatch = true
            } else if acc.bestBody == nil {
                acc.bestBody = row
            }
            bySession[row.sessionId] = acc
        }

        let hits: [SessionSearchHit] = bySession.values.map { acc in
            if let body = acc.bestBody {
                return SessionSearchHit(
                    sessionId: acc.sessionId,
                    messageId: body.messageId,
                    snippet: makeSnippet(from: body.content, terms: terms),
                    isTitleMatch: acc.isTitleMatch,
                    updatedAt: acc.updatedAt
                )
            } else {
                return SessionSearchHit(
                    sessionId: acc.sessionId,
                    messageId: nil,
                    snippet: "",
                    isTitleMatch: true,
                    updatedAt: acc.updatedAt
                )
            }
        }

        let sorted = hits.sorted { lhs, rhs in
            if lhs.isTitleMatch != rhs.isTitleMatch { return lhs.isTitleMatch }
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.sessionId < rhs.sessionId
        }
        return Array(sorted.prefix(limit))
    }

    private static let setupSQL = """
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    CREATE TABLE IF NOT EXISTS search_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5(
        session_id UNINDEXED,
        message_id UNINDEXED,
        is_title UNINDEXED,
        updated_at UNINDEXED,
        content,
        tokenize = 'trigram'
    );
    """

    private func ensureOpen() -> Bool {
        if db != nil && schemaReady { return true }
        if openAndInitializeSchema() { return true }
        resetCorruptDatabase()
        return openAndInitializeSchema()
    }

    private func openAndInitializeSchema() -> Bool {
        let dir = dbURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if db == nil {
            var handle: OpaquePointer?
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
            guard sqlite3_open_v2(dbURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
                if let handle { sqlite3_close_v2(handle) }
                return false
            }
            db = handle
        }

        guard execute(Self.setupSQL) else {
            close()
            return false
        }
        schemaReady = true
        return true
    }

    private func resetCorruptDatabase() {
        close()
        let fm = FileManager.default
        try? fm.removeItem(at: dbURL)
        try? fm.removeItem(at: URL(fileURLWithPath: dbURL.path + "-wal"))
        try? fm.removeItem(at: URL(fileURLWithPath: dbURL.path + "-shm"))
    }

    private func execute(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func executeTransaction(_ work: () -> Bool) -> Bool {
        guard execute("BEGIN IMMEDIATE;") else { return false }
        if work() {
            if execute("COMMIT;") { return true }
        }
        _ = execute("ROLLBACK;")
        return false
    }

    private func setPopulatedFlag() -> Bool {
        let sql = "INSERT OR REPLACE INTO search_meta (key, value) VALUES ('populated', '1');"
        return execute(sql)
    }

    private func deleteRows(sessionId: String) -> Bool {
        let sql = "DELETE FROM search_fts WHERE session_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, sessionId, -1, Self.sqliteTransient)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func insertRows(for session: Session) -> Bool {
        let trimmedTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            guard insertRow(
                sessionId: session.id,
                messageId: "",
                isTitle: true,
                updatedAt: session.updatedAt,
                content: trimmedTitle
            ) else { return false }
        }
        // Insert messages newest-first so ties/ORDER BY keep recent matching messages first.
        for message in session.messages.reversed() {
            let text = Self.indexableText(for: message)
            guard !text.isEmpty else { continue }
            guard insertRow(
                sessionId: session.id,
                messageId: message.id,
                isTitle: false,
                updatedAt: session.updatedAt,
                content: text
            ) else { return false }
        }
        return true
    }

    private func insertRow(
        sessionId: String,
        messageId: String,
        isTitle: Bool,
        updatedAt: Date,
        content: String
    ) -> Bool {
        let sql = """
        INSERT INTO search_fts (session_id, message_id, is_title, updated_at, content)
        VALUES (?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, sessionId, -1, Self.sqliteTransient)
        sqlite3_bind_text(stmt, 2, messageId, -1, Self.sqliteTransient)
        sqlite3_bind_int(stmt, 3, isTitle ? 1 : 0)
        sqlite3_bind_double(stmt, 4, updatedAt.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 5, content, -1, Self.sqliteTransient)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}

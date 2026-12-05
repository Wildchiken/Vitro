import Foundation
import Observation

/// Conversation state and actions (port of chat-demo `services/chat/store.ts`).
@MainActor
@Observable
final class ChatStore {
    static let fileRetryLimit = 2
    static let fileRetryBaseDelay: Double = 1
    static let sessionCacheLimit = 8
    static let streamFlushInterval: Duration = .milliseconds(60)

    /// How long to gather deltas before redrawing a reply of `bytes` UTF-8 bytes of text and thinking.
    /// Redrawing costs more the longer the reply is: at a fixed 60 ms a very long one kept the main thread busy
    /// all the time and the screen stuttered, so long replies redraw less often (up to every 400 ms).
    static func flushInterval(forReplyBytes bytes: Int) -> Duration {
        streamFlushInterval + .milliseconds(min(340, max(0, bytes - 15_000) / 300))
    }

    private(set) var ready = false
    private(set) var initError = false
    /// Locks interaction while importing or deleting all history.
    private(set) var importingHistory = false
    /// List metadata only, sorted by updatedAt desc.
    private(set) var sessions: [SessionSummary] = []
    private(set) var sessionCache: [String: Session] = [:]
    /// Hot per-turn streaming state isolated from `sessionCache` so 60ms deltas avoid tree churn.
    private(set) var activeStreams: [String: ActiveStreamState] = [:]
    private(set) var loadErrors: Set<String> = []
    private(set) var saveErrors: Set<String> = []
    /// App-wide "last active chat" fallback used for cache pinning, new-window bootstrap and
    /// soft-delete bookkeeping. Each window's visible chat is `WindowSessionController.activeSessionId`;
    /// UI code updates this only through `setLastActiveFallback(_:)`. nil = new chat (welcome screen).
    private(set) var lastActiveSessionId: String?
    /// Sessions currently generating a reply.
    private(set) var streamingIds: Set<String> = []
    /// Full-text search matches keyed by session id (`nil` result ids = not actively searching).
    private(set) var searchHits: [String: SessionSearchHit] = [:]
    private(set) var searchResultIds: [String]?
    private(set) var isSearching = false

    @ObservationIgnored let client: any DeepSeekClientProtocol
    @ObservationIgnored let repository: any SessionPersisting
    @ObservationIgnored let settings: any SettingsProviding
    @ObservationIgnored let drafts: any DraftPreparing
    @ObservationIgnored let uploads: any FileUploading
    @ObservationIgnored let readAloud: any ReadAloudControlling
    @ObservationIgnored let toast: any ToastPresenting
    @ObservationIgnored let backgroundCoordinator: any BackgroundGenerationCoordinating

    struct PendingDelete {
        let id: String
        let summary: SessionSummary
        let cachedSession: Session?
        let pendingFiles: [StoredFile]?
        let wasActive: Bool
        let wasUnsaved: Bool
        let epoch: Int
        let commitTask: Task<Void, Never>
        let toast: (any ToastPresenting)?
        let undoActionID: UUID
        let onUndo: (@MainActor @Sendable () -> Void)?
    }

    /// Per-session stream tasks and live buffers (observable stream UI state lives in `activeStreams` / `streamingIds`).
    @ObservationIgnored var streams = StreamRuntime()
    @ObservationIgnored private var windowSessionCounts: [String: Int] = [:]
    @ObservationIgnored var titleRequests: Set<String> = [] // session ids allowed to receive a title
    @ObservationIgnored var unsaved: Set<String> = []
    @ObservationIgnored var pendingFiles: [String: [StoredFile]] = [:]
    @ObservationIgnored var deleting: Set<String> = []
    @ObservationIgnored var pendingDelete: PendingDelete?
    @ObservationIgnored var pendingDeleteCommit: Task<Void, Never>?
    @ObservationIgnored var saveChains: [String: Task<Void, Never>] = [:]
    /// LRU stamps used by `trimCache()`.
    @ObservationIgnored var recency = CacheRecency()
    @ObservationIgnored var loads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var derivedCache: [String: DerivedSessionView] = [:]
    @ObservationIgnored var historyEpoch = 0
    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var pendingFocusMessages: [String: String] = [:]

    init(
        client: any DeepSeekClientProtocol,
        repository: any SessionPersisting,
        settings: any SettingsProviding,
        drafts: any DraftPreparing,
        uploads: any FileUploading,
        readAloud: any ReadAloudControlling,
        toast: any ToastPresenting,
        backgroundCoordinator: (any BackgroundGenerationCoordinating)? = nil
    ) {
        self.client = client
        self.repository = repository
        self.settings = settings
        self.drafts = drafts
        self.uploads = uploads
        self.readAloud = readAloud
        self.toast = toast
        self.backgroundCoordinator = backgroundCoordinator ?? NoopBackgroundGenerationCoordinator()
    }

    // MARK: Accessors & Shared Cache Helpers

    func session(_ id: String) -> Session? { sessionCache[id] }

    func activeStream(for sessionId: String) -> ActiveStreamState? {
        activeStreams[sessionId]
    }

    func derivedView(for sessionId: String) -> DerivedSessionView? {
        if let cached = derivedCache[sessionId] { return cached }
        guard let session = sessionCache[sessionId] else { return nil }
        let view = DerivedSessionView(
            path: Branches.visibleMessages(session),
            versions: Branches.versions(session)
        )
        derivedCache[sessionId] = view
        return view
    }

    func isStreaming(_ sessionId: String?) -> Bool {
        guard let sessionId else { return false }
        return streamingIds.contains(sessionId)
    }

    var lastActiveSession: Session? { lastActiveSessionId.flatMap { sessionCache[$0] } }

    func touch(_ id: String) {
        recency.touch(id)
    }

    func retainWindowSession(_ id: String?) {
        guard let id else { return }
        windowSessionCounts[id, default: 0] += 1
    }

    func releaseWindowSession(_ id: String?) {
        guard let id, let count = windowSessionCounts[id] else { return }
        if count <= 1 {
            windowSessionCounts.removeValue(forKey: id)
        } else {
            windowSessionCounts[id] = count - 1
        }
        trimCache()
    }

    func trimCache() {
        guard sessionCache.count > Self.sessionCacheLimit else { return }
        let removable = sessionCache.keys
            .filter {
                $0 != lastActiveSessionId
                    && (windowSessionCounts[$0] ?? 0) == 0
                    && !streamingIds.contains($0)
                    && !unsaved.contains($0)
                    && !deleting.contains($0)
            }
            .sorted { recency.isOlder($0, than: $1) }
        for id in removable.prefix(sessionCache.count - Self.sessionCacheLimit) {
            sessionCache[id] = nil
            derivedCache[id] = nil
            recency.forget(id)
        }
    }

    func sortSessions() {
        sessions.sort {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func updateSession(_ id: String, _ change: (inout Session) -> Void) {
        guard var session = sessionCache[id] else { return }
        let before = session.summary
        change(&session)
        sessionCache[id] = session
        derivedCache[id] = nil
        let after = session.summary // built once: it makes the list preview
        if after != before, let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index] = after
            if after.pinned != before.pinned || after.updatedAt != before.updatedAt {
                sortSessions()
            }
        }
    }

    func updateReply(_ sessionId: String, _ reply: AssistantMessage) {
        updateSession(sessionId) { session in
            guard let index = session.messages.firstIndex(where: { $0.id == reply.id }) else { return }
            var updated = reply
            updated.parentId = session.messages[index].parentId
            updated.selectedChildId = session.messages[index].selectedChildId
            session.messages[index] = .assistant(updated)
        }
    }

    /// Combines persisted session state with any in-flight streaming message without dirtying `sessionCache`.
    func mergedSession(_ id: String) -> Session? {
        guard var session = sessionCache[id] else { return nil }
        if let stream = activeStreams[id],
           let index = session.messages.firstIndex(where: { $0.id == stream.messageId }) {
            var liveReply = streams.liveReplies[id]?() ?? stream.reply
            liveReply.parentId = session.messages[index].parentId
            liveReply.selectedChildId = session.messages[index].selectedChildId
            session.messages[index] = .assistant(liveReply)
        }
        return session
    }

    // MARK: Internal Observable Mutators (for extension files)

    func mutateSummary(at index: Int, _ change: (inout SessionSummary) -> Void) {
        guard sessions.indices.contains(index) else { return }
        change(&sessions[index])
    }

    /// Adds a freshly created session at the top of the list and caches it.
    func insertNewSession(_ session: Session, makeActive: Bool) {
        sessions.insert(session.summary, at: 0)
        sessionCache[session.id] = session
        derivedCache[session.id] = nil
        if makeActive {
            lastActiveSessionId = session.id
        }
    }

    func setLastActiveFallback(_ id: String?) {
        lastActiveSessionId = id
    }

    func setImportingHistory(_ importing: Bool) {
        importingHistory = importing
    }

    func markSaveError(_ sessionId: String, hasError: Bool) {
        if hasError {
            saveErrors.insert(sessionId)
        } else {
            saveErrors.remove(sessionId)
        }
    }

    func setStreaming(_ sessionId: String, active: Bool) {
        if active {
            streamingIds.insert(sessionId)
        } else {
            streamingIds.remove(sessionId)
        }
    }

    func setActiveStream(_ sessionId: String, state: ActiveStreamState?) {
        activeStreams[sessionId] = state
    }

    func updateActiveStream(_ sessionId: String, reply: AssistantMessage) {
        activeStreams[sessionId]?.update(reply)
    }

    func cacheSession(_ id: String, session: Session) {
        sessionCache[id] = session
        derivedCache[id] = nil
    }

    func setSearchState(hits: [String: SessionSearchHit], resultIds: [String]?, isSearching: Bool) {
        self.searchHits = hits
        self.searchResultIds = resultIds
        self.isSearching = isSearching
    }

    func setSearching(_ searching: Bool) {
        self.isSearching = searching
    }

    func removeSearchEntry(for id: String) {
        searchHits.removeValue(forKey: id)
        searchResultIds?.removeAll { $0 == id }
    }

    func removeSessionForSoftDelete(at index: Int, id: String, wasActive: Bool) {
        sessions.remove(at: index)
        removeSearchEntry(for: id)
        pendingFocusMessages.removeValue(forKey: id)
        activeStreams[id] = nil
        // The stream task itself was already moved to `streams.cancelling` by `softDelete`.
        streams.discardLiveReply(for: id)
        windowSessionCounts.removeValue(forKey: id)
        titleRequests.remove(id)
        setStreaming(id, active: false)
        if wasActive { lastActiveSessionId = nil }
        sessionCache[id] = nil
        derivedCache[id] = nil
    }

    func appendSummaryIfMissing(_ summary: SessionSummary) {
        if !sessions.contains(where: { $0.id == summary.id }) {
            sessions.append(summary)
            sortSessions()
        }
    }

    func clearDeletedSessionState(_ id: String) {
        unsaved.remove(id)
        pendingFiles[id] = nil
        recency.forget(id)
        activeStreams[id] = nil
        streams.discardLiveReply(for: id)
        streams.cancelling[id] = nil
        windowSessionCounts.removeValue(forKey: id)
        derivedCache[id] = nil
        drafts.clear(id)
        sessions.removeAll { $0.id == id }
        removeSearchEntry(for: id)
        pendingFocusMessages.removeValue(forKey: id)
        sessionCache[id] = nil
        loadErrors.remove(id)
        saveErrors.remove(id)
        if lastActiveSessionId == id { lastActiveSessionId = nil }
    }

    func resetStateForReplacedHistory(summaries: [SessionSummary]) {
        searchTask?.cancel()
        searchTask = nil
        pendingFocusMessages.removeAll()
        searchHits = [:]
        searchResultIds = nil
        isSearching = false
        loads.removeAll()
        activeStreams.removeAll()
        streams.discardAllLiveState()
        windowSessionCounts.removeAll()
        streamingIds.removeAll()
        derivedCache.removeAll()
        recency.removeAll()
        unsaved.removeAll()
        pendingFiles.removeAll()
        drafts.clearAll()
        uploads.cancelAll()
        ready = true
        initError = false
        sessions = summaries
        sessionCache = [:]
        loadErrors = []
        saveErrors = []
        lastActiveSessionId = nil
    }

    // MARK: Lifecycle

    func initialize() async {
        guard !ready else { return }
        initError = false
        do {
            sessions = try await repository.loadSummaries()
            ready = true
        } catch {
            initError = true
        }
    }

    #if DEBUG
    /// Seeds in-memory conversations synchronously for Xcode Previews and UI test harnesses.
    func seedForPreview(sessions seedSessions: [Session], activeId targetId: String?) {
        ready = true
        initError = false
        sessions = seedSessions.map(\.summary).sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
        sessionCache.removeAll()
        derivedCache.removeAll()
        for session in seedSessions {
            sessionCache[session.id] = session
            _ = derivedView(for: session.id)
        }
        lastActiveSessionId = targetId
    }
    #endif

    /// Replies still generating when the app was killed are treated as stopped.
    static func settleInterrupted(_ session: Session, markBackgroundInterrupted: Bool = false) -> Session {
        var result = session
        result.messages = session.messages.map { message in
            guard case let .assistant(reply) = message, reply.status.isActive else { return message }
            var settled = ReplyLogic.settle(reply, status: .stopped, now: session.updatedAt)
            if markBackgroundInterrupted {
                settled.interruptedByBackground = true
            }
            return .assistant(settled)
        }
        return result
    }

    func ensureLoaded(_ id: String) {
        guard sessionCache[id] == nil, loads[id] == nil else { return }
        loadErrors.remove(id)
        let epoch = historyEpoch
        let repository = repository
        loads[id] = Task { [weak self] in
            defer { if let self, epoch == self.historyEpoch { self.loads[id] = nil } }
            do {
                guard let stored = try await repository.loadSession(id) else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                guard let self, epoch == self.historyEpoch,
                      let summary = self.sessions.first(where: { $0.id == id }) else { return }
                var session = Self.settleInterrupted(stored, markBackgroundInterrupted: true)
                // The list may have been renamed or pinned meanwhile — keep the latest metadata.
                session.title = summary.title
                session.pinned = summary.pinned
                if let focusMessageId = self.pendingFocusMessages.removeValue(forKey: id) {
                    session = Branches.reveal(session, messageId: focusMessageId)
                }
                self.touch(id)
                self.sessionCache[id] = session
                self.derivedCache[id] = nil
                if session != stored { self.persist(id) }
                self.trimCache()
            } catch {
                guard let self, epoch == self.historyEpoch else { return }
                self.loadErrors.insert(id)
            }
        }
    }

    func retryLoad(_ id: String) {
        loads[id] = nil
        ensureLoaded(id)
    }

    // MARK: Navigation

    func newChat() {
        guard !importingHistory else { return }
        readAloud.stop()
        lastActiveSessionId = nil
        trimCache()
    }

    func select(_ id: String) {
        guard !importingHistory, sessions.contains(where: { $0.id == id }) else { return }
        if lastActiveSessionId != id { readAloud.stop() }
        touch(id)
        lastActiveSessionId = id
        ensureLoaded(id)
        trimCache()
    }
}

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
        if session.summary != before, let index = sessions.firstIndex(where: { $0.id == id }) {
            sessions[index] = session.summary
            if session.summary.pinned != before.pinned || session.summary.updatedAt != before.updatedAt {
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

    // MARK: Session Metadata & Conversation Actions

    func rename(_ id: String, title: String) {
        guard !importingHistory, !deleting.contains(id) else { return }
        // A manual rename cancels any pending automatic title, including clearing the title.
        titleRequests.remove(id)
        if sessionCache[id] != nil {
            updateSession(id) { $0.title = title }
            persist(id)
        } else {
            guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
            let previousTitle = sessions[index].title
            sessions[index].title = title
            let epoch = historyEpoch
            let previous = saveChains[id]
            let repository = repository
            saveChains[id] = Task { [weak self] in
                await previous?.value
                guard let self, epoch == self.historyEpoch, !self.deleting.contains(id) else { return }
                do {
                    try await repository.rename(id, title: title)
                    guard epoch == self.historyEpoch, !self.deleting.contains(id) else { return }
                    if self.sessionCache[id] != nil {
                        self.updateSession(id) { $0.title = title }
                    }
                } catch {
                    guard epoch == self.historyEpoch, !self.deleting.contains(id) else { return }
                    if let idx = self.sessions.firstIndex(where: { $0.id == id }), self.sessions[idx].title == title {
                        self.sessions[idx].title = previousTitle
                    }
                    self.toast.show(L10n.t("sessionSaveFailed", locale: self.settings.locale), style: .error, link: nil, linkTitle: nil)
                }
            }
        }
    }

    func setSessionSystemPrompt(_ sessionId: String, prompt: String?) {
        guard !importingHistory, !deleting.contains(sessionId),
              sessionCache[sessionId] != nil else { return }
        updateSession(sessionId) { $0.systemPrompt = prompt }
        persist(sessionId)
    }

    private func lastAssistantModel(in session: Session) -> String? {
        let path = derivedView(for: session.id)?.path ?? Branches.visibleMessages(session)
        for message in path.reversed() {
            if case let .assistant(reply) = message,
               let model = reply.model?.trimmingCharacters(in: .whitespacesAndNewlines),
               !model.isEmpty {
                return model
            }
        }
        return nil
    }

    private func lastAssistantThinking(in session: Session) -> Bool? {
        let path = derivedView(for: session.id)?.path ?? Branches.visibleMessages(session)
        for message in path.reversed() {
            guard case let .assistant(reply) = message else { continue }
            if let thinking = reply.thinking { return thinking }
            if reply.blocks.contains(where: { if case .thinking = $0 { true } else { false } }) {
                return true
            }
        }
        return nil
    }

    private func lastAssistantSearch(in session: Session) -> Bool? {
        let path = derivedView(for: session.id)?.path ?? Branches.visibleMessages(session)
        for message in path.reversed() {
            guard case let .assistant(reply) = message else { continue }
            if let search = reply.search { return search }
            if reply.blocks.contains(where: { block in
                if case let .serverToolUse(use) = block {
                    return use.name == "deepseek_web_search"
                }
                return false
            }) {
                return true
            }
        }
        return nil
    }

    func resolvedModel(for sessionId: String?) -> String {
        guard let sessionId, let session = sessionCache[sessionId] else {
            return settings.resolvedModel
        }
        return (session.model ?? lastAssistantModel(in: session)).map(ChatModel.canonical) ?? settings.resolvedModel
    }

    func resolvedThinking(for sessionId: String?) -> Bool {
        guard let sessionId, let session = sessionCache[sessionId] else {
            return settings.thinking
        }
        return session.thinking ?? lastAssistantThinking(in: session) ?? false
    }

    func resolvedSearch(for sessionId: String?) -> Bool {
        guard let sessionId, let session = sessionCache[sessionId] else {
            return settings.search
        }
        return session.search ?? lastAssistantSearch(in: session) ?? false
    }

    func setSessionModel(_ sessionId: String, model: String) {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !importingHistory, !deleting.contains(sessionId),
              sessionCache[sessionId] != nil else { return }
        updateSession(sessionId) { $0.model = trimmed }
        persist(sessionId)
    }

    func setSessionThinking(_ sessionId: String, enabled: Bool) {
        guard !importingHistory, !deleting.contains(sessionId),
              sessionCache[sessionId] != nil else { return }
        updateSession(sessionId) { $0.thinking = enabled }
        persist(sessionId)
    }

    func setSessionSearch(_ sessionId: String, enabled: Bool) {
        guard !importingHistory, !deleting.contains(sessionId),
              sessionCache[sessionId] != nil else { return }
        updateSession(sessionId) { $0.search = enabled }
        persist(sessionId)
    }

    func togglePin(_ id: String) {
        guard !importingHistory, !deleting.contains(id) else { return }
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let previousPinned = sessions[index].pinned
        let nextPinned = !previousPinned
        if sessionCache[id] != nil {
            updateSession(id) { $0.pinned = nextPinned }
            persist(id)
        } else {
            sessions[index].pinned = nextPinned
            sortSessions()
            let epoch = historyEpoch
            let previous = saveChains[id]
            let repository = repository
            saveChains[id] = Task { [weak self] in
                await previous?.value
                guard let self, epoch == self.historyEpoch, !self.deleting.contains(id) else { return }
                do {
                    try await repository.setPinned(id, pinned: nextPinned)
                    guard epoch == self.historyEpoch, !self.deleting.contains(id) else { return }
                    if self.sessionCache[id] != nil {
                        self.updateSession(id) { $0.pinned = nextPinned }
                    }
                } catch {
                    guard epoch == self.historyEpoch, !self.deleting.contains(id) else { return }
                    if let idx = self.sessions.firstIndex(where: { $0.id == id }), self.sessions[idx].pinned == nextPinned {
                        self.sessions[idx].pinned = previousPinned
                        self.sortSessions()
                    }
                    self.toast.show(L10n.t("sessionSaveFailed", locale: self.settings.locale), style: .error, link: nil, linkTitle: nil)
                }
            }
        }
    }

    func stop(_ sessionId: String) {
        readAloud.stop()
        streams.tasks[sessionId]?.cancel()
    }

    private func makeReply(for sessionId: String, overrideModel: String? = nil) -> AssistantMessage {
        let chosenModel = overrideModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (chosenModel?.isEmpty == false ? chosenModel : nil) ?? resolvedModel(for: sessionId)
        return AssistantMessage(
            id: IDGenerator.make(),
            createdAt: Date(),
            model: model,
            thinking: resolvedThinking(for: sessionId),
            search: resolvedSearch(for: sessionId),
            prefix: true,
            status: .pending,
            blocks: []
        )
    }

    private func canModify(_ sessionId: String) -> Bool {
        !importingHistory && !deleting.contains(sessionId) && streams.tasks[sessionId] == nil && sessionCache[sessionId] != nil
    }

    /// Sends the latest draft of a session; nil creates a new session inheriting current draft settings.
    @discardableResult
    func send(from targetSessionId: String?, draftKey: String? = nil) -> Bool {
        sendReturningSessionId(from: targetSessionId, draftKey: draftKey, makeActive: true) != nil
    }

    /// Sends the latest draft of a session (or explicit per-window `draftKey` when creating a new session)
    /// and returns the target or newly created session identifier.
    @discardableResult
    func sendReturningSessionId(
        from targetSessionId: String?,
        draftKey: String? = nil,
        makeActive: Bool = true
    ) -> String? {
        let resolvedDraftKey = draftKey ?? targetSessionId
        guard !importingHistory, ready, let prepared = drafts.prepareDraft(resolvedDraftKey) else { return nil }
        // V4 Pro has no image input; stop before sending instead of surfacing an API 400.
        let targetModel = targetSessionId.map { resolvedModel(for: $0) } ?? settings.resolvedModel
        if !ChatModel.supportsImages(targetModel), prepared.files.contains(where: \.attachment.isImage) {
            toast.show(L10n.t("modelNoImageSupport", locale: settings.locale), style: .error, link: nil, linkTitle: nil)
            return nil
        }
        let now = Date()
        var sessionId = targetSessionId ?? ""
        if let targetSessionId {
            guard canModify(targetSessionId) else { return nil }
        } else {
            let session = Session(
                id: IDGenerator.make(),
                title: "",
                createdAt: now,
                updatedAt: now,
                messages: [],
                rootMessageId: nil,
                model: settings.resolvedModel,
                thinking: settings.thinking,
                search: settings.search
            )
            sessionId = session.id
            touch(session.id)
            sessions.insert(session.summary, at: 0)
            sessionCache[session.id] = session
            derivedCache[session.id] = nil
            if makeActive {
                lastActiveSessionId = session.id
            }
        }
        guard let current = sessionCache[sessionId] else { return nil }
        let history = Branches.visibleMessages(current)
        let question = UserMessage(id: IDGenerator.make(), content: prepared.text,
                                   files: prepared.files.map(\.attachment), createdAt: now)
        let reply = makeReply(for: sessionId)
        updateSession(sessionId) { session in
            session = Branches.appendBranch(session, parentId: history.last?.id, messages: [.user(question), .assistant(reply)])
            session.updatedAt = now
        }
        if !prepared.files.isEmpty {
            pendingFiles[sessionId, default: []] += prepared.files.map { StoredFile(id: $0.attachment.id, data: $0.data) }
        }
        persist(sessionId)
        drafts.clearSent(resolvedDraftKey)
        readAloud.stop()
        startStream(sessionId, reply: reply, request: StreamRequest(history: history, question: question))
        return sessionId
    }

    /// Regenerates a reply on the current path: adds a new version under the same question,
    /// optionally overriding the model for this single attempt without altering the conversation's default.
    func regenerate(_ sessionId: String, messageId: String, overrideModel: String? = nil) {
        guard canModify(sessionId), let session = sessionCache[sessionId] else { return }
        let path = Branches.visibleMessages(session)
        guard let index = path.firstIndex(where: { $0.id == messageId }), index > 0,
              case let .user(question) = path[index - 1], case .assistant = path[index] else { return }
        let reply = makeReply(for: sessionId, overrideModel: overrideModel)
        updateSession(sessionId) { s in
            s = Branches.appendBranch(s, parentId: question.id, messages: [.assistant(reply)])
            s.updatedAt = Date()
        }
        persist(sessionId)
        readAloud.stop()
        startStream(sessionId, reply: reply, request: StreamRequest(history: Array(path[..<(index - 1)]), question: question))
    }

    /// Editing a question adds a sibling version (keeping the original files); old answers stay reachable.
    @discardableResult
    func edit(_ sessionId: String, messageId: String, content: String) -> Bool {
        guard canModify(sessionId), let session = sessionCache[sessionId] else { return false }
        let path = Branches.visibleMessages(session)
        guard let index = path.firstIndex(where: { $0.id == messageId }), case let .user(previous) = path[index] else { return false }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !previous.files.isEmpty else { return false }
        let question = UserMessage(id: IDGenerator.make(), content: text, files: previous.files, createdAt: Date())
        let reply = makeReply(for: sessionId)
        updateSession(sessionId) { s in
            s = Branches.appendBranch(s, parentId: index > 0 ? path[index - 1].id : nil,
                                      messages: [.user(question), .assistant(reply)])
            s.updatedAt = Date()
        }
        persist(sessionId)
        readAloud.stop()
        startStream(sessionId, reply: reply, request: StreamRequest(history: Array(path[..<index]), question: question))
        return true
    }

    func selectVersion(_ sessionId: String, messageId: String) {
        guard canModify(sessionId) else { return }
        readAloud.stop()
        updateSession(sessionId) { $0 = Branches.selectVersion($0, messageId: messageId) }
        persist(sessionId)
    }

    /// Continues the last unfinished answer: keeps the message and its toggles, appending the new stream.
    func continueReply(_ sessionId: String, messageId: String) {
        guard canModify(sessionId), let session = sessionCache[sessionId] else { return }
        let path = Branches.visibleMessages(session)
        guard path.count >= 2, case let .user(question) = path[path.count - 2],
              case let .assistant(previous) = path[path.count - 1], previous.id == messageId,
              ReplyLogic.canContinue(previous) else { return }
        var reply = previous
        reply.model = previous.model ?? resolvedModel(for: sessionId)
        reply.thinking = previous.thinking ?? resolvedThinking(for: sessionId)
        reply.search = previous.search ?? resolvedSearch(for: sessionId)
        reply.interruptedByBackground = nil
        reply.status = .pending
        reply.stopReason = nil
        reply.error = nil
        updateReply(sessionId, reply)
        updateSession(sessionId) { $0.updatedAt = Date() }
        persist(sessionId)
        readAloud.stop()
        startStream(sessionId, reply: reply,
                    request: StreamRequest(history: Array(path.dropLast(2)), question: question, prefix: previous))
    }

    /// Retries after an attachment re-upload failure, keeping the reply's position.
    func retryUpload(_ sessionId: String, messageId: String) {
        guard canModify(sessionId), let session = sessionCache[sessionId] else { return }
        let path = Branches.visibleMessages(session)
        guard let index = path.firstIndex(where: { $0.id == messageId }), index > 0,
              case let .user(question) = path[index - 1], case var .assistant(reply) = path[index],
              reply.error?.kind == .upload else { return }
        reply.status = .pending
        reply.error = nil
        updateReply(sessionId, reply)
        persist(sessionId)
        startStream(sessionId, reply: reply, request: StreamRequest(history: Array(path[..<(index - 1)]), question: question))
    }
}

// MARK: - Grouped per-session bookkeeping

/// Non-observable streaming bookkeeping, grouped so every cleanup path clears the same fields.
struct StreamRuntime {
    /// Running SSE tasks by session id.
    var tasks: [String: Task<Void, Never>] = [:]
    /// Tasks cancelled by a soft delete, awaited before the delete commits.
    var cancelling: [String: Task<Void, Never>] = [:]
    /// Live reply buffers read by `session(_:)` while a stream is in flight.
    var liveReplies: [String: () -> AssistantMessage] = [:]
    /// Sessions whose background execution time ran out mid-stream.
    var expiredInBackground: Set<String> = []

    func hasLiveWork(_ id: String) -> Bool {
        tasks[id] != nil || liveReplies[id] != nil
    }

    mutating func discardLiveReply(for id: String) {
        liveReplies[id] = nil
        expiredInBackground.remove(id)
    }

    /// Drops buffers and cancellations for every session; running `tasks` are left to their owners.
    mutating func discardAllLiveState() {
        liveReplies.removeAll()
        cancelling.removeAll()
        expiredInBackground.removeAll()
    }
}

/// Monotonic access stamps for least-recently-used cache trimming.
struct CacheRecency {
    private var stamps: [String: Int] = [:]
    private var counter = 0

    mutating func touch(_ id: String) {
        counter += 1
        stamps[id] = counter
    }

    mutating func forget(_ id: String) {
        stamps[id] = nil
    }

    mutating func removeAll() {
        stamps.removeAll()
    }

    func isOlder(_ lhs: String, than rhs: String) -> Bool {
        (stamps[lhs] ?? 0) < (stamps[rhs] ?? 0)
    }
}

import Foundation
import Observation

/// Session metadata (rename, pin, per-session model / thinking / search) and conversation actions
/// (send, regenerate, edit, version switch, continue, retry upload).
extension ChatStore {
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
            mutateSummary(at: index) { $0.title = title }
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
                        self.mutateSummary(at: idx) { $0.title = previousTitle }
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
        let remembered = (session.model ?? lastAssistantModel(in: session)).map(ChatModel.canonical)
        guard let remembered, settings.serves(model: remembered) else { return settings.resolvedModel }
        return remembered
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
            mutateSummary(at: index) { $0.pinned = nextPinned }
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
                        self.mutateSummary(at: idx) { $0.pinned = previousPinned }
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
            insertNewSession(session, makeActive: makeActive)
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

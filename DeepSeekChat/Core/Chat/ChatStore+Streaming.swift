import Foundation

/// SSE streaming, attachment upload preparation, retry handling, and batched delta flushing for `ChatStore`.
extension ChatStore {
    struct StreamRequest {
        var history: [Message]
        var question: UserMessage
        var prefix: AssistantMessage?
    }

    static func fallbackTitle(for question: UserMessage) -> String? {
        let firstLine = question.content
            .components(separatedBy: .newlines)
            .lazy
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty }
        let raw = firstLine ?? question.files.first?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return nil }
        return raw.count > 32 ? String(raw.prefix(32)) + "…" : raw
    }

    func startStream(_ sessionId: String, reply: AssistantMessage, request: StreamRequest) {
        if (sessionCache[sessionId]?.title ?? "").isEmpty { titleRequests.insert(sessionId) }
        setStreaming(sessionId, active: true)
        streams.tasks[sessionId] = Task { [weak self] in
            await self?.runStream(sessionId, initial: reply, request: request)
        }
    }

    /// Replaces the request snapshot with the latest session messages (serverIds may have been reset).
    func refresh(_ sessionId: String, _ request: StreamRequest) -> StreamRequest {
        guard let session = sessionCache[sessionId] else { return request }
        let byId = Dictionary(session.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return StreamRequest(
            history: request.history.map { byId[$0.id] ?? $0 },
            question: byId[request.question.id]?.user ?? request.question,
            prefix: request.prefix
        )
    }

    /// Writes uploaded serverIds back to every message referencing the same attachment.
    func saveServerIds(_ sessionId: String, _ ids: [String: String]) {
        guard !ids.isEmpty else { return }
        updateSession(sessionId) { session in
            session.messages = session.messages.map { message in
                guard case var .user(user) = message, user.files.contains(where: { ids[$0.id] != nil }) else { return message }
                user.files = user.files.map { file in
                    var updated = file
                    if let id = ids[file.id] { updated.serverId = id }
                    return updated
                }
                return .user(user)
            }
        }
        persist(sessionId)
    }

    /// The attachment's server id: existing, from a finished upload task, or re-uploaded from the local original.
    /// nil when no original exists locally (imported document metadata): shown, but not sent.
    func ensureServerId(_ file: FileAttachment) async throws -> String? {
        let kind = settings.apiConfig.kind
        if let serverId = file.serverId, kind.canUse(fileId: serverId) { return serverId }
        if let serverId = uploads.serverId(for: file.id), kind.canUse(fileId: serverId) { return serverId }
        guard let data = await repository.loadFile(file.id) ?? pendingFiles.values.joined().first(where: { $0.id == file.id })?.data else {
            return nil
        }
        return try await uploads.upload(id: file.id, data: data, name: file.name,
                                        isImage: file.isImage, mimeType: file.mimeType)
    }

    /// Drops ids another service issued, so a file that couldn't be re-uploaded is left out rather than rejected.
    private func usable(_ files: [FileAttachment]) -> [FileAttachment] {
        let kind = settings.apiConfig.kind
        return files.map { file in
            var file = file
            if let id = file.serverId, !kind.canUse(fileId: id) { file.serverId = nil }
            return file
        }
    }

    private func usable(_ messages: [Message]) -> [Message] {
        messages.map { message in
            guard case var .user(user) = message else { return message }
            user.files = usable(user.files)
            return .user(user)
        }
    }

    private func usable(_ question: UserMessage) -> UserMessage {
        var question = question
        question.files = usable(question.files)
        return question
    }

    /// Local originals of every attachment the request names, for endpoints that keep no files.
    private func inlineFiles(for request: StreamRequest) async -> [String: InlineFile] {
        var result: [String: InlineFile] = [:]
        let history = ReplyLogic.contextRounds(request.history).flatMap { $0.0.files }
        for file in history + request.question.files {
            guard let serverId = file.serverId ?? uploads.serverId(for: file.id) else { continue }
            guard let data = await repository.loadFile(file.id)
                    ?? pendingFiles.values.joined().first(where: { $0.id == file.id })?.data else { continue }
            let bytes = file.isImage ? SharedImageNormalizer.removingLocation(from: data) ?? data : data
            result[serverId] = InlineFile(name: file.name, mimeType: file.mimeType, data: bytes)
        }
        return result
    }

    /// Ensures serverIds before sending. This round's files upload in parallel — any failure fails the send
    /// (successful ones are saved and reused). History files without serverId upload newest-first; failures
    /// are skipped silently and retried next time.
    func prepareFiles(_ sessionId: String, _ original: StreamRequest) async throws -> StreamRequest {
        let request = refresh(sessionId, original)
        var serverIds: [String: String] = [:]
        var firstError: Error?
        await withTaskGroup(of: (String, Result<String?, Error>).self) { group in
            for file in request.question.files {
                group.addTask { @MainActor in
                    do { return (file.id, .success(try await self.ensureServerId(file))) }
                    catch { return (file.id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case let .success(serverId?): serverIds[id] = serverId
                case .success(nil): break
                case let .failure(error): if firstError == nil { firstError = error }
                }
            }
        }
        saveServerIds(sessionId, serverIds)
        try Task.checkCancellation()
        if let firstError { throw firstError }

        var pending: [FileAttachment] = []
        var seen = Set(serverIds.keys)
        for (user, _) in ReplyLogic.contextRounds(request.history).reversed() {
            for file in user.files where file.serverId.map(settings.apiConfig.kind.canUse) != true
                && seen.insert(file.id).inserted {
                pending.append(file)
            }
        }
        for file in pending {
            try Task.checkCancellation()
            if let serverId = try? await ensureServerId(file) {
                saveServerIds(sessionId, [file.id: serverId])
            }
        }
        try Task.checkCancellation()
        return refresh(sessionId, request)
    }

    func collectServerFileIds(_ request: StreamRequest) -> Set<String> {
        var ids = Set(request.question.files.compactMap(\.serverId))
        for (user, _) in ReplyLogic.contextRounds(request.history) {
            ids.formUnion(user.files.compactMap(\.serverId))
        }
        return ids
    }

    /// When the server reports invalid file_ids, clear those serverIds (or all used ones if none named)
    /// and drop their upload tasks so the next attempt re-uploads from local originals.
    func resetInvalidatedFiles(_ sessionId: String, _ request: StreamRequest, error: Error) -> Bool {
        guard APIErrors.fileErrorCode(error) != nil, let apiError = error as? APIError,
              let session = sessionCache[sessionId] else { return false }
        let mentioned = APIErrors.extractFileIds(apiError.message)
        let targets = mentioned.isEmpty ? collectServerFileIds(refresh(sessionId, request)) : Set(mentioned)
        guard !targets.isEmpty else { return false }
        var localIds: [String] = []
        let messages = session.messages.map { message -> Message in
            guard case var .user(user) = message else { return message }
            var changed = false
            user.files = user.files.map { file in
                guard let serverId = file.serverId, targets.contains(serverId) else { return file }
                localIds.append(file.id)
                changed = true
                var updated = file
                updated.serverId = nil
                return updated
            }
            return changed ? .user(user) : message
        }
        guard !localIds.isEmpty else { return false }
        updateSession(sessionId) { $0.messages = messages }
        localIds.forEach(uploads.cancel)
        persist(sessionId)
        return true
    }

    func handleBackgroundExpiration(_ sessionId: String, replyId: String) {
        guard activeStreams[sessionId]?.messageId == replyId else { return }
        streams.expiredInBackground.insert(sessionId)
        streams.tasks[sessionId]?.cancel()
    }

    /// Prepares attachments, sends the request and consumes the stream. Deltas are batched into
    /// `activeStreams[sessionId]` at a fixed cadence; the settled reply is committed to `sessionCache`
    /// and persisted when it completes, fails, or stops.
    func runStream(_ sessionId: String, initial: AssistantMessage, request: StreamRequest) async {
        let buffer = ReplyBuffer(initial)
        let replyId = initial.id
        streams.liveReplies[sessionId] = { buffer.reply }
        setActiveStream(sessionId, state: ActiveStreamState(sessionId: sessionId, initial: initial))
        backgroundCoordinator.beginGeneration(sessionId: sessionId) { [weak self] in
            self?.handleBackgroundExpiration(sessionId, replyId: replyId)
        }
        var reply: AssistantMessage {
            get { buffer.reply }
            set { buffer.reply = newValue }
        }
        /// Batches UI updates into the isolated `ActiveStreamState` so history rows stay cold.
        func markDirty() {
            buffer.dirty = true
            guard !buffer.scheduled else { return }
            buffer.scheduled = true
            Task { [weak self] in
                try? await Task.sleep(for: Self.flushInterval(forReplyBytes: buffer.reply.contentBytes))
                buffer.scheduled = false
                guard let self, self.activeStreams[sessionId]?.messageId == replyId, buffer.dirty else { return }
                buffer.dirty = false
                self.updateActiveStream(sessionId, reply: buffer.reply)
            }
        }

        defer {
            buffer.dirty = false
            backgroundCoordinator.endGeneration(sessionId: sessionId)
            let isCurrentStream = (activeStreams[sessionId]?.messageId == replyId)
            if isCurrentStream {
                streams.liveReplies[sessionId] = nil
                setActiveStream(sessionId, state: nil)
                setStreaming(sessionId, active: false)
                streams.tasks[sessionId] = nil
                if sessionCache[sessionId] != nil && pendingDelete?.id != sessionId && !deleting.contains(sessionId) {
                    updateReply(sessionId, buffer.reply)
                    if !importingHistory, titleRequests.contains(sessionId),
                       sessionCache[sessionId]?.title.isEmpty == true,
                       buffer.reply.status == .done || (buffer.reply.status == .stopped && !buffer.reply.blocks.isEmpty),
                       let fallback = Self.fallbackTitle(for: request.question) {
                        updateSession(sessionId) { if $0.title.isEmpty { $0.title = fallback } }
                        // The service gave no title of its own: ask for one, in place of the question's start.
                        if buffer.reply.status == .done, sessionCache[sessionId]?.title == fallback {
                            writeTitle(sessionId, question: request.question.content,
                                       reply: buffer.reply.replyText, provisional: fallback)
                        }
                    }
                    persist(sessionId)

                    if !backgroundCoordinator.isApplicationActive {
                        let sessionTitle = sessionCache[sessionId]?.title ?? ""
                        if buffer.reply.interruptedByBackground == true {
                            backgroundCoordinator.notifyGenerationInterrupted(
                                sessionId: sessionId,
                                sessionTitle: sessionTitle
                            )
                        } else if buffer.reply.status == .done {
                            let preview = sessionCache[sessionId]?.computeLastPreview() ?? buffer.reply.replyText
                            backgroundCoordinator.notifyGenerationCompleted(
                                sessionId: sessionId,
                                sessionTitle: sessionTitle,
                                preview: preview
                            )
                        }
                    }
                }
                titleRequests.remove(sessionId)
            }
        }

        var attempt = 0
        while true {
            var preparing = true
            var receivedContent = false
            do {
                let prepared = try await prepareFiles(sessionId, request)
                preparing = false
                // Continuation reuses the original snapshot (with today's place); new/regenerated replies get a fresh one.
                let today = LatestReminder.make(locale: settings.locale, location: settings.location)
                let latestReminder = prepared.prefix?.latestReminder
                    .map { LatestReminder.replacingPlace(in: $0, with: today) } ?? today
                reply.latestReminder = latestReminder
                updateActiveStream(sessionId, reply: reply)
                persist(sessionId)

                let effectiveCustomPrompt = sessionCache[sessionId]?.systemPrompt ?? settings.customSystemPrompt
                let model = initial.model ?? resolvedModel(for: sessionId)
                var body = CreateMessageRequest(
                    model: model,
                    system: ReplyLogic.composedSystemPrompt(custom: effectiveCustomPrompt, kind: settings.apiConfig.kind),
                    messages: ReplyLogic.requestMessages(history: usable(prepared.history), question: usable(prepared.question),
                                                         prefix: prepared.prefix, thinking: initial.thinking ?? false,
                                                         latestReminder: latestReminder,
                                                         images: ChatModel.supportsImages(model)),
                    thinking: initial.thinking == true,
                    effort: settings.thinkingEffort,
                    tools: ReplyLogic.serverTools(search: initial.search ?? false),
                    title: titleRequests.contains(sessionId) ? .init(enabled: true) : nil
                )
                let config = settings.apiConfig
                if config.kind == .openAI {
                    body.inlineFiles = await inlineFiles(for: prepared)
                }
                var blockIndexes: [Int: Int] = [:]
                for try await event in client.streamMessage(config, body: body) {
                    if case .contentBlockStart = event { receivedContent = true }
                    if case let .messageDelta(stopReason, title?, _) = event,
                       stopReason == .endTurn || stopReason == .maxTokens,
                       titleRequests.contains(sessionId), !Task.isCancelled, !importingHistory {
                        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            updateSession(sessionId) { if $0.title.isEmpty { $0.title = trimmed } }
                            titleRequests.remove(sessionId)
                        }
                    }
                    ReplyLogic.apply(event, to: &buffer.reply, now: Date(), blockIndexes: &blockIndexes)
                    markDirty()
                }
                try Task.checkCancellation()
                reply = ReplyLogic.settle(reply, status: .done, now: Date())
                break
            } catch {
                if Task.isCancelled || error is CancellationError {
                    let expiredInBackground = streams.expiredInBackground.remove(sessionId) != nil
                    reply = ReplyLogic.settle(reply, status: .stopped, now: Date())
                    if expiredInBackground {
                        reply.interruptedByBackground = true
                    }
                    break
                }
                if preparing {
                    reply = ReplyLogic.settle(reply, status: .error, now: Date(), error: ReplyError(
                        kind: .upload, message: "", localMessage: APIErrors.describeUploadError(error),
                        retryable: APIErrors.isRetryable(error)))
                    break
                }
                // Attachment invalidated: re-upload and resend. Never auto-resend after content arrived.
                if attempt < Self.fileRetryLimit, !receivedContent, resetInvalidatedFiles(sessionId, request, error: error) {
                    let delay = Self.fileRetryBaseDelay * pow(2, Double(attempt))
                    attempt += 1
                    try? await Task.sleep(for: .seconds(delay))
                    if Task.isCancelled {
                        let expiredInBackground = streams.expiredInBackground.remove(sessionId) != nil
                        reply = ReplyLogic.settle(reply, status: .stopped, now: Date())
                        if expiredInBackground {
                            reply.interruptedByBackground = true
                        }
                        break
                    }
                    continue
                }
                if let apiError = error as? APIError {
                    if apiError.kind == .interrupted, reply.stopReason != nil {
                        // Got the stop reason in message_delta; only the final message_stop is missing.
                        reply = ReplyLogic.settle(reply, status: .done, now: Date())
                    } else if !backgroundCoordinator.isApplicationActive && (apiError.kind == .network || apiError.kind == .interrupted) {
                        reply = ReplyLogic.settle(reply, status: .stopped, now: Date())
                        reply.interruptedByBackground = true
                    } else {
                        reply = ReplyLogic.settle(reply, status: .error, now: Date(), error: ReplyError(
                            kind: apiError.kind, message: apiError.message, status: apiError.status))
                    }
                } else if !backgroundCoordinator.isApplicationActive, error is URLError {
                    reply = ReplyLogic.settle(reply, status: .stopped, now: Date())
                    reply.interruptedByBackground = true
                } else {
                    reply = ReplyLogic.settle(reply, status: .error, now: Date(), error: ReplyError(
                        kind: .protocolError, message: error.localizedDescription))
                }
                break
            }
        }
    }
}

extension ChatStore {
    /// Replaces `provisional` with a title the model writes from the first exchange. Leaves the title alone if
    /// it has changed meanwhile (renamed by hand), and quietly keeps `provisional` if the request fails.
    func writeTitle(_ sessionId: String, question: String, reply: String, provisional: String) {
        guard !question.isEmpty || !reply.isEmpty else { return }
        let client = client
        let config = settings.apiConfig
        let body = CreateMessageRequest(
            model: resolvedModel(for: sessionId),
            system: TitleWriter.system,
            messages: [.userText(TitleWriter.prompt(question: question, reply: reply))],
            thinking: false,
            tools: [],
            title: nil
        )
        Task { [weak self] in
            var text = ""
            do {
                for try await event in client.streamMessage(config, body: body) {
                    if case let .contentBlockDelta(_, .text(piece)) = event {
                        text += piece
                        if text.count > 200 { break }
                    }
                }
            } catch {
                return
            }
            guard let self, let title = TitleWriter.cleaned(text), title != provisional,
                  !self.importingHistory, !self.deleting.contains(sessionId),
                  self.sessionCache[sessionId]?.title == provisional else { return }
            self.updateSession(sessionId) { $0.title = title }
            self.persist(sessionId)
        }
    }
}

/// Mutable holder for the reply being streamed (shared with the batched flush task).
@MainActor
private final class ReplyBuffer {
    var reply: AssistantMessage
    var dirty = false
    var scheduled = false
    init(_ reply: AssistantMessage) { self.reply = reply }
}

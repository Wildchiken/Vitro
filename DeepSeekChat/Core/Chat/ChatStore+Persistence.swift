import Foundation

/// Serialized session persistence, undoable deletion, history replacement, and export helpers for `ChatStore`.
extension ChatStore {
    /// Serialised per session so writes never land out of order.
    func persist(_ sessionId: String) {
        guard let session = mergedSession(sessionId) else { return }
        unsaved.insert(sessionId)
        if deleting.contains(sessionId) || importingHistory { return }
        let epoch = historyEpoch
        let files = pendingFiles[sessionId] ?? []
        let savedIds = Set(files.map(\.id))
        let previous = saveChains[sessionId]
        let repository = repository
        saveChains[sessionId] = Task { [weak self] in
            await previous?.value
            do {
                try await repository.save(session, files: files)
                guard let self, epoch == self.historyEpoch else { return }
                if !savedIds.isEmpty {
                    self.pendingFiles[sessionId]?.removeAll { savedIds.contains($0.id) }
                    if self.pendingFiles[sessionId]?.isEmpty == true {
                        self.pendingFiles[sessionId] = nil
                    }
                }
                if self.activeStreams[sessionId] == nil && self.sessionCache[sessionId] == session {
                    self.unsaved.remove(sessionId)
                    self.markSaveError(sessionId, hasError: false)
                    self.trimCache()
                }
            } catch {
                guard let self, epoch == self.historyEpoch, self.sessionCache[sessionId] != nil else { return }
                self.markSaveError(sessionId, hasError: true)
            }
        }
    }

    func retrySave() {
        guard !importingHistory else { return }
        unsaved.forEach(persist)
    }

    /// Flushes unsaved sessions, commits any pending soft delete, and awaits active save chains. A pending delete is
    /// left alone while the app is only inactive (Control Center, the app switcher), so Undo is still there after.
    func flushAllForBackground(commitDelete: Bool = true) async {
        guard !importingHistory else { return }
        unsaved.forEach(persist)
        if commitDelete { await flushPendingDelete() }
        let activeSaves = Array(saveChains.values)
        for task in activeSaves {
            await task.value
        }
    }

    /// Removes a session immediately from the UI and delays permanent disk deletion so the user can undo.
    func softDelete(
        _ id: String,
        commitDelay: Duration? = nil,
        toast overrideToast: (any ToastPresenting)? = nil,
        onUndo: (@MainActor @Sendable () -> Void)? = nil
    ) {
        guard !importingHistory, !deleting.contains(id), pendingDelete?.id != id else { return }
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }

        if let prior = pendingDelete {
            pendingDelete = nil
            prior.commitTask.cancel()
            pendingDeleteCommit = Task { [weak self] in
                await self?.commitPendingDelete(prior)
            }
        }

        let wasStreaming = (activeStreams[id] != nil || streams.hasLiveWork(id))
        let cachedSession = mergedSession(id).map { Self.settleInterrupted($0) }
        let summary = cachedSession?.summary ?? sessions[index]
        let savedPendingFiles = pendingFiles[id]
        let wasActive = (lastActiveSessionId == id)
        let wasUnsaved = unsaved.contains(id) || wasStreaming
        let epoch = historyEpoch

        if wasActive { readAloud.stop() }
        backgroundCoordinator.endGeneration(sessionId: id)
        if let task = streams.tasks.removeValue(forKey: id) {
            task.cancel()
            streams.cancelling[id] = task
        }
        loads[id]?.cancel()
        loads[id] = nil

        removeSessionForSoftDelete(at: index, id: id, wasActive: wasActive)

        let targetToast = overrideToast ?? self.toast
        // The delete becomes permanent when the Undo button goes away, not before.
        let delay = commitDelay ?? targetToast.actionLifetime
        let commitTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await self.commitPendingIfMatching(id: id)
        }
        let undo = ToastAction(title: L10n.t("undo", locale: settings.locale)) { [weak self] in
            self?.undoDelete()
        }

        pendingDelete = PendingDelete(
            id: id,
            summary: summary,
            cachedSession: cachedSession,
            pendingFiles: savedPendingFiles,
            wasActive: wasActive,
            wasUnsaved: wasUnsaved,
            epoch: epoch,
            commitTask: commitTask,
            toast: targetToast,
            undoActionID: undo.id,
            onUndo: onUndo
        )

        targetToast.show(L10n.t("sessionDeleted", locale: settings.locale), style: .info, link: nil, linkTitle: nil,
                         action: undo)
    }

    /// Restores the most recently soft-deleted session before its delayed disk commit fires.
    func undoDelete() {
        guard let pending = pendingDelete else { return }
        pendingDelete = nil
        pending.commitTask.cancel()
        guard pending.epoch == historyEpoch else { return }

        appendSummaryIfMissing(pending.summary)
        if let cached = pending.cachedSession {
            cacheSession(pending.id, session: cached)
            _ = derivedView(for: pending.id)
        }
        if let files = pending.pendingFiles {
            pendingFiles[pending.id] = files
        }
        if pending.wasUnsaved {
            unsaved.insert(pending.id)
            if pending.cachedSession != nil {
                persist(pending.id)
            }
        }
        if pending.wasActive {
            setLastActiveFallback(pending.id)
            ensureLoaded(pending.id)
        }
        pending.onUndo?()
    }

    /// Immediately commits any pending soft delete to disk.
    func flushPendingDelete() async {
        if let pending = pendingDelete {
            pendingDelete = nil
            pending.commitTask.cancel()
            await commitPendingDelete(pending)
        }
        await pendingDeleteCommit?.value
        pendingDeleteCommit = nil
    }

    func commitPendingIfMatching(id: String) async {
        guard let pending = pendingDelete, pending.id == id else { return }
        pendingDelete = nil
        await commitPendingDelete(pending)
    }

    func commitPendingDelete(_ pending: PendingDelete) async {
        let id = pending.id
        guard !deleting.contains(id) else { return }
        deleting.insert(id)
        defer { deleting.remove(id) }
        pending.toast?.retract(actionID: pending.undoActionID)

        await streams.cancelling.removeValue(forKey: id)?.value
        await streams.tasks[id]?.value
        await saveChains[id]?.value
        guard pending.epoch == historyEpoch else { return }

        do {
            try await repository.delete(id)
        } catch {
            (pending.toast ?? self.toast).show(L10n.t("sessionDeleteFailed", locale: settings.locale), style: .error, link: nil, linkTitle: nil)
            appendSummaryIfMissing(pending.summary)
            if let cached = pending.cachedSession {
                cacheSession(id, session: cached)
                _ = derivedView(for: id)
            }
            if let files = pending.pendingFiles { pendingFiles[id] = files }
            if pending.wasUnsaved { unsaved.insert(id) }
            return
        }

        clearDeletedSessionState(id)
    }

    /// Deletes a session (stops generation first). Remote files are not deleted.
    @discardableResult
    func delete(_ id: String) async -> Bool {
        guard !importingHistory, !deleting.contains(id) else { return false }
        if let pending = pendingDelete, pending.id == id {
            await flushPendingDelete()
            return !sessions.contains(where: { $0.id == id })
        }
        let epoch = historyEpoch
        deleting.insert(id)
        defer {
            deleting.remove(id)
            if sessionCache[id] != nil { persist(id) }
        }
        if lastActiveSessionId == id { readAloud.stop() }
        streams.tasks[id]?.cancel()
        await streams.cancelling.removeValue(forKey: id)?.value
        await streams.tasks[id]?.value
        await saveChains[id]?.value
        guard epoch == historyEpoch else { return false }
        do {
            try await repository.delete(id)
        } catch {
            toast.show(L10n.t("sessionDeleteFailed", locale: settings.locale), style: .error, link: nil, linkTitle: nil)
            return false
        }
        clearDeletedSessionState(id)
        return true
    }

    /// Replaces all history (import, or delete-all with empty input): stops generation and locks the UI,
    /// writes to staging and swaps atomically. On failure the existing history is kept.
    func replaceHistory(sessions newSessions: [Session], files: [StoredFile]) async throws -> Int {
        guard !importingHistory else { throw CancellationError() }
        setImportingHistory(true)
        defer {
            setImportingHistory(false)
            retrySave()
            if let id = lastActiveSessionId { ensureLoaded(id) }
        }
        readAloud.stop()
        await flushPendingDelete()
        for task in streams.tasks.values { task.cancel() }
        for task in streams.tasks.values { await task.value }
        for task in saveChains.values { await task.value }
        historyEpoch += 1
        let summaries = try await repository.replaceAll(sessions: newSessions, files: files)
        resetStateForReplacedHistory(summaries: summaries)
        return summaries.count
    }

    /// Every session for export (memory snapshot for loaded ones, disk for the rest).
    func sessionsForExport() async throws -> [Session] {
        var result: [Session] = []
        for summary in sessions {
            if let cached = mergedSession(summary.id) {
                result.append(Self.settleInterrupted(cached))
            } else if let stored = try await repository.loadSession(summary.id) {
                var session = stored
                session.title = summary.title
                result.append(Self.settleInterrupted(session))
            } else {
                throw CocoaError(.fileReadNoSuchFile)
            }
        }
        return result
    }

    /// Returns a coherent session snapshot (including any in-flight stream) for export.
    func exportSessionSnapshot(for sessionId: String) -> Session? {
        mergedSession(sessionId)
    }

    /// Formats the active branch of a session into clean Markdown for sharing or copying.
    func exportMarkdown(for sessionId: String) -> String? {
        guard let session = mergedSession(sessionId) else { return nil }
        return ConversationExportBuilder.markdownDocument(for: session, locale: settings.locale)
    }
}

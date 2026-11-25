import Foundation

/// Full-text SQLite FTS5 query execution and branch-reveal message focusing for `ChatStore`.
extension ChatStore {
    /// Selects a session and switches branches if needed so `messageId` is visible on the active path.
    func select(_ id: String, focusingMessage messageId: String?) {
        guard let messageId else {
            select(id)
            return
        }
        guard !importingHistory, sessions.contains(where: { $0.id == id }) else { return }
        if sessionCache[id] != nil {
            revealMessageInBranch(id, messageId: messageId)
        } else {
            pendingFocusMessages[id] = messageId
        }
        select(id)
    }

    func revealMessageInBranch(_ sessionId: String, messageId: String) {
        guard let current = sessionCache[sessionId] else { return }
        let revealed = Branches.reveal(current, messageId: messageId)
        guard revealed != current else { return }
        cacheSession(sessionId, session: revealed)
        persist(sessionId)
    }

    /// Runs debounced SQLite FTS5 full-text search combined with unsaved in-memory sessions.
    func updateSearchQuery(_ rawQuery: String, debounce: Duration = .milliseconds(160)) {
        searchTask?.cancel()
        searchTask = nil

        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setSearchState(hits: [:], resultIds: nil, isSearching: false)
            return
        }

        setSearching(true)
        let epoch = historyEpoch
        let repository = repository
        searchTask = Task { [weak self] in
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
            }
            guard !Task.isCancelled else { return }
            let diskHits = (try? await repository.searchSessions(query: trimmed)) ?? []
            guard !Task.isCancelled, let self, epoch == self.historyEpoch else { return }

            let activeIds = Set(self.sessions.map(\.id))
            var merged: [String: SessionSearchHit] = [:]
            for hit in diskHits where activeIds.contains(hit.sessionId) {
                merged[hit.sessionId] = hit
            }

            let unsavedSessions = self.unsaved.compactMap { self.mergedSession($0) }
            if !unsavedSessions.isEmpty {
                for hit in SessionSearchIndex.searchInMemory(sessions: unsavedSessions, query: trimmed)
                where activeIds.contains(hit.sessionId) {
                    merged[hit.sessionId] = hit
                }
            }

            let ordered = merged.values.sorted { lhs, rhs in
                if lhs.isTitleMatch != rhs.isTitleMatch { return lhs.isTitleMatch }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.sessionId < rhs.sessionId
            }

            self.setSearchState(hits: merged, resultIds: ordered.map(\.sessionId), isSearching: false)
        }
    }
}

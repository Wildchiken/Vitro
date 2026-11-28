import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func testSessionRepository() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-repo-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let initial = try await repo.loadSummaries()
    try check(initial.isEmpty, "Empty directory should yield no summaries")

    let fileData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
    let file = FileAttachment(id: "f1", serverId: nil, name: "img.png", size: Int64(fileData.count), isImage: true, mimeType: "image/png")
    let u1 = makeUser(id: "u1", content: "Hello repo", files: [file])
    let a1 = makeAssistant(id: "a1", text: "Hi there", parentId: "u1")
    var session = Session(id: "sess-1", title: "Original", createdAt: Date(), updatedAt: Date(), messages: [.user(u1), .assistant(a1)], rootMessageId: "u1")

    try await repo.save(session, files: [StoredFile(id: "f1", data: fileData)])
    let summaries1 = try await repo.loadSummaries()
    try checkEqual(summaries1.map(\.id), ["sess-1"])

    let loadedFile = await repo.loadFile("f1")
    try checkEqual(loadedFile, fileData)

    try await repo.rename("sess-1", title: "Renamed")
    let loaded = try await repo.loadSession("sess-1")
    try checkEqual(loaded?.title, "Renamed")

    session.id = "sess-2"
    session.title = "Replaced"
    let replacedSummaries = try await repo.replaceAll(sessions: [session], files: [StoredFile(id: "f2", data: fileData)])
    try checkEqual(replacedSummaries.map(\.id), ["sess-2"])
    let staleSession = try await repo.loadSession("sess-1")
    try check(staleSession == nil, "replaceAll must remove stale sessions")
    let loadedF2 = await repo.loadFile("f2")
    try checkEqual(loadedF2, fileData)

    try await repo.delete("sess-2")
    let remaining = try await repo.loadSummaries()
    try check(remaining.isEmpty, "delete should empty summaries")
}

@MainActor
func testChatStoreStreamingAndCancellation() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-store-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let suiteName = "io.github.wildchiken.vitro.storetests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        throw TestFailure(description: "Could not allocate defaults suite")
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore())
    settings.apiKey = "sk-mock"
    let repo = SessionRepository(root: tempDir)
    let drafts = MockDrafts()
    let uploads = MockUploads()
    let readAloud = MockReadAloud()
    let toast = MockToast()

    // 1. Streaming hot/cold isolation + completion + derivedView + export
    let client = MockDeepSeekClient { _ in
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "msg-1", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .text("", citations: nil)))
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("Partial chunk ")))
                try? await Task.sleep(for: .milliseconds(160))
                if Task.isCancelled { continuation.finish(); return }
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("Final chunk.")))
                continuation.yield(.contentBlockStop(index: 0))
                continuation.yield(.messageDelta(stopReason: .endTurn, title: "Auto Title", usage: nil))
                continuation.yield(.messageStop)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: uploads,
        readAloud: readAloud,
        toast: toast
    )
    await store.initialize()
    try check(store.ready, "ChatStore should become ready")

    drafts.queued[nil] = PreparedDraft(text: "Explain Swift concurrency", files: [])
    try check(store.send(from: nil), "send(from: nil) must succeed with queued draft")
    guard let sid = store.lastActiveSessionId else { throw TestFailure(description: "Missing lastActiveSessionId after send") }

    try await Task.sleep(for: .milliseconds(90))
    guard let active = store.activeStream(for: sid) else {
        throw TestFailure(description: "Expected activeStream while generation is in-flight")
    }
    try check(active.revision > 0, "Expected Hot-path activeStream revision to advance after 60ms flush")
    try check(active.reply.replyText.contains("Partial chunk"), "Hot stream should reflect partial text")

    let coldReplyDuringStream = store.session(sid)?.messages.last?.assistant
    try checkEqual(coldReplyDuringStream?.replyText ?? "", "", "Cold sessionCache must stay untouched during 60ms streaming deltas")

    while store.isStreaming(sid) {
        try await Task.sleep(for: .milliseconds(20))
    }

    try check(store.activeStream(for: sid) == nil, "activeStream must be cleared after completion")
    let finishedSession = store.session(sid)
    try checkEqual(finishedSession?.title, "Auto Title")
    try checkEqual(finishedSession?.messages.last?.assistant?.replyText, "Partial chunk Final chunk.")
    try checkEqual(finishedSession?.messages.last?.assistant?.status, .done)

    let derived = store.derivedView(for: sid)
    try checkEqual(derived?.path.count, 2)
    let md = store.exportMarkdown(for: sid) ?? ""
    try check(md.contains("# Auto Title") && md.contains("Partial chunk Final chunk."), "Exported markdown mismatch")

    // 2. Cancellation
    let slowClient = MockDeepSeekClient { _ in
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "msg-2", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .text("", citations: nil)))
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("Generating...")))
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    let cancelStore = ChatStore(
        client: slowClient,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: uploads,
        readAloud: readAloud,
        toast: toast
    )
    await cancelStore.initialize()
    drafts.queued[nil] = PreparedDraft(text: "Slow prompt", files: [])
    try check(cancelStore.send(from: nil), "send should start slow stream")
    guard let cancelSid = cancelStore.lastActiveSessionId else { throw TestFailure(description: "Missing cancel session id") }
    try await Task.sleep(for: .milliseconds(80))
    cancelStore.stop(cancelSid)
    while cancelStore.isStreaming(cancelSid) {
        try await Task.sleep(for: .milliseconds(20))
    }
    try checkEqual(cancelStore.session(cancelSid)?.messages.last?.assistant?.status, .stopped)
}

func testHistoryArchiveRoundTrip() throws {
    let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
    let img = FileAttachment(id: "img-1", serverId: nil, name: "chart.png", size: Int64(pngBytes.count), isImage: true, mimeType: "image/png")
    let u = makeUser(id: "u1", content: "Analyze chart", files: [img])
    let a = makeAssistant(id: "a1", text: "Looks upward.", parentId: "u1")
    let session = Session(
        id: "arch-1",
        title: "Archive Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_001),
        messages: [.user(u), .assistant(a)],
        rootMessageId: "u1"
    )

    let zipURL = try HistoryArchive.exportArchive(sessions: [session], loadFile: { id in
        id == "img-1" ? pngBytes : nil
    }, locale: .enUS)
    defer { try? FileManager.default.removeItem(at: zipURL.deletingLastPathComponent()) }

    let (importedSessions, importedFiles) = try HistoryArchive.importArchive(from: zipURL)
    try checkEqual(importedSessions.count, 1)
    try checkEqual(importedSessions[0].id, "arch-1")
    try checkEqual(importedSessions[0].title, "Archive Session")
    try checkEqual(importedSessions[0].messages.count, 2)
    try checkEqual(importedFiles.count, 1)
    try checkEqual(importedFiles[0].data, pngBytes)
}

@MainActor
func testChatStoreSoftDeleteAndUndo() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-soft-delete-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let fileBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let attachment = FileAttachment(id: "file-soft-1", serverId: nil, name: "note.png", size: Int64(fileBytes.count), isImage: true, mimeType: "image/png")
    let u1 = makeUser(id: "sd-u1", content: "Soft delete test", files: [attachment])
    let a1 = makeAssistant(id: "sd-a1", text: "Preserved reply", parentId: u1.id)
    let sid = "session-soft-delete"
    let session = Session(
        id: sid,
        title: "Soft Delete Target",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(u1), .assistant(a1)],
        rootMessageId: u1.id
    )
    try await repo.save(session, files: [StoredFile(id: attachment.id, data: fileBytes)])

    let suite = "ds-soft-delete-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let drafts = MockDrafts()
    let uploads = MockUploads()
    let readAloud = MockReadAloud()
    let toast = MockToast()
    let client = MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: uploads,
        readAloud: readAloud,
        toast: toast
    )
    await store.initialize()
    try checkEqual(store.sessions.map(\.id), [sid], "Session should be loaded before softDelete")
    store.select(sid)
    try await Task.sleep(for: .milliseconds(30))
    try checkEqual(store.lastActiveSessionId, sid)

    // 1. Soft delete hides session immediately & exposes Undo action without touching disk yet.
    store.softDelete(sid, commitDelay: .milliseconds(140))
    try check(store.sessions.isEmpty, "softDelete must remove session immediately from visible list")
    try check(store.lastActiveSessionId == nil, "softDelete of active session must clear lastActiveSessionId")
    try check(toast.lastAction != nil, "softDelete must present an Undo toast action")
    let preservedOnDiskBeforeCommit = try await repo.loadSession(sid)
    try check(preservedOnDiskBeforeCommit != nil, "Repository must retain session during undo window")

    // 2. Undo restores session, lastActiveSessionId, and keeps attachments intact past original timer.
    toast.lastAction?.handler()
    try checkEqual(store.sessions.map(\.id), [sid], "undoDelete must restore session summary")
    try checkEqual(store.lastActiveSessionId, sid, "undoDelete must restore lastActiveSessionId")
    try await Task.sleep(for: .milliseconds(180))
    let preservedAfterUndo = try await repo.loadSession(sid)
    let preservedFileAfterUndo = await repo.loadFile(attachment.id)
    try check(preservedAfterUndo != nil && preservedFileAfterUndo == fileBytes, "undoDelete must cancel disk deletion")

    // 3. Soft delete without undo commits permanent disk removal after commitDelay.
    store.softDelete(sid, commitDelay: .milliseconds(60))
    try await Task.sleep(for: .milliseconds(180))
    let deletedSession = try await repo.loadSession(sid)
    let deletedFile = await repo.loadFile(attachment.id)
    try check(deletedSession == nil && deletedFile == nil, "Repository must delete session and orphaned files after commitDelay")
}

@MainActor
func testPinnedSessionMigrationAndGrouping() async throws {
    // 1. Legacy JSON without "pinned" key must decode as pinned == false for both Session and SessionSummary.
    let legacyUser = makeUser(id: "pin-u1", content: "Legacy hello")
    let sampleSession = Session(
        id: "legacy-session-1",
        title: "Legacy Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_050),
        messages: [.user(legacyUser)],
        rootMessageId: legacyUser.id,
        pinned: true
    )
    let encoder = JSONEncoder()
    let rawSessionObj = try JSONSerialization.jsonObject(with: encoder.encode(sampleSession)) as? [String: Any]
    var strippedSessionObj = rawSessionObj ?? [:]
    strippedSessionObj.removeValue(forKey: "pinned")
    let legacySessionData = try JSONSerialization.data(withJSONObject: strippedSessionObj)
    let decodedSession = try JSONDecoder().decode(Session.self, from: legacySessionData)
    try checkEqual(decodedSession.pinned, false, "Legacy Session JSON without pinned key must decode as false")

    let rawSummaryObj = try JSONSerialization.jsonObject(with: encoder.encode(sampleSession.summary)) as? [String: Any]
    var strippedSummaryObj = rawSummaryObj ?? [:]
    strippedSummaryObj.removeValue(forKey: "pinned")
    let legacySummaryData = try JSONSerialization.data(withJSONObject: strippedSummaryObj)
    let decodedSummary = try JSONDecoder().decode(SessionSummary.self, from: legacySummaryData)
    try checkEqual(decodedSummary.pinned, false, "Legacy SessionSummary JSON without pinned key must decode as false")

    // 2. SessionRepository.setPinned persists on disk and sorts pinned sessions ahead of newer unpinned ones.
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-pinned-sessions-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let oldId = "session-old-pinned"
    let newId = "session-newer-unpinned"
    let oldSession = Session(
        id: oldId,
        title: "Older Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(makeUser(id: "old-u1", content: "Older"))],
        rootMessageId: "old-u1"
    )
    let newSession = Session(
        id: newId,
        title: "Newer Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_200),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
        messages: [.user(makeUser(id: "new-u1", content: "Newer"))],
        rootMessageId: "new-u1"
    )
    try await repo.save(oldSession, files: [])
    try await repo.save(newSession, files: [])

    let initialSummaries = try await repo.loadSummaries()
    try checkEqual(initialSummaries.map(\.id), [newId, oldId], "Unpinned sessions sort newest-first")

    try await repo.setPinned(oldId, pinned: true)
    let afterPinSummaries = try await repo.loadSummaries()
    try checkEqual(afterPinSummaries.map(\.id), [oldId, newId], "Pinned older session must sort before newer unpinned session")
    let reloadedOld = try await repo.loadSession(oldId)
    try checkEqual(reloadedOld?.pinned, true, "setPinned must persist pinned = true inside stored Session")

    // 3. ChatStore.togglePin updates ordering and persists across reload; unpin restores chronological order.
    let suite = "ds-pinned-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    try checkEqual(store.sessions.map(\.id), [oldId, newId])
    try checkEqual(store.sessions.first?.pinned, true)

    store.select(oldId)
    try await Task.sleep(for: .milliseconds(30))
    try checkEqual(store.lastActiveSession?.pinned, true, "ensureLoaded must preserve pinned flag on activeSession")

    store.togglePin(oldId)
    try await Task.sleep(for: .milliseconds(60))
    try checkEqual(store.sessions.map(\.id), [newId, oldId], "Unpinning must restore updatedAt descending order")
    try checkEqual(store.sessions.first(where: { $0.id == oldId })?.pinned, false)
    let reloadedUnpinned = try await repo.loadSession(oldId)
    try checkEqual(reloadedUnpinned?.pinned, false, "togglePin must persist unpin to repository")
}

@MainActor
func testChatStoreSerializedMutationsRollbackAndBackgroundFlush() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-controlled-repo-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = ControlledSessionRepository(root: tempDir)
    let firstId = "session-first"
    let secondId = "session-second"
    let firstSession = Session(
        id: firstId,
        title: "Original First",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(makeUser(id: "c-u1", content: "First"))],
        rootMessageId: "c-u1"
    )
    let secondSession = Session(
        id: secondId,
        title: "Newer Second",
        createdAt: Date(timeIntervalSince1970: 1_700_000_200),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
        messages: [.user(makeUser(id: "c-u2", content: "Second"))],
        rootMessageId: "c-u2"
    )
    try await repo.save(firstSession, files: [])
    try await repo.save(secondSession, files: [])

    let suite = "ds-controlled-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let toast = MockToast()
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: toast
    )
    await store.initialize()
    try checkEqual(store.sessions.map(\.id), [secondId, firstId])

    // 1. Failing uncached rename rolls back title and shows an error toast.
    await repo.setBehavior(failRename: true)
    store.rename(firstId, title: "Should Revert")
    try checkEqual(store.sessions.first(where: { $0.id == firstId })?.title, "Should Revert")
    try await Task.sleep(for: .milliseconds(50))
    try checkEqual(store.sessions.first(where: { $0.id == firstId })?.title, "Original First", "Failed uncached rename must revert title")
    try check(toast.shown.last?.1 == .error, "Failed uncached rename must surface an error toast")

    // 2. Failing uncached togglePin rolls back pinned flag + sort order and shows an error toast.
    let toastCountBeforePin = toast.shown.count
    await repo.setBehavior(failRename: false, failSetPinned: true)
    store.togglePin(firstId)
    try checkEqual(store.sessions.map(\.id), [firstId, secondId])
    try await Task.sleep(for: .milliseconds(50))
    try checkEqual(store.sessions.first(where: { $0.id == firstId })?.pinned, false, "Failed uncached pin must revert pinned flag")
    try checkEqual(store.sessions.map(\.id), [secondId, firstId], "Failed uncached pin must restore sort order")
    try check(toast.shown.count == toastCountBeforePin + 1 && toast.shown.last?.1 == .error, "Failed uncached pin must surface an error toast")

    // 3. flushAllForBackground commits pending soft deletes and awaits in-flight uncached mutations before returning.
    await repo.setBehavior(saveDelayMs: 60, failRename: false, failSetPinned: false)
    store.togglePin(firstId)
    store.softDelete(secondId, commitDelay: .seconds(30))
    await store.flushAllForBackground()

    let persistedFirst = try await repo.loadSession(firstId)
    let persistedSecond = try await repo.loadSession(secondId)
    try checkEqual(persistedFirst?.pinned, true, "flushAllForBackground must await active serialized pin write")
    try check(persistedSecond == nil, "flushAllForBackground must commit pending soft deletion immediately")
}

@MainActor
func testSessionSearchIndexAndFullTextSearch() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-search-fts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Pre-populate repository on disk WITHOUT touching search index to verify lazy backfill.
    let s1Id = "search-s1"
    let s1u1 = makeUser(id: "s1-u1", content: "解释一下狭义相对论里的质能等价。")
    let s1a1 = makeAssistant(id: "s1-a1", text: "质能公式为 E = mc^2，说明质量和能量内在统一。", parentId: s1u1.id)
    var s1u1Linked = s1u1
    s1u1Linked.selectedChildId = s1a1.id
    let session1 = Session(
        id: s1Id,
        title: "物理公式回顾",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(s1u1Linked), .assistant(s1a1)],
        rootMessageId: s1u1Linked.id
    )

    // Session 2 has two branches under u2: main branch a2Main, alternate branch a2Alt containing "ResponseCache"
    let s2Id = "search-s2"
    let s2u1 = makeUser(id: "s2-u1", content: "如何用 Swift 6 actor 设计缓存？")
    let s2aAlt = makeAssistant(id: "s2-a-alt", text: "旧版本里我写过 ResponseCache 的初步草稿。", parentId: s2u1.id)
    let s2aMain = makeAssistant(id: "s2-a-main", text: "推荐使用隔离状态与 async/await。", parentId: s2u1.id)
    var s2u1Linked = s2u1
    s2u1Linked.selectedChildId = s2aMain.id
    let session2 = Session(
        id: s2Id,
        title: "Swift 并发设计",
        createdAt: Date(timeIntervalSince1970: 1_700_000_200),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
        messages: [.user(s2u1Linked), .assistant(s2aAlt), .assistant(s2aMain)],
        rootMessageId: s2u1Linked.id
    )

    let repo = SessionRepository(root: tempDir)
    try await repo.save(session1, files: [])
    try await repo.save(session2, files: [])

    // 2. Backfill + FTS5 3+ char trigram & 1-2 char LIKE fallback queries
    let singleCharHits = try await repo.searchSessions(query: "量")
    try checkEqual(singleCharHits.map(\.sessionId), [s1Id], "1-char CJK query must match message body")
    try checkEqual(singleCharHits.first?.messageId, s1a1.id)
    try check(singleCharHits.first?.snippet.contains("量") == true, "Snippet must contain matched single char")

    let twoCharHits = try await repo.searchSessions(query: "相对")
    try checkEqual(twoCharHits.map(\.sessionId), [s1Id], "2-char CJK query must match message body")

    let trigramHits = try await repo.searchSessions(query: "质能等")
    try checkEqual(trigramHits.map(\.sessionId), [s1Id], "3-char trigram query must match message body")

    let englishHits = try await repo.searchSessions(query: "responsecache")
    try checkEqual(englishHits.map(\.sessionId), [s2Id], "Case-insensitive English query must match alternate branch message")
    try checkEqual(englishHits.first?.messageId, s2aAlt.id)

    let multiTermHits = try await repo.searchSessions(query: "Swift 并发")
    try checkEqual(multiTermHits.map(\.sessionId), [s2Id], "Mixed Latin + CJK multi-term query must match title")
    try checkEqual(multiTermHits.first?.isTitleMatch, true)

    // 3. Incremental rename / save / delete sync
    try await repo.rename(s1Id, title: "爱因斯坦手记")
    let afterRenameOld = try await repo.searchSessions(query: "物理公式回顾")
    try check(afterRenameOld.isEmpty, "Renamed session must remove old title from search index")
    let afterRenameNew = try await repo.searchSessions(query: "爱因斯坦")
    try checkEqual(afterRenameNew.map(\.sessionId), [s1Id], "Renamed session must be searchable by new title")

    // 4. Branches.reveal + ChatStore.select(_, focusingMessage:) switches to alternate branch containing match
    let suite = "ds-search-store-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    store.updateSearchQuery("ResponseCache", debounce: .zero)
    try await Task.sleep(for: .milliseconds(50))
    try checkEqual(store.searchResultIds, [s2Id])
    let targetMsgId = store.searchHits[s2Id]?.messageId
    try checkEqual(targetMsgId, s2aAlt.id)

    store.select(s2Id, focusingMessage: targetMsgId)
    try await Task.sleep(for: .milliseconds(60))
    let visibleIds = store.derivedView(for: s2Id)?.path.map(\.id) ?? []
    try check(visibleIds.contains(s2aAlt.id), "select(_:focusingMessage:) must reveal alternate branch message")

    // 5. Deleting session removes from search index; replaceAll re-indexes atomically without stale WAL/FD
    _ = await store.delete(s1Id)
    let afterDeleteHits = try await repo.searchSessions(query: "爱因斯坦")
    try check(afterDeleteHits.isEmpty, "Deleted session must be removed from search index")

    let replacement = Session(
        id: "search-s3",
        title: "全新知识库",
        createdAt: Date(timeIntervalSince1970: 1_700_001_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_001_100),
        messages: [.user(makeUser(id: "s3-u1", content: "验证 replaceAll 后的 SQLite 索引重建"))],
        rootMessageId: "s3-u1"
    )
    _ = try await store.replaceHistory(sessions: [replacement], files: [])
    let afterReplaceOld = try await repo.searchSessions(query: "ResponseCache")
    let afterReplaceNew = try await repo.searchSessions(query: "重建")
    try check(afterReplaceOld.isEmpty, "replaceHistory must clear prior index rows")
    try checkEqual(afterReplaceNew.map(\.sessionId), ["search-s3"], "replaceHistory must populate fresh index rows")
}

@MainActor
func testAPIProfileMigrationIsolationAndSwitching() throws {
    let suite = "io.github.wildchiken.vitro.profiles.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    // 1. Seed legacy UserDefaults + Keychain entries before initializing AppSettings
    defaults.set("https://legacy.proxy.example/anthropic", forKey: "chat-demo:api-base-url")
    defaults.set("deepseek-reasoner", forKey: "chat-demo:model")
    let keychain = InMemoryKeychainStore(["chat-demo:api-key": "sk-legacy-default"])

    let settings = AppSettings(defaults: defaults, keychain: keychain)
    try checkEqual(settings.profiles.count, 1, "Legacy state must migrate into one default profile")
    try checkEqual(settings.activeProfile.id, AppSettings.defaultProfileId)
    try checkEqual(settings.activeProfile.baseURL, "https://legacy.proxy.example/anthropic")
    try checkEqual(settings.activeProfile.model, "deepseek-reasoner")
    try checkEqual(settings.apiKey, "sk-legacy-default")
    try check(settings.hasAPIKey(for: AppSettings.defaultProfileId), "Default profile should preserve migrated API key")

    // 2. Add a second profile with isolated Keychain secret, endpoint, and model
    let workProfile = settings.addProfile(
        name: "Work Gateway",
        baseURL: "https://work.gateway.example/v1",
        model: "deepseek-v4-pro",
        apiKey: "sk-work-999"
    )
    try checkEqual(settings.profiles.count, 2)
    try checkEqual(settings.activeProfileId, workProfile.id)
    try checkEqual(settings.apiKey, "sk-work-999")
    try checkEqual(settings.apiBaseURL, "https://work.gateway.example/v1")
    try checkEqual(settings.resolvedModel, "deepseek-v4-pro")

    // Legacy key must remain intact inside default profile's keychain slot
    try checkEqual(keychain.get(account: "chat-demo:api-key"), "sk-legacy-default")
    try checkEqual(keychain.get(account: AppSettings.keychainAccount(for: workProfile.id)), "sk-work-999")

    // 3. Switching back restores default profile values seamlessly & persists across re-init
    settings.selectProfile(AppSettings.defaultProfileId)
    try checkEqual(settings.apiKey, "sk-legacy-default")
    try checkEqual(settings.resolvedModel, "deepseek-flash", "Retired deepseek-reasoner must resolve to deepseek-flash")

    let reloaded = AppSettings(defaults: defaults, keychain: keychain)
    try checkEqual(reloaded.profiles.count, 2)
    try checkEqual(reloaded.activeProfileId, AppSettings.defaultProfileId)
    try checkEqual(reloaded.apiKey, "sk-legacy-default")

    // 4. Deleting active secondary profile wipes its keychain key and falls back; last profile cannot be deleted
    reloaded.selectProfile(workProfile.id)
    let deletedWork = reloaded.deleteProfile(workProfile.id)
    try check(deletedWork, "Deleting secondary profile must succeed")
    try check(keychain.get(account: AppSettings.keychainAccount(for: workProfile.id)) == nil, "Deleting profile must remove its keychain entry")
    try checkEqual(reloaded.activeProfileId, AppSettings.defaultProfileId, "Deleting active profile must fall back to remaining profile")
    try check(!reloaded.deleteProfile(AppSettings.defaultProfileId), "Cannot delete the last remaining profile")
}

@MainActor
func testSystemPromptCompositionInStreamRequest() async throws {
    try checkEqual(
        ReplyLogic.composedSystemPrompt(custom: "   \n  "),
        ReplyLogic.systemPrompt,
        "Blank custom prompt must leave base system prompt unchanged"
    )
    let composed = ReplyLogic.composedSystemPrompt(custom: "Always show big-O complexity.")
    try check(composed.hasPrefix(ReplyLogic.systemPrompt), "Composed prompt must retain base assistant prompt prefix")
    try check(composed.contains("Always show big-O complexity."), "Composed prompt must append custom prompt")

    let suite = "io.github.wildchiken.vitro.sysprompt.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.customSystemPrompt = "Respond strictly in crisp engineering prose."

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-sysprompt-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let repo = SessionRepository(root: tempDir)
    let drafts = MockDrafts()
    drafts.queued[nil] = PreparedDraft(text: "Review this actor", files: [])

    final class CapturedRequestBox: @unchecked Sendable {
        var system: String?
    }
    let captured = CapturedRequestBox()
    let client = MockDeepSeekClient { body in
        captured.system = body.system
        return AsyncThrowingStream { continuation in
            continuation.yield(.messageStart(id: "sp-msg-1", usage: nil))
            continuation.yield(.contentBlockStart(index: 0, block: .text("OK", citations: nil)))
            continuation.yield(.contentBlockStop(index: 0))
            continuation.yield(.messageDelta(stopReason: .endTurn, title: "Actor Review", usage: nil))
            continuation.yield(.messageStop)
            continuation.finish()
        }
    }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    try check(store.send(from: nil), "send(from: nil) must enqueue request")
    try await Task.sleep(for: .milliseconds(80))
    try check(captured.system?.contains("Respond strictly in crisp engineering prose.") == true,
              "ChatStore must send composed custom system prompt inside CreateMessageRequest.system")
}

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Suite 26: Multi-Window Routing, Per-Window Soft-Delete Toast & Notification Primer

@MainActor
func testWindowRoutingPolicyNotificationPrimerAndPerWindowToast() async throws {
    let w1 = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let w2 = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    let w3 = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    let t1 = Date(timeIntervalSince1970: 100)
    let t2 = Date(timeIntervalSince1970: 200)
    let t3 = Date(timeIntervalSince1970: 300)

    // 1. Notification tap prefers a window already showing that session (even if another window is active).
    let snapshots = [
        WindowSnapshot(windowId: w1, activeSessionId: "s-target", isActive: false, lastFocusedAt: t1),
        WindowSnapshot(windowId: w2, activeSessionId: "s-other", isActive: true, lastFocusedAt: t3),
    ]
    try checkEqual(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "s-target", among: snapshots),
        w1,
        "Notification must open inside the window already displaying the target session"
    )

    // 2. When no window displays the session, prefer the currently active / most-recently-focused single window.
    let snapshotsNoMatch = [
        WindowSnapshot(windowId: w1, activeSessionId: "s-a", isActive: false, lastFocusedAt: t1),
        WindowSnapshot(windowId: w2, activeSessionId: "s-b", isActive: true, lastFocusedAt: t2),
        WindowSnapshot(windowId: w3, activeSessionId: "s-c", isActive: false, lastFocusedAt: t3),
    ]
    try checkEqual(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "s-missing", among: snapshotsNoMatch),
        w2
    )
    try checkEqual(
        WindowRoutingPolicy.preferredWindowId(among: [
            WindowSnapshot(windowId: w1, activeSessionId: nil, isActive: false, lastFocusedAt: t1),
            WindowSnapshot(windowId: w3, activeSessionId: nil, isActive: false, lastFocusedAt: t3),
        ]),
        w3
    )

    // 3. Notification primer policy: never prompts without backgrounding during active generation; fires once after.
    var primer = NotificationPrimerPolicy()
    primer.markLeftDuringGeneration(hasActiveGeneration: false)
    try checkEqual(primer.evaluateForegroundReturn(needsPermissionUpgrade: true), false)
    primer.markLeftDuringGeneration(hasActiveGeneration: true)
    try checkEqual(primer.evaluateForegroundReturn(needsPermissionUpgrade: true), true)
    primer.markLeftDuringGeneration(hasActiveGeneration: true)
    try checkEqual(primer.evaluateForegroundReturn(needsPermissionUpgrade: true), false, "Primer must show at most once")

    // 4. Per-window softDelete routes toast & Undo strictly to the originating window toast.
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-wtoast-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    var sUser = makeUser(id: "wt-u1", content: "hi")
    sUser.selectedChildId = "wt-a1"
    let s = Session(
        id: "wt-s1",
        title: "Window 1 Chat",
        createdAt: Date(),
        updatedAt: Date(),
        messages: [.user(sUser), .assistant(makeAssistant(id: "wt-a1", text: "hello", parentId: "wt-u1"))],
        rootMessageId: "wt-u1"
    )
    try await repo.save(s)

    let suite = "deepseek.test.wt.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))

    let fallbackToast = MockToast()
    let win1Toast = MockToast()
    let win2Toast = MockToast()
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: fallbackToast,
        backgroundCoordinator: NoopBackgroundGenerationCoordinator()
    )
    await store.initialize()

    var undoCallbackFired = false
    store.softDelete("wt-s1", commitDelay: .seconds(5), toast: win1Toast) {
        undoCallbackFired = true
    }
    try checkEqual(win1Toast.shown.count, 1)
    try checkEqual(win2Toast.shown.count, 0)
    try checkEqual(fallbackToast.shown.count, 0, "Window-scoped softDelete must not hit fallback/global toast")

    win1Toast.lastAction?.handler()
    try check(undoCallbackFired, "Undo callback must fire to restore caller window selection")
    try checkEqual(store.sessions.count, 1)
}

// MARK: - Suite 27: Shared Handoff Store & AskDeepSeekRunner Intent Logic

func testSharedHandoffStoreAndAskDeepSeekRunner() async throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-handoff-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = SharedHandoffStore(baseDirectory: dir)
    let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let deepLink: URL = try checkNotNil(store.save(
        id: "share-42",
        text: "总结重点",
        url: "https://swift.org/concurrency",
        pageTitle: "Swift Concurrency",
        files: [
            SharedHandoffFileData(filename: "../unsafe/diagram.png", mimeType: "image/png", data: samplePNG, isImage: true)
        ]
    ))
    try checkEqual(DeepLink.parse(deepLink), .share(handoffId: "share-42"))
    try check(store.loadData(id: "../escape") == nil, "Path traversal ids must be rejected")

    let consumed = try checkNotNil(store.loadData(id: "share-42"))
    store.acknowledge(id: "share-42")
    try checkEqual(consumed.files.count, 1)
    try checkEqual(consumed.files[0].attachment.filename, "diagram.png")
    try checkEqual(consumed.files[0].data, samplePNG)
    let prompt = SharedHandoffStore.composePrompt(from: consumed.payload)
    try check(
        prompt.contains("Swift Concurrency") && prompt.contains("https://swift.org/concurrency") && prompt.contains("总结重点"),
        "Composed handoff prompt must include title, URL, and text"
    )
    try check(store.loadData(id: "share-42") == nil, "Acknowledged share handoff must be removed cleanly")

    // AskDeepSeekRunner validation & streaming collection
    let missingKeyErr: AskDeepSeekError? = await {
        do {
            _ = try await AskDeepSeekRunner.ask(
                question: "Hi",
                thinking: false,
                config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: ""),
                model: "deepseek-flash",
                customSystemPrompt: "",
                locale: .zhCN,
                location: nil,
                client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } }
            )
            return nil
        } catch let e as AskDeepSeekError {
            return e
        } catch {
            return nil
        }
    }()
    try checkEqual(missingKeyErr, .missingAPIKey)

    final class CapturedRequestBox: @unchecked Sendable {
        var lastBody: CreateMessageRequest?
    }
    let box = CapturedRequestBox()
    let answer = try await AskDeepSeekRunner.ask(
        question: "解释 Swift Actor",
        thinking: true,
        search: false,
        config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: "sk-test"),
        model: "deepseek-reasoner",
        customSystemPrompt: "简洁回答",
        locale: .zhCN,
        location: nil,
        client: MockDeepSeekClient { body in
            box.lastBody = body
            return AsyncThrowingStream { continuation in
                continuation.yield(.messageStart(id: "intent-msg-1", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .thinking("思考", signature: nil)))
                continuation.yield(.contentBlockStop(index: 0))
                continuation.yield(.contentBlockStart(index: 1, block: .text("Actor 串行保护状态。", citations: nil)))
                continuation.yield(.contentBlockStop(index: 1))
                continuation.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
                continuation.yield(.messageStop)
                continuation.finish()
            }
        }
    )
    try checkEqual(answer, "Actor 串行保护状态。")
    try checkEqual(box.lastBody?.thinking.type, "enabled")
    try checkEqual(box.lastBody?.model, "deepseek-flash", "Retired model ids are mapped before hitting the API")
    try checkEqual(box.lastBody?.outputConfig?.effort, "high")
    try check(box.lastBody?.system.contains("简洁回答") == true, "Request system prompt must include custom system prompt")
}

// MARK: - Suite 28: Per-Window New-Chat Draft Isolation, External Entry Preservation & Foreground Onboarding

@MainActor
func testPerWindowNewChatDraftsExternalEntriesAndOnboarding() async throws {
    // 1. Independent per-window new-chat draft stacks & ChatStore send isolation
    let winA = NewChatDraftStack(windowDraftId: "win-A")
    let winB = NewChatDraftStack(windowDraftId: "win-B")
    try check(winA.activeKey != winB.activeKey, "Two windows must own distinct new-chat draft keys")

    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-windraft-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    let suite = "deepseek.test.wd.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))

    let drafts = MockDrafts()
    drafts.queued[winA.activeKey] = PreparedDraft(text: "Window A draft", files: [])
    drafts.queued[winB.activeKey] = PreparedDraft(text: "Window B draft", files: [])

    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast(),
        backgroundCoordinator: NoopBackgroundGenerationCoordinator()
    )
    await store.initialize()

    let createdFromA = store.sendReturningSessionId(from: nil, draftKey: winA.activeKey, makeActive: false)
    try check(createdFromA != nil, "Sending window A new-chat draft must create a session")
    try check(drafts.queued[winA.activeKey] == nil, "Sending window A draft must clear window A's slot")
    try checkEqual(drafts.queued[winB.activeKey]?.text, "Window B draft", "Sending window A must NOT clear window B's draft")

    // 2. External entries (DeepLink + Share) never overwrite or concatenate existing unsent text
    var draftTexts: [String: String] = [:]
    var stack = NewChatDraftStack(windowDraftId: "win-main")

    // Empty draft -> fills in place
    let emptySlot = stack.prepareForExternalEntry(currentHasContent: false, makeSlotId: { "unused" })
    try checkEqual(emptySlot, stack.baseKey, "Empty draft must fill in place")

    // User types original text
    draftTexts[stack.activeKey] = "正在写给产品经理的方案"

    // DeepLink arrives -> opens fresh slot, keeps original intact
    let linkSlot = stack.prepareForExternalEntry(
        currentHasContent: !(draftTexts[stack.activeKey] ?? "").isEmpty,
        makeSlotId: { "link-1" }
    )
    draftTexts[linkSlot] = "DeepLink prompt"
    try check(linkSlot != stack.baseKey, "DeepLink must open an independent draft slot when input is non-empty")
    try checkEqual(draftTexts[stack.baseKey], "正在写给产品经理的方案", "Original draft must stay intact")
    try checkEqual(draftTexts[linkSlot], "DeepLink prompt", "External content must not be concatenated with original")

    // Share arrives -> opens another fresh slot, keeping both previous drafts intact
    let shareSlot = stack.prepareForExternalEntry(
        currentHasContent: !(draftTexts[stack.activeKey] ?? "").isEmpty,
        makeSlotId: { "share-1" }
    )
    draftTexts[shareSlot] = "Shared webpage summary"
    try checkEqual(stack.preservedKeys, [stack.baseKey, linkSlot])

    // SceneStorage encode/decode round-trip survives window restoration
    let restoredStack = try checkNotNil(NewChatDraftStack.decoded(from: stack.encoded()))
    try checkEqual(restoredStack, stack, "NewChatDraftStack must round-trip cleanly via SceneStorage")

    // User switches back to original draft (index 0) -> current share draft stays preserved too
    let recoveredOriginal = stack.restorePreservedDraft(
        at: 0,
        currentHasContent: !(draftTexts[stack.activeKey] ?? "").isEmpty,
        hasContent: { !(draftTexts[$0] ?? "").isEmpty }
    )
    try checkEqual(recoveredOriginal, stack.baseKey)
    try checkEqual(draftTexts[stack.activeKey], "正在写给产品经理的方案")
    try check(stack.preservedKeys.contains(shareSlot), "Switching back must not lose the external share draft")

    // Sending active draft promotes latest preserved draft back automatically
    draftTexts.removeValue(forKey: stack.activeKey)
    stack.handleActiveDraftSent { !(draftTexts[$0] ?? "").isEmpty }
    try checkEqual(stack.activeKey, shareSlot, "After sending, latest preserved draft should become active")

    // 3. OnboardingPresentationPolicy picks active foreground window (NOT hardcoded window #1) once app-wide
    let w1 = UUID()
    let w2 = UUID()
    let now = Date()
    let snapshots = [
        WindowSnapshot(windowId: w1, activeSessionId: nil, isActive: false, lastFocusedAt: now.addingTimeInterval(-20)),
        WindowSnapshot(windowId: w2, activeSessionId: nil, isActive: true, lastFocusedAt: now)
    ]
    var onboarding = OnboardingPresentationPolicy()
    try check(
        !onboarding.claimWindowIfNeeded(candidateId: w1, windows: snapshots, hasAPIKey: false, hasSeenOnboarding: false),
        "Inactive window #1 must NOT steal onboarding from the active foreground window"
    )
    try check(
        onboarding.claimWindowIfNeeded(candidateId: w2, windows: snapshots, hasAPIKey: false, hasSeenOnboarding: false),
        "Active foreground window #2 must claim onboarding"
    )
    try check(
        !onboarding.claimWindowIfNeeded(candidateId: w1, windows: snapshots, hasAPIKey: false, hasSeenOnboarding: false),
        "Onboarding must never present a second time across the app"
    )
}

// MARK: - Suite 29: Share Handoff Partial Import, Transparent PNG Preservation & Crash Recovery

func makeTestImageFile(at url: URL, uti: CFString, withAlpha: Bool, width: Int = 8, height: Int = 8) throws {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = withAlpha
        ? CGImageAlphaInfo.premultipliedLast.rawValue
        : CGImageAlphaInfo.noneSkipLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        throw TestFailure(description: "Failed to create CGContext")
    }
    if withAlpha {
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.3, green: 0.42, blue: 1.0, alpha: 0.5)
        ctx.fill(CGRect(x: 2, y: 2, width: 4, height: 4))
    } else {
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    guard let cgImage = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
        throw TestFailure(description: "Failed to create CGImageDestination")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw TestFailure(description: "Failed to finalize test image at \(url.path)")
    }
}

func testShareHandoffPartialImportTransparentPNGAndCrashRecovery() throws {
    let rootDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-share-hard-\(UUID().uuidString)", isDirectory: true)
    let sourceDir = rootDir.appendingPathComponent("sources", isDirectory: true)
    let stageDir = rootDir.appendingPathComponent("stage", isDirectory: true)
    let appGroupDir = rootDir.appendingPathComponent("appgroup", isDirectory: true)
    let draftsDir = rootDir.appendingPathComponent("drafts", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootDir) }

    try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

    // 1. Build 10 opaque JPEGs + 1 transparent PNG + 1 transparent TIFF (non-web alpha image)
    var stagedFiles: [SharedHandoffStagedFile] = []
    for i in 1...10 {
        let jpgURL = sourceDir.appendingPathComponent("photo_\(i).jpg")
        try makeTestImageFile(at: jpgURL, uti: UTType.jpeg.identifier as CFString, withAlpha: false)
        let norm = try checkNotNil(SharedImageNormalizer.normalizeFile(
            at: jpgURL,
            suggestedName: "photo_\(i).jpg",
            fallbackIndex: i - 1,
            destinationDirectory: stageDir
        ))
        try check(norm.copiedOriginal, "Web-native JPEG should be copied without re-decoding")
        try checkEqual(norm.mimeType, "image/jpeg")
        stagedFiles.append(SharedHandoffStagedFile(
            filename: norm.filename,
            mimeType: norm.mimeType,
            sourceURL: norm.fileURL,
            byteSize: norm.byteSize,
            isImage: true
        ))
    }

    let pngURL = sourceDir.appendingPathComponent("sticker_alpha.png")
    try makeTestImageFile(at: pngURL, uti: UTType.png.identifier as CFString, withAlpha: true)
    let originalPNGBytes = try Data(contentsOf: pngURL)
    let pngNorm = try checkNotNil(SharedImageNormalizer.normalizeFile(
        at: pngURL,
        suggestedName: "sticker_alpha.png",
        fallbackIndex: 10,
        destinationDirectory: stageDir
    ))
    try check(pngNorm.copiedOriginal, "PNG must be copied untouched without JPEG conversion")
    try checkEqual(pngNorm.mimeType, "image/png")
    try check(pngNorm.filename.hasSuffix(".png"), "Transparent PNG filename must stay .png")
    try check(pngNorm.hasAlpha, "Transparent PNG must report hasAlpha == true")
    try check(SharedImageNormalizer.imageHasAlpha(at: pngNorm.fileURL), "Staged PNG must preserve alpha transparency")
    try checkEqual(try Data(contentsOf: pngNorm.fileURL), originalPNGBytes, "PNG bytes must be identical")
    stagedFiles.append(SharedHandoffStagedFile(
        filename: pngNorm.filename,
        mimeType: pngNorm.mimeType,
        sourceURL: pngNorm.fileURL,
        byteSize: pngNorm.byteSize,
        isImage: true
    ))

    // Also verify a non-web image WITH alpha (TIFF) transcodes to PNG instead of JPEG
    let tiffURL = sourceDir.appendingPathComponent("layer.tiff")
    try makeTestImageFile(at: tiffURL, uti: UTType.tiff.identifier as CFString, withAlpha: true)
    let tiffNorm = try checkNotNil(SharedImageNormalizer.normalizeFile(
        at: tiffURL,
        suggestedName: "layer.tiff",
        fallbackIndex: 11,
        destinationDirectory: stageDir
    ))
    try checkEqual(tiffNorm.mimeType, "image/png", "Transparent TIFF must transcode to PNG, never JPEG")
    try check(SharedImageNormalizer.imageHasAlpha(at: tiffNorm.fileURL), "Transcoded transparent image must keep alpha")

    // Oversized web-format stills are downscaled to 4096 px on the long edge instead of passing through.
    let hugeURL = sourceDir.appendingPathComponent("huge_screenshot.png")
    try makeTestImageFile(at: hugeURL, uti: UTType.png.identifier as CFString, withAlpha: false, width: 6000, height: 3000)
    let hugeNorm = try checkNotNil(SharedImageNormalizer.normalizeFile(
        at: hugeURL,
        suggestedName: "huge_screenshot.png",
        fallbackIndex: 12,
        destinationDirectory: stageDir
    ))
    try check(!hugeNorm.copiedOriginal, "A 6000 px PNG must be re-encoded, not copied")
    let hugeProps = try checkNotNil(
        CGImageSourceCreateWithURL(hugeNorm.fileURL as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
    )
    let hugeWidth = (hugeProps[kCGImagePropertyPixelWidth] as? Int) ?? 0
    let hugeHeight = (hugeProps[kCGImagePropertyPixelHeight] as? Int) ?? 0
    try checkEqual(max(hugeWidth, hugeHeight), 4096, "Long edge must be capped at 4096 px")
    try checkEqual(hugeHeight, 2048, "Aspect ratio must be kept")
    try check(hugeNorm.filename.hasPrefix("huge_screenshot."), "Downscaled image keeps its name stem")

    // 2. Partition 10 images + 1 oversized file (65 MB PDF) + 1 transparent PNG -> keeps 11 valid, explains oversized
    struct CandidateItem {
        let name: String
        let byteCount: Int64
        let isImage: Bool
    }
    var mixedBatch = stagedFiles.map { CandidateItem(name: $0.filename, byteCount: $0.byteSize, isImage: true) }
    mixedBatch.insert(CandidateItem(name: "huge_report.pdf", byteCount: 65 * 1024 * 1024, isImage: false), at: 5)

    let partitioned = SharedAttachmentPolicy.partition(
        mixedBatch,
        existingCount: 0,
        name: \.name,
        byteCount: \.byteCount,
        isImage: \.isImage
    )
    try checkEqual(partitioned.accepted.count, 11, "All 10 JPEGs + 1 transparent PNG must be accepted")
    try checkEqual(partitioned.rejected.count, 1, "Only oversized PDF should be rejected")
    try checkEqual(partitioned.rejected[0].filename, "huge_report.pdf")
    try checkEqual(partitioned.rejected[0].reason, .tooLarge(maxMB: 64))
    let noticeZH = SharedAttachmentPolicy.formatSkippedSummary(
        importedCount: partitioned.accepted.count,
        skipped: partitioned.rejected,
        isChinese: true
    )
    try check(
        noticeZH.contains("11") && noticeZH.contains("huge_report.pdf") && noticeZH.contains("64 MB"),
        "Skipped summary must clearly explain imported count and skipped filename/reason"
    )

    // 3. Two-phase handoff & mid-import kill recovery (load without deleting -> restart still finds package!)
    let handoffStore = SharedHandoffStore(baseDirectory: appGroupDir)
    let savedURL = try checkNotNil(handoffStore.saveStagedFiles(
        id: "share-batch-1",
        text: "帮我整理这 11 张图",
        stagedFiles: stagedFiles,
        skippedAttachments: partitioned.rejected
    ))
    try checkEqual(DeepLink.parse(savedURL), .share(handoffId: "share-batch-1"))
    try checkEqual(handoffStore.pendingIDs(), ["share-batch-1"])

    // Simulate host app starting import, reading package, and being killed BEFORE acknowledge()
    let preCrashLoad = try checkNotNil(handoffStore.load(id: "share-batch-1"))
    try checkEqual(preCrashLoad.files.count, 11)
    try checkEqual(handoffStore.pendingIDs(), ["share-batch-1"], "Package must stay on disk until acknowledged")

    // Simulate relaunch: pendingIDs() automatically recovers the unimported share
    let relaunchLoad = try checkNotNil(handoffStore.loadData(id: "share-batch-1"))
    try checkEqual(relaunchLoad.files.count, 11)
    try checkEqual(relaunchLoad.payload.skippedAttachments, partitioned.rejected)
    let recoveredPNG = try checkNotNil(relaunchLoad.files.first(where: { $0.attachment.filename == "sticker_alpha.png" }))
    try checkEqual(recoveredPNG.data, originalPNGBytes, "Recovered PNG data must preserve transparency bytes")

    // Durable DraftPersistence round-trip for text + attachments before acknowledge()
    let draftPersistence = DraftPersistence(fileURL: draftsDir.appendingPathComponent("drafts.json"))
    let draftKey = "new:win-recovery"
    try check(draftPersistence.save([draftKey: "帮我整理这 11 张图"]), "Draft text persistence must succeed")
    var persistedMetas: [PersistedDraftAttachment] = []
    for (idx, file) in relaunchLoad.files.enumerated() {
        let attId = "att-\(idx)"
        try check(draftPersistence.saveAttachmentData(file.data, id: attId), "Attachment binary persistence must succeed")
        persistedMetas.append(PersistedDraftAttachment(
            id: attId,
            name: file.attachment.filename,
            mimeType: file.attachment.mimeType,
            isImage: file.attachment.isImage
        ))
    }
    try check(draftPersistence.saveAttachments([draftKey: persistedMetas]), "Draft attachments metadata persistence must succeed")

    // Only now acknowledge -> shared package deleted, durable draft intact across next relaunch!
    handoffStore.acknowledge(id: "share-batch-1")
    try check(handoffStore.pendingIDs().isEmpty, "Acknowledged package must be deleted cleanly")

    let freshPersistence = DraftPersistence(fileURL: draftsDir.appendingPathComponent("drafts.json"))
    try checkEqual(freshPersistence.load()[draftKey], "帮我整理这 11 张图")
    let restoredMetas = freshPersistence.loadAttachments()[draftKey] ?? []
    try checkEqual(restoredMetas.count, 11, "All 11 draft attachments must survive app restart")
    let pngMeta = try checkNotNil(restoredMetas.first(where: { $0.name == "sticker_alpha.png" }))
    try checkEqual(freshPersistence.loadAttachmentData(id: pngMeta.id), originalPNGBytes)
}

// MARK: - Suite 30: Shortcuts DeepThink Timeout & Cold-Start Single-Window Notification Routing

func testShortcutsTimeoutAndColdStartNotificationRouting() async throws {
    // 1. Hanging DeepThink request hits timeoutSeconds -> .timedOut(thinking: true)
    let deepThinkTimeoutErr: AskDeepSeekError? = await {
        do {
            _ = try await AskDeepSeekRunner.ask(
                question: "复杂数学证明",
                thinking: true,
                config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: "sk-test"),
                model: "deepseek-reasoner",
                customSystemPrompt: "",
                locale: .zhCN,
                location: nil,
                client: MockDeepSeekClient { _ in
                    AsyncThrowingStream { _ in
                        // Intentionally never finishes to simulate long DeepThink exceeding Shortcuts budget.
                    }
                },
                timeoutSeconds: 0.05
            )
            return nil
        } catch let e as AskDeepSeekError {
            return e
        } catch {
            return nil
        }
    }()
    try checkEqual(deepThinkTimeoutErr, .timedOut(thinking: true), "DeepThink timeout must report thinking=true")

    // 2. Non-thinking request timeout -> .timedOut(thinking: false)
    let standardTimeoutErr: AskDeepSeekError? = await {
        do {
            _ = try await AskDeepSeekRunner.ask(
                question: "快速问答",
                thinking: false,
                config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: "sk-test"),
                model: "deepseek-v4-pro",
                customSystemPrompt: "",
                locale: .zhCN,
                location: nil,
                client: MockDeepSeekClient { _ in
                    AsyncThrowingStream { continuation in
                        continuation.finish(throwing: URLError(.timedOut))
                    }
                }
            )
            return nil
        } catch let e as AskDeepSeekError {
            return e
        } catch {
            return nil
        }
    }()
    try checkEqual(standardTimeoutErr, .timedOut(thinking: false), "URLError.timedOut must map cleanly")

    // 3. Cold-start notification tap: 0 windows -> nil (queues pending launch request for single opening window);
    //    when single window boots -> routes exclusively to that window, never opening a duplicate window.
    try check(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "notif-s1", among: []) == nil,
        "Cold-start notification before any window exists must queue pending launch request"
    )
    let singleWin = UUID()
    let coldBootSnapshots = [
        WindowSnapshot(windowId: singleWin, activeSessionId: nil, isActive: true, lastFocusedAt: Date())
    ]
    try checkEqual(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "notif-s1", among: coldBootSnapshots),
        singleWin,
        "Notification must open target session inside the single active window"
    )
}

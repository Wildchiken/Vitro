import SwiftUI
import UIKit
#if canImport(CoreSpotlight)
import CoreSpotlight
#endif

/// Root scene container: manages independent per-window session state (`WindowSessionController`),
/// per-window presentation (`router` + `toast`), adaptive split view / push drawer navigation,
/// deep links, Spotlight continuation, and share-extension handoffs.
struct RootView: View {
    var initialSessionId: String? = nil
    var initialLaunchEffects: InitialLaunchEffects? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appContainer) private var container
    @AppStorage("chat-demo:ipad-landscape-sidebar") private var landscapeSidebarPref: String = "automatic"
    @SceneStorage("window.activeSessionId") private var storedSessionId: String = ""
    @SceneStorage("window.scrollAnchors") private var storedScrollAnchors: String = ""
    @SceneStorage("window.newChatDraftState") private var storedNewChatDraftState: String = ""

    @State private var windowSession = WindowSessionController()
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var isPortraitViewport = false
    @State private var didMeasureOrientation = false
    @State private var didBootstrapWindow = false
    @State private var didRestoreDraftState = false

    var body: some View {
        @Bindable var router = windowSession.router
        let store = container.chatStore
        let settings = container.settings
        let uploads = container.uploads
        let readAloud = container.readAloud

        let hasModalSheet = router.showSettings || router.showOnboarding || router.sources != nil

        Group {
            if horizontalSizeClass == .regular {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    SidebarView(isSplitSidebar: true) {
                        if isPortraitViewport {
                            columnVisibility = .detailOnly
                        }
                    }
                    .navigationSplitViewColumnWidth(min: 260, ideal: 296, max: 350)
                } detail: {
                    NavigationStack { ChatScreen(showsDrawerButton: false) }
                        .background(Color.chatBackground.ignoresSafeArea())
                }
                .navigationSplitViewStyle(.automatic)
                .onChange(of: router.drawerOpen, initial: true) { _, open in
                    // iPad has no drawer; a drawer-open request (e.g. `-previewOpenDrawer`) shows the sidebar column.
                    guard open else { return }
                    router.drawerOpen = false
                    columnVisibility = .all
                }
                .onChange(of: columnVisibility) { _, visibility in
                    let isDetailOnly = (visibility == .detailOnly)
                    if router.sidebarCollapsed != isDetailOnly {
                        router.sidebarCollapsed = isDetailOnly
                    }
                    if !isPortraitViewport {
                        landscapeSidebarPref = isDetailOnly ? "detailOnly" : "all"
                    }
                }
            } else {
                // iPhone: chat-app style push drawer (matches ChatGPT / DeepSeek habits).
                PushDrawerContainer(isOpen: $router.drawerOpen, disableGestures: hasModalSheet) {
                    SidebarView(isSplitSidebar: false) {
                        withAnimation(reduceMotion ? nil : DSMotion.spring) { router.drawerOpen = false }
                    }
                } content: {
                    NavigationStack { ChatScreen(showsDrawerButton: true) }
                        .background(Color.chatBackground.ignoresSafeArea())
                }
            }
        }
        .focusedSceneValue(\.activeWindowSession, windowSession)
        .background {
            SceneSessionReader(controller: windowSession)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.height > proxy.size.width
        } action: { portrait in
            if !didMeasureOrientation {
                didMeasureOrientation = true
                isPortraitViewport = portrait
                if portrait {
                    columnVisibility = .automatic
                } else if landscapeSidebarPref == "detailOnly" {
                    columnVisibility = .detailOnly
                } else if landscapeSidebarPref == "all" {
                    columnVisibility = .all
                }
            } else if isPortraitViewport != portrait {
                isPortraitViewport = portrait
                if portrait {
                    columnVisibility = .automatic
                } else {
                    columnVisibility = (landscapeSidebarPref == "detailOnly") ? .detailOnly : .all
                }
            }
        }
        .overlay {
            if !hasModalSheet {
                ToastOverlay()
                    .environment(\.windowSession, windowSession)
            }
        }
        .modifier(SessionDialogs())
        .environment(\.windowSession, windowSession)
        .background {
            ZStack {
                Color.clear
                    .sheet(isPresented: $router.showSettings) {
                        SettingsView()
                            .environment(\.appContainer, container)
                            .environment(\.windowSession, windowSession)
                            .environment(\.dynamicTypeSize, dynamicTypeSize)
                    }
                Color.clear
                    .sheet(item: $router.sources) { payload in
                        SourcesSheet(payload: payload)
                            .presentationDetents(payload.focused == nil ? [.medium, .large] : [.medium])
                            .presentationDragIndicator(.visible)
                            .environment(\.appContainer, container)
                            .environment(\.windowSession, windowSession)
                            .environment(\.dynamicTypeSize, dynamicTypeSize)
                    }
                Color.clear
                    .sheet(isPresented: $router.showOnboarding) {
                        OnboardingSheet()
                            .environment(\.appContainer, container)
                            .environment(\.windowSession, windowSession)
                            .environment(\.dynamicTypeSize, dynamicTypeSize)
                    }
            }
        }
        .task {
            // Start KaTeX's offscreen web view after launch settles so the first formula doesn't pay ~2 s.
            try? await Task.sleep(for: .seconds(2))
            MathSnapshotStore.shared.prewarm()
        }
        .onAppear {
            configureWindowCallbacks()
            restoreWindowDraftStateIfNeeded()
            container.windows.register(windowSession)
            container.windows.setSceneActive(windowSession, active: scenePhase == .active)
            if !didBootstrapWindow && !windowSession.hasExplicitSessionNavigation && windowSession.activeSessionId == nil {
                if let initialSessionId {
                    windowSession.activeSessionId = initialSessionId
                }
            }
        }
        .onDisappear {
            container.windows.unregister(windowSession)
        }
        .task {
            configureWindowCallbacks()
            restoreWindowDraftStateIfNeeded()
            container.windows.register(windowSession)
            container.windows.setSceneActive(windowSession, active: scenePhase == .active)
            windowSession.restoreScrollAnchors(from: storedScrollAnchors)
            await store.initialize()

            if !didBootstrapWindow {
                didBootstrapWindow = true
                initialLaunchEffects?.applyIfNeeded(to: windowSession)

                if let pending = container.windows.consumePendingLaunchRequest() {
                    applyLaunchRequest(pending)
                } else if !windowSession.hasExplicitSessionNavigation {
                    if let initialSessionId {
                        let target = (!storedSessionId.isEmpty && store.sessions.contains(where: { $0.id == storedSessionId }))
                            ? storedSessionId
                            : initialSessionId
                        windowSession.activeSessionId = target
                        store.retainWindowSession(target)
                        store.ensureLoaded(target)
                    } else if !ProcessInfo.processInfo.arguments.contains("-previewMode"),
                              !storedSessionId.isEmpty,
                              store.sessions.contains(where: { $0.id == storedSessionId }) {
                        windowSession.activeSessionId = storedSessionId
                        store.retainWindowSession(storedSessionId)
                        store.ensureLoaded(storedSessionId)
                        store.setLastActiveFallback(storedSessionId)
                    } else if container.windows.claimInitialFallbackSession() {
                        windowSession.activeSessionId = store.lastActiveSessionId
                        store.retainWindowSession(store.lastActiveSessionId)
                        if let activeId = store.lastActiveSessionId {
                            store.ensureLoaded(activeId)
                        }
                    } else {
                        windowSession.activeSessionId = nil
                    }
                }
            }

            presentOnboardingIfNeeded()
            if container.windows.isPreferred(windowSession) {
                importPendingShareHandoffsIfNeeded()
            }
            if container.windows.claimSpotlightSync(), let diskRepo = container.repository as? SessionRepository {
                Task.detached(priority: .utility) {
                    await diskRepo.syncSpotlightIfNeeded()
                }
            }
        }
        .onChange(of: windowSession.newChatDrafts) { _, _ in
            storedNewChatDraftState = windowSession.encodeNewChatDraftState()
        }
        .onChange(of: windowSession.activeSessionId) { oldId, newId in
            if oldId != newId {
                store.releaseWindowSession(oldId)
                store.retainWindowSession(newId)
            }
            if container.windows.isPreferred(windowSession) {
                store.setLastActiveFallback(newId)
            }
            if let newId {
                storedSessionId = newId
                store.ensureLoaded(newId)
                container.notifications.clearDeliveredNotifications(for: newId)
            } else {
                storedSessionId = ""
            }
        }
        .onChange(of: store.sessions.map(\.id)) { _, ids in
            if let current = windowSession.activeSessionId, !ids.contains(current) {
                windowSession.activeSessionId = nil
            }
        }
        .onChange(of: windowSession.scrollAnchors) { _, _ in
            storedScrollAnchors = windowSession.encodeScrollAnchors()
        }
        .onChange(of: router.showSettings) { _, open in
            if open { container.windows.markFocused(windowSession) }
        }
        .onChange(of: router.drawerOpen) { _, open in
            if open { container.windows.markFocused(windowSession) }
        }
        .onChange(of: router.deleteTarget) { _, target in
            if target != nil { container.windows.markFocused(windowSession) }
        }
        .onOpenURL { url in
            container.windows.markFocused(windowSession)
            handleDeepLink(url)
        }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            container.windows.markFocused(windowSession)
            handleSpotlightActivity(activity)
        }
        .onContinueUserActivity(WindowSessionController.openSessionActivityType) { activity in
            container.windows.markFocused(windowSession)
            if let sessionId = activity.userInfo?["sessionId"] as? String, !sessionId.isEmpty {
                openSessionInCurrentWindow(sessionId)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            container.windows.setSceneActive(windowSession, active: phase == .active)
            if phase == .active {
                if let currentId = windowSession.activeSessionId {
                    container.notifications.clearDeliveredNotifications(for: currentId)
                }
                presentOnboardingIfNeeded()
                if container.windows.isPreferred(windowSession) {
                    let notifications = container.notifications
                    Task { [weak windowSession] in
                        if await notifications.shouldShowPrimerOnForegroundReturn() {
                            windowSession?.router.showNotificationPrimer = true
                        }
                    }
                    importPendingShareHandoffsIfNeeded()
                }
                return
            }
            if phase == .background {
                container.notifications.noteBackgroundedDuringGeneration()
            }
            var bgTask: UIBackgroundTaskIdentifier = .invalid
            bgTask = UIApplication.shared.beginBackgroundTask(withName: "DeepSeekChat.FlushState") {
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                    bgTask = .invalid
                }
            }
            Task { @MainActor in
                container.drafts.flush()
                await store.flushAllForBackground()
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                    bgTask = .invalid
                }
            }
        }
        .onChange(of: uploads.quotaNotice) { _, notice in
            guard let notice, container.windows.isPreferred(windowSession) else { return }
            windowSession.toast.show(
                notice.text,
                style: .error,
                link: URL(string: "https://api-docs.deepseek.com/api/delete-file"),
                linkTitle: tr("uploadDeleteFiles")
            )
            uploads.quotaNotice = nil
        }
        .onChange(of: readAloud.error) { _, error in
            guard let error, container.windows.isPreferred(windowSession) else { return }
            windowSession.toast.show(error, style: .error)
            readAloud.error = nil
        }
        .tint(Color.brand)
        .preferredColorScheme(settings.theme.colorScheme)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: settings.theme)
        .environment(\.locale, settings.locale.foundationLocale)
        .onChange(of: router.sidebarSearchFocusRequest) { _, _ in
            if horizontalSizeClass == .regular {
                if columnVisibility == .detailOnly || (isPortraitViewport && columnVisibility == .automatic) {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                        columnVisibility = .all
                    }
                }
            } else if !router.drawerOpen {
                withAnimation(reduceMotion ? nil : DSMotion.spring) {
                    router.drawerOpen = true
                }
            }
        }
        .onChange(of: router.sidebarToggleRequest) { _, _ in
            if horizontalSizeClass == .regular {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
                }
            } else {
                withAnimation(reduceMotion ? nil : DSMotion.spring) {
                    router.drawerOpen.toggle()
                }
            }
        }
    }

    private func configureWindowCallbacks() {
        windowSession.bind(settings: container.settings)
        windowSession.openSessionAction = { sessionId in
            openSessionInCurrentWindow(sessionId)
        }
        windowSession.openNewChatAction = { prompt, thinking, search, startVoice in
            openNewChatInCurrentWindow(prompt: prompt, thinking: thinking, search: search, startVoice: startVoice)
        }
        windowSession.openSettingsAction = { page in
            windowSession.router.openSettings(page)
        }
    }

    private func applyLaunchRequest(_ request: WindowRegistry.PendingLaunchRequest) {
        switch request {
        case let .openSession(sessionId):
            openSessionInCurrentWindow(sessionId)
        case let .newChat(prompt, thinking, search, startVoice):
            openNewChatInCurrentWindow(prompt: prompt, thinking: thinking, search: search, startVoice: startVoice)
        case let .openSettings(page):
            windowSession.router.openSettings(page)
        }
    }

    private func restoreWindowDraftStateIfNeeded() {
        guard !didRestoreDraftState else { return }
        didRestoreDraftState = true
        if !storedNewChatDraftState.isEmpty {
            windowSession.restoreNewChatDraftState(from: storedNewChatDraftState)
        } else {
            storedNewChatDraftState = windowSession.encodeNewChatDraftState()
        }
    }

    private func presentOnboardingIfNeeded() {
        if container.windows.claimOnboardingIfNeeded(for: windowSession, settings: container.settings) {
            windowSession.router.showOnboarding = true
        }
    }

    private func openSessionInCurrentWindow(_ sessionId: String) {
        windowSession.hasExplicitSessionNavigation = true
        let store = container.chatStore
        let router = windowSession.router
        Task { @MainActor in
            await store.initialize()
            router.drawerOpen = false
            router.showSettings = false
            router.showOnboarding = false
            windowSession.activeSessionId = sessionId
            store.touch(sessionId)
            store.ensureLoaded(sessionId)
            store.setLastActiveFallback(sessionId)
        }
    }

    private func openNewChatInCurrentWindow(
        prompt: String?,
        thinking: Bool?,
        search: Bool?,
        startVoice: Bool
    ) {
        restoreWindowDraftStateIfNeeded()
        windowSession.hasExplicitSessionNavigation = true
        let store = container.chatStore
        let router = windowSession.router
        let settings = container.settings
        Task { @MainActor in
            await store.initialize()
            router.drawerOpen = false
            router.showSettings = false
            router.showOnboarding = false
            if let thinking { settings.thinking = thinking }
            if let search { settings.search = search }
            windowSession.activeSessionId = nil
            store.setLastActiveFallback(nil)
            let trimmedPrompt = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmedPrompt.isEmpty {
                let targetDraftKey = windowSession.prepareExternalEntryDraftKey(using: container.drafts)
                container.drafts.setText(trimmedPrompt, for: targetDraftKey)
                storedNewChatDraftState = windowSession.encodeNewChatDraftState()
                container.drafts.flush()
            } else if startVoice {
                _ = windowSession.prepareExternalEntryDraftKey(using: container.drafts)
                storedNewChatDraftState = windowSession.encodeNewChatDraftState()
            }
            if startVoice {
                router.requestVoiceInput()
            } else {
                router.focusComposer()
            }
        }
    }

    private func importPendingShareHandoffsIfNeeded() {
        guard !ProcessInfo.processInfo.arguments.contains("-previewMode") else { return }
        let pending = SharedHandoffStore().pendingIDs()
        guard !pending.isEmpty else { return }
        Task { @MainActor in
            await container.chatStore.initialize()
            for id in pending {
                importShareHandoff(id: id)
            }
        }
    }

    private func importShareHandoff(id: String) {
        restoreWindowDraftStateIfNeeded()
        guard container.windows.beginHandoffImport(id) else { return }
        defer { container.windows.endHandoffImport(id) }

        let handoffStore = SharedHandoffStore()
        guard let loaded = handoffStore.load(id: id) else { return }

        let composed = SharedHandoffStore.composePrompt(from: loaded.payload)
        var pendingFiles: [PendingFile] = []
        var readSkipped: [SharedHandoffSkippedAttachment] = []

        for entry in loaded.files {
            autoreleasepool {
                guard let data = try? Data(contentsOf: entry.fileURL) else {
                    readSkipped.append(SharedHandoffSkippedAttachment(
                        filename: entry.attachment.filename,
                        reason: .unreadable
                    ))
                    return
                }
                pendingFiles.append(PendingFile(
                    name: entry.attachment.filename,
                    data: data,
                    mimeType: entry.attachment.mimeType,
                    thumbnail: entry.attachment.isImage ? DraftStore.thumbnail(data) : nil
                ))
            }
        }

        let hasPayloadContent = !composed.isEmpty || !pendingFiles.isEmpty
        var addedCount = 0
        var validationRejected: [SharedHandoffSkippedAttachment] = []

        if hasPayloadContent {
            windowSession.hasExplicitSessionNavigation = true
            windowSession.router.drawerOpen = false
            windowSession.router.showSettings = false
            windowSession.router.showOnboarding = false
            windowSession.activeSessionId = nil
            container.chatStore.setLastActiveFallback(nil)

            let targetDraftKey = windowSession.prepareExternalEntryDraftKey(using: container.drafts)
            if !composed.isEmpty {
                container.drafts.setText(composed, for: targetDraftKey)
            }
            if !pendingFiles.isEmpty {
                let result = container.drafts.addFilesAllowingPartial(
                    pendingFiles,
                    to: targetDraftKey,
                    startUploads: container.settings.hasAPIKey
                )
                addedCount = result.addedCount
                validationRejected = result.rejected
            }
            storedNewChatDraftState = windowSession.encodeNewChatDraftState()

            // Confirm text & accepted attachment originals are durably persisted BEFORE deleting the shared package.
            let persisted = container.drafts.flush()
            guard persisted else {
                windowSession.toast.show(tr("shareImportPersistFailed"), style: .error)
                return
            }
            windowSession.router.focusComposer()
        }

        handoffStore.acknowledge(id: id)

        let allSkipped = loaded.payload.skippedAttachments + readSkipped + validationRejected
        if !allSkipped.isEmpty {
            let summary = SharedAttachmentPolicy.formatSkippedSummary(
                importedCount: addedCount,
                skipped: allSkipped,
                isChinese: container.settings.locale == .zhCN
            )
            if !summary.isEmpty {
                windowSession.toast.show(summary, style: addedCount > 0 ? .info : .error)
            }
        }
    }

    private func handleDeepLink(_ url: URL) {
        restoreWindowDraftStateIfNeeded()
        guard let link = DeepLink.parse(url) else { return }
        let store = container.chatStore
        let router = windowSession.router

        Task { @MainActor in
            await store.initialize()
            router.drawerOpen = false
            switch link {
            case let .newChat(prompt, thinking, search, startVoice):
                openNewChatInCurrentWindow(prompt: prompt, thinking: thinking, search: search, startVoice: startVoice)

            case let .openSession(id, messageId):
                windowSession.hasExplicitSessionNavigation = true
                router.showSettings = false
                router.showOnboarding = false
                windowSession.activeSessionId = id
                store.touch(id)
                store.ensureLoaded(id)
                store.setLastActiveFallback(id)
                if let messageId {
                    store.select(id, focusingMessage: messageId)
                    router.jumpToMessage(sessionId: id, messageId: messageId)
                }

            case .openSettings:
                router.openSettings()

            case let .share(handoffId):
                importShareHandoff(id: handoffId)
            }
        }
    }

    private func handleSpotlightActivity(_ activity: NSUserActivity) {
        #if canImport(CoreSpotlight)
        guard let sessionId = SystemSpotlightIndexer.sessionId(from: activity) else { return }
        openSessionInCurrentWindow(sessionId)
        #endif
    }
}

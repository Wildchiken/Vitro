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

    @State private var windowSession = WindowSessionController()
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var isPortraitViewport = false
    @State private var didMeasureOrientation = false
    @State private var didBootstrapWindow = false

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
                    SidebarView(isSplitSidebar: true)
                        .navigationSplitViewColumnWidth(min: 260, ideal: 296, max: 350)
                } detail: {
                    NavigationStack { ChatScreen(showsDrawerButton: false) }
                        .background(Color.chatBackground.ignoresSafeArea())
                }
                .navigationSplitViewStyle(.automatic)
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
                PushDrawerContainer(isOpen: $router.drawerOpen, disableGestures: hasModalSheet) {
                    SidebarView(isSplitSidebar: false) {
                        withAnimation(DSMotion.spring) { router.drawerOpen = false }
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
        .onAppear {
            configureWindowCallbacks()
            container.windows.register(windowSession)
            container.windows.setSceneActive(windowSession, active: scenePhase == .active)
            if !didBootstrapWindow && windowSession.activeSessionId == nil {
                if let initialSessionId {
                    windowSession.activeSessionId = initialSessionId
                } else if windowSession.windowNumber == 1, let previewActive = store.activeId {
                    windowSession.activeSessionId = previewActive
                }
            }
        }
        .onDisappear {
            container.windows.unregister(windowSession)
        }
        .task {
            configureWindowCallbacks()
            container.windows.register(windowSession)
            container.windows.setSceneActive(windowSession, active: scenePhase == .active)
            windowSession.restoreScrollAnchors(from: storedScrollAnchors)
            await store.initialize()

            if !didBootstrapWindow {
                didBootstrapWindow = true
                initialLaunchEffects?.applyIfNeeded(to: windowSession)

                if let pending = container.windows.consumePendingLaunchRequest() {
                    applyLaunchRequest(pending)
                } else if let initialSessionId {
                    let target = (!storedSessionId.isEmpty && store.sessions.contains(where: { $0.id == storedSessionId }))
                        ? storedSessionId
                        : initialSessionId
                    windowSession.activeSessionId = target
                    store.retainWindowSession(target)
                    store.ensureLoaded(target)
                } else if let previewActive = store.activeId, windowSession.windowNumber == 1 {
                    windowSession.activeSessionId = previewActive
                    store.retainWindowSession(previewActive)
                    store.ensureLoaded(previewActive)
                } else if !ProcessInfo.processInfo.arguments.contains("-previewMode"),
                          !storedSessionId.isEmpty,
                          store.sessions.contains(where: { $0.id == storedSessionId }) {
                    windowSession.activeSessionId = storedSessionId
                    store.retainWindowSession(storedSessionId)
                    store.ensureLoaded(storedSessionId)
                    store.setLastActiveFallback(storedSessionId)
                } else if windowSession.windowNumber == 1 {
                    windowSession.activeSessionId = store.activeId
                    store.retainWindowSession(store.activeId)
                    if let activeId = store.activeId {
                        store.ensureLoaded(activeId)
                    }
                } else {
                    windowSession.activeSessionId = nil
                }
            }

            if windowSession.windowNumber == 1 && !settings.hasAPIKey && !settings.hasSeenOnboarding {
                router.showOnboarding = true
            }
            if windowSession.windowNumber == 1, let diskRepo = container.repository as? SessionRepository {
                Task.detached(priority: .utility) {
                    await diskRepo.syncSpotlightIfNeeded()
                }
            }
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
                BackgroundGenerationManager.shared.clearDeliveredNotifications(for: newId)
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
                    BackgroundGenerationManager.shared.clearDeliveredNotifications(for: currentId)
                }
                if container.windows.isPreferred(windowSession) {
                    BackgroundGenerationManager.shared.handleForegroundReturn(for: windowSession)
                }
                return
            }
            if phase == .background {
                BackgroundGenerationManager.shared.noteBackgroundedDuringGeneration()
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

    private func openSessionInCurrentWindow(_ sessionId: String) {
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
            if let prompt, !prompt.isEmpty {
                container.drafts.setText(prompt, for: nil)
            }
            if startVoice {
                router.requestVoiceInput()
            } else {
                router.focusComposer()
            }
        }
    }

    private func handleDeepLink(_ url: URL) {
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
                router.showSettings = false
                router.showOnboarding = false
                guard let consumed = SharedHandoffStore().consume(id: handoffId) else { return }
                windowSession.activeSessionId = nil
                store.setLastActiveFallback(nil)
                let composed = SharedHandoffStore.composePrompt(from: consumed.payload)
                if !composed.isEmpty {
                    container.drafts.setText(composed, for: nil)
                }
                let pendingFiles = consumed.files.map { entry in
                    PendingFile(
                        name: entry.attachment.filename,
                        data: entry.data,
                        mimeType: entry.attachment.mimeType,
                        thumbnail: entry.attachment.isImage ? DraftStore.thumbnail(entry.data) : nil
                    )
                }
                if !pendingFiles.isEmpty,
                   let error = container.drafts.addFiles(pendingFiles, to: nil) {
                    windowSession.toast.show(error, style: .error)
                }
                router.focusComposer()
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

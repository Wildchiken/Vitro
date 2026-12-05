import SwiftUI
import UIKit

@main
struct DeepSeekChatApp: App {
    @State private var container: AppContainer
    private let previewDynamicTypeSize: DynamicTypeSize?
    private let initialLaunchEffects: InitialLaunchEffects?
#if DEBUG
    private let webSecurityPort: Int?
#endif

    init() {
        #if DEBUG
        let config = Self.parsePreviewArguments()
        if let config {
            self.webSecurityPort = config.webSecurityPort
            if config.remoteImageCheck {
                RemoteImageLoader.shared.resetDebugStats()
            }
            L10n.locale = config.locale
            let previewContainer = AppContainer.preview(
                hasAPIKey: config.hasAPIKey,
                activeSessionIndex: config.emptySessions ? nil : config.activeSessionIndex,
                locale: config.locale,
                theme: config.theme,
                emptySessions: config.emptySessions,
                showcase: config.showcase,
                remoteImageCheck: config.remoteImageCheck,
                mathBenchmark: config.mathBenchmark
            )
            if config.cleanComposer {
                previewContainer.settings.thinking = false
                previewContainer.settings.search = false
            }
            if config.forceThinking {
                previewContainer.settings.thinking = true
                if let activeId = previewContainer.chatStore.lastActiveSessionId {
                    previewContainer.chatStore.setSessionThinking(activeId, enabled: true)
                }
            }
            if config.openOnboarding {
                previewContainer.settings.hasSeenOnboarding = false
            }
            _container = State(initialValue: previewContainer)
            self.previewDynamicTypeSize = config.dynamicTypeSize
            self.initialLaunchEffects = InitialLaunchEffects(
                openDrawer: config.openDrawer,
                openSettings: config.openSettings,
                showErrorToast: config.showErrorToast,
                searchQuery: config.searchQuery,
                showNotificationPrimer: config.showNotificationPrimer
            )
            return
        }
        self.webSecurityPort = nil
        #endif
        DeepSeekAPI.purgeCachedResponsesFromEarlierVersions()
        _container = State(initialValue: AppContainer.shared)
        self.previewDynamicTypeSize = nil
        self.initialLaunchEffects = nil
    }

    var body: some Scene {
        WindowGroup(id: "chat") {
            Group {
#if DEBUG
                if let webSecurityPort {
                    WebSecurityAuditView(port: webSecurityPort)
                } else {
                    ThemeAwareRootView(
                        initialSessionId: nil,
                        theme: container.settings.theme,
                        previewDynamicTypeSize: previewDynamicTypeSize,
                        initialLaunchEffects: initialLaunchEffects
                    )
                    .environment(\.appContainer, container)
                }
#else
                ThemeAwareRootView(
                    initialSessionId: nil,
                    theme: container.settings.theme,
                    previewDynamicTypeSize: previewDynamicTypeSize,
                    initialLaunchEffects: initialLaunchEffects
                )
                .environment(\.appContainer, container)
#endif
            }
        }
        .commands {
            AppCommands(container: container)
        }

        WindowGroup(id: "chat-session", for: String.self) { $sessionId in
            ThemeAwareRootView(
                initialSessionId: sessionId,
                theme: container.settings.theme,
                previewDynamicTypeSize: previewDynamicTypeSize,
                initialLaunchEffects: nil
            )
            .environment(\.appContainer, container)
        }
        .commands {
            AppCommands(container: container)
        }
    }

    private struct ThemeAwareRootView: View {
        var initialSessionId: String?
        var theme: ThemePreference
        var previewDynamicTypeSize: DynamicTypeSize?
        var initialLaunchEffects: InitialLaunchEffects?

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Group {
                if let previewDynamicTypeSize {
                    RootView(initialSessionId: initialSessionId, initialLaunchEffects: initialLaunchEffects)
                        .environment(\.dynamicTypeSize, previewDynamicTypeSize)
                } else {
                    RootView(initialSessionId: initialSessionId, initialLaunchEffects: initialLaunchEffects)
                }
            }
            .preferredColorScheme(theme.colorScheme)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: theme)
        }
    }

    #if DEBUG
    private struct PreviewLaunchConfig {
        var locale: AppLocale = .zhCN
        var theme: ThemePreference = .system
        var hasAPIKey = true
        var activeSessionIndex: Int? = 0
        var openDrawer = false
        var openSettings = false
        var openOnboarding = false
        var showErrorToast = false
        var showNotificationPrimer = false
        var dynamicTypeSize: DynamicTypeSize?
        var searchQuery: String?
        var cleanComposer = false
        var emptySessions = false
        var forceThinking = false
        var showcase = false
        var remoteImageCheck = false
        var mathBenchmark = false
        var webSecurityPort: Int?
    }

    private static func parsePreviewArguments() -> PreviewLaunchConfig? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-previewMode") else { return nil }
        var config = PreviewLaunchConfig()
        if let idx = args.firstIndex(of: "-previewLocale"), idx + 1 < args.count {
            let value = args[idx + 1]
            config.locale = AppLocale(rawValue: value) ?? .zhCN
        }
        if let idx = args.firstIndex(of: "-previewTheme"), idx + 1 < args.count {
            switch args[idx + 1].lowercased() {
            case "light": config.theme = .light
            case "dark": config.theme = .dark
            default: config.theme = .system
            }
        }
        if args.contains("-previewNoKey") { config.hasAPIKey = false }
        if args.contains("-previewWelcome") { config.activeSessionIndex = nil }
        if args.contains("-previewOpenDrawer") { config.openDrawer = true }
        if args.contains("-previewOpenSettings") { config.openSettings = true }
        if args.contains("-previewOnboarding") {
            config.openOnboarding = true
            config.hasAPIKey = false
        }
        if args.contains("-previewToastError") { config.showErrorToast = true }
        if args.contains("-previewNotificationPrimer") { config.showNotificationPrimer = true }
        if let idx = args.firstIndex(of: "-previewContentSize"), idx + 1 < args.count {
            switch args[idx + 1].uppercased() {
            case "AX3": config.dynamicTypeSize = .accessibility3
            case "AX5": config.dynamicTypeSize = .accessibility5
            default: break
            }
        }
        if let idx = args.firstIndex(of: "-previewSearchQuery"), idx + 1 < args.count {
            config.searchQuery = args[idx + 1]
        }
        if args.contains("-previewCleanComposer") { config.cleanComposer = true }
        if args.contains("-previewEmptySessions") { config.emptySessions = true }
        if let idx = args.firstIndex(of: "-previewPasteboard"), idx + 1 < args.count {
            // UI tests: the test runner cannot reliably write the system pasteboard, so the app seeds it itself.
            // Deferred: rendering images with UIKit during App init breaks the accent color from the asset catalog.
            let fixture = args[idx + 1]
            DispatchQueue.main.async { PreviewFixtures.seedPasteboard(fixture) }
        }
        if args.contains("-previewThinking") { config.forceThinking = true }
        if args.contains("-previewShowcase") { config.showcase = true }
        if args.contains("-previewMathBenchmark") {
            config.mathBenchmark = true
            config.activeSessionIndex = 0
        }
        if args.contains("-previewRemoteImageCheck") {
            config.remoteImageCheck = true
            config.activeSessionIndex = 0
        }
        if let idx = args.firstIndex(of: "-previewWebSecurityPort"), idx + 1 < args.count,
           let port = Int(args[idx + 1]) {
            config.webSecurityPort = port
        }
        if let idx = args.firstIndex(of: "-previewSessionIndex"), idx + 1 < args.count,
           let parsedIndex = Int(args[idx + 1]) {
            config.activeSessionIndex = parsedIndex
        }
        if args.contains("-previewInterrupted") { config.activeSessionIndex = 4 }
        return config
    }
    #endif
}

/// One-shot launch presentation flags consumed strictly by the initial window so secondary windows stay untouched.
@MainActor
final class InitialLaunchEffects {
    var openDrawer: Bool
    var openSettings: Bool
    var showErrorToast: Bool
    var searchQuery: String?
    var showNotificationPrimer: Bool
    private var consumed = false

    init(
        openDrawer: Bool = false,
        openSettings: Bool = false,
        showErrorToast: Bool = false,
        searchQuery: String? = nil,
        showNotificationPrimer: Bool = false
    ) {
        self.openDrawer = openDrawer
        self.openSettings = openSettings
        self.showErrorToast = showErrorToast
        self.searchQuery = searchQuery
        self.showNotificationPrimer = showNotificationPrimer
    }

    func applyIfNeeded(to windowSession: WindowSessionController) {
        guard !consumed else { return }
        consumed = true
        if let searchQuery {
            windowSession.router.initialSidebarSearchQuery = searchQuery
        }
        // `openDrawer` is applied by RootView once launch has selected the initial chat (see `listRequested`).
        if openSettings {
            windowSession.router.openSettings()
        }
        if showNotificationPrimer {
            windowSession.router.showNotificationPrimer = true
        }
        if showErrorToast {
            windowSession.toast.show(
                tr("commonNetworkErrorToast"),
                style: .error,
                action: ToastAction(title: tr("retry")) {}
            )
        }
    }
}

private struct AppCommands: Commands {
    let container: AppContainer
    @FocusedValue(\.activeWindowSession) private var focusedWindow

    private var store: ChatStore { container.chatStore }
    private var settings: AppSettings { container.settings }
    private var targetWindow: WindowSessionController? { focusedWindow ?? container.windows.preferredWindow() }
    private var targetSessionId: String? { targetWindow?.activeSessionId }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(tr("newChat")) {
                guard !store.importingHistory, let win = targetWindow else { return }
                container.windows.markFocused(win)
                win.router.showChat()
                win.activeSessionId = nil
                win.router.focusComposer()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(store.importingHistory)
        }

        CommandGroup(replacing: .appSettings) {
            Button(tr("settings")) {
                guard let win = targetWindow else { return }
                container.windows.markFocused(win)
                win.router.openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu(tr("commandConversation")) {
            Button(tr("commandSearchSessions")) {
                guard let win = targetWindow else { return }
                container.windows.markFocused(win)
                win.router.focusSidebarSearch()
            }
            .keyboardShortcut("f", modifiers: .command)

            Divider()

            Button(tr("commandToggleThinking")) {
                if let sid = targetSessionId {
                    store.setSessionThinking(sid, enabled: !store.resolvedThinking(for: sid))
                } else {
                    settings.thinking.toggle()
                }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])

            Button(tr("commandToggleSearch")) {
                if let sid = targetSessionId {
                    store.setSessionSearch(sid, enabled: !store.resolvedSearch(for: sid))
                } else {
                    settings.search.toggle()
                }
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])

            Divider()

            Button(tr("commandStopGeneration")) {
                if let id = targetSessionId, store.isStreaming(id) {
                    store.stop(id)
                }
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!isActiveStreaming)

            Button(tr("commandCopyLastReply")) {
                if let text = lastAssistantReplyText, let win = targetWindow {
                    UIPasteboard.general.string = text
                    win.toast.show(tr("copied"), style: .success)
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(lastAssistantReplyText == nil)

            Divider()

            Button(tr("commandPreviousBranch")) {
                if let target = previousBranchTarget {
                    store.selectVersion(target.sessionId, messageId: target.messageId)
                }
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(previousBranchTarget == nil)

            Button(tr("commandNextBranch")) {
                if let target = nextBranchTarget {
                    store.selectVersion(target.sessionId, messageId: target.messageId)
                }
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(nextBranchTarget == nil)

            Divider()

            Button(tr("commandToggleSidebar")) {
                targetWindow?.router.requestToggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
        }
    }

    private var isActiveStreaming: Bool {
        guard let id = targetSessionId else { return false }
        return store.isStreaming(id)
    }

    private var lastAssistantReplyText: String? {
        guard let sid = targetSessionId else { return nil }
        let path = store.derivedView(for: sid)?.path
            ?? store.session(sid).map { Branches.visibleMessages($0) }
            ?? []
        for message in path.reversed() {
            if case .assistant(let msg) = message {
                let text = msg.replyText
                if !text.isEmpty { return text }
            }
        }
        return nil
    }

    private var previousBranchTarget: (sessionId: String, messageId: String)? {
        branchTarget { $0.previous }
    }

    private var nextBranchTarget: (sessionId: String, messageId: String)? {
        branchTarget { $0.next }
    }

    private func branchTarget(_ selector: (MessageVersions) -> String?) -> (sessionId: String, messageId: String)? {
        guard let sid = targetSessionId, !store.isStreaming(sid) else { return nil }
        let derived = store.derivedView(for: sid)
        let path = derived?.path ?? store.session(sid).map { Branches.visibleMessages($0) } ?? []
        let versions = derived?.versions ?? store.session(sid).map { Branches.versions($0) } ?? [:]
        for message in path.reversed() {
            if let info = versions[message.id], let target = selector(info) {
                return (sid, target)
            }
        }
        return nil
    }
}

import SwiftUI
import Observation

/// Composition root assembling shared domain services (sessions, settings, drafts, background generation)
/// while isolating UI presentation (`WindowSessionController.router` & `.toast`) per scene window.
@MainActor
@Observable
final class AppContainer {
    static let shared = AppContainer()

    let client: any DeepSeekClientProtocol
    let repository: any SessionPersisting
    let settings: AppSettings
    let uploads: UploadManager
    let drafts: DraftStore
    let readAloud: ReadAloudController
    let chatStore: ChatStore
    let windows: WindowRegistry
    let backgroundCoordinator: any BackgroundGenerationCoordinating
    /// Notification permission / primer / delivered-notification cleanup for views.
    let notifications: any GenerationNotificationControlling
    @ObservationIgnored let fallbackToast: any ToastPresenting

    init(
        client: (any DeepSeekClientProtocol)? = nil,
        repository: (any SessionPersisting)? = nil,
        settings: AppSettings? = nil,
        toast: (any ToastPresenting)? = nil,
        uploads: UploadManager? = nil,
        drafts: DraftStore? = nil,
        readAloud: ReadAloudController? = nil,
        backgroundCoordinator: (any BackgroundGenerationCoordinating)? = nil,
        notifications: (any GenerationNotificationControlling)? = nil
    ) {
        let resolvedClient = client ?? LiveDeepSeekClient()
        let defaultRepository: any SessionPersisting
        #if canImport(CoreSpotlight)
        defaultRepository = SessionRepository(spotlight: SystemSpotlightIndexer.shared)
        #else
        defaultRepository = SessionRepository.shared
        #endif
        let resolvedRepository: any SessionPersisting = repository ?? defaultRepository
        let resolvedSettings = settings ?? .shared
        let resolvedRegistry = WindowRegistry()
        let resolvedToast: any ToastPresenting = toast ?? WindowRoutingToastProxy(windows: resolvedRegistry)
        let resolvedUploads = uploads ?? .shared
        let resolvedDrafts = drafts ?? .shared
        let resolvedReadAloud = readAloud ?? .shared
        let resolvedBackgroundCoordinator: any BackgroundGenerationCoordinating =
            backgroundCoordinator ?? BackgroundGenerationManager.shared

        self.client = resolvedClient
        self.repository = resolvedRepository
        self.settings = resolvedSettings
        self.uploads = resolvedUploads
        self.drafts = resolvedDrafts
        self.readAloud = resolvedReadAloud
        self.windows = resolvedRegistry
        self.fallbackToast = resolvedToast
        self.backgroundCoordinator = resolvedBackgroundCoordinator
        // Injected coordinators (tests, previews) get a no-op notification controller unless one is supplied.
        self.notifications = notifications
            ?? (backgroundCoordinator == nil ? BackgroundGenerationManager.shared : NoopGenerationNotificationController())
        let store = ChatStore(
            client: resolvedClient,
            repository: resolvedRepository,
            settings: resolvedSettings,
            drafts: resolvedDrafts,
            uploads: resolvedUploads,
            readAloud: resolvedReadAloud,
            toast: resolvedToast,
            backgroundCoordinator: resolvedBackgroundCoordinator
        )
        self.chatStore = store

        if backgroundCoordinator == nil {
            BackgroundGenerationManager.shared.installDelegate()
            BackgroundGenerationManager.shared.onNotificationOpenSession = { [weak resolvedRegistry, weak store] sessionId in
                guard let resolvedRegistry, let store else { return }
                resolvedRegistry.routeNotificationOpenSession(sessionId, store: store)
            }
        }
    }
}

private struct AppContainerKey: EnvironmentKey {
    static var defaultValue: AppContainer {
        MainActor.assumeIsolated { .shared }
    }
}

extension EnvironmentValues {
    var appContainer: AppContainer {
        get { self[AppContainerKey.self] }
        set { self[AppContainerKey.self] = newValue }
    }
}

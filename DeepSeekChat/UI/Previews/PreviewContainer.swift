#if DEBUG
import Foundation
import SwiftUI
import WebKit

@MainActor
extension AppContainer {
    /// Creates an isolated, self-contained `AppContainer` pre-seeded with realistic rich fixtures.
    static func preview(
        hasAPIKey: Bool = true,
        activeSessionIndex: Int? = 0,
        locale: AppLocale = .zhCN,
        theme: ThemePreference = .system,
        emptySessions: Bool = false,
        showcase: Bool = false,
        remoteImageCheck: Bool = false,
        mathBenchmark: Bool = false
    ) -> AppContainer {
        L10n.locale = locale
        let suiteName = "io.github.wildchiken.vitro.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let keychain = InMemoryKeychainStore(hasAPIKey ? ["chat-demo:api-key": "sk-preview-deepseek-0123456789abcdef"] : [:])
        let settings = AppSettings(defaults: defaults, keychain: keychain)
        settings.locale = locale
        settings.theme = theme
        settings.thinking = false
        settings.search = false
        settings.hasSeenOnboarding = true
        if hasAPIKey && !showcase {
            settings.accountBalance = AccountBalance(isAvailable: true, balanceInfos: [
                BalanceInfo(currency: "CNY", totalBalance: "28.40", grantedBalance: "0.00", toppedUpBalance: "28.40")
            ])
        }

        let client = PreviewDeepSeekClient(includeBalance: !showcase)
        let sessions: [Session]
        if mathBenchmark {
            sessions = [PreviewFixtures.mathBenchmarkSession()]
        } else if remoteImageCheck {
            sessions = [PreviewFixtures.remoteImageCheckSession(locale: locale)]
        } else if emptySessions {
            sessions = []
        } else if showcase {
            sessions = PreviewFixtures.showcaseSessions(locale: locale)
        } else {
            sessions = PreviewFixtures.sampleSessions(locale: locale)
        }
        let repository = PreviewSessionRepository(sessions: sessions)
        let uploads = UploadManager(client: client, settings: settings)
        let drafts = DraftStore(uploads: uploads, persistence: nil)
        let readAloud = ReadAloudController(client: client, settings: settings)

        let container = AppContainer(
            client: client,
            repository: repository,
            settings: settings,
            uploads: uploads,
            drafts: drafts,
            readAloud: readAloud,
            backgroundCoordinator: NoopBackgroundGenerationCoordinator()
        )

        let activeId: String? = activeSessionIndex.flatMap { idx in
            sessions.indices.contains(idx) ? sessions[idx].id : nil
        }
        container.chatStore.seedForPreview(sessions: sessions, activeId: activeId)
        return container
    }
}

#endif

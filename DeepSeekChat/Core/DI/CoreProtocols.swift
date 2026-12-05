import Foundation

/// Platform-agnostic notice severity shared across Core and UI layers.
enum AppNoticeStyle: Sendable {
    case info
    case success
    case error
}

/// Interactive button displayed inside a transient toast (e.g. Undo soft delete).
struct ToastAction: Sendable {
    let id = UUID()
    let title: String
    let handler: @MainActor @Sendable () -> Void
}

/// Abstracts transient toast presentation so Core stores do not depend on SwiftUI views.
@MainActor
protocol ToastPresenting: AnyObject {
    func show(_ text: String, style: AppNoticeStyle, link: URL?, linkTitle: String?, action: ToastAction?)
    /// How long a toast with a button stays up. What the button can undo has to last as long.
    var actionLifetime: Duration { get }
    /// Takes down the toast carrying this action, if it is still shown or waiting.
    func retract(actionID: UUID)
}

extension ToastPresenting {
    var actionLifetime: Duration { .seconds(8) }
    func retract(actionID: UUID) {}

    func show(
        _ text: String,
        style: AppNoticeStyle = .info,
        link: URL? = nil,
        linkTitle: String? = nil,
        action: ToastAction? = nil
    ) {
        show(text, style: style, link: link, linkTitle: linkTitle, action: action)
    }
}

/// Abstracts read-aloud lifecycle control for `ChatStore` and `VoiceInputController`.
@MainActor
protocol ReadAloudControlling: AnyObject {
    func stop()
}

/// Abstracts attachment upload orchestration for `DraftStore` and `ChatStore`.
@MainActor
protocol FileUploading: AnyObject {
    func serverId(for id: String) -> String?
    @discardableResult
    func upload(id: String, data: Data, name: String, isImage: Bool, mimeType: String) async throws -> String
    func cancel(_ id: String)
    func cancelAll()
}

/// UI-free prepared draft payload passed from `DraftPreparing` to `ChatStore`.
struct PreparedDraft: Sendable {
    var text: String
    var files: [(attachment: FileAttachment, data: Data)]
}

/// Abstracts per-session draft preparation & cleanup without requiring `UIKit` (`UIImage`) in `ChatStore`.
@MainActor
protocol DraftPreparing: AnyObject {
    func prepareDraft(_ sessionId: String?) -> PreparedDraft?
    func clearSent(_ sessionId: String?)
    func clear(_ sessionId: String?)
    func clearAll()
}

/// Async repository boundary for session index, message trees, and attachment originals.
protocol SessionPersisting: Sendable {
    func loadSummaries() async throws -> [SessionSummary]
    func loadSession(_ id: String) async throws -> Session?
    func save(_ session: Session, files: [StoredFile]) async throws
    func rename(_ id: String, title: String) async throws
    func setPinned(_ id: String, pinned: Bool) async throws
    func delete(_ id: String) async throws
    func loadFile(_ id: String) async -> Data?
    nonisolated func loadFileSync(_ id: String) -> Data?
    func loadAllSessions() async throws -> [Session]
    func replaceAll(sessions: [Session], files: [StoredFile]) async throws -> [SessionSummary]
    func searchSessions(query: String) async throws -> [SessionSearchHit]
}

/// Abstracts CoreSpotlight session indexing so Core persistence compiles and runs cleanly on macOS tests.
protocol SpotlightIndexing: Sendable {
    func index(_ session: Session) async
    func updateTitle(sessionId: String, title: String) async
    func remove(sessionId: String) async
    func reindexAll(_ sessions: [Session]) async
}

struct NoopSpotlightIndexer: SpotlightIndexing {
    init() {}
    func index(_ session: Session) async {}
    func updateTitle(sessionId: String, title: String) async {}
    func remove(sessionId: String) async {}
    func reindexAll(_ sessions: [Session]) async {}
}

/// Abstracts background execution extension & local user notifications so Core streaming stays UIKit-free.
@MainActor
protocol BackgroundGenerationCoordinating: AnyObject {
    var isApplicationActive: Bool { get }
    func beginGeneration(sessionId: String, onExpire: @escaping @MainActor () -> Void)
    func endGeneration(sessionId: String)
    func notifyGenerationCompleted(sessionId: String, sessionTitle: String, preview: String)
    func notifyGenerationInterrupted(sessionId: String, sessionTitle: String)
}

@MainActor
final class NoopBackgroundGenerationCoordinator: BackgroundGenerationCoordinating {
    var isApplicationActive: Bool { true }
    init() {}
    func beginGeneration(sessionId: String, onExpire: @escaping @MainActor () -> Void) {}
    func endGeneration(sessionId: String) {}
    func notifyGenerationCompleted(sessionId: String, sessionTitle: String, preview: String) {}
    func notifyGenerationInterrupted(sessionId: String, sessionTitle: String) {}
}

/// Notification permission states the UI cares about (mirrors `UNAuthorizationStatus` without importing it into Core).
enum GenerationNotificationAuthorization: Sendable {
    case notDetermined, denied, authorized, provisional
}

/// UI-facing side of background generation: notification permission, delivered-notification cleanup
/// and the "left during generation" primer. Injected through `AppContainer.notifications`.
@MainActor
protocol GenerationNotificationControlling: AnyObject {
    func clearDeliveredNotifications(for sessionId: String)
    func noteBackgroundedDuringGeneration()
    /// Returns true when the in-app notification primer should be shown for this foreground return.
    func shouldShowPrimerOnForegroundReturn() async -> Bool
    @discardableResult
    func requestProminentAuthorization() async -> GenerationNotificationAuthorization
    func currentAuthorizationStatus() async -> GenerationNotificationAuthorization
}

@MainActor
final class NoopGenerationNotificationController: GenerationNotificationControlling {
    init() {}
    func clearDeliveredNotifications(for sessionId: String) {}
    func noteBackgroundedDuringGeneration() {}
    func shouldShowPrimerOnForegroundReturn() async -> Bool { false }
    func requestProminentAuthorization() async -> GenerationNotificationAuthorization { .authorized }
    func currentAuthorizationStatus() async -> GenerationNotificationAuthorization { .authorized }
}

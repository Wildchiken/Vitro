import Foundation
import Observation
import SwiftUI
import UIKit

/// Per-window navigation, presentation, toast, reading-position, and new-chat draft controller so every
/// iPadOS / iOS scene manages its own active chat, unsent new-chat drafts, and UI overlays without leaking across windows.
@MainActor
@Observable
final class WindowSessionController {
    static let openSessionActivityType = "\(Bundle.main.bundleIdentifier ?? "io.github.wildchiken.vitro").openSession"

    let id = UUID()
    let router: AppRouter
    let toast: ToastCenter

    var activeSessionId: String?
    var scrollAnchors: [String: String] = [:]
    var isSceneActive: Bool = false
    var lastFocusedAt: Date = Date()
    var newChatDrafts: NewChatDraftStack

    /// Set once an explicit navigation (notification tap, deep link, shortcut, share, user tap) has
    /// targeted this window so initial bootstrap fallback restoration never overwrites it.
    @ObservationIgnored var hasExplicitSessionNavigation: Bool = false
    @ObservationIgnored weak var sceneSession: UISceneSession?
    @ObservationIgnored var openSessionAction: ((String) -> Void)?
    @ObservationIgnored var openNewChatAction: ((_ prompt: String?, _ thinking: Bool?, _ search: Bool?, _ startVoice: Bool) -> Void)?
    @ObservationIgnored var openSettingsAction: ((AppRouter.SettingsPage) -> Void)?

    init(activeSessionId: String? = nil, windowDraftId: String = UUID().uuidString) {
        self.activeSessionId = activeSessionId
        self.newChatDrafts = NewChatDraftStack(windowDraftId: windowDraftId)
        let windowToast = ToastCenter()
        self.toast = windowToast
        self.router = AppRouter(toast: windowToast)
    }


    func draftKey(for sessionId: String?) -> String {
        sessionId ?? newChatDrafts.activeKey
    }

    func bind(settings: AppSettings) {
        router.bind(settings: settings)
    }

    func encodeScrollAnchors() -> String {
        guard !scrollAnchors.isEmpty,
              let data = try? JSONEncoder().encode(scrollAnchors) else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    func restoreScrollAnchors(from raw: String) {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        for (sessionId, messageId) in decoded where scrollAnchors[sessionId] == nil {
            scrollAnchors[sessionId] = messageId
        }
    }

    func encodeNewChatDraftState() -> String {
        newChatDrafts.encoded()
    }

    func restoreNewChatDraftState(from raw: String) {
        guard let decoded = NewChatDraftStack.decoded(from: raw) else { return }
        newChatDrafts = decoded
    }

    /// Returns a draft key suitable for an incoming external entry (deep link, Shortcut, Share):
    /// reuses the active new-chat slot if empty; otherwise preserves the existing draft and opens a fresh slot.
    @discardableResult
    func prepareExternalEntryDraftKey(using drafts: DraftStore) -> String {
        let currentHasContent = drafts.hasContent(for: newChatDrafts.activeKey)
        return newChatDrafts.prepareForExternalEntry(currentHasContent: currentHasContent)
    }

    func preservedNewChatDraftKeys(using drafts: DraftStore) -> [String] {
        newChatDrafts.nonEmptyPreservedKeys { drafts.hasContent(for: $0) }
    }

    @discardableResult
    func switchToPreservedNewChatDraft(at index: Int? = nil, using drafts: DraftStore) -> String? {
        let currentHasContent = drafts.hasContent(for: newChatDrafts.activeKey)
        return newChatDrafts.restorePreservedDraft(
            at: index,
            currentHasContent: currentHasContent,
            hasContent: { drafts.hasContent(for: $0) }
        )
    }

    func handleNewChatDraftSent(using drafts: DraftStore) {
        newChatDrafts.handleActiveDraftSent { drafts.hasContent(for: $0) }
    }
}

private struct WindowSessionControllerKey: EnvironmentKey {
    static var defaultValue: WindowSessionController {
        MainActor.assumeIsolated { WindowSessionController() }
    }
}

extension EnvironmentValues {
    var windowSession: WindowSessionController {
        get { self[WindowSessionControllerKey.self] }
        set { self[WindowSessionControllerKey.self] = newValue }
    }
}

private struct ActiveWindowSessionKey: FocusedValueKey {
    typealias Value = WindowSessionController
}

extension FocusedValues {
    var activeWindowSession: WindowSessionController? {
        get { self[ActiveWindowSessionKey.self] }
        set { self[ActiveWindowSessionKey.self] = newValue }
    }
}

/// Captures the hosting `UIWindowScene.session` for single-window notification / Intent activation.
struct SceneSessionReader: UIViewRepresentable {
    var controller: WindowSessionController

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.controller = controller
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.controller = controller
        uiView.syncSession()
    }

    final class ProbeView: UIView {
        weak var controller: WindowSessionController?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isHidden = true
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncSession()
        }

        func syncSession() {
            if let session = window?.windowScene?.session {
                controller?.sceneSession = session
            }
        }
    }
}

/// Shared registry of live scene controllers used strictly for choosing the single target window
/// when an external entry point (local notification tap, App Intent, Spotlight, Share, onboarding, fallback error) fires.
@MainActor
final class WindowRegistry {
    enum PendingLaunchRequest {
        case openSession(String)
        case newChat(prompt: String?, thinking: Bool?, search: Bool?, startVoice: Bool)
        case openSettings(AppRouter.SettingsPage)
    }

    private struct Entry {
        weak var window: WindowSessionController?
    }

    private var entries: [Entry] = []
    private var pendingLaunchRequest: PendingLaunchRequest?
    private var onboardingPolicy = OnboardingPresentationPolicy()
    private var didClaimInitialFallbackSession = false
    private var didClaimSpotlightSync = false
    private var inFlightHandoffIds: Set<String> = []

    private func liveWindows() -> [WindowSessionController] {
        entries.removeAll { $0.window == nil }
        return entries.compactMap(\.window)
    }

    func register(_ window: WindowSessionController) {
        let existing = liveWindows()
        if existing.contains(where: { $0.id == window.id }) { return }
        window.lastFocusedAt = Date()
        entries.append(Entry(window: window))
    }

    func unregister(_ window: WindowSessionController) {
        entries.removeAll { $0.window == nil || $0.window?.id == window.id }
    }

    func markFocused(_ window: WindowSessionController) {
        window.lastFocusedAt = Date()
    }

    func setSceneActive(_ window: WindowSessionController, active: Bool) {
        window.isSceneActive = active
        if active {
            window.lastFocusedAt = Date()
        }
    }

    func snapshots() -> [WindowSnapshot] {
        liveWindows().map {
            WindowSnapshot(
                windowId: $0.id,
                activeSessionId: $0.activeSessionId,
                isActive: $0.isSceneActive,
                lastFocusedAt: $0.lastFocusedAt
            )
        }
    }

    func preferredWindow() -> WindowSessionController? {
        guard let targetId = WindowRoutingPolicy.preferredWindowId(among: snapshots()) else {
            return nil
        }
        return liveWindows().first { $0.id == targetId }
    }

    func isPreferred(_ window: WindowSessionController) -> Bool {
        preferredWindow()?.id == window.id
    }

    func consumePendingLaunchRequest() -> PendingLaunchRequest? {
        defer { pendingLaunchRequest = nil }
        return pendingLaunchRequest
    }

    /// Claims first-run onboarding strictly once across the app for the currently active foreground window.
    func claimOnboardingIfNeeded(for window: WindowSessionController, settings: AppSettings) -> Bool {
        if liveWindows().contains(where: { $0.router.showOnboarding }) {
            return false
        }
        return onboardingPolicy.claimWindowIfNeeded(
            candidateId: window.id,
            windows: snapshots(),
            hasAPIKey: settings.hasAPIKey,
            hasSeenOnboarding: settings.hasSeenOnboarding
        )
    }

    /// One-shot claim so only the first bootstrapping window without explicit/restored session state
    /// inherits the fallback last-active session, without privileging a hardcoded window number.
    func claimInitialFallbackSession() -> Bool {
        guard !didClaimInitialFallbackSession else { return false }
        didClaimInitialFallbackSession = true
        return true
    }

    /// One-shot claim for background CoreSpotlight synchronization.
    func claimSpotlightSync() -> Bool {
        guard !didClaimSpotlightSync else { return false }
        didClaimSpotlightSync = true
        return true
    }

    func beginHandoffImport(_ id: String) -> Bool {
        inFlightHandoffIds.insert(id).inserted
    }

    func endHandoffImport(_ id: String) {
        inFlightHandoffIds.remove(id)
    }

    /// Routes a notification tap to at most ONE window:
    /// prefers a window already showing `sessionId`, otherwise the foreground/most-recent window.
    func routeNotificationOpenSession(_ sessionId: String, store: ChatStore) {
        guard let targetId = WindowRoutingPolicy.targetWindowId(forNotificationSession: sessionId, among: snapshots()),
              let target = liveWindows().first(where: { $0.id == targetId }) else {
            pendingLaunchRequest = .openSession(sessionId)
            return
        }
        target.hasExplicitSessionNavigation = true
        markFocused(target)
        if let action = target.openSessionAction {
            action(sessionId)
        } else {
            target.router.showChat()
            target.router.showSettings = false
            target.router.showOnboarding = false
            target.activeSessionId = sessionId
            store.ensureLoaded(sessionId)
        }
        activateScene(for: target)
    }

    /// Routes a new-chat / voice-ask request (from AppIntents, Control Center, or Shortcuts) to the single foreground window.
    func routeNewChat(
        prompt: String?,
        thinking: Bool?,
        search: Bool?,
        startVoice: Bool,
        container: AppContainer
    ) {
        guard let target = preferredWindow() else {
            pendingLaunchRequest = .newChat(prompt: prompt, thinking: thinking, search: search, startVoice: startVoice)
            return
        }
        target.hasExplicitSessionNavigation = true
        markFocused(target)
        if let action = target.openNewChatAction {
            action(prompt, thinking, search, startVoice)
        } else {
            if let thinking { container.settings.thinking = thinking }
            if let search { container.settings.search = search }
            target.router.showSettings = false
            target.router.showOnboarding = false
            target.router.showChat()
            target.activeSessionId = nil
            if let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                let targetKey = target.prepareExternalEntryDraftKey(using: container.drafts)
                container.drafts.setText(trimmed, for: targetKey)
            }
            if startVoice {
                target.router.requestVoiceInput()
            } else {
                target.router.focusComposer()
            }
        }
        activateScene(for: target)
    }

    private func activateScene(for window: WindowSessionController) {
        guard let sceneSession = window.sceneSession,
              UIApplication.shared.connectedScenes.count > 1 || !window.isSceneActive else {
            return
        }
        UIApplication.shared.requestSceneSessionActivation(
            sceneSession,
            userActivity: nil,
            options: nil,
            errorHandler: nil
        )
    }
}

/// Forwards Core fallback notices (save errors, unattributed delete errors) strictly to the
/// single currently focused/preferred window rather than broadcasting to every open window.
@MainActor
final class WindowRoutingToastProxy: ToastPresenting {
    weak var windows: WindowRegistry?

    init(windows: WindowRegistry) {
        self.windows = windows
    }

    func show(
        _ text: String,
        style: AppNoticeStyle,
        link: URL?,
        linkTitle: String?,
        action: ToastAction?
    ) {
        windows?.preferredWindow()?.toast.show(text, style: style, link: link, linkTitle: linkTitle, action: action)
    }

    var actionLifetime: Duration { windows?.preferredWindow()?.toast.actionLifetime ?? .seconds(8) }

    func retract(actionID: UUID) {
        windows?.preferredWindow()?.toast.retract(actionID: actionID)
    }
}

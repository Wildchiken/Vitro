import Foundation
import Observation
import SwiftUI
import UIKit

/// Per-window navigation, presentation, toast, and reading-position controller so every
/// iPadOS / iOS scene manages its own active chat and UI overlays without leaking across windows.
@MainActor
@Observable
final class WindowSessionController {
    static let openSessionActivityType = "\(Bundle.main.bundleIdentifier ?? "org.vitrochat.app").openSession"

    let id = UUID()
    var windowNumber: Int = 1
    let router: AppRouter
    let toast: ToastCenter

    var activeSessionId: String?
    var scrollAnchors: [String: String] = [:]
    var isSceneActive: Bool = false
    var lastFocusedAt: Date = Date()

    @ObservationIgnored weak var sceneSession: UISceneSession?
    @ObservationIgnored var openSessionAction: ((String) -> Void)?
    @ObservationIgnored var openNewChatAction: ((_ prompt: String?, _ thinking: Bool?, _ search: Bool?, _ startVoice: Bool) -> Void)?
    @ObservationIgnored var openSettingsAction: ((AppRouter.SettingsPage) -> Void)?

    init(activeSessionId: String? = nil) {
        self.activeSessionId = activeSessionId
        let windowToast = ToastCenter()
        self.toast = windowToast
        self.router = AppRouter(toast: windowToast)
    }

    func bind(settings: AppSettings) {
        router.configure(settings: settings, toast: toast)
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
/// when an external entry point (local notification tap, App Intent, Spotlight, fallback error) fires.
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
    private var nextWindowNumber = 1
    private var pendingLaunchRequest: PendingLaunchRequest?

    private func liveWindows() -> [WindowSessionController] {
        entries.removeAll { $0.window == nil }
        return entries.compactMap(\.window)
    }

    func register(_ window: WindowSessionController) {
        let existing = liveWindows()
        if existing.contains(where: { $0.id == window.id }) { return }
        window.windowNumber = nextWindowNumber
        nextWindowNumber += 1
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

    /// Routes a notification tap to at most ONE window:
    /// prefers a window already showing `sessionId`, otherwise the foreground/most-recent window.
    func routeNotificationOpenSession(_ sessionId: String, store: ChatStore) {
        guard let targetId = WindowRoutingPolicy.targetWindowId(forNotificationSession: sessionId, among: snapshots()),
              let target = liveWindows().first(where: { $0.id == targetId }) else {
            pendingLaunchRequest = .openSession(sessionId)
            return
        }
        markFocused(target)
        if let action = target.openSessionAction {
            action(sessionId)
        } else {
            target.router.drawerOpen = false
            target.router.showSettings = false
            target.router.showOnboarding = false
            target.activeSessionId = sessionId
            store.ensureLoaded(sessionId)
        }
        activateScene(for: target)
    }

    /// Routes a new-chat / voice-ask request (from AppIntents or Shortcuts) to the single foreground window.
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
        markFocused(target)
        if let action = target.openNewChatAction {
            action(prompt, thinking, search, startVoice)
        } else {
            if let thinking { container.settings.thinking = thinking }
            if let search { container.settings.search = search }
            target.router.showSettings = false
            target.router.showOnboarding = false
            target.router.drawerOpen = false
            target.activeSessionId = nil
            if let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                container.drafts.setText(trimmed, for: nil)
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
}

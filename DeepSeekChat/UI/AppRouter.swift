import SwiftUI
import Observation

/// Per-window UI presentation state so each iPadOS / iOS scene manages its own
/// sheets, dialogs, drawers, search focus, and scroll requests independently.
@MainActor
@Observable
final class AppRouter {
    enum SettingsPage: Hashable {
        case root
        case general
        case modelAndChat
        case accountAndAPI
        case dataAndPrivacy
        case about
    }

    var showSettings = false
    var showOnboarding = false
    var showNotificationPrimer = false
    var composerFocusRequest = 0
    var voiceInputRequest = 0
    var sidebarSearchFocusRequest = 0
    var sidebarToggleRequest = 0
    var settingsPage: SettingsPage = .root
    /// Compact layout drawer.
    var drawerOpen = false
    /// Regular width sidebar collapsed state.
    var sidebarCollapsed = false
    /// Deferred message scroll + highlight target triggered by full-text search jumps.
    var pendingScrollTarget: MessageScrollTarget?
    /// Initial search text seeded under DEBUG launch arguments for UI verification.
    var initialSidebarSearchQuery: String?
    /// Search results / citation sheet.
    var sources: SourcesPayload?
    /// Rename dialog target.
    var renameTarget: SessionSummary?
    /// Delete confirmation target.
    var deleteTarget: SessionSummary?
    /// Global Y coordinate at the bottom of the navigation bar / top chrome inside `ChatScreen`.
    var topChromeBottomY: CGFloat = 0
    /// Measured height of the bottom composer dock inside `ChatScreen` (0 on centered welcome).
    var bottomDockHeight: CGFloat = 0

    @ObservationIgnored private var settingsProvider: (() -> any SettingsProviding)?
    @ObservationIgnored private var toastProvider: (() -> any ToastPresenting)?

    init(
        settings: (any SettingsProviding)? = nil,
        toast: (any ToastPresenting)? = nil
    ) {
        self.settingsProvider = settings.map { s in { s } }
        self.toastProvider = toast.map { t in { t } }
    }

    func configure(settings: any SettingsProviding, toast: any ToastPresenting) {
        self.settingsProvider = { settings }
        self.toastProvider = { toast }
    }

    private var settings: any SettingsProviding { settingsProvider?() ?? AppSettings.shared }
    private var toast: any ToastPresenting { toastProvider?() ?? ToastCenter.shared }

    func openSettings(_ page: SettingsPage = .root) {
        settingsPage = page
        drawerOpen = false
        showSettings = true
    }

    func focusComposer() {
        composerFocusRequest += 1
    }

    func requestVoiceInput() {
        voiceInputRequest += 1
    }

    func focusSidebarSearch() {
        sidebarSearchFocusRequest += 1
    }

    func requestToggleSidebar() {
        sidebarToggleRequest += 1
    }

    func jumpToMessage(sessionId: String, messageId: String) {
        pendingScrollTarget = MessageScrollTarget(sessionId: sessionId, messageId: messageId)
    }

    /// Opens account settings when no API key is configured. Returns whether a key exists.
    func ensureAPIKey() -> Bool {
        if settings.hasAPIKey { return true }
        toast.show(tr("apiKeyMissing"), style: .info, link: nil, linkTitle: nil)
        openSettings(.accountAndAPI)
        return false
    }
}

struct MessageScrollTarget: Equatable, Sendable {
    let id = UUID()
    let sessionId: String
    let messageId: String
}

struct SourcesPayload: Identifiable {
    let id = UUID()
    var title: String
    var sources: [Source]
    /// When set, the sheet highlights this source (citation tap).
    var focused: Source?
}

/// Session list grouping: Today / Yesterday / 7 days / 30 days / by month (port of `sessionGroups.ts`).
enum SessionGroups {
    struct Group: Identifiable {
        var id: String
        var label: String
        var sessions: [SessionSummary]
    }

    @MainActor
    static func group(_ sessions: [SessionSummary], now: Date = Date()) -> [Group] {
        let pinned = sessions.filter(\.pinned)
        let regular = sessions.filter { !$0.pinned }
        var groups: [Group] = []
        if !pinned.isEmpty {
            groups.append(Group(id: "pinned", label: tr("pinnedSessions"), sessions: pinned))
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        for session in regular {
            let day = calendar.startOfDay(for: session.updatedAt)
            let diff = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            let key: String? = switch diff {
            case ...0: "sessionHistoryTimelineLabelToday"
            case 1: "sessionHistoryTimelineLabelYesterday"
            case 2..<7: "sessionHistoryTimelineLabel7days"
            case 7..<30: "sessionHistoryTimelineLabel30days"
            default: nil
            }
            let comps = calendar.dateComponents([.year, .month], from: session.updatedAt)
            let groupKey = key ?? String(format: "%04d-%02d", comps.year ?? 0, comps.month ?? 0)
            if groups.last?.id == groupKey {
                groups[groups.count - 1].sessions.append(session)
            } else {
                groups.append(Group(id: groupKey, label: key.map { tr($0) } ?? groupKey, sessions: [session]))
            }
        }
        return groups
    }
}

import Foundation

/// Lightweight snapshot of a live scene window used by `WindowRoutingPolicy`
/// so Core routing decisions stay UIKit-free and unit-testable on macOS.
struct WindowSnapshot: Equatable, Sendable {
    var windowId: UUID
    var activeSessionId: String?
    var isActive: Bool
    var lastFocusedAt: Date
}

/// Deterministic single-window routing rules for notifications, deep links, shortcuts, and Spotlight.
enum WindowRoutingPolicy {
    /// Picks at most ONE target window when opening a session from a notification tap:
    /// 1. A window already displaying `sessionId` (preferring an active/most recently focused one);
    /// 2. Otherwise the currently active window;
    /// 3. Otherwise the most recently focused window.
    static func targetWindowId(forNotificationSession sessionId: String, among windows: [WindowSnapshot]) -> UUID? {
        guard !windows.isEmpty else { return nil }
        let matching = windows.filter { $0.activeSessionId == sessionId }
        if let bestMatch = sortByPriority(matching).first {
            return bestMatch.windowId
        }
        return preferredWindowId(among: windows)
    }

    /// Picks the single foreground/most-recently-focused window for shortcuts, deep links, or fallback notices.
    static func preferredWindowId(among windows: [WindowSnapshot]) -> UUID? {
        sortByPriority(windows).first?.windowId
    }

    private static func sortByPriority(_ windows: [WindowSnapshot]) -> [WindowSnapshot] {
        windows.sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive {
                return lhs.isActive && !rhs.isActive
            }
            if lhs.lastFocusedAt != rhs.lastFocusedAt {
                return lhs.lastFocusedAt > rhs.lastFocusedAt
            }
            return lhs.windowId.uuidString < rhs.windowId.uuidString
        }
    }
}

/// Decides when to show the soft in-app notification explanation instead of prompting on the first message.
struct NotificationPrimerPolicy: Equatable, Sendable {
    var leftDuringGeneration = false
    var didShowPrimer = false

    mutating func markLeftDuringGeneration(hasActiveGeneration: Bool) {
        if hasActiveGeneration {
            leftDuringGeneration = true
        }
    }

    mutating func evaluateForegroundReturn(needsPermissionUpgrade: Bool) -> Bool {
        guard leftDuringGeneration else { return false }
        leftDuringGeneration = false
        guard !didShowPrimer, needsPermissionUpgrade else { return false }
        didShowPrimer = true
        return true
    }
}

/// Ensures first-run onboarding is presented strictly once across the entire app
/// in whichever foreground window is currently active/preferred (never privileged to window #1).
struct OnboardingPresentationPolicy: Equatable, Sendable {
    private(set) var presentedWindowId: UUID?

    mutating func claimWindowIfNeeded(
        candidateId: UUID,
        windows: [WindowSnapshot],
        hasAPIKey: Bool,
        hasSeenOnboarding: Bool
    ) -> Bool {
        guard !hasAPIKey, !hasSeenOnboarding, presentedWindowId == nil else {
            return false
        }
        guard WindowRoutingPolicy.preferredWindowId(among: windows) == candidateId else {
            return false
        }
        if windows.count > 1,
           let candidate = windows.first(where: { $0.windowId == candidateId }),
           !candidate.isActive,
           windows.contains(where: \.isActive) {
            return false
        }
        presentedWindowId = candidateId
        return true
    }

    mutating func markDismissed(windowId: UUID) {
        if presentedWindowId == windowId {
            // Keep onboarding suppressed after dismissal; `hasSeenOnboarding` persists across launches.
        }
    }
}

/// Per-window new-chat draft slot coordinator persisted per scene via `@SceneStorage`.
/// - Each window owns its own `baseKey` (`new:<windowId>`) so two windows on New Chat never share
///   unsent input and sending in one window clears only that window's draft.
/// - External entries (deep links, Shortcuts, Share Extension) never overwrite or concatenate onto
///   an existing unsent draft: empty draft fills in place, non-empty draft is preserved in
///   `preservedKeys` while a fresh independent slot opens for the external content.
struct NewChatDraftStack: Codable, Equatable, Sendable {
    var baseKey: String
    var activeKey: String
    var preservedKeys: [String]

    init(windowDraftId: String = UUID().uuidString) {
        let base = Self.makeBaseKey(windowDraftId: windowDraftId)
        self.baseKey = base
        self.activeKey = base
        self.preservedKeys = []
    }

    static func makeBaseKey(windowDraftId: String) -> String {
        "new:\(windowDraftId)"
    }

    /// Returns the draft key to fill for an external entry.
    /// If the current new-chat draft is empty, reuses `activeKey`; otherwise preserves `activeKey`
    /// and switches `activeKey` to a fresh independent slot.
    @discardableResult
    mutating func prepareForExternalEntry(
        currentHasContent: Bool,
        makeSlotId: () -> String = { UUID().uuidString }
    ) -> String {
        guard currentHasContent else { return activeKey }
        if !preservedKeys.contains(activeKey) {
            preservedKeys.append(activeKey)
        }
        let fresh = "\(baseKey):ext:\(makeSlotId())"
        activeKey = fresh
        return fresh
    }

    /// Switches back to a preserved draft (most recent by default). If the current draft still
    /// contains content, it is pushed onto `preservedKeys` so nothing is lost when switching back.
    @discardableResult
    mutating func restorePreservedDraft(
        at index: Int? = nil,
        currentHasContent: Bool,
        hasContent: (String) -> Bool
    ) -> String? {
        pruneEmptyPreserved(hasContent: hasContent)
        guard !preservedKeys.isEmpty else { return nil }
        let targetIndex = index.flatMap { preservedKeys.indices.contains($0) ? $0 : nil }
            ?? (preservedKeys.count - 1)
        let restored = preservedKeys.remove(at: targetIndex)
        if currentHasContent && activeKey != restored && !preservedKeys.contains(activeKey) {
            preservedKeys.append(activeKey)
        }
        activeKey = restored
        return restored
    }

    /// After the active new-chat draft is sent, restores the latest non-empty preserved draft
    /// (if any) so the user's original unsent work is waiting when they open New Chat again.
    mutating func handleActiveDraftSent(hasContent: (String) -> Bool) {
        pruneEmptyPreserved(hasContent: hasContent)
        if let previous = preservedKeys.popLast() {
            activeKey = previous
        } else {
            activeKey = baseKey
        }
    }

    mutating func pruneEmptyPreserved(hasContent: (String) -> Bool) {
        preservedKeys.removeAll { $0 == activeKey || !hasContent($0) }
    }

    func nonEmptyPreservedKeys(hasContent: (String) -> Bool) -> [String] {
        preservedKeys.filter { $0 != activeKey && hasContent($0) }
    }

    func encoded() -> String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func decoded(from raw: String) -> NewChatDraftStack? {
        guard !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(NewChatDraftStack.self, from: data),
              !decoded.baseKey.isEmpty,
              !decoded.activeKey.isEmpty else {
            return nil
        }
        return decoded
    }
}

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

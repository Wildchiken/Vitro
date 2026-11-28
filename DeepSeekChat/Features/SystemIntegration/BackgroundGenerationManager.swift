#if canImport(UIKit) && canImport(UserNotifications)
import Foundation
import UIKit
import UserNotifications

/// Extends active streaming execution briefly in the background via `UIApplication.beginBackgroundTask`
/// and delivers single-window deep-linking notifications without prompting for notification permission
/// on the user's very first outgoing message (uses `.provisional` quiet delivery first, plus an
/// contextual in-app primer only after leaving during an active generation).
@MainActor
final class BackgroundGenerationManager: NSObject, BackgroundGenerationCoordinating, GenerationNotificationControlling, UNUserNotificationCenterDelegate {
    /// Process-wide instance (one `UIApplication` background task and notification delegate).
    /// Only `AppContainer` should reference it; views use `container.notifications`.
    static let shared = BackgroundGenerationManager()

    private static let didShowPrimerKey = "chat-demo:did-show-notification-primer"

    var onNotificationOpenSession: ((String) -> Void)?

    private var activeSessions: [String: @MainActor () -> Void] = [:]
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private var requestedProvisional = false
    private var delegateInstalled = false
    private var primerPolicy: NotificationPrimerPolicy

    private override init() {
        self.primerPolicy = NotificationPrimerPolicy(
            leftDuringGeneration: false,
            didShowPrimer: UserDefaults.standard.bool(forKey: Self.didShowPrimerKey)
        )
        super.init()
    }

    var isApplicationActive: Bool {
        UIApplication.shared.applicationState == .active
    }

    var hasActiveGeneration: Bool {
        !activeSessions.isEmpty
    }

    func installDelegate() {
        guard !delegateInstalled else { return }
        guard !ProcessInfo.processInfo.arguments.contains("-previewMode") else { return }
        delegateInstalled = true
        UNUserNotificationCenter.current().delegate = self
    }

    func beginGeneration(sessionId: String, onExpire: @escaping @MainActor () -> Void) {
        activeSessions[sessionId] = onExpire
        if bgTaskId == .invalid {
            bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "DeepSeekChat.StreamGeneration") { [weak self] in
                Task { @MainActor in
                    self?.handleExpiration()
                }
            }
        }
        guard !requestedProvisional, !ProcessInfo.processInfo.arguments.contains("-previewMode") else { return }
        requestedProvisional = true
        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge, .provisional])
            }
        }
    }

    func endGeneration(sessionId: String) {
        activeSessions.removeValue(forKey: sessionId)
        if activeSessions.isEmpty, bgTaskId != .invalid {
            let taskToEnd = bgTaskId
            bgTaskId = .invalid
            UIApplication.shared.endBackgroundTask(taskToEnd)
        }
    }

    func noteBackgroundedDuringGeneration() {
        primerPolicy.markLeftDuringGeneration(hasActiveGeneration: hasActiveGeneration)
    }

    func shouldShowPrimerOnForegroundReturn() async -> Bool {
        guard !ProcessInfo.processInfo.arguments.contains("-previewMode"),
              primerPolicy.leftDuringGeneration,
              !primerPolicy.didShowPrimer else {
            return false
        }
        let status = await currentAuthorizationStatus()
        let needsUpgrade = (status == .provisional || status == .notDetermined)
        guard primerPolicy.evaluateForegroundReturn(needsPermissionUpgrade: needsUpgrade) else { return false }
        UserDefaults.standard.set(true, forKey: Self.didShowPrimerKey)
        return true
    }

    @discardableResult
    func requestProminentAuthorization() async -> GenerationNotificationAuthorization {
        guard !ProcessInfo.processInfo.arguments.contains("-previewMode") else {
            return .authorized
        }
        let center = UNUserNotificationCenter.current()
        let current = await center.notificationSettings().authorizationStatus
        if current == .denied {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                _ = await UIApplication.shared.open(url)
            }
            return .denied
        }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return Self.map(await center.notificationSettings().authorizationStatus)
    }

    func currentAuthorizationStatus() async -> GenerationNotificationAuthorization {
        guard !ProcessInfo.processInfo.arguments.contains("-previewMode") else {
            return .provisional
        }
        return Self.map(await UNUserNotificationCenter.current().notificationSettings().authorizationStatus)
    }

    private static func map(_ status: UNAuthorizationStatus) -> GenerationNotificationAuthorization {
        switch status {
        case .authorized: .authorized
        case .provisional, .ephemeral: .provisional
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    func notifyGenerationCompleted(sessionId: String, sessionTitle: String, preview: String) {
        guard !isApplicationActive else { return }
        let trimmedTitle = sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPreview = preview.trimmingCharacters(in: .whitespacesAndNewlines)

        let content = UNMutableNotificationContent()
        content.title = trimmedTitle.isEmpty ? tr("notificationReplyReadyTitle") : trimmedTitle
        content.body = trimmedPreview.isEmpty ? tr("notificationReplyReadyBody") : String(trimmedPreview.prefix(120))
        content.sound = .default
        content.userInfo = ["sessionId": sessionId]
        content.threadIdentifier = sessionId

        let request = UNNotificationRequest(identifier: notificationId(for: sessionId), content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func notifyGenerationInterrupted(sessionId: String, sessionTitle: String) {
        guard !isApplicationActive else { return }
        let trimmedTitle = sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        let content = UNMutableNotificationContent()
        content.title = trimmedTitle.isEmpty ? tr("appTitle") : trimmedTitle
        content.body = tr("notificationReplyInterruptedBody")
        content.sound = .default
        content.userInfo = ["sessionId": sessionId]
        content.threadIdentifier = sessionId

        let request = UNNotificationRequest(identifier: notificationId(for: sessionId), content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func clearDeliveredNotifications(for sessionId: String) {
        guard !ProcessInfo.processInfo.arguments.contains("-previewMode") else { return }
        let identifier = notificationId(for: sessionId)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    private func notificationId(for sessionId: String) -> String {
        "reply-\(sessionId)"
    }

    private func handleExpiration() {
        let handlers = Array(activeSessions.values)
        activeSessions.removeAll()
        for handler in handlers {
            handler()
        }
        if bgTaskId != .invalid {
            let taskToEnd = bgTaskId
            bgTaskId = .invalid
            UIApplication.shared.endBackgroundTask(taskToEnd)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let isActive = await MainActor.run { self.isApplicationActive }
        return isActive ? [] : [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let sessionId = response.notification.request.content.userInfo["sessionId"] as? String,
              !sessionId.isEmpty else {
            return
        }
        await MainActor.run {
            self.onNotificationOpenSession?(sessionId)
        }
    }
}
#endif

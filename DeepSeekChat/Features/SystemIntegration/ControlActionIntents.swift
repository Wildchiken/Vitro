#if canImport(AppIntents)
import AppIntents
import Foundation

/// Control Center action compiled into both `DeepSeekChat` and `DeepSeekWidgetsExtension`.
/// Executed directly in the foreground main app (`openAppWhenRun = true`) without relying on custom URL schemes.
struct OpenNewChatControlIntent: AppIntent {
    static var title: LocalizedStringResource = "New Chat"
    static var description = IntentDescription("Open Vitro in a new chat.")
    static var openAppWhenRun: Bool = true
    static var isDiscoverable: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let container = AppContainer.shared
        await container.chatStore.initialize()
        container.windows.routeNewChat(
            prompt: nil,
            thinking: nil,
            search: nil,
            startVoice: false,
            container: container
        )
        #endif
        return .result()
    }
}

/// Control Center action compiled into both `DeepSeekChat` and `DeepSeekWidgetsExtension`.
/// Launches Vitro directly into the foreground and starts voice input without custom URL schemes.
struct OpenVoiceAskControlIntent: AppIntent {
    static var title: LocalizedStringResource = "Voice Ask"
    static var description = IntentDescription("Open Vitro and start voice dictation.")
    static var openAppWhenRun: Bool = true
    static var isDiscoverable: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        let container = AppContainer.shared
        await container.chatStore.initialize()
        container.windows.routeNewChat(
            prompt: nil,
            thinking: nil,
            search: nil,
            startVoice: true,
            container: container
        )
        #endif
        return .result()
    }
}
#endif

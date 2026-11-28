#if canImport(AppIntents)
import AppIntents
import Foundation

/// Opens Vitro with a clean new conversation in the active window, optionally pre-filling a prompt.
struct NewDeepSeekChatIntent: AppIntent {
    static var title: LocalizedStringResource = "New Vitro Chat"
    static var description = IntentDescription("Opens Vitro and starts a new conversation.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Prompt")
    var prompt: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        let container = AppContainer.shared
        await container.chatStore.initialize()
        container.windows.routeNewChat(
            prompt: prompt,
            thinking: nil,
            search: nil,
            startVoice: false,
            container: container
        )
        return .result()
    }
}

/// Opens Vitro directly into a new conversation and activates voice dictation.
struct VoiceAskDeepSeekIntent: AppIntent {
    static var title: LocalizedStringResource = "Voice Ask Vitro"
    static var description = IntentDescription("Opens Vitro in a new conversation and starts voice input.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let container = AppContainer.shared
        await container.chatStore.initialize()
        container.windows.routeNewChat(
            prompt: nil,
            thinking: nil,
            search: nil,
            startVoice: true,
            container: container
        )
        return .result()
    }
}

/// Sends a single-turn question directly to the configured API endpoint and returns the reply text.
struct AskDeepSeekIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Vitro"
    static var description = IntentDescription("Sends a question directly to Vitro and returns the reply text.")
    static var openAppWhenRun: Bool = false

    enum IntentError: Error, CustomLocalizedStringResourceConvertible {
        case missingAPIKey
        case emptyQuestion
        case emptyResponse
        case timedOutDeepThink
        case timedOut

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .missingAPIKey:
                "Please set up your API Key in Vitro Settings first."
            case .emptyQuestion:
                "Question cannot be empty."
            case .emptyResponse:
                "Vitro returned an empty response."
            case .timedOutDeepThink:
                "DeepThink took too long for Shortcuts and timed out. Turn off DeepThink in this shortcut, or open Vitro directly for long reasoning."
            case .timedOut:
                "The request to Vitro timed out. Check your network or API endpoint and try again."
            }
        }
    }

    @Parameter(title: "Question")
    var question: String

    @Parameter(title: "DeepThink", default: false)
    var thinking: Bool

    @Parameter(title: "Web Search", default: false)
    var search: Bool

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let snapshot = await MainActor.run {
            let settings = AppContainer.shared.settings
            return (
                config: settings.apiConfig,
                model: settings.resolvedModel,
                customSystemPrompt: settings.customSystemPrompt,
                locale: settings.locale,
                location: settings.location,
                client: AppContainer.shared.client
            )
        }

        do {
            let answer = try await AskDeepSeekRunner.ask(
                question: question,
                thinking: thinking,
                // Shortcuts gives up after ~25 s, so DeepThink runs at the lightest strength here.
                effort: .low,
                search: search,
                config: snapshot.config,
                model: snapshot.model,
                customSystemPrompt: snapshot.customSystemPrompt,
                locale: snapshot.locale,
                location: snapshot.location,
                client: snapshot.client,
                timeoutSeconds: 25
            )
            return .result(value: answer, dialog: IntentDialog(stringLiteral: answer))
        } catch let error as AskDeepSeekError {
            switch error {
            case .missingAPIKey: throw IntentError.missingAPIKey
            case .emptyQuestion: throw IntentError.emptyQuestion
            case .emptyResponse: throw IntentError.emptyResponse
            case let .timedOut(wasThinking):
                throw wasThinking ? IntentError.timedOutDeepThink : IntentError.timedOut
            }
        }
    }
}

/// Exposes Siri & Shortcuts phrases for DeepSeek.
struct DeepSeekShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskDeepSeekIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question"
            ],
            shortTitle: "Ask Vitro",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: NewDeepSeekChatIntent(),
            phrases: [
                "New chat in \(.applicationName)",
                "Start a chat with \(.applicationName)"
            ],
            shortTitle: "New Chat",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: VoiceAskDeepSeekIntent(),
            phrases: [
                "Voice ask \(.applicationName)",
                "Talk to \(.applicationName)"
            ],
            shortTitle: "Voice Ask",
            systemImageName: "mic.fill"
        )
    }
}
#endif

import Foundation

enum AskDeepSeekError: Error, Equatable, Sendable {
    case missingAPIKey
    case emptyQuestion
    case emptyResponse
}

/// UI-free single-turn ask runner shared by Shortcuts (`AskDeepSeekIntent`) and unit tests.
enum AskDeepSeekRunner {
    static func ask(
        question: String,
        thinking: Bool,
        search: Bool = false,
        config: APIConfig,
        model: String,
        customSystemPrompt: String,
        locale: AppLocale,
        location: UserLocation?,
        client: any DeepSeekClientProtocol
    ) async throws -> String {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty else { throw AskDeepSeekError.emptyQuestion }
        guard !config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AskDeepSeekError.missingAPIKey
        }

        let now = Date()
        let userMessage = UserMessage(id: IDGenerator.make(), content: trimmedQuestion, files: [], createdAt: now)
        let latestReminder = LatestReminder.make(locale: locale, location: location)
        let body = CreateMessageRequest(
            model: model,
            system: ReplyLogic.composedSystemPrompt(custom: customSystemPrompt),
            messages: ReplyLogic.requestMessages(
                history: [],
                question: userMessage,
                prefix: nil,
                thinking: thinking,
                latestReminder: latestReminder
            ),
            thinking: .init(type: thinking ? "enabled" : "disabled"),
            tools: ReplyLogic.serverTools(search: search),
            title: nil
        )

        var reply = AssistantMessage(
            id: IDGenerator.make(),
            createdAt: now,
            model: model,
            thinking: thinking,
            search: search,
            prefix: true,
            status: .pending,
            blocks: []
        )
        var blockIndexes: [Int: Int] = [:]
        for try await event in client.streamMessage(config, body: body) {
            ReplyLogic.apply(event, to: &reply, now: Date(), blockIndexes: &blockIndexes)
        }

        let answer = reply.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw AskDeepSeekError.emptyResponse }
        return answer
    }
}

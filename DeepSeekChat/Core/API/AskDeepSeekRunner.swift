import Foundation

enum AskDeepSeekError: Error, Equatable, Sendable {
    case missingAPIKey
    case emptyQuestion
    case emptyResponse
    case timedOut(thinking: Bool)
}

/// UI-free single-turn ask runner shared by Shortcuts (`AskDeepSeekIntent`) and unit tests.
enum AskDeepSeekRunner {
    static func ask(
        question: String,
        thinking: Bool,
        effort: ThinkingEffort = .default,
        search: Bool = false,
        config: APIConfig,
        model: String,
        customSystemPrompt: String,
        locale: AppLocale,
        location: UserLocation?,
        client: any DeepSeekClientProtocol,
        timeoutSeconds: TimeInterval? = nil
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
            system: ReplyLogic.composedSystemPrompt(custom: customSystemPrompt, kind: config.kind),
            messages: ReplyLogic.requestMessages(
                history: [],
                question: userMessage,
                prefix: nil,
                thinking: thinking,
                latestReminder: latestReminder
            ),
            thinking: thinking,
            effort: effort,
            tools: ReplyLogic.serverTools(search: search),
            title: nil
        )

        let runStream: @Sendable () async throws -> String = {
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
            do {
                for try await event in client.streamMessage(config, body: body) {
                    try Task.checkCancellation()
                    ReplyLogic.apply(event, to: &reply, now: Date(), blockIndexes: &blockIndexes)
                }
            } catch let urlError as URLError where urlError.code == .timedOut {
                throw AskDeepSeekError.timedOut(thinking: thinking)
            }
            let answer = reply.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { throw AskDeepSeekError.emptyResponse }
            return answer
        }

        guard let timeoutSeconds, timeoutSeconds > 0 else {
            return try await runStream()
        }

        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await runStream()
            }
            group.addTask {
                let ns = UInt64(max(1, timeoutSeconds * 1_000_000_000))
                try await Task.sleep(nanoseconds: ns)
                throw AskDeepSeekError.timedOut(thinking: thinking)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw AskDeepSeekError.emptyResponse
            }
            return first
        }
    }
}

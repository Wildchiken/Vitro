import Foundation

extension HistoryArchive {
    /// Converts local `Session` trees to archive JSON types (port of chat-demo `toArchive.ts`).
    enum ToArchive {
        /// Returns the ZIP entry path for an image original, or `nil` when absent / non-image (metadata only).
        typealias ExportImage = (_ id: String, _ name: String, _ isImage: Bool) -> String?

        static func toSessionFile(
            _ session: Session,
            locale: AppLocale,
            exportImage: ExportImage
        ) throws -> Format.SessionFile {
            let (ordered, ids) = try numberMessages(session.messages)
            let idOf: (Message) throws -> Int = { message in
                guard let value = ids[message.id] else { throw HistoryArchiveError("backupInvalidBranches") }
                return value
            }

            // A user turn inherits its thinking/search flags from its first assistant reply.
            var firstReply: [String: AssistantMessage] = [:]
            for message in ordered {
                if case let .assistant(reply) = message, let parentId = reply.parentId, firstReply[parentId] == nil {
                    firstReply[parentId] = reply
                }
            }

            let messages: [Format.ChatMessage] = try ordered.map { message in
                let numericId = try idOf(message)
                let parentNumericId = message.parentId.flatMap { ids[$0] }
                switch message {
                case let .user(user):
                    let reply = firstReply[user.id]
                    return Format.ChatMessage(
                        id: numericId,
                        parentId: parentNumericId,
                        role: .user,
                        status: .finished,
                        thinkingEnabled: reply?.thinking ?? false,
                        searchEnabled: reply?.search ?? false,
                        accumulatedTokenUsage: 0,
                        insertedAt: Time.format(user.createdAt),
                        fragments: userFragments(user, exportImage: exportImage)
                    )
                case let .assistant(reply):
                    return Format.ChatMessage(
                        id: numericId,
                        parentId: parentNumericId,
                        role: .assistant,
                        status: replyStatus(reply),
                        thinkingEnabled: reply.thinking ?? false,
                        searchEnabled: reply.search ?? false,
                        accumulatedTokenUsage: contextTokens(reply),
                        insertedAt: Time.format(reply.createdAt),
                        fragments: assistantFragments(reply, locale: locale)
                    )
                }
            }

            let currentId: Int
            if let last = Branches.visibleMessages(session).last {
                currentId = try idOf(last)
            } else {
                // Format expects a number; 0 when the session has no messages.
                currentId = 0
            }

            var replyModels: [Int: String] = [:]
            for case let .assistant(reply) in ordered {
                if let model = reply.model, let number = ids[reply.id] { replyModels[number] = model }
            }

            return Format.SessionFile(
                id: session.id,
                title: session.title.isEmpty ? nil : session.title,
                currentMessageId: currentId,
                insertedAt: Time.format(session.createdAt),
                updatedAt: Time.format(session.updatedAt),
                messages: messages,
                pinned: session.pinned,
                extras: Format.Extras(systemPrompt: session.systemPrompt, model: session.model,
                                      thinking: session.thinking, search: session.search, replyModels: replyModels)
            )
        }

        // MARK: - Message numbering (parent_id < id)

        private static func numberMessages(_ messages: [Message]) throws -> (ordered: [Message], ids: [String: Int]) {
            let byId = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var ids: [String: Int] = [:]
            ids.reserveCapacity(messages.count)
            var ordered: [Message] = []
            ordered.reserveCapacity(messages.count)

            func visit(_ message: Message, depth: Int) throws {
                if ids[message.id] != nil { return }
                if let parentId = message.parentId {
                    guard depth < messages.count, let parent = byId[parentId] else {
                        throw HistoryArchiveError("backupInvalidBranches")
                    }
                    try visit(parent, depth: depth + 1)
                }
                ordered.append(message)
                ids[message.id] = ordered.count
            }

            for message in messages {
                try visit(message, depth: 0)
            }
            return (ordered, ids)
        }

        // MARK: - Fragments

        private static func userFragments(_ message: UserMessage, exportImage: ExportImage) -> [Format.Fragment] {
            let entries = message.files.map { file in
                Format.FileEntry(
                    id: file.id,
                    fileName: file.name,
                    fileSize: file.size,
                    tokenUsage: nil,
                    insertedAt: Time.format(message.createdAt),
                    exportPath: exportImage(file.id, file.name, file.isImage),
                    isImage: file.isImage,
                    width: nil,
                    height: nil
                )
            }
            var fragments: [Format.Fragment] = []
            if !entries.isEmpty { fragments.append(.file(entries)) }
            fragments.append(.request(message.content))
            return fragments
        }

        private static func toolFragment(_ tool: ServerToolUseBlock, result: ReplyBlock?) -> Format.Fragment? {
            switch tool.input {
            case let .search(_, queries):
                let searchResult: WebSearchToolResultBlock? = if case let .webSearchToolResult(r) = result { r } else { nil }
                let status: Format.ToolStatus = if let searchResult {
                    searchResult.hasError ? "FAILED" : "FINISHED"
                } else {
                    "WIP"
                }
                let items: [Format.SearchResult] = (searchResult?.results ?? []).map { item in
                    Format.SearchResult(
                        url: item.url,
                        title: item.title,
                        snippet: item.snippet ?? "",
                        publishedAt: Time.isoOrNull(item.pageAge),
                        siteName: item.siteName,
                        siteIcon: item.siteIcon
                    )
                }
                return .toolSearch(queries: queries, results: items, status: status)

            case let .readLink(inputURL):
                guard case let .webFetchToolResult(fetch) = result,
                      fetch.kind == .readLink,
                      case let .result(page) = fetch.content,
                      let signature = fetch.signature,
                      !signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return nil
                }
                let resolvedURL = page.url.isEmpty ? inputURL : page.url
                return .readLink([Format.ReadLinkResult(
                    url: resolvedURL.isEmpty ? nil : resolvedURL,
                    title: page.content.title,
                    signature: signature
                )])

            case let .findInPage(_, pattern):
                let status: Format.ToolStatus = if case let .webFetchToolResult(fetch) = result {
                    fetch.content.result != nil ? "FINISHED" : "FAILED"
                } else {
                    "WIP"
                }
                return .toolFind(status: status, pattern: pattern)

            case let .openPage(inputURL):
                let page: WebFetchResult? = if case let .webFetchToolResult(fetch) = result {
                    fetch.content.result
                } else {
                    nil
                }
                let status: Format.ToolStatus = if case .webFetchToolResult = result {
                    page != nil ? "FINISHED" : "FAILED"
                } else {
                    "WIP"
                }
                let url = inputURL.isEmpty ? page?.url : inputURL
                return .toolOpen(
                    status: status,
                    url: (url?.isEmpty == false) ? url : nil,
                    title: page?.content.title,
                    snippet: page != nil ? "" : nil,
                    siteName: nil,
                    publishedAt: page.flatMap { Time.isoOrNull($0.publishedAt) }
                )
            }
        }

        private static func assistantFragments(_ message: AssistantMessage, locale: AppLocale) -> [Format.Fragment] {
            var results: [String: ReplyBlock] = [:]
            for block in message.blocks {
                switch block {
                case let .webSearchToolResult(r): results[r.toolUseId] = block
                case let .webFetchToolResult(r): results[r.toolUseId] = block
                default: break
                }
            }

            let usedWeb = message.blocks.contains {
                if case .serverToolUse = $0 { true } else { false }
            }

            var fragments: [Format.Fragment] = []
            var openTextIndex: Int?
            var openIsTemplate = false

            for block in message.blocks {
                switch block {
                case let .text(part):
                    let isTemplate = part.isTemplate == true
                    let chunk = (!isTemplate && usedWeb)
                        ? part.text.replacingOccurrences(of: #"\[citation:\d+\]"#, with: "", options: .regularExpression)
                        : part.text
                    if let index = openTextIndex, openIsTemplate == isTemplate {
                        switch fragments[index] {
                        case let .response(existing):
                            fragments[index] = .response(existing + chunk)
                        case let .templateResponse(existing):
                            fragments[index] = .templateResponse(existing + chunk)
                        default:
                            break
                        }
                    } else {
                        openIsTemplate = isTemplate
                        openTextIndex = fragments.count
                        fragments.append(isTemplate ? .templateResponse(chunk) : .response(chunk))
                    }

                case let .thinking(part):
                    guard !part.thinking.isEmpty else { continue }
                    let elapsed: Double? = if let secs = part.elapsedSeconds {
                        secs
                    } else if let start = part.startedAt, let end = part.endedAt {
                        end.timeIntervalSince(start)
                    } else {
                        nil
                    }
                    fragments.append(.think(content: part.thinking, elapsedSecs: elapsed))
                    openTextIndex = nil

                case let .serverToolUse(tool):
                    if let converted = toolFragment(tool, result: results[tool.id]) {
                        fragments.append(converted)
                        openTextIndex = nil
                    }

                case .webSearchToolResult, .webFetchToolResult:
                    break
                }
            }

            // Save error / refusal notices as templates so they never enter future request contexts.
            let hasTemplate = message.blocks.contains(where: \.isTemplate)
            if (message.status == .error && message.error != nil) || (!hasTemplate && message.stopReason == .refusal) {
                if let notice = ReplyNotice.describe(message, locale: locale) {
                    fragments.append(.templateResponse(notice.text))
                }
            }
            return fragments
        }

        private static func replyStatus(_ message: AssistantMessage) -> Format.Status {
            if message.stopReason == .refusal { return .contentFilter }
            switch message.status {
            case .done: return message.stopReason == .maxTokens ? .incomplete : .finished
            case .stopped: return .incomplete
            case .error: return .failed
            case .pending, .streaming: return .wip
            }
        }

        private static func contextTokens(_ message: AssistantMessage) -> Int {
            guard let usage = message.usage else { return 0 }
            return usage.inputTokens
                + usage.cacheCreationInputTokens
                + usage.cacheReadInputTokens
                + usage.outputTokens
        }
    }
}

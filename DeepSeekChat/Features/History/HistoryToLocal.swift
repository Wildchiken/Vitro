import Foundation

extension HistoryArchive {
    /// Converts archive JSON sessions into local `Session` trees (port of chat-demo `toLocal.ts`).
    enum ToLocal {
        /// Links are rendered as clickable URLs; only HTTP / HTTPS schemes are accepted.
        static func isWebURL(_ value: String) -> Bool {
            guard let url = URL(string: value),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host, !host.isEmpty else {
                return false
            }
            return true
        }

        static func toLocalSession(_ file: Format.SessionFile) throws -> (session: Session, images: [String: String]) {
            let (messages, rootId) = try buildTree(file)
            let createdAt = Time.parseArchive(file.insertedAt) ?? Date()
            let updatedAt = Time.parseArchive(file.updatedAt) ?? createdAt
            var session = Session(
                id: file.id,
                // Empty title displays as "New chat" and exports back as null.
                title: file.title ?? "",
                createdAt: createdAt,
                updatedAt: updatedAt,
                messages: messages.map { message in
                    guard case var .assistant(reply) = message, let number = Int(reply.id) else { return message }
                    reply.model = file.extras.replyModels[number]
                    return .assistant(reply)
                },
                rootMessageId: rootId
            )
            session.pinned = file.pinned
            session.systemPrompt = file.extras.systemPrompt
            session.model = file.extras.model
            session.thinking = file.extras.thinking
            session.search = file.extras.search

            var images: [String: String] = [:]
            let dirPrefix = Paths.sessionFilesDir(file.id)
            for message in file.messages {
                for fragment in message.fragments {
                    guard case let .file(entries) = fragment else { continue }
                    for entry in entries where entry.isImage {
                        guard let rawPath = entry.exportPath else { continue }
                        let path = Paths.nfc(rawPath)
                        // Images must stay inside this session's files directory, and one entry cannot map to two ids.
                        guard Paths.hasPrefix(path, dirPrefix),
                              (images[path] ?? entry.id) == entry.id else {
                            throw HistoryArchiveError("backupInvalidFiles")
                        }
                        images[path] = entry.id
                    }
                }
            }
            return (session, images)
        }

        // MARK: - Tree reconstruction

        private static func buildTree(_ file: Format.SessionFile) throws -> ([Message], String?) {
            let sorted = file.messages.sorted { $0.id < $1.id }
            var byId: [Int: Message] = [:]
            byId.reserveCapacity(sorted.count)
            var orderedIds: [Int] = []
            orderedIds.reserveCapacity(sorted.count)

            for raw in sorted {
                if byId[raw.id] != nil {
                    throw HistoryArchiveError("backupInvalidBranches")
                }
                let parent = raw.parentId.flatMap { byId[$0] }
                if raw.parentId == nil {
                    guard raw.role == .user else { throw HistoryArchiveError("backupInvalidBranches") }
                } else {
                    guard let parent else { throw HistoryArchiveError("backupInvalidBranches") }
                    // A question may follow an unanswered question: a chat imported ending on one continues that way,
                    // and Vitro's own export of it has to import again.
                    if case (.assistant, .assistant) = (parent, raw.role) {
                        throw HistoryArchiveError("backupInvalidBranches")
                    }
                }

                var local: Message = raw.role == .user ? .user(toUser(raw)) : .assistant(toAssistant(raw))
                local.parentId = raw.parentId.map(String.init)
                if let parentId = raw.parentId, var parentMsg = byId[parentId] {
                    // Ascending id traversal means other nodes default to their largest-id child.
                    parentMsg.selectedChildId = local.id
                    byId[parentId] = parentMsg
                }
                byId[raw.id] = local
                orderedIds.append(raw.id)
            }

            if orderedIds.isEmpty {
                return ([], nil)
            }

            guard var current = byId[file.currentMessageId] else {
                throw HistoryArchiveError("backupInvalidBranches")
            }
            // The current message is where the user stopped; do not expand children beyond it.
            current.selectedChildId = nil
            byId[file.currentMessageId] = current

            while let parentIdStr = current.parentId, let parentKey = Int(parentIdStr),
                  var parent = byId[parentKey] {
                parent.selectedChildId = current.id
                byId[parentKey] = parent
                current = parent
            }

            let rootId = current.id
            let messages = orderedIds.compactMap { byId[$0] }
            return (messages, rootId)
        }

        // MARK: - Message mapping

        private static func toFileAttachment(_ entry: Format.FileEntry) -> FileAttachment {
            FileAttachment(
                id: entry.id,
                serverId: nil,
                name: entry.fileName,
                size: entry.fileSize,
                isImage: entry.isImage,
                // Image identity comes from the archive; bytes sniffing fills MIME later.
                mimeType: ""
            )
        }

        private static func toUser(_ message: Format.ChatMessage) -> UserMessage {
            var content = ""
            var files: [FileAttachment] = []
            for fragment in message.fragments {
                switch fragment {
                case let .request(text):
                    content += text
                case let .file(entries):
                    files.append(contentsOf: entries.map(toFileAttachment))
                default:
                    break
                }
            }
            return UserMessage(
                id: String(message.id),
                content: content,
                files: files,
                createdAt: Time.parseArchive(message.insertedAt) ?? Date(),
                parentId: nil,
                selectedChildId: nil
            )
        }

        private static func toolBlocks(
            id: String,
            input: ServerToolInput,
            kind: ServerToolKind,
            result: ReplyBlock?
        ) -> [ReplyBlock] {
            let name = kind == .readLink ? "deepseek_read_url" : "deepseek_web_search"
            let use = ReplyBlock.serverToolUse(ServerToolUseBlock(id: id, name: name, input: input, kind: kind))
            if let result { return [use, result] }
            return [use]
        }

        private static func fetchBlock(
            toolUseId: String,
            kind: ServerToolKind,
            content: WebFetchContent,
            signature: String? = nil
        ) -> ReplyBlock {
            .webFetchToolResult(WebFetchToolResultBlock(
                toolUseId: toolUseId,
                content: content,
                kind: kind,
                signature: signature
            ))
        }

        private static func toBlocks(_ fragments: [Format.Fragment], messageId: String) -> [ReplyBlock] {
            let searchKind: ServerToolKind = fragments.contains {
                switch $0 {
                case .toolOpen, .toolFind: true
                default: false
                }
            } ? .deepSearch : .search

            var blocks: [ReplyBlock] = []
            for (index, fragment) in fragments.enumerated() {
                let id = "history-\(messageId)-\(index)"
                switch fragment {
                case let .response(text):
                    blocks.append(.text(TextPart(text: text)))
                case let .templateResponse(text):
                    blocks.append(.text(TextPart(text: text, isTemplate: true)))
                case let .think(content, elapsedSecs):
                    blocks.append(.thinking(ThinkingPart(
                        thinking: content,
                        signature: nil,
                        startedAt: nil,
                        endedAt: nil,
                        elapsedSeconds: elapsedSecs
                    )))
                case let .toolSearch(queries, results, status):
                    let resultBlock: ReplyBlock?
                    if status == "WIP" {
                        resultBlock = nil
                    } else if status == "FAILED" {
                        resultBlock = .webSearchToolResult(WebSearchToolResultBlock(
                            toolUseId: id,
                            content: [.error(code: "unavailable")],
                            kind: searchKind
                        ))
                    } else {
                        let items: [WebSearchResultItem] = results
                            .filter { isWebURL($0.url) }
                            .map { item in
                                .result(WebSearchResult(
                                    title: item.title,
                                    url: item.url,
                                    snippet: item.snippet,
                                    siteIcon: item.siteIcon.flatMap { isWebURL($0) ? $0 : nil },
                                    siteName: item.siteName,
                                    pageAge: item.publishedAt
                                ))
                            }
                        resultBlock = .webSearchToolResult(WebSearchToolResultBlock(
                            toolUseId: id,
                            content: items,
                            kind: searchKind
                        ))
                    }
                    blocks.append(contentsOf: toolBlocks(
                        id: id,
                        input: .search(query: queries.first ?? "", queries: queries),
                        kind: searchKind,
                        result: resultBlock
                    ))
                case let .toolOpen(status, rawURL, title, _, _, publishedAt):
                    guard let url = rawURL, isWebURL(url) else { continue }
                    let resultBlock: ReplyBlock? = status == "WIP"
                        ? nil
                        : fetchBlock(
                            toolUseId: id,
                            kind: .deepSearch,
                            content: status == "FINISHED"
                                ? .result(WebFetchResult(url: url, title: title, publishedAt: publishedAt))
                                : .error(code: "unavailable")
                        )
                    blocks.append(contentsOf: toolBlocks(
                        id: id,
                        input: .openPage(url: url),
                        kind: .deepSearch,
                        result: resultBlock
                    ))
                case let .toolFind(status, pattern):
                    let resultBlock: ReplyBlock? = status == "WIP"
                        ? nil
                        : fetchBlock(
                            toolUseId: id,
                            kind: .deepSearch,
                            content: status == "FINISHED"
                                ? .result(WebFetchResult(url: "", title: nil, publishedAt: nil))
                                : .error(code: "unavailable")
                        )
                    blocks.append(contentsOf: toolBlocks(
                        id: id,
                        input: .findInPage(url: "", pattern: pattern ?? ""),
                        kind: .deepSearch,
                        result: resultBlock
                    ))
                case let .readLink(items):
                    for (resultIndex, item) in items.enumerated() {
                        let url = item.url.flatMap { isWebURL($0) ? $0 : nil } ?? ""
                        if url.isEmpty && item.signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            continue
                        }
                        let toolId = "\(id)-\(resultIndex)"
                        let resultBlock = fetchBlock(
                            toolUseId: toolId,
                            kind: .readLink,
                            content: .result(WebFetchResult(url: url, title: item.title, publishedAt: nil)),
                            signature: item.signature
                        )
                        blocks.append(contentsOf: toolBlocks(
                            id: toolId,
                            input: .readLink(url: url),
                            kind: .readLink,
                            result: resultBlock
                        ))
                    }
                case .request, .file:
                    break
                }
            }
            return blocks
        }

        private static func mapStatus(_ status: Format.Status) -> ReplyStatus {
            switch status {
            case .finished, .contentFilter: .done
            case .failed, .contextLengthExceeded, .timeout: .error
            case .incomplete, .wip: .stopped
            }
        }

        private static func toAssistant(_ message: Format.ChatMessage) -> AssistantMessage {
            let id = String(message.id)
            let blocks = toBlocks(message.fragments, messageId: id)
            let refused = message.status == .contentFilter
            let filteredBlocks = refused
                ? blocks.filter { block in
                    switch block {
                    case .thinking: false
                    case let .text(part): part.isTemplate == true
                    default: true
                    }
                }
                : blocks
            return AssistantMessage(
                id: id,
                createdAt: Time.parseArchive(message.insertedAt) ?? Date(),
                model: nil,
                thinking: message.thinkingEnabled,
                search: message.searchEnabled,
                latestReminder: nil,
                prefix: false,
                status: mapStatus(message.status),
                blocks: filteredBlocks,
                stopReason: refused ? .refusal : nil,
                usage: nil,
                error: nil,
                parentId: nil,
                selectedChildId: nil
            )
        }
    }
}

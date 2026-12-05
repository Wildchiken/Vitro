import Foundation

// Reply reducer and request builder (port of chat-demo `services/chat/reply.ts`).

enum ReplyLogic {
    /// Assistant identity statement sent with every generation request.
    static let systemPrompt = "该助手为DeepSeek，由深度求索公司创造。"

    /// Appends an optional user-configured system instruction after the base assistant statement.
    static func composedSystemPrompt(custom: String, kind: APIKind = .deepSeek) -> String {
        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .deepSeek else { return trimmed }
        guard !trimmed.isEmpty else { return systemPrompt }
        return "\(systemPrompt)\n\n\(trimmed)"
    }

    /// Read-link is always on; the Search toggle controls whether the search tool (incl. deep search) is declared.
    static func serverTools(search: Bool) -> [ServerToolParam] {
        search ? [.readURL, .webSearch] : [.readURL]
    }

    private static func replyBlock(_ block: OutputBlock, now: Date) -> ReplyBlock? {
        switch block {
        case let .text(text, citations):
            .text(TextPart(text: text, citations: citations ?? []))
        case let .thinking(thinking, signature):
            .thinking(ThinkingPart(thinking: thinking, signature: signature, startedAt: now))
        case let .serverToolUse(b): .serverToolUse(b)
        case let .webSearchToolResult(b): .webSearchToolResult(b)
        case let .webFetchToolResult(b): .webFetchToolResult(b)
        case .toolUse: nil
        }
    }

    /// Merges one stream event into the reply. Only recognised blocks are appended; `blockIndexes`
    /// maps this request's event indexes to positions in `reply.blocks` (skipped blocks take no slot).
    /// Continuation appends after existing content; message_delta updates stop reason and usage.
    static func apply(_ event: MessageStreamEvent, to reply: inout AssistantMessage, now: Date,
                      blockIndexes: inout [Int: Int]) {
        reply.status = .streaming
        switch event {
        case let .messageStart(_, usage):
            if let usage { reply.usage = usage }

        case let .contentBlockStart(index, block):
            blockIndexes[index] = nil
            guard let item = replyBlock(block, now: now) else {
                // Client tool content is not kept; an unfinished tool round trip can't be a prefix.
                if case .toolUse = block { reply.prefix = false }
                return
            }
            blockIndexes[index] = reply.blocks.count
            reply.blocks.append(item)

        case let .contentBlockDelta(index, delta):
            guard let position = blockIndexes[index], reply.blocks.indices.contains(position) else { return }
            switch (reply.blocks[position], delta) {
            case (.text(var part), .text(let text)):
                part.text += text
                reply.blocks[position] = .text(part)
            case (.thinking(var part), .thinking(let text)):
                part.thinking += text
                reply.blocks[position] = .thinking(part)
            case (.thinking(var part), .signature(let signature)):
                part.signature = (part.signature ?? "") + signature
                reply.blocks[position] = .thinking(part)
            case (.text(var part), .citation(let citation)):
                part.citations = (part.citations ?? []) + [citation]
                reply.blocks[position] = .text(part)
            default:
                break
            }

        case let .contentBlockStop(index):
            guard let position = blockIndexes.removeValue(forKey: index),
                  reply.blocks.indices.contains(position),
                  case var .thinking(part) = reply.blocks[position],
                  part.startedAt != nil, part.endedAt == nil else { return }
            part.endedAt = now
            reply.blocks[position] = .thinking(part)

        case let .messageDelta(stopReason, _, usage):
            reply.stopReason = stopReason
            if let usage { reply.usage = usage }

        case .messageStop:
            break
        }
    }

    /// Finishes a reply: open thinking blocks end now. On a safety refusal the already-streamed
    /// thinking and text must be discarded by the client (protocol requirement); tool blocks stay.
    static func settle(_ reply: AssistantMessage, status: ReplyStatus, now: Date, error: ReplyError? = nil) -> AssistantMessage {
        var result = reply
        result.status = status
        result.error = error
        let refused = reply.stopReason == .refusal
        result.blocks = reply.blocks.compactMap { block in
            switch block {
            case .thinking where refused, .text where refused:
                return nil
            case var .thinking(part) where part.startedAt != nil && part.endedAt == nil:
                part.endedAt = now
                return .thinking(part)
            default:
                return block
            }
        }
        return result
    }

    /// Only replies that hit the output limit or were stopped can continue; errors can't.
    /// Refusals, client tool calls, server tool blocks and template text can't be prefixes.
    static func canContinue(_ reply: AssistantMessage) -> Bool {
        guard reply.prefix, reply.stopReason != .refusal, reply.stopReason != .toolUse,
              !reply.blocks.contains(where: { $0.isToolBlock || $0.isTemplate }) else { return false }
        return reply.status == .stopped || (reply.status == .done && reply.stopReason == .maxTokens)
    }

    /// Finished/stopped replies with answer text enter the context; refused rounds and templates don't.
    static func isUsableReply(_ message: Message) -> AssistantMessage? {
        guard case let .assistant(reply) = message,
              reply.status == .done || reply.status == .stopped,
              reply.stopReason != .refusal,
              !reply.blocks.contains(where: \.isTemplate),
              !reply.replyText.isEmpty else { return nil }
        return reply
    }

    /// Rounds of history that enter the request context: a question immediately followed by a usable reply.
    static func contextRounds(_ history: [Message]) -> [(UserMessage, AssistantMessage)] {
        var rounds: [(UserMessage, AssistantMessage)] = []
        var i = 0
        while i + 1 < history.count {
            if case let .user(user) = history[i], let reply = isUsableReply(history[i + 1]) {
                rounds.append((user, reply))
                i += 2
            } else {
                i += 1
            }
        }
        return rounds
    }

    /// Dictated words added after typed ones: a space between them unless one is there already, or either side is
    /// Chinese or Japanese, which are written without spaces.
    static func appendingDictation(_ spoken: String, to typed: String) -> String {
        guard let last = typed.last, let first = spoken.first else { return typed + spoken }
        func unspaced(_ character: Character) -> Bool {
            character.unicodeScalars.contains {
                (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                    || (0xFF00...0xFFEF).contains($0.value)
            }
        }
        let separate = !last.isWhitespace && !first.isWhitespace && !first.isPunctuation
            && !unspaced(last) && !unspaced(first)
        return separate ? typed + " " + spoken : typed + spoken
    }

    /// Files referenced by Files API file_id: images as `image`, others as `document`.
    /// Attachments still lacking a serverId (no local original) are left out of the request.
    private static func fileBlocks(_ files: [FileAttachment], images: Bool = true) -> [UserBlockParam] {
        files.compactMap { file in
            guard let serverId = file.serverId else { return nil }
            // An earlier image would make a model without image input reject the whole conversation.
            if file.isImage && !images {
                return UserBlockParam(kind: .text("[An image was attached here. This model can't read images.]"))
            }
            return UserBlockParam(kind: file.isImage ? .image(fileId: serverId) : .document(fileId: serverId))
        }
    }

    /// With files, content is a block array: files first, then text.
    private static func userParam(_ message: UserMessage, images: Bool = true) -> MessageParam {
        let blocks = fileBlocks(message.files, images: images)
        if blocks.isEmpty { return .userText(message.content) }
        return .userBlocks(blocks + (message.content.isEmpty ? [] : [UserBlockParam(kind: .text(message.content))]))
    }

    /// Converts assistant blocks for history / continuation:
    /// - historical thinking isn't sent back; continuation with thinking keeps this round's non-blank thinking;
    /// - text drops citations; adjacent text concatenates, text separated by thinking/tools joins with a blank line;
    /// - only read_link tool calls/results are kept, and only with a valid signature.
    private static func assistantParam(_ reply: AssistantMessage, prefix: Bool = false, thinking: Bool = false) -> [AssistantBlockParam] {
        // Successfully read pages restore their content via the signature; without one, drop call and result.
        var unsignedReadLinks = Set<String>()
        for block in reply.blocks {
            if case let .webFetchToolResult(r) = block, r.kind == .readLink, r.content.result != nil,
               (r.signature ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                unsignedReadLinks.insert(r.toolUseId)
            }
        }
        var content: [AssistantBlockParam] = []
        var openText: Int? // index of the text param being concatenated
        for block in reply.blocks {
            // Blank thinking doesn't move the continuation point nor separate text.
            if prefix, case let .thinking(part) = block, part.thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            if case let .text(part) = block {
                if let i = openText, case let .text(existing) = content[i] {
                    content[i] = .text(existing + part.text)
                } else {
                    let separator: String = if case .text? = content.last { "\n\n" } else { "" }
                    content.append(.text(separator + part.text))
                    openText = content.count - 1
                }
                continue
            }
            openText = nil
            switch block {
            case let .thinking(part) where prefix && thinking:
                content.append(.thinking(thinking: part.thinking, signature: part.signature ?? ""))
            case let .serverToolUse(use) where use.kind == .readLink && !unsignedReadLinks.contains(use.id):
                content.append(.serverToolUse(use))
            case let .webFetchToolResult(r) where r.kind == .readLink && !unsignedReadLinks.contains(r.toolUseId):
                content.append(.webFetchToolResult(r))
            default:
                break
            }
        }
        return content.filter { if case let .text(text) = $0 { !text.isEmpty } else { true } }
    }

    /// Converts the conversation into request messages: paired usable rounds, then this round's question.
    /// For continuation the current assistant reply is appended last.
    static func requestMessages(history: [Message], question: UserMessage, prefix: AssistantMessage? = nil,
                                thinking: Bool, latestReminder: String?, images: Bool = true) -> [MessageParam] {
        var messages: [MessageParam] = []
        var previousReminder: String?
        func appendReminder(_ reminder: String?) {
            // Only insert when first seen on this branch or changed.
            guard let reminder, !reminder.isEmpty, reminder != previousReminder else { return }
            messages.append(.latestReminder(reminder))
            previousReminder = reminder
        }
        for (user, reply) in contextRounds(history) {
            // A historical question with no text and no uploaded files is empty: omit it with its answer.
            if user.content.isEmpty && fileBlocks(user.files).isEmpty { continue }
            // Replayed with this round's place, so a cleared location isn't sent again.
            appendReminder(reply.latestReminder.map { stored in
                latestReminder.map { LatestReminder.replacingPlace(in: stored, with: $0) } ?? stored
            })
            messages.append(userParam(user, images: images))
            messages.append(.assistant(assistantParam(reply)))
        }
        appendReminder(latestReminder)
        messages.append(userParam(question))
        if let prefix, prefix.prefix {
            let assistant = assistantParam(prefix, prefix: true, thinking: thinking)
            // Without non-blank text or thinking, resend the question to avoid an empty prefill.
            let hasContent = assistant.contains { block in
                switch block {
                case let .text(text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                case let .thinking(thinking, _): !thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                default: false
                }
            }
            if hasContent { messages.append(.assistant(assistant)) }
        }
        return messages
    }
}

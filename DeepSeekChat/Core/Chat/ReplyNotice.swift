import Foundation

/// Notice shown when a reply failed or didn't end normally (port of chat-demo `describe.ts`).
struct ReplyNotice: Hashable, Sendable {
    enum Presentation: Hashable, Sendable {
        /// Red error line with a warning icon.
        case error
        /// Template answer shown with the normal answer style.
        case response
    }

    enum Action: Hashable, Sendable { case apiKey, topUp }

    var text: String
    var presentation: Presentation = .error
    var action: Action?

    private static func templateText(_ reply: AssistantMessage) -> String {
        reply.blocks.reduce(into: "") { result, block in
            if case let .text(part) = block, part.isTemplate == true { result += part.text }
        }
    }

    /// Thread-safe variant (used by history export, which writes notices in the export language).
    static func describe(_ reply: AssistantMessage, locale: AppLocale) -> ReplyNotice? {
        let t = { (key: String) in L10n.t(key, locale: locale) }
        if reply.status == .error, let error = reply.error {
            // Imported history may come from other versions; unknown keys fall back to the saved text.
            let message: String = if let local = error.localMessage, L10n.has(local.key) {
                L10n.t(local.key, local.params ?? [:], locale: locale)
            } else {
                error.message
            }
            if error.kind == .upload {
                return ReplyNotice(text: message.isEmpty ? t("uploadFileStatusFailed") : message)
            }
            if error.kind == .network {
                return ReplyNotice(text: t("commonNetworkErrorToast"))
            }
            // The stream just stopped: say so, or the half reply looks finished.
            if error.kind == .interrupted {
                return ReplyNotice(text: t("replyCutOff"))
            }
            switch APIErrorCondition.classify(status: error.status) {
            case .unauthorized: return ReplyNotice(text: t("replyInvalidApiKey"), action: .apiKey)
            case .insufficientBalance: return ReplyNotice(text: t("replyInsufficientBalance"), action: .topUp)
            case .rateLimited: return ReplyNotice(text: t("replyRateLimited"))
            case .serverBusy: return ReplyNotice(text: t("completionServerBusyToast"))
            case .tooLarge: return ReplyNotice(text: t("replyTooLarge"))
            default:
                // A wrong address answers with a web page or a JSON dump, which helps nobody on the card.
                let readable = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if readable.hasPrefix("<") || readable.hasPrefix("{") || readable.hasPrefix("[") {
                    return ReplyNotice(text: t("replyUnexpectedResponse"))
                }
                return readable.isEmpty ? nil : ReplyNotice(text: String(readable.prefix(300)))
            }
        }
        let template = templateText(reply)
        // Archives carry no structured error: the error copy is stored as a template.
        if reply.status == .error, !template.isEmpty {
            return ReplyNotice(text: template)
        }
        if reply.stopReason == .refusal {
            return ReplyNotice(text: template.isEmpty ? t("replyRefused") : template, presentation: .response)
        }
        if !template.isEmpty {
            return ReplyNotice(text: template, presentation: .response)
        }
        // Finished without a word: say so instead of leaving a bare action row.
        if reply.status == .done, reply.blocks.isEmpty {
            return ReplyNotice(text: t("replyEmpty"))
        }
        return nil
    }

    /// The Markdown a reply shows as its answer, without the thinking and search steps: the text after the last
    /// of them, then any template answer. A refused reply's discarded text stays hidden.
    static func answerMarkdown(_ reply: AssistantMessage, locale: AppLocale) -> String {
        let answer = reply.stopReason == .refusal
            ? nil
            : ReplyLayoutBuilder.build(reply, streaming: false).answer?.markdown
        let notice = describe(reply, locale: locale)
        return [answer, notice?.presentation == .response ? notice?.text : nil]
            .compactMap { $0?.trimmingCharacters(in: .newlines) }
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    static func describe(_ reply: AssistantMessage) -> ReplyNotice? {
        describe(reply, locale: L10n.locale)
    }
}

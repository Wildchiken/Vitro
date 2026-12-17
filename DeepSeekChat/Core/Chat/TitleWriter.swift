import Foundation

/// A short title for a new conversation, asked of the model once its first reply is done. Until it comes
/// back, the conversation shows the start of the question (`ChatStore.fallbackTitle`).
enum TitleWriter {
    static let system = """
    You name conversations. Reply with the title only: no quotes, no punctuation at the end, no explanation. \
    Use the language of the user's message. At most 12 characters for Chinese, Japanese or Korean, otherwise \
    at most 6 words. Name the topic, not the request: "Swift 并发入门", not "用户想了解 Swift 并发".
    """

    /// The first exchange, cut short: the start says what it is about.
    static func prompt(question: String, reply: String) -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        Title this conversation.

        <user>
        \(q.count > 1200 ? String(q.prefix(1200)) + "…" : q)
        </user>

        <assistant>
        \(r.count > 1200 ? String(r.prefix(1200)) + "…" : r)
        </assistant>
        """
    }

    /// The model's answer as a title: first line, without a "Title:" label, quotes, Markdown marks or closing
    /// punctuation. nil when nothing usable is left.
    static func cleaned(_ raw: String) -> String? {
        var line = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        line = line.replacingOccurrences(of: #"[*_#`]"#, with: "", options: .regularExpression)
        line = line.replacingOccurrences(
            of: #"^\s*(?i)(title|标题|題名|タイトル)\s*[:：]\s*"#, with: "", options: .regularExpression
        )
        let wrappers = CharacterSet(charactersIn: "\"'“”‘’「」『』《》<>")
        let closing = CharacterSet(charactersIn: ".。!！?？,，;；:：、…").union(.whitespaces)
        line = line.trimmingCharacters(in: wrappers.union(.whitespaces))
        line = line.trimmingCharacters(in: closing)
        line = line.trimmingCharacters(in: wrappers.union(.whitespaces))
        guard !line.isEmpty else { return nil }
        return line.count > 40 ? String(line.prefix(40)) + "…" : line
    }
}

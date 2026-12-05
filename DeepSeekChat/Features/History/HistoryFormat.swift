import CoreFoundation
import Foundation

extension HistoryArchive {
    /// Archive types of DeepSeek's history export (`deepseek_data-*.zip`), port of chat-demo `format.ts`,
    /// with the validation of `schema.ts` (`init(json:)`) and JSON encoding (`json`).
    ///
    /// - Times are UTC RFC 3339 ending in `Z` (variable fractional precision), kept as validated strings;
    /// - nullable fields must be present (explicit `null`); optional fields may be absent and are
    ///   strictly validated when present;
    /// - containers and metadata are strict (failure aborts the import); an incompatible content fragment
    ///   is dropped on its own. Fragment types without a local mapping (`TIP`, `CONTENT_RISK`,
    ///   `PARTIAL_FILE_READ`, `TOOL_IMAGE_SEARCH`, unknown) are dropped as well, since they are never shown.
    enum Format {
        static let exportFormatVersion = 3

        typealias Object = [String: Any]

        struct SessionIndexEntry {
            var id: String
            var title: String?
            var messageCount: Int
            var insertedAt: String
            var updatedAt: String
            var pinned = false
        }

        struct SessionFile {
            var id: String
            var title: String?
            /// The message the user stays on: the only source of the selected branch.
            var currentMessageId: Int
            var insertedAt: String
            var updatedAt: String
            var messages: [ChatMessage]
            var pinned = false
            var extras = Extras()
        }

        /// What Vitro keeps beyond the exchange format, under the key `vitro`; other readers skip it.
        struct Extras: Equatable {
            var systemPrompt: String?
            var model: String?
            var thinking: Bool?
            var search: Bool?
            /// Model that wrote each reply, by message number.
            var replyModels: [Int: String] = [:]

            init(systemPrompt: String? = nil, model: String? = nil, thinking: Bool? = nil, search: Bool? = nil,
                 replyModels: [Int: String] = [:]) {
                self.systemPrompt = systemPrompt
                self.model = model
                self.thinking = thinking
                self.search = search
                self.replyModels = replyModels
            }

            /// Anything missing or of the wrong type is left unset: these are conveniences, not conversation.
            init(_ value: Any?) {
                guard let object = value as? [String: Any] else { return }
                systemPrompt = object["system_prompt"] as? String
                model = object["model"] as? String
                thinking = object["thinking"] as? Bool
                search = object["search"] as? Bool
                for (key, model) in object["reply_models"] as? [String: String] ?? [:] {
                    if let number = Int(key) { replyModels[number] = model }
                }
            }

            var json: [String: Any] {
                var object: [String: Any] = [:]
                if let systemPrompt { object["system_prompt"] = systemPrompt }
                if let model { object["model"] = model }
                if let thinking { object["thinking"] = thinking }
                if let search { object["search"] = search }
                if !replyModels.isEmpty {
                    object["reply_models"] = Dictionary(uniqueKeysWithValues: replyModels.map { (String($0.key), $0.value) })
                }
                return object
            }
        }

        enum Role: String { case user = "USER", assistant = "ASSISTANT" }

        enum Status: String {
            case wip = "WIP"
            case finished = "FINISHED"
            case contentFilter = "CONTENT_FILTER"
            case failed = "FAILED"
            case incomplete = "INCOMPLETE"
            case contextLengthExceeded = "CONTEXT_LENGTH_EXCEEDED"
            case timeout = "TIMEOUT"
        }

        struct ChatMessage {
            var id: Int
            var parentId: Int?
            var role: Role
            var status: Status
            var thinkingEnabled: Bool
            var searchEnabled: Bool
            var accumulatedTokenUsage: Int
            var insertedAt: String
            var fragments: [Fragment]
        }

        struct SearchResult {
            var url: String
            var title: String
            var snippet: String
            var publishedAt: String?
            var siteName: String?
            /// Optional site icon (written as null when unknown).
            var siteIcon: String?
        }

        /// `WIP` / `FINISHED` / `FAILED` (TOOL_SEARCH, TOOL_OPEN) plus `NO_RESULT` (TOOL_FIND).
        typealias ToolStatus = String

        struct ReadLinkResult {
            /// Optional display URL (key omitted when nil).
            var url: String?
            var title: String?
            /// Encrypted page; the server decrypts it to restore the page context.
            var signature: String
        }

        struct FileEntry {
            /// UUID without the `file-` prefix.
            var id: String
            var fileName: String
            var fileSize: Int64
            var tokenUsage: Int?
            var insertedAt: String
            /// ZIP entry name when the image was exported, else null; the entry may still be missing.
            var exportPath: String?
            var isImage: Bool
            var width: Int?
            var height: Int?
        }

        enum Fragment {
            case request(String)
            case response(String)
            case think(content: String, elapsedSecs: Double?)
            /// Server template (overload, content filter, too long...), never used as context.
            case templateResponse(String)
            case toolSearch(queries: [String], results: [SearchResult], status: ToolStatus?)
            case toolOpen(status: ToolStatus, url: String?, title: String?, snippet: String?, siteName: String?,
                          publishedAt: String?)
            case toolFind(status: ToolStatus, pattern: String?)
            case readLink([ReadLinkResult])
            case file([FileEntry])
        }
    }
}

// MARK: - Validation (schema.ts)

extension HistoryArchive.Format {
    private static func invalid() -> HistoryArchiveError { HistoryArchiveError("backupIncomplete") }

    static func record(_ value: Any?) throws -> Object {
        guard let object = value as? Object else { throw invalid() }
        return object
    }

    static func string(_ value: Any?) throws -> String {
        guard let text = value as? String else { throw invalid() }
        return text
    }

    private static func numberValue(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    static func boolean(_ value: Any?) throws -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw invalid() }
        return number.boolValue
    }

    static func number(_ value: Any?) throws -> Double {
        guard let number = numberValue(value), number.doubleValue.isFinite else { throw invalid() }
        return number.doubleValue
    }

    /// Non-negative safe integer.
    static func count(_ value: Any?) throws -> Int {
        guard let number = numberValue(value) else { throw invalid() }
        let double = number.doubleValue
        guard double.isFinite, double >= 0, double <= 9_007_199_254_740_991, double.rounded() == double else {
            throw invalid()
        }
        return Int(double)
    }

    static func time(_ value: Any?) throws -> String {
        guard let text = value as? String, HistoryArchive.Time.parseArchive(text) != nil else { throw invalid() }
        return text
    }

    /// Present and null → nil; missing keys are invalid (nullable ≠ optional).
    static func nullable<T>(_ value: Any?, _ read: (Any?) throws -> T) throws -> T? {
        value is NSNull ? nil : try read(value)
    }

    static func list<T>(_ value: Any?, _ read: (Any?) throws -> T) throws -> [T] {
        guard let array = value as? [Any] else { throw invalid() }
        return try array.map(read)
    }

    private static func oneOf(_ value: Any?, _ values: [String]) throws -> String {
        guard let text = value as? String, values.contains(text) else { throw invalid() }
        return text
    }

    private static func searchStatus(_ value: Any?) throws -> String {
        try oneOf(value, ["WIP", "FINISHED", "FAILED"])
    }

    /// Optional `stage_id` / `group_id` are validated but not kept.
    private static func checkToolMetadata(_ item: Object) throws {
        if item.keys.contains("stage_id") { _ = try count(item["stage_id"]) }
        if item.keys.contains("group_id") { _ = try count(item["group_id"]) }
    }

    /// Session ids build entry names and must not contain path separators.
    static func sessionId(_ value: Any?) throws -> String {
        let id = try string(value)
        guard !id.isEmpty, !id.unicodeScalars.contains("/"), !id.unicodeScalars.contains("\\"),
              id != ".", id != ".." else { throw invalid() }
        return id
    }

    /// Attachment ids become file names on disk, so one that isn't a plain name is replaced. Failing here instead
    /// would be swallowed with the whole fragment and the attachments would silently vanish.
    static func fileId(_ value: Any?) throws -> String {
        SafePath.component(for: try string(value))
    }

    /// The version decides format compatibility; field structure is checked by the readers.
    static func checkManifest(_ value: Any?) throws {
        let version = try record(value)["export_format_version"]
        if let number = numberValue(version) {
            if number.doubleValue > Double(exportFormatVersion) { throw HistoryArchiveError("backupNewerVersion") }
            if number.doubleValue == Double(exportFormatVersion) { return }
        }
        throw HistoryArchiveError("backupInvalidVersion")
    }

    static func readSessionIndex(_ value: Any?) throws -> [SessionIndexEntry] {
        try list(value) { value in
            let item = try record(value)
            return SessionIndexEntry(
                id: try sessionId(item["id"]),
                title: try nullable(item["title"], string),
                messageCount: try count(item["message_count"]),
                insertedAt: try time(item["inserted_at"]),
                updatedAt: try time(item["updated_at"])
            )
        }
    }

    static func readSessionFile(_ value: Any?) throws -> SessionFile {
        let item = try record(value)
        return SessionFile(
            id: try sessionId(item["id"]),
            title: try nullable(item["title"], string),
            currentMessageId: try count(item["current_message_id"]),
            insertedAt: try time(item["inserted_at"]),
            updatedAt: try time(item["updated_at"]),
            messages: try list(item["messages"], readMessage),
            pinned: item["pinned"] as? Bool ?? false,
            extras: Extras(item["vitro"])
        )
    }

    private static func readMessage(_ value: Any?) throws -> ChatMessage {
        let item = try record(value)
        let roleText = try oneOf(item["role"], ["USER", "ASSISTANT"])
        let statusText = try oneOf(item["status"], ["WIP", "FINISHED", "CONTENT_FILTER", "FAILED", "INCOMPLETE",
                                                    "CONTEXT_LENGTH_EXCEEDED", "TIMEOUT"])
        return ChatMessage(
            id: try count(item["id"]),
            parentId: try nullable(item["parent_id"], count),
            role: Role(rawValue: roleText)!,
            status: Status(rawValue: statusText)!,
            thinkingEnabled: try boolean(item["thinking_enabled"]),
            searchEnabled: try boolean(item["search_enabled"]),
            accumulatedTokenUsage: try count(item["accumulated_token_usage"]),
            insertedAt: try time(item["inserted_at"]),
            // A single incompatible fragment doesn't affect the rest of the message.
            fragments: try list(item["fragments"]) { try? readFragment($0) }.compactMap { $0 }
        )
    }

    private static func readSearchResult(_ value: Any?) throws -> SearchResult {
        let item = try record(value)
        return SearchResult(
            url: try string(item["url"]),
            title: try string(item["title"]),
            snippet: try string(item["snippet"]),
            publishedAt: try nullable(item["published_at"], time),
            siteName: try nullable(item["site_name"], string),
            siteIcon: item.keys.contains("site_icon") ? try nullable(item["site_icon"], string) : nil
        )
    }

    private static func readFileEntry(_ value: Any?) throws -> FileEntry {
        let item = try record(value)
        return FileEntry(
            id: try fileId(item["id"]),
            fileName: try string(item["file_name"]),
            fileSize: Int64(try count(item["file_size"])),
            tokenUsage: try nullable(item["token_usage"], count),
            insertedAt: try time(item["inserted_at"]),
            exportPath: try nullable(item["export_path"], string),
            isImage: try boolean(item["is_image"]),
            width: try nullable(item["width"], count),
            height: try nullable(item["height"], count)
        )
    }

    /// nil for fragment types that have no local representation.
    private static func readFragment(_ value: Any?) throws -> Fragment? {
        let item = try record(value)
        switch try string(item["type"]) {
        case "REQUEST":
            return .request(try string(item["content"]))
        case "RESPONSE":
            return .response(try string(item["content"]))
        case "TEMPLATE_RESPONSE":
            return .templateResponse(try string(item["content"]))
        case "THINK":
            return .think(content: try string(item["content"]), elapsedSecs: try nullable(item["elapsed_secs"], number))
        case "TOOL_SEARCH":
            let queries = try list(item["queries"], string)
            let results = try list(item["results"], readSearchResult)
            let status = item.keys.contains("status") ? try searchStatus(item["status"]) : nil
            try checkToolMetadata(item)
            return .toolSearch(queries: queries, results: results, status: status)
        case "TOOL_OPEN":
            let status = try searchStatus(item["status"])
            let url = try nullable(item["url"], string)
            let title = try nullable(item["title"], string)
            let snippet = item.keys.contains("snippet") ? try nullable(item["snippet"], string) : nil
            let siteName = item.keys.contains("site_name") ? try nullable(item["site_name"], string) : nil
            let publishedAt = try nullable(item["published_at"], time)
            try checkToolMetadata(item)
            return .toolOpen(status: status, url: url, title: title, snippet: snippet, siteName: siteName,
                             publishedAt: publishedAt)
        case "TOOL_FIND":
            let status = try oneOf(item["status"], ["WIP", "FINISHED", "NO_RESULT", "FAILED"])
            let pattern = item.keys.contains("pattern") ? try string(item["pattern"]) : nil
            try checkToolMetadata(item)
            return .toolFind(status: status, pattern: pattern)
        case "READ_LINK":
            return .readLink(try list(item["results"]) { value in
                let entry = try record(value)
                return ReadLinkResult(
                    url: entry.keys.contains("url") ? try string(entry["url"]) : nil,
                    title: entry.keys.contains("title") ? try nullable(entry["title"], string) : nil,
                    signature: try string(entry["signature"])
                )
            })
        case "FILE":
            return .file(try list(item["files"], readFileEntry))
        default:
            // TIP, CONTENT_RISK, PARTIAL_FILE_READ, TOOL_IMAGE_SEARCH and unknown types: not displayed.
            return nil
        }
    }
}

// MARK: - Encoding

private func orNull(_ value: Any?) -> Any { value ?? NSNull() }

extension HistoryArchive.Format {

    static func manifestJSON() -> Object { ["export_format_version": exportFormatVersion] }

    static func indexEntry(_ file: SessionFile) -> SessionIndexEntry {
        SessionIndexEntry(id: file.id, title: file.title, messageCount: file.messages.count,
                          insertedAt: file.insertedAt, updatedAt: file.updatedAt, pinned: file.pinned)
    }

    static func encode(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys])
    }
}

extension HistoryArchive.Format.SessionIndexEntry {
    var json: HistoryArchive.Format.Object {
        ["id": id, "title": orNull(title), "pinned": pinned, "message_count": messageCount,
         "inserted_at": insertedAt, "updated_at": updatedAt]
    }
}

extension HistoryArchive.Format.SessionFile {
    var json: HistoryArchive.Format.Object {
        var object: HistoryArchive.Format.Object = [
            "id": id, "title": orNull(title), "pinned": pinned, "current_message_id": currentMessageId,
            "inserted_at": insertedAt, "updated_at": updatedAt, "messages": messages.map(\.json),
        ]
        if extras != HistoryArchive.Format.Extras() { object["vitro"] = extras.json }
        return object
    }
}

extension HistoryArchive.Format.ChatMessage {
    var json: HistoryArchive.Format.Object {
        ["id": id, "parent_id": orNull(parentId), "role": role.rawValue, "status": status.rawValue,
         "thinking_enabled": thinkingEnabled, "search_enabled": searchEnabled,
         "accumulated_token_usage": accumulatedTokenUsage, "inserted_at": insertedAt,
         "fragments": fragments.map(\.json)]
    }
}

extension HistoryArchive.Format.Fragment {
    var json: HistoryArchive.Format.Object {
        switch self {
        case let .request(content):
            return ["type": "REQUEST", "content": content]
        case let .response(content):
            return ["type": "RESPONSE", "content": content]
        case let .templateResponse(content):
            return ["type": "TEMPLATE_RESPONSE", "content": content]
        case let .think(content, elapsedSecs):
            let elapsed: Any = elapsedSecs.flatMap { $0.isFinite ? $0 : nil } ?? NSNull()
            return ["type": "THINK", "content": content, "elapsed_secs": elapsed]
        case let .toolSearch(queries, results, status):
            var object: HistoryArchive.Format.Object = [
                "type": "TOOL_SEARCH",
                "queries": queries,
                "results": results.map { result -> HistoryArchive.Format.Object in
                    ["url": result.url, "title": result.title, "snippet": result.snippet,
                     "published_at": orNull(result.publishedAt), "site_name": orNull(result.siteName),
                     "site_icon": orNull(result.siteIcon)]
                },
            ]
            if let status { object["status"] = status }
            return object
        case let .toolOpen(status, url, title, snippet, siteName, publishedAt):
            return ["type": "TOOL_OPEN", "status": status, "url": orNull(url), "title": orNull(title),
                    "snippet": orNull(snippet), "site_name": orNull(siteName),
                    "published_at": orNull(publishedAt)]
        case let .toolFind(status, pattern):
            var object: HistoryArchive.Format.Object = ["type": "TOOL_FIND", "status": status]
            if let pattern { object["pattern"] = pattern }
            return object
        case let .readLink(results):
            return ["type": "READ_LINK", "results": results.map { result -> HistoryArchive.Format.Object in
                var object: HistoryArchive.Format.Object = ["title": orNull(result.title),
                                                            "signature": result.signature]
                if let url = result.url { object["url"] = url }
                return object
            }]
        case let .file(files):
            return ["type": "FILE", "files": files.map { file -> HistoryArchive.Format.Object in
                ["id": file.id, "file_name": file.fileName, "file_size": file.fileSize,
                 "token_usage": orNull(file.tokenUsage), "inserted_at": file.insertedAt,
                 "export_path": orNull(file.exportPath), "is_image": file.isImage,
                 "width": orNull(file.width), "height": orNull(file.height)]
            }]
        }
    }
}

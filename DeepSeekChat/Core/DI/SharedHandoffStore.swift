import Foundation

/// Attachment metadata persisted alongside a Share Extension handoff payload inside the App Group container.
struct SharedHandoffAttachment: Codable, Hashable, Sendable {
    var filename: String
    var mimeType: String
    var relativePath: String
    var isImage: Bool
}

/// Serializable payload written by the Share Extension and consumed into a clean new chat draft by the host app.
struct SharedHandoffPayload: Codable, Hashable, Sendable {
    var id: String
    var createdAt: Date
    var text: String?
    var url: String?
    var pageTitle: String?
    var attachments: [SharedHandoffAttachment]

    init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        text: String? = nil,
        url: String? = nil,
        pageTitle: String? = nil,
        attachments: [SharedHandoffAttachment] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.url = url
        self.pageTitle = pageTitle
        self.attachments = attachments
    }
}

struct SharedHandoffFileData: Sendable {
    var filename: String
    var mimeType: String
    var data: Data
    var isImage: Bool
}

/// Manages handoff packages passed from the iOS Share Extension via the configured App Group to the main app.
struct SharedHandoffStore: Sendable {
    static var appGroupIdentifier: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "VitroAppGroupIdentifier") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("$(") {
                return trimmed
            }
        }
        if let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            let rootId: String
            if let range = bundleId.range(of: ".ShareExtension", options: [.anchored, .backwards]) {
                rootId = String(bundleId[..<range.lowerBound])
            } else if let range = bundleId.range(of: ".Widgets", options: [.anchored, .backwards]) {
                rootId = String(bundleId[..<range.lowerBound])
            } else {
                rootId = bundleId
            }
            return "group.\(rootId)"
        }
        return "group.org.vitrochat.app"
    }
    private static let directoryName = "ShareHandoffs"
    private static let payloadFileName = "payload.json"
    private static let defaultMaxAge: TimeInterval = 24 * 60 * 60

    private let baseDirectory: URL?

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            self.baseDirectory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)
        }
    }

    var isAvailable: Bool { baseDirectory != nil }

    private var handoffsRoot: URL? {
        baseDirectory?.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    private func validatedPackageURL(for id: String) -> URL? {
        guard !id.isEmpty,
              !id.contains("/"),
              !id.contains("\\"),
              !id.contains("..") else { return nil }
        return handoffsRoot?.appendingPathComponent(id, isDirectory: true)
    }

    /// Saves the payload and any referenced binary attachments into `<AppGroup>/ShareHandoffs/<id>/`
    /// and returns `vitro://share?id=<id>` on success.
    @discardableResult
    func save(
        id: String = UUID().uuidString,
        text: String? = nil,
        url: String? = nil,
        pageTitle: String? = nil,
        files: [SharedHandoffFileData] = [],
        now: Date = Date()
    ) -> URL? {
        guard let root = handoffsRoot,
              let packageDir = validatedPackageURL(for: id) else { return nil }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            pruneStale(olderThan: Self.defaultMaxAge, now: now)
            try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)

            var savedAttachments: [SharedHandoffAttachment] = []
            for (index, item) in files.enumerated() {
                let sanitized = Self.sanitizeFilename(item.filename, fallbackIndex: index)
                let relative = "\(index)-\(sanitized)"
                let destURL = packageDir.appendingPathComponent(relative)
                try item.data.write(to: destURL, options: .atomic)
                savedAttachments.append(
                    SharedHandoffAttachment(
                        filename: sanitized,
                        mimeType: item.mimeType,
                        relativePath: relative,
                        isImage: item.isImage
                    )
                )
            }

            let payload = SharedHandoffPayload(
                id: id,
                createdAt: now,
                text: text?.trimmingCharacters(in: .whitespacesAndNewlines),
                url: url?.trimmingCharacters(in: .whitespacesAndNewlines),
                pageTitle: pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                attachments: savedAttachments
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let jsonData = try encoder.encode(payload)
            try jsonData.write(to: packageDir.appendingPathComponent(Self.payloadFileName), options: .atomic)
            return URL(string: "vitro://share?id=\(id)")
        } catch {
            try? fm.removeItem(at: packageDir)
            return nil
        }
    }

    /// Loads and removes the handoff package for `id` so shared items are imported at most once.
    func consume(id: String) -> (payload: SharedHandoffPayload, files: [(attachment: SharedHandoffAttachment, data: Data)])? {
        guard let packageDir = validatedPackageURL(for: id) else { return nil }
        let fm = FileManager.default
        let payloadURL = packageDir.appendingPathComponent(Self.payloadFileName)
        guard let jsonData = try? Data(contentsOf: payloadURL) else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(SharedHandoffPayload.self, from: jsonData) else {
            try? fm.removeItem(at: packageDir)
            return nil
        }

        var loadedFiles: [(attachment: SharedHandoffAttachment, data: Data)] = []
        for attachment in payload.attachments {
            guard !attachment.relativePath.contains("/"),
                  !attachment.relativePath.contains("..") else { continue }
            let fileURL = packageDir.appendingPathComponent(attachment.relativePath)
            if let data = try? Data(contentsOf: fileURL) {
                loadedFiles.append((attachment: attachment, data: data))
            }
        }
        try? fm.removeItem(at: packageDir)
        return (payload: payload, files: loadedFiles)
    }

    func pruneStale(olderThan maxAge: TimeInterval = 24 * 60 * 60, now: Date = Date()) {
        guard let root = handoffsRoot else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        let cutoff = now.addingTimeInterval(-maxAge)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }

    /// Builds a clean editable prompt string combining shared page title, URL, and excerpted text without duplication.
    static func composePrompt(from payload: SharedHandoffPayload) -> String {
        let title = (payload.pageTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = (payload.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (payload.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var parts: [String] = []
        if !title.isEmpty && title != url && !text.contains(title) {
            parts.append(title)
        }
        if !url.isEmpty && !text.contains(url) {
            parts.append(url)
        }
        if !text.isEmpty {
            parts.append(text)
        }
        return parts.joined(separator: "\n\n")
    }

    private static func sanitizeFilename(_ raw: String, fallbackIndex: Int) -> String {
        let leaf = (raw as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if leaf.isEmpty || leaf == "." || leaf == ".." {
            return "SharedItem_\(fallbackIndex + 1)"
        }
        return leaf
    }
}

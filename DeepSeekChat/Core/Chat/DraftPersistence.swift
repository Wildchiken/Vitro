import Foundation

/// Serializable metadata for an unsent draft attachment stored alongside `drafts.json`.
struct PersistedDraftAttachment: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var mimeType: String
    var isImage: Bool
}

/// Atomic JSON & binary persistence for unsent per-session / per-window draft text and attachments
/// (`Application Support/ChatData/drafts.json`, `draft_attachments.json`, and `DraftAttachments/<id>`).
struct DraftPersistence: Sendable {
    let fileURL: URL

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ChatData", isDirectory: true)
            .appendingPathComponent("drafts.json")
    }

    var attachmentsIndexURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("draft_attachments.json")
    }

    var attachmentsDirectoryURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("DraftAttachments", isDirectory: true)
    }

    init(fileURL: URL = defaultURL) {
        self.fileURL = fileURL
    }

    func load() -> [String: String] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    @discardableResult
    func save(_ texts: [String: String]) -> Bool {
        let nonEmpty = texts.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let fm = FileManager.default
        if nonEmpty.isEmpty {
            try? fm.removeItem(at: fileURL)
            return true
        }
        let dir = fileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(nonEmpty)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func attachmentFileURL(for id: String) -> URL? {
        guard !id.isEmpty, !id.contains("/"), !id.contains("\\"), !id.contains("..") else { return nil }
        return attachmentsDirectoryURL.appendingPathComponent(id)
    }

    @discardableResult
    func saveAttachmentData(_ data: Data, id: String) -> Bool {
        guard let url = attachmentFileURL(for: id) else { return false }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: attachmentsDirectoryURL, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func loadAttachmentData(id: String) -> Data? {
        guard let url = attachmentFileURL(for: id) else { return nil }
        return try? Data(contentsOf: url)
    }

    func removeAttachmentData(id: String) {
        guard let url = attachmentFileURL(for: id) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func loadAttachments() -> [String: [PersistedDraftAttachment]] {
        guard let data = try? Data(contentsOf: attachmentsIndexURL),
              let decoded = try? JSONDecoder().decode([String: [PersistedDraftAttachment]].self, from: data) else {
            return [:]
        }
        return decoded.filter { !$0.value.isEmpty }
    }

    @discardableResult
    func saveAttachments(_ map: [String: [PersistedDraftAttachment]]) -> Bool {
        let nonEmpty = map.filter { !$0.value.isEmpty }
        let fm = FileManager.default
        if nonEmpty.isEmpty {
            try? fm.removeItem(at: attachmentsIndexURL)
            try? fm.removeItem(at: attachmentsDirectoryURL)
            return true
        }
        let dir = attachmentsIndexURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(nonEmpty)
            try data.write(to: attachmentsIndexURL, options: .atomic)
            let liveIds = Set(nonEmpty.values.flatMap { $0.map(\.id) })
            pruneUnusedAttachmentFiles(keeping: liveIds)
            return true
        } catch {
            return false
        }
    }

    func pruneUnusedAttachmentFiles(keeping liveIds: Set<String>) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: attachmentsDirectoryURL, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries where !liveIds.contains(entry.lastPathComponent) {
            try? fm.removeItem(at: entry)
        }
    }
}

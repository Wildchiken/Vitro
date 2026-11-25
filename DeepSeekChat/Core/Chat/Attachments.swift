import Foundation
import Observation
import UniformTypeIdentifiers
import UIKit

/// A file chosen by the user, before it becomes a draft attachment.
struct PendingFile: Sendable {
    var name: String
    var data: Data
    var mimeType: String
    var thumbnail: UIImage? = nil

    var isImage: Bool { mimeType.hasPrefix("image/") }
}

/// Upload rules (port of chat-demo `attachments.ts`).
enum AttachmentRules {
    /// Single-file limit, same as the Files API.
    static let maxSizeMB = 64
    /// Files uploaded as user_data (plain text, code, spreadsheets, e-books) have a smaller limit.
    static let maxUserDataSizeMB = 32
    static let maxCount = 50
    /// Concurrent uploads.
    static let maxConcurrent = 3

    /// Documents that need server-side layout recognition.
    private static let layoutRecognitionExts: Set<String> = ["pdf", "doc", "docx", "ppt", "pptx"]

    /// Lower-cased extension without the dot; empty when none.
    static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    static func isAccepted(_ name: String) -> Bool {
        UploadExtensions.all.contains(fileExtension(name))
    }

    /// Images send no purpose; PDF/Word/PPT use layout recognition; the rest is user_data.
    static func purpose(name: String, isImage: Bool) -> FilePurpose? {
        if isImage { return nil }
        return layoutRecognitionExts.contains(fileExtension(name)) ? .richLayoutRecognition : .userData
    }

    static func maxSizeMB(name: String, isImage: Bool) -> Int {
        purpose(name: name, isImage: isImage) == .userData ? maxUserDataSizeMB : maxSizeMB
    }

    /// Format → size → count; any failure rejects the whole batch.
    static func validate(_ files: [PendingFile], currentCount: Int) -> LocalMessage? {
        if files.contains(where: { !isAccepted($0.name) }) {
            return LocalMessage("uploadUnsupportedFormat")
        }
        if let oversized = files.first(where: { $0.data.count > maxSizeMB(name: $0.name, isImage: $0.isImage) * 1024 * 1024 }) {
            return LocalMessage("uploadMaxMBSize", ["size": String(maxSizeMB(name: oversized.name, isImage: oversized.isImage))])
        }
        if currentCount + files.count > maxCount {
            return LocalMessage("uploadMaxFiles", ["count": String(maxCount)])
        }
        return nil
    }

    /// MIME from the extension (UTType), falling back to octet-stream.
    static func mimeType(for name: String) -> String {
        let ext = fileExtension(name)
        if let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType { return mime }
        return ext.isEmpty ? "application/octet-stream" : "application/octet-stream"
    }

    /// Upper-cased extension for card metadata.
    static func displayExtension(_ name: String) -> String { fileExtension(name).uppercased() }

    static func formatSize(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB"]
        var value = Double(bytes) / 1024
        var unit = 0
        while value >= 1024 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return value < 10 ? String(format: "%.1f %@", value, units[unit]) : "\(Int(value.rounded())) \(units[unit])"
    }
}

enum UploadTaskState: Equatable, Sendable {
    case uploading
    case done(serverId: String)
    case error(LocalMessage, retryable: Bool)
}

/// Upload tasks keyed by the attachment's local id: uploads start as soon as a file is picked and are
/// reused on send — never uploaded twice. Imported attachments have no task and upload before sending.
@MainActor
@Observable
final class UploadManager: FileUploading {
    static let shared = UploadManager()

    private(set) var tasks: [String: UploadTaskState] = [:]
    /// Quota failure explanation to toast (file count / storage limit).
    var quotaNotice: LocalMessage?

    @ObservationIgnored private let client: any DeepSeekClientProtocol
    @ObservationIgnored private let settings: any SettingsProviding
    @ObservationIgnored private var inFlight: [String: Task<String, Error>] = [:]
    @ObservationIgnored private var running = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        client: any DeepSeekClientProtocol = LiveDeepSeekClient(),
        settings: (any SettingsProviding)? = nil
    ) {
        self.client = client
        self.settings = settings ?? AppSettings.shared
    }

    private func acquire() async {
        if running < AttachmentRules.maxConcurrent {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    func serverId(for id: String) -> String? {
        if case let .done(serverId) = tasks[id] { return serverId }
        return nil
    }

    /// Starts (or joins an in-flight) upload and returns the server file_id.
    @discardableResult
    func upload(id: String, data: Data, name: String, isImage: Bool, mimeType: String) async throws -> String {
        if let task = inFlight[id] { return try await task.value }
        let config = settings.apiConfig
        let client = client
        tasks[id] = .uploading
        let task = Task<String, Error> { [weak self] in
            guard let self else { throw CancellationError() }
            await self.acquire()
            defer { self.release() }
            try Task.checkCancellation()
            let object = try await client.uploadFile(
                config, data: data, filename: name, mimeType: mimeType,
                purpose: AttachmentRules.purpose(name: name, isImage: isImage))
            return object.id
        }
        inFlight[id] = task
        defer {
            if inFlight[id] == task { inFlight[id] = nil }
        }
        do {
            let serverId = try await task.value
            if inFlight[id] == task { tasks[id] = .done(serverId: serverId) }
            return serverId
        } catch {
            if inFlight[id] == task {
                if task.isCancelled || error is CancellationError {
                    tasks[id] = nil
                } else {
                    tasks[id] = .error(APIErrors.describeUploadError(error), retryable: APIErrors.isRetryable(error))
                    if let notice = APIErrors.describeUploadQuota(error) { quotaNotice = notice }
                }
            }
            throw error
        }
    }

    func cancel(_ id: String) {
        inFlight[id]?.cancel()
        inFlight[id] = nil
        tasks[id] = nil
    }

    func cancelAll() {
        for id in Array(inFlight.keys) + Array(tasks.keys) { cancel(id) }
    }
}

// MARK: - Drafts

struct DraftAttachment: Identifiable {
    /// Local id: key of the stored original and of the upload task.
    var id: String
    var name: String
    var data: Data
    var mimeType: String
    var isImage: Bool
    var thumbnail: UIImage?

    var size: Int64 { Int64(data.count) }
}

struct Draft {
    var text = ""
    var attachments: [DraftAttachment] = []

    var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
}

/// Unsent input per conversation (persisting unsent text safely across termination). The key `nil` is the new-chat draft.
@MainActor
@Observable
final class DraftStore: DraftPreparing {
    static let shared = DraftStore()

    private(set) var drafts: [String: Draft] = [:]
    private static let newChatKey = "__new__"
    @ObservationIgnored private let uploaderProvider: (() -> any FileUploading)?
    @ObservationIgnored private let persistence: DraftPersistence?
    @ObservationIgnored private var persistTask: Task<Void, Never>?

    init(
        uploads: (any FileUploading)? = nil,
        persistence: DraftPersistence? = DraftPersistence()
    ) {
        if let uploads {
            self.uploaderProvider = { uploads }
        } else {
            self.uploaderProvider = nil
        }
        self.persistence = persistence
        if let saved = persistence?.load(), !saved.isEmpty {
            var restored: [String: Draft] = [:]
            for (key, text) in saved {
                restored[key] = Draft(text: text, attachments: [])
            }
            self.drafts = restored
        }
    }

    private var uploader: any FileUploading {
        uploaderProvider?() ?? UploadManager.shared
    }

    private func key(_ sessionId: String?) -> String { sessionId ?? Self.newChatKey }

    func draft(for sessionId: String?) -> Draft { drafts[key(sessionId)] ?? Draft() }

    private func update(_ sessionId: String?, _ change: (inout Draft) -> Void) {
        var draft = draft(for: sessionId)
        change(&draft)
        drafts[key(sessionId)] = draft.isEmpty ? nil : draft
    }

    func setText(_ text: String, for sessionId: String?) {
        update(sessionId) { $0.text = text }
        schedulePersist()
    }

    /// Validates the batch, then adds previews and starts uploading.
    func addFiles(_ files: [PendingFile], to sessionId: String?) -> LocalMessage? {
        guard !files.isEmpty else { return nil }
        if let error = AttachmentRules.validate(files, currentCount: draft(for: sessionId).attachments.count) {
            return error
        }
        let added = files.map { file in
            DraftAttachment(id: IDGenerator.make(), name: file.name, data: file.data, mimeType: file.mimeType,
                            isImage: file.isImage, thumbnail: file.thumbnail ?? (file.isImage ? Self.thumbnail(file.data) : nil))
        }
        update(sessionId) { $0.attachments += added }
        added.forEach(startUpload)
        return nil
    }

    private func startUpload(_ attachment: DraftAttachment) {
        let uploader = uploader
        Task {
            _ = try? await uploader.upload(
                id: attachment.id, data: attachment.data, name: attachment.name,
                isImage: attachment.isImage, mimeType: attachment.mimeType)
        }
    }

    func retry(_ attachmentId: String, in sessionId: String?) {
        guard let attachment = draft(for: sessionId).attachments.first(where: { $0.id == attachmentId }) else { return }
        startUpload(attachment)
    }

    func remove(_ attachmentId: String, from sessionId: String?) {
        uploader.cancel(attachmentId)
        update(sessionId) { $0.attachments.removeAll { $0.id == attachmentId } }
    }

    struct Prepared {
        var text: String
        var files: [(attachment: FileAttachment, data: Data)]
    }

    /// Shared rule for the send button and submission: has content, and every attachment uploaded.
    func prepare(_ sessionId: String?) -> Prepared? {
        let draft = draft(for: sessionId)
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty && draft.attachments.isEmpty { return nil }
        var files: [(FileAttachment, Data)] = []
        for attachment in draft.attachments {
            guard let serverId = uploader.serverId(for: attachment.id) else { return nil }
            files.append((FileAttachment(id: attachment.id, serverId: serverId, name: attachment.name,
                                         size: attachment.size, isImage: attachment.isImage,
                                         mimeType: attachment.mimeType), attachment.data))
        }
        return Prepared(text: text, files: files)
    }

    func prepareDraft(_ sessionId: String?) -> PreparedDraft? {
        prepare(sessionId).map { PreparedDraft(text: $0.text, files: $0.files) }
    }

    /// After sending, originals and serverIds belong to the session; keep the finished upload state.
    func clearSent(_ sessionId: String?) {
        drafts[key(sessionId)] = nil
        schedulePersist()
    }

    /// After deleting a session or replacing history: drop the draft and cancel its uploads.
    func clear(_ sessionId: String?) {
        draft(for: sessionId).attachments.forEach { uploader.cancel($0.id) }
        drafts[key(sessionId)] = nil
        schedulePersist()
    }

    func clearAll() {
        for draft in drafts.values {
            draft.attachments.forEach { uploader.cancel($0.id) }
        }
        drafts = [:]
        schedulePersist()
    }

    /// Writes pending unsent draft text immediately (called when backgrounding).
    func flush() {
        persistTask?.cancel()
        persistTask = nil
        guard let persistence else { return }
        let snapshot = drafts.reduce(into: [String: String]()) { result, entry in
            let trimmed = entry.value.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result[entry.key] = entry.value.text
            }
        }
        persistence.save(snapshot)
    }

    private func schedulePersist() {
        guard persistence != nil else { return }
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    nonisolated static func thumbnail(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingThumbnail(of: CGSize(width: 240, height: 240)) ?? image
    }
}

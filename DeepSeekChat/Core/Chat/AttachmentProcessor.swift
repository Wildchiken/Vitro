import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Off-main-thread attachment loading for `ChatInputBar`.
///
/// Every image source (Photos, paste, drag & drop, camera) goes through `SharedImageNormalizer`, the same code the
/// Share Extension uses: PNG/JPEG/GIF/WebP pass through when they are small enough, HEIC/TIFF and the like become
/// JPEG (or PNG when transparent), and anything over 4096 px on the long edge is downscaled.
enum AttachmentProcessor {
    nonisolated static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    /// Scratch directory for normalized images; each item's file is read back and deleted right away.
    nonisolated private static func scratchDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AttachmentNormalize", isDirectory: true)
    }

    /// Normalizes image bytes into an upload-ready file. Returns nil when the data is not a decodable image.
    nonisolated static func normalizedImage(data: Data, suggestedName: String?, index: Int) -> PendingFile? {
        guard let result = SharedImageNormalizer.normalizeData(
            data,
            suggestedName: suggestedName,
            fallbackIndex: index,
            destinationDirectory: scratchDirectory()
        ) else { return nil }
        return readBack(result)
    }

    /// Normalizes an image file on disk into an upload-ready file. Returns nil when it is not a decodable image.
    nonisolated static func normalizedImage(at url: URL, suggestedName: String?, index: Int) -> PendingFile? {
        guard let result = SharedImageNormalizer.normalizeFile(
            at: url,
            suggestedName: suggestedName,
            fallbackIndex: index,
            destinationDirectory: scratchDirectory()
        ) else { return nil }
        return readBack(result)
    }

    nonisolated private static func readBack(_ result: SharedImageNormalizer.Result) -> PendingFile? {
        defer { try? FileManager.default.removeItem(at: result.fileURL) }
        guard let data = try? Data(contentsOf: result.fileURL) else { return nil }
        return PendingFile(
            name: result.filename,
            data: data,
            mimeType: result.mimeType,
            thumbnail: DraftStore.thumbnail(data)
        )
    }

    /// Loads selected Photos items and normalizes them off the main thread.
    static func loadPhotos(_ items: [PhotosPickerItem]) async -> (files: [PendingFile], hadFailure: Bool) {
        var rawItems: [(index: Int, data: Data)] = []
        var hadFailure = false
        for (index, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                hadFailure = true
                continue
            }
            rawItems.append((index, data))
        }
        let files: [PendingFile] = await Task.detached(priority: .userInitiated) {
            let stamp = timestamp()
            return rawItems.compactMap { entry in
                normalizedImage(data: entry.data, suggestedName: "IMG_\(stamp)_\(entry.index + 1)", index: entry.index)
            }
        }.value
        return (files, hadFailure || files.count < rawItems.count)
    }

    /// Camera capture: JPEG-encode and downscale off the main thread.
    static func loadCameraImage(_ image: UIImage) async -> PendingFile? {
        await Task.detached(priority: .userInitiated) {
            guard let data = image.jpegData(compressionQuality: 0.9) else { return nil }
            return normalizedImage(data: data, suggestedName: "IMG_\(timestamp())", index: 0)
        }.value
    }

    /// Reads security-scoped URLs and generates thumbnails off the main thread.
    static func loadFiles(_ urls: [URL]) async -> (files: [PendingFile], hadFailure: Bool) {
        await Task.detached(priority: .userInitiated) {
            var loaded: [PendingFile] = []
            var failed = false
            for (index, url) in urls.enumerated() {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let file = loadFile(at: url, suggestedName: url.lastPathComponent, index: index) {
                    loaded.append(file)
                } else {
                    failed = true
                }
            }
            return (loaded, failed)
        }.value
    }

    /// One file on disk: images are normalized (HEIC → JPEG, oversized → downscaled); other files are read as-is.
    nonisolated private static func loadFile(at url: URL, suggestedName: String?, index: Int) -> PendingFile? {
        let name = resolvedName(suggestedName: suggestedName, url: url)
        let type = UTType(filenameExtension: url.pathExtension) ?? UTType(filenameExtension: AttachmentRules.fileExtension(name))
        if let type, type.conforms(to: .image), type != .svg {
            // An image that ImageIO cannot decode is unreadable; uploading its raw bytes would only fail server-side.
            return normalizedImage(at: url, suggestedName: name, index: index)
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let mime = AttachmentRules.mimeType(for: name)
        let thumb = mime.hasPrefix("image/") ? DraftStore.thumbnail(data) : nil
        return PendingFile(name: name, data: data, mimeType: mime, thumbnail: thumb)
    }

    /// Keeps the suggested name but makes sure it ends in the real file extension
    /// ("Screenshot 2026.11.29" must not be read as a ".29" file).
    nonisolated static func resolvedName(suggestedName: String?, url: URL) -> String {
        let fileExt = url.pathExtension
        let trimmed = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return url.lastPathComponent }
        guard !fileExt.isEmpty else { return trimmed }
        if AttachmentRules.fileExtension(trimmed) == fileExt.lowercased() { return trimmed }
        return trimmed + "." + fileExt
    }

    /// The type to load from a provider, or nil when the provider carries no file or image (plain copied text or a web
    /// link: those belong in the text field, not in the attachment row).
    nonisolated static func attachableType(for provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        let images = types.filter { $0.conforms(to: .image) }
        // Prefer a web format the API takes as-is, then any image (HEIC is converted later).
        let preferred: [UTType] = [.png, .jpeg, .gif, .webP]
        if let web = preferred.first(where: { images.contains($0) }) { return web }
        if let image = images.first { return image }
        let isTextOrLink: (UTType) -> Bool = { $0.conforms(to: .text) || $0.conforms(to: .url) }
        if let file = types.first(where: { $0.conforms(to: .data) && !isTextOrLink($0) }) { return file }
        // A copied text file (.txt, .md, code) is only text by type; it is a file when it has a name.
        if provider.suggestedName != nil, let text = types.first(where: { $0.conforms(to: .text) && !$0.conforms(to: .url) }) {
            return text
        }
        return nil
    }

    /// Reads drag-and-drop or pasteboard `NSItemProvider` payloads. Providers without a file or image are skipped
    /// silently (`skippedText`), not reported as failures.
    static func loadDropped(_ providers: [NSItemProvider]) async -> (files: [PendingFile], hadFailure: Bool, skippedText: Int) {
        var files: [PendingFile] = []
        var hadFailure = false
        var skippedText = 0
        let stamp = timestamp()
        for (index, provider) in providers.enumerated() {
            guard let type = attachableType(for: provider) else {
                skippedText += 1
                continue
            }
            // Pasteboard items usually carry no name; without one the file would show its random temp-file name.
            let suggestedName = provider.suggestedName ?? "Pasted_\(stamp)_\(index + 1)"
            let file: PendingFile? = await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                    // The URL is only valid inside this callback, which runs on a background queue.
                    guard let url else {
                        continuation.resume(returning: nil)
                        return
                    }
                    var name = suggestedName
                    if url.pathExtension.isEmpty, let ext = type.preferredFilenameExtension,
                       AttachmentRules.fileExtension(name).isEmpty || !AttachmentRules.isAccepted(name) {
                        name += "." + ext
                    }
                    continuation.resume(returning: loadFile(at: url, suggestedName: name, index: index))
                }
            }
            if let file { files.append(file) } else { hadFailure = true }
        }
        return (files, hadFailure, skippedText)
    }

    /// Pasteboard images that are only available as `UIImage` (no file representation), encoded off the main thread.
    static func loadPastedImages(_ images: [UIImage]) async -> [PendingFile] {
        await Task.detached(priority: .userInitiated) {
            let stamp = timestamp()
            return images.enumerated().compactMap { index, image in
                guard let data = image.pngData() else { return nil }
                return normalizedImage(data: data, suggestedName: "PASTE_\(stamp)_\(index + 1)", index: index)
            }
        }.value
    }

    /// Whether the pasteboard holds something the attachment row can take. Uses type metadata only, so it never
    /// triggers the system "pasted from" notice.
    static func pasteboardHasAttachableContent(_ pasteboard: UIPasteboard = .general) -> Bool {
        if pasteboard.hasImages { return true }
        return pasteboard.types.contains { identifier in
            guard let type = UTType(identifier) else { return false }
            if type == .fileURL { return true }
            return type.conforms(to: .data) && !type.conforms(to: .text) && !type.conforms(to: .url)
        }
    }
}

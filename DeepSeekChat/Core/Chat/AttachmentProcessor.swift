import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Off-main-thread attachment loading and HEIC-to-JPEG conversion for `ChatInputBar`.
enum AttachmentProcessor {
    nonisolated static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    /// Loads selected Photos items and normalizes non-web image formats (like HEIC) into JPEG off the main thread.
    static func loadPhotos(_ items: [PhotosPickerItem]) async -> (files: [PendingFile], hadFailure: Bool) {
        var rawItems: [(index: Int, data: Data, ext: String?, mime: String?)] = []
        var hadFailure = false
        for (index, item) in items.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                hadFailure = true
                continue
            }
            let type = item.supportedContentTypes.first
            rawItems.append((index, data, type?.preferredFilenameExtension, type?.preferredMIMEType))
        }
        let files: [PendingFile] = await Task.detached(priority: .userInitiated) {
            let stamp = timestamp()
            return rawItems.compactMap { entry in
                let base = "IMG_\(stamp)_\(entry.index + 1)"
                if let ext = entry.ext,
                   ["png", "jpg", "jpeg", "gif", "webp"].contains(ext.lowercased()),
                   let mime = entry.mime {
                    return PendingFile(
                        name: "\(base).\(ext)",
                        data: entry.data,
                        mimeType: mime,
                        thumbnail: DraftStore.thumbnail(entry.data)
                    )
                } else if SharedImageNormalizer.imageHasAlpha(data: entry.data),
                          let image = UIImage(data: entry.data),
                          let png = image.pngData() {
                    return PendingFile(
                        name: "\(base).png",
                        data: png,
                        mimeType: "image/png",
                        thumbnail: DraftStore.thumbnail(png)
                    )
                } else if let image = UIImage(data: entry.data), let jpeg = image.jpegData(compressionQuality: 0.88) {
                    return PendingFile(
                        name: "\(base).jpg",
                        data: jpeg,
                        mimeType: "image/jpeg",
                        thumbnail: DraftStore.thumbnail(jpeg)
                    )
                }
                return nil
            }
        }.value
        return (files, hadFailure || files.count < rawItems.count)
    }

    /// Reads security-scoped URLs and generates thumbnails off the main thread.
    static func loadFiles(_ urls: [URL]) async -> (files: [PendingFile], hadFailure: Bool) {
        await Task.detached(priority: .userInitiated) {
            var loaded: [PendingFile] = []
            var failed = false
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else {
                    failed = true
                    continue
                }
                let name = url.lastPathComponent
                let mime = AttachmentRules.mimeType(for: name)
                let thumb = mime.hasPrefix("image/") ? DraftStore.thumbnail(data) : nil
                loaded.append(PendingFile(name: name, data: data, mimeType: mime, thumbnail: thumb))
            }
            return (loaded, failed)
        }.value
    }

    /// Reads drag-and-drop `NSItemProvider` payloads (iPad / multitasking).
    static func loadDropped(_ providers: [NSItemProvider]) async -> (files: [PendingFile], hadFailure: Bool) {
        var files: [PendingFile] = []
        var hadFailure = false
        for provider in providers {
            let suggestedName = provider.suggestedName
            let file: PendingFile? = await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _ in
                    guard let url, let data = try? Data(contentsOf: url) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let name = suggestedName.map { name in
                        name.contains(".") ? name : name + "." + url.pathExtension
                    } ?? url.lastPathComponent
                    let mime = AttachmentRules.mimeType(for: name)
                    let thumb = mime.hasPrefix("image/") ? DraftStore.thumbnail(data) : nil
                    continuation.resume(returning: PendingFile(name: name, data: data, mimeType: mime, thumbnail: thumb))
                }
            }
            if let file { files.append(file) } else { hadFailure = true }
        }
        return (files, hadFailure)
    }
}

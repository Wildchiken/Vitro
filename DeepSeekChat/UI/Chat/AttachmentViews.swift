import SwiftUI
import QuickLook

// MARK: - File icon

enum FileIcon {
    static func symbol(for name: String, isImage: Bool) -> (String, Color) {
        if isImage { return ("photo", .teal) }
        switch AttachmentRules.fileExtension(name) {
        case "pdf": return ("doc.richtext.fill", .red)
        case "doc", "docx", "rtf", "odt": return ("doc.text.fill", .blue)
        case "xls", "xlsx", "csv", "tsv", "numbers", "ods": return ("tablecells.fill", .green)
        case "ppt", "pptx", "key", "odp": return ("rectangle.on.rectangle.angled.fill", .orange)
        case "txt", "md", "log": return ("doc.plaintext.fill", .gray)
        case "epub", "mobi", "azw3": return ("book.closed.fill", .brown)
        case "html", "htm", "xml", "json", "yaml", "yml", "js", "ts", "py", "swift", "java", "c", "cpp", "h",
             "go", "rs", "rb", "php", "css", "sh", "kt", "sql":
            return ("chevron.left.forwardslash.chevron.right", .indigo)
        default: return ("doc.fill", .gray)
        }
    }
}

/// Compact file card: icon, name, "PDF · 1.2 MB" or a status line.
struct FileCardView: View {
    var name: String
    var isImage: Bool
    var size: Int64
    var status: String?
    var statusIsError = false

    var body: some View {
        let (symbol, color) = FileIcon.symbol(for: name, isImage: isImage)
        HStack(spacing: DSSpacing.md) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(DSFont.meta.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(status ?? [AttachmentRules.displayExtension(name), AttachmentRules.formatSize(size)]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(statusIsError ? Color.errorText : Color.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(DSSpacing.sm)
        .padding(.trailing, DSSpacing.xs)
        .frame(width: 210, alignment: .leading)
        .background(Color.subtleFill, in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
    }
}

// MARK: - Draft attachments (input bar)

struct DraftAttachmentsRow: View {
    var draftKey: String
    var attachments: [DraftAttachment]
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    card(attachment)
                }
            }
            .padding(.top, 6)
            .padding(.trailing, 6)
        }
    }

    private func card(_ attachment: DraftAttachment) -> some View {
        let state = container.uploads.tasks[attachment.id]
        let isError: Bool = if case .error = state { true } else { false }
        let retryable: Bool = if case let .error(_, retryable) = state { retryable } else { false }
        let statusText: String? = switch state {
        case .uploading?: tr("uploadFileStatusUploading")
        case let .error(message, retryable)?: retryable ? tr("uploadRetry", ["message": message.text]) : message.text
        default: nil
        }
        return ZStack(alignment: .topTrailing) {
            Group {
                if attachment.isImage, let thumbnail = attachment.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
                        .overlay {
                            if state == .uploading {
                                RoundedRectangle(cornerRadius: DSRadius.small).fill(.black.opacity(0.35))
                                ProgressView().tint(.white)
                            } else if isError {
                                RoundedRectangle(cornerRadius: DSRadius.small).fill(.black.opacity(0.45))
                                Image(systemName: retryable ? "arrow.clockwise" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(.white)
                            }
                        }
                } else {
                    FileCardView(name: attachment.name, isImage: attachment.isImage, size: attachment.size,
                                 status: statusText, statusIsError: isError)
                        .overlay(alignment: .trailing) {
                            if state == .uploading { ProgressView().controlSize(.small).padding(.trailing, 10) }
                        }
                }
            }
            // Thumbnails carry no text, so VoiceOver (and UI tests) need the file name spelled out.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(statusText.map { "\(attachment.name), \($0)" } ?? attachment.name)
            .accessibilityAddTraits(attachment.isImage ? .isImage : [])
            .accessibilityIdentifier("composer.attachment")
            .onTapGesture {
                if retryable {
                    container.drafts.retry(attachment.id, in: draftKey)
                } else if isError, let statusText {
                    windowSession.toast.show(statusText, style: .error)
                }
            }

            Button {
                container.drafts.remove(attachment.id, from: draftKey)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.headline)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .offset(x: 14, y: -14)
            .accessibilityLabel(tr("removeAttachment"))
        }
    }
}

// MARK: - Sent attachments (message)

/// Thumbnail cache for attachment originals stored on disk.
@MainActor
final class AttachmentImageCache {
    static let shared = AttachmentImageCache()
    private let cache = NSCache<NSString, UIImage>()

    func cached(_ id: String) -> UIImage? { cache.object(forKey: id as NSString) }

    func thumbnail(_ id: String, repository: any SessionPersisting) async -> UIImage? {
        if let image = cached(id) { return image }
        guard let data = await repository.loadFile(id) else { return nil }
        let image = await Task.detached(priority: .userInitiated) {
            UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 480, height: 480))
        }.value
        if let image { cache.setObject(image, forKey: id as NSString) }
        return image
    }
}

struct MessageAttachmentsView: View {
    var files: [FileAttachment]
    @State private var preview: FileAttachment?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            let images = files.filter(\.isImage)
            if images.count == 1, let file = images.first {
                AttachmentThumbnail(file: file, size: 172)
                    .onTapGesture { preview = file }
            } else if images.count > 1 {
                let row = HStack(spacing: 6) {
                    ForEach(images) { file in
                        AttachmentThumbnail(file: file, size: 96)
                            .onTapGesture { preview = file }
                    }
                }
                ViewThatFits(in: .horizontal) {
                    row
                    ScrollView(.horizontal, showsIndicators: false) {
                        row
                    }
                }
            }
            ForEach(files.filter { !$0.isImage }) { file in
                FileCardView(name: file.name, isImage: false, size: file.size)
                    .onTapGesture { preview = file }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .sheet(item: $preview) { file in
            AttachmentPreview(file: file)
        }
    }
}

struct AttachmentThumbnail: View {
    var file: FileAttachment
    var size: CGFloat = 96
    @Environment(\.appContainer) private var container
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.subtleFill
                    Image(systemName: "photo").foregroundStyle(.tertiary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
        .task(id: file.id) {
            image = await AttachmentImageCache.shared.thumbnail(file.id, repository: container.repository)
        }
    }
}

/// Quick Look preview of a stored original (or a placeholder when only metadata exists).
struct AttachmentPreview: View {
    var file: FileAttachment
    @Environment(\.appContainer) private var container
    @State private var url: URL?
    @State private var tempDir: URL?
    @State private var missing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let url {
                    QuickLookView(url: url)
                } else if missing {
                    VStack(spacing: 12) {
                        FileCardView(name: file.name, isImage: file.isImage, size: file.size)
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("done")) { dismiss() } }
                if let url {
                    ToolbarItem(placement: .topBarLeading) { ShareLink(item: url) }
                }
            }
        }
        .task {
            guard let data = await container.repository.loadFile(file.id) else {
                missing = true
                return
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ds-preview-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let target = dir.appendingPathComponent(file.name.isEmpty ? "file" : file.name)
            do {
                try data.write(to: target, options: .atomic)
                tempDir = dir
                url = target
            } catch {
                try? FileManager.default.removeItem(at: dir)
                missing = true
            }
        }
        .onDisappear {
            if let dir = tempDir {
                tempDir = nil
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }
}

struct QuickLookView: UIViewControllerRepresentable {
    var url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

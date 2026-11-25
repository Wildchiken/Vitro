import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share Extension entry point: collects URLs, web pages, text, photos, or files from system Share Sheets,
/// lets the user add an optional question, and opens DeepSeek with a clean prefilled new chat.
final class ShareViewController: UIViewController {
    private let model = ShareExtensionModel()

    override func viewDidLoad() {
        super.viewDidLoad()

        let rootView = ShareComposeView(
            model: model,
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(
                    withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
                )
            },
            onSend: { [weak self] in
                self?.handoffToHostApp()
            }
        )
        let hosting = UIHostingController(rootView: rootView)
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        hosting.didMove(toParent: self)

        Task { [weak self] in
            guard let items = self?.extensionContext?.inputItems as? [NSExtensionItem] else {
                await MainActor.run { self?.model.isLoading = false }
                return
            }
            await self?.model.load(from: items)
        }
    }

    private func handoffToHostApp() {
        guard let url = model.buildHandoffURL() else {
            model.errorMessage = model.isChinese ? "没有可发送的内容" : "Nothing to send"
            return
        }
        _ = openHostApp(url: url)
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func openHostApp(url: URL) -> Bool {
        let openSelector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: openSelector),
               let imp = current.method(for: openSelector) {
                typealias OpenURLIMP = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let openURL = unsafeBitCast(imp, to: OpenURLIMP.self)
                openURL(current, openSelector, url as NSURL, [:], nil)
                return true
            }
            responder = current.next
        }
        return false
    }
}

@MainActor
@Observable
private final class ShareExtensionModel {
    var isLoading = true
    var promptText = ""
    var sharedURL: String?
    var pageTitle: String?
    var sharedText: String?
    var files: [SharedHandoffFileData] = []
    var errorMessage: String?

    var isChinese: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    }

    var canSend: Bool {
        !isLoading && (
            !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !(sharedURL ?? "").isEmpty
                || !(sharedText ?? "").isEmpty
                || !files.isEmpty
        )
    }

    func load(from items: [NSExtensionItem]) async {
        defer { isLoading = false }

        var foundTitle: String?
        var foundURL: String?
        var foundTextParts: [String] = []
        var foundFiles: [SharedHandoffFileData] = []

        for item in items {
            if foundTitle == nil, let title = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                foundTitle = title
            }
            for provider in (item.attachments ?? []) {
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if let file = await Self.loadImage(from: provider, index: foundFiles.count) {
                        foundFiles.append(file)
                    }
                    continue
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await Self.loadURL(from: provider) {
                        if url.isFileURL {
                            if let file = Self.loadFile(at: url) {
                                foundFiles.append(file)
                            }
                        } else if foundURL == nil {
                            foundURL = url.absoluteString
                        }
                        continue
                    }
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await Self.loadText(from: provider) {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            foundTextParts.append(trimmed)
                        }
                    }
                    continue
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
                    if let file = await Self.loadGenericFile(from: provider, index: foundFiles.count) {
                        foundFiles.append(file)
                    }
                }
            }
        }

        pageTitle = foundTitle
        sharedURL = foundURL
        let joinedText = foundTextParts.joined(separator: "\n")
        sharedText = joinedText.isEmpty ? nil : joinedText
        files = Array(foundFiles.prefix(10))
    }

    func buildHandoffURL() -> URL? {
        let userNote = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedText: String = {
            if !userNote.isEmpty, let sharedText, !sharedText.isEmpty {
                return "\(userNote)\n\n\(sharedText)"
            }
            return !userNote.isEmpty ? userNote : (sharedText ?? "")
        }()

        let store = SharedHandoffStore()
        if store.isAvailable,
           let handoffURL = store.save(
               text: combinedText.isEmpty ? nil : combinedText,
               url: sharedURL,
               pageTitle: pageTitle,
               files: files
           ) {
            return handoffURL
        }

        let payload = SharedHandoffPayload(
            text: combinedText.isEmpty ? nil : combinedText,
            url: sharedURL,
            pageTitle: pageTitle
        )
        let fallbackPrompt = SharedHandoffStore.composePrompt(from: payload)
        guard !fallbackPrompt.isEmpty,
              var components = URLComponents(string: "vitro://new") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "prompt", value: String(fallbackPrompt.prefix(6000)))]
        return components.url
    }

    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadText(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                if let str = item as? String {
                    continuation.resume(returning: str)
                } else if let attr = item as? NSAttributedString {
                    continuation.resume(returning: attr.string)
                } else if let data = item as? Data {
                    continuation.resume(returning: String(data: data, encoding: .utf8))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func loadImage(from provider: NSItemProvider, index: Int) async -> SharedHandoffFileData? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                let rawData: Data? = switch item {
                case let image as UIImage:
                    image.jpegData(compressionQuality: 0.88)
                case let url as URL:
                    try? Data(contentsOf: url)
                case let data as Data:
                    data
                default:
                    nil
                }
                guard let data = rawData else {
                    continuation.resume(returning: nil)
                    return
                }
                let name = "SharedImage_\(index + 1).jpg"
                if let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.88) {
                    continuation.resume(returning: SharedHandoffFileData(
                        filename: name,
                        mimeType: "image/jpeg",
                        data: jpeg,
                        isImage: true
                    ))
                } else {
                    continuation.resume(returning: SharedHandoffFileData(
                        filename: name,
                        mimeType: "image/png",
                        data: data,
                        isImage: true
                    ))
                }
            }
        }
    }

    private static func loadGenericFile(from provider: NSItemProvider, index: Int) async -> SharedHandoffFileData? {
        let suggestedName = provider.suggestedName
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let loaded = loadFile(at: url, suggestedName: suggestedName, fallbackIndex: index)
                continuation.resume(returning: loaded)
            }
        }
    }

    private nonisolated static func loadFile(at url: URL, suggestedName: String? = nil, fallbackIndex: Int = 0) -> SharedHandoffFileData? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count <= 25 * 1024 * 1024 else { return nil }
        let name = suggestedName.flatMap { !$0.isEmpty ? $0 : nil } ?? url.lastPathComponent
        let resolvedName = name.isEmpty ? "File_\(fallbackIndex + 1)" : name
        let ext = (resolvedName as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        let isImg = mime.hasPrefix("image/")
        return SharedHandoffFileData(filename: resolvedName, mimeType: mime, data: data, isImage: isImg)
    }
}

private struct ShareComposeView: View {
    @Bindable var model: ShareExtensionModel
    var onCancel: () -> Void
    var onSend: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if model.isLoading {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(model.isChinese ? "正在读取分享内容…" : "Loading shared content…")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    if let url = model.sharedURL {
                        Section(model.isChinese ? "网页 / 链接" : "Link") {
                            VStack(alignment: .leading, spacing: 4) {
                                if let pageTitle = model.pageTitle, !pageTitle.isEmpty {
                                    Text(pageTitle)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(2)
                                }
                                Text(url)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }

                    if let text = model.sharedText {
                        Section(model.isChinese ? "分享文本" : "Shared Text") {
                            Text(text)
                                .font(.callout)
                                .lineLimit(5)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !model.files.isEmpty {
                        Section(model.isChinese ? "附件" : "Attachments") {
                            ForEach(Array(model.files.enumerated()), id: \.offset) { _, file in
                                Label(
                                    file.filename,
                                    systemImage: file.isImage ? "photo" : "doc"
                                )
                                .font(.callout)
                                .lineLimit(1)
                            }
                        }
                    }

                    Section(model.isChinese ? "附加提问（可选）" : "Question (Optional)") {
                        TextField(
                            model.isChinese ? "补充问题或直接发送给 Vitro…" : "Add a question or send directly to Vitro…",
                            text: $model.promptText,
                            axis: .vertical
                        )
                        .lineLimit(2...6)
                    }
                }

                if let errorMessage = model.errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(model.isChinese ? "问 Vitro" : "Ask Vitro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.isChinese ? "取消" : "Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.isChinese ? "发送" : "Send", action: onSend)
                        .disabled(!model.canSend)
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

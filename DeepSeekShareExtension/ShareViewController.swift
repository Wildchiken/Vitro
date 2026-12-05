import Foundation
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share Extension entry point: collects URLs, web pages, text, photos, or files from system Share Sheets
/// using disk-staged memory-safe processing, preserves PNG transparency, reports any skipped attachments,
/// refuses to silently drop attachments when the App Group container is unavailable, and keeps saved
/// packages intact for automatic recovery on next launch if the host app cannot be opened immediately.
final class ShareViewController: UIViewController {
    private let model = ShareExtensionModel()

    override func viewDidLoad() {
        super.viewDidLoad()

        let rootView = ShareComposeView(
            model: model,
            onCancel: { [weak self] in
                self?.model.cleanupStaging()
                self?.extensionContext?.cancelRequest(
                    withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
                )
            },
            onSend: { [weak self] in
                self?.handoffToHostApp(textOnlyOverride: false)
            },
            onSendTextOnly: { [weak self] in
                self?.handoffToHostApp(textOnlyOverride: true)
            },
            onFinishAfterSaved: { [weak self] in
                self?.model.cleanupStaging()
                self?.extensionContext?.completeRequest(returningItems: nil)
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

    private func handoffToHostApp(textOnlyOverride: Bool) {
        model.errorMessage = nil
        switch model.prepareHandoff(textOnlyOverride: textOnlyOverride) {
        case .nothingToSend:
            model.errorMessage = model.isChinese ? "没有可发送的内容" : "Nothing to send"
        case let .containerUnavailableWithAttachments(count, hasText):
            model.containerUnavailableWithAttachments = true
            model.canFallbackToTextOnly = hasText
            model.errorMessage = model.isChinese
                ? "无法访问共享容器，\(count) 个附件无法带入 Vitro。请检查 App Group 配置。"
                : "Shared container is unavailable, so \(count) attachment(s) cannot be transferred to Vitro. Please check App Group configuration."
        case let .ready(url, persistedInAppGroup):
            model.isOpeningHostApp = true
            openHostApp(url: url) { [weak self] opened in
                Task { @MainActor in
                    guard let self else { return }
                    self.model.isOpeningHostApp = false
                    if opened {
                        self.model.cleanupStaging()
                        self.extensionContext?.completeRequest(returningItems: nil)
                    } else if persistedInAppGroup {
                        // Keep the saved package intact in App Group and stay open so the user sees confirmation.
                        self.model.savedForNextLaunch = true
                    } else {
                        self.model.errorMessage = self.model.isChinese
                            ? "未能自动打开 Vitro，请手动打开应用后重试。"
                            : "Couldn't open Vitro automatically. Please open the app and try again."
                    }
                }
            }
        }
    }

    private func openHostApp(url: URL, completion: @escaping @Sendable (Bool) -> Void) {
        // Only UIApplication takes a plain dictionary here. A UIWindowScene earlier in the chain answers the same
        // selector but wants its own options object: passing it a dictionary crashed the extension on Send.
        let openSelector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication, current.responds(to: openSelector),
               let imp = current.method(for: openSelector) {
                typealias CompletionBlock = @convention(block) (Bool) -> Void
                typealias OpenURLIMP = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, CompletionBlock?) -> Void
                let openURL = unsafeBitCast(imp, to: OpenURLIMP.self)
                let block: CompletionBlock = { success in
                    completion(success)
                }
                openURL(current, openSelector, url as NSURL, [:], block)
                return
            }
            responder = current.next
        }
        completion(false)
    }
}

@MainActor
@Observable
private final class ShareExtensionModel {
    enum HandoffPreparation {
        case nothingToSend
        case containerUnavailableWithAttachments(attachmentCount: Int, hasText: Bool)
        case ready(url: URL, persistedInAppGroup: Bool)
    }

    var isLoading = true
    var isOpeningHostApp = false
    var promptText = ""
    var sharedURL: String?
    var pageTitle: String?
    var sharedText: String?
    var stagedFiles: [SharedHandoffStagedFile] = []
    var skippedFiles: [SharedHandoffSkippedAttachment] = []
    var errorMessage: String?
    var containerUnavailableWithAttachments = false
    var canFallbackToTextOnly = false
    var savedForNextLaunch = false

    private let stagingDir: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("VitroShareStaging-\(UUID().uuidString)", isDirectory: true)
    private var savedHandoffURL: URL?

    var isChinese: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    }

    var combinedText: String {
        let userNote = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !userNote.isEmpty, let sharedText, !sharedText.isEmpty {
            return "\(userNote)\n\n\(sharedText)"
        }
        return !userNote.isEmpty ? userNote : (sharedText ?? "")
    }

    var hasAnyTextOrURL: Bool {
        !combinedText.isEmpty || !(sharedURL ?? "").isEmpty
    }

    var canSend: Bool {
        !isLoading && !isOpeningHostApp && (hasAnyTextOrURL || !stagedFiles.isEmpty)
    }

    func cleanupStaging() {
        try? FileManager.default.removeItem(at: stagingDir)
    }

    func load(from items: [NSExtensionItem]) async {
        defer { isLoading = false }

        try? FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        var foundTitle: String?
        var foundURL: String?
        var foundTextParts: [String] = []
        var acceptedFiles: [SharedHandoffStagedFile] = []
        var skipped: [SharedHandoffSkippedAttachment] = []
        var itemIndex = 0

        for item in items {
            if foundTitle == nil,
               let title = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty {
                foundTitle = title
            }
            for provider in (item.attachments ?? []) {
                itemIndex += 1
                if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    if acceptedFiles.count >= SharedAttachmentPolicy.maxCount {
                        let name = provider.suggestedName ?? "SharedImage_\(itemIndex)"
                        skipped.append(SharedHandoffSkippedAttachment(
                            filename: name,
                            reason: .tooManyFiles(maxCount: SharedAttachmentPolicy.maxCount)
                        ))
                        continue
                    }
                    switch await Self.stageImage(from: provider, index: itemIndex - 1, stagingDir: stagingDir) {
                    case let .success(staged):
                        acceptedFiles.append(staged)
                    case let .skipped(entry):
                        skipped.append(entry)
                    }
                    continue
                }
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await Self.loadURL(from: provider) {
                        if url.isFileURL {
                            if acceptedFiles.count >= SharedAttachmentPolicy.maxCount {
                                skipped.append(SharedHandoffSkippedAttachment(
                                    filename: url.lastPathComponent,
                                    reason: .tooManyFiles(maxCount: SharedAttachmentPolicy.maxCount)
                                ))
                                continue
                            }
                            switch Self.stageFile(at: url, suggestedName: provider.suggestedName, fallbackIndex: itemIndex - 1, stagingDir: stagingDir) {
                            case let .success(staged):
                                acceptedFiles.append(staged)
                            case let .skipped(entry):
                                skipped.append(entry)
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
                    if acceptedFiles.count >= SharedAttachmentPolicy.maxCount {
                        let name = provider.suggestedName ?? "File_\(itemIndex)"
                        skipped.append(SharedHandoffSkippedAttachment(
                            filename: name,
                            reason: .tooManyFiles(maxCount: SharedAttachmentPolicy.maxCount)
                        ))
                        continue
                    }
                    switch await Self.stageGenericFile(from: provider, index: itemIndex - 1, stagingDir: stagingDir) {
                    case let .success(staged):
                        acceptedFiles.append(staged)
                    case let .skipped(entry):
                        skipped.append(entry)
                    }
                }
            }
        }

        pageTitle = foundTitle
        sharedURL = foundURL
        let joinedText = foundTextParts.joined(separator: "\n")
        sharedText = joinedText.isEmpty ? nil : joinedText
        stagedFiles = acceptedFiles
        skippedFiles = skipped
    }

    func prepareHandoff(textOnlyOverride: Bool) -> HandoffPreparation {
        if let existingURL = savedHandoffURL, !textOnlyOverride {
            return .ready(url: existingURL, persistedInAppGroup: true)
        }

        let text = combinedText
        guard !text.isEmpty || !(sharedURL ?? "").isEmpty || (!textOnlyOverride && !stagedFiles.isEmpty) else {
            return .nothingToSend
        }

        if !textOnlyOverride {
            let store = SharedHandoffStore()
            if store.isAvailable,
               let handoffURL = store.saveStagedFiles(
                   text: text.isEmpty ? nil : text,
                   url: sharedURL,
                   pageTitle: pageTitle,
                   stagedFiles: stagedFiles,
                   skippedAttachments: skippedFiles
               ) {
                savedHandoffURL = handoffURL
                return .ready(url: handoffURL, persistedInAppGroup: true)
            }

            if !stagedFiles.isEmpty {
                return .containerUnavailableWithAttachments(
                    attachmentCount: stagedFiles.count,
                    hasText: hasAnyTextOrURL
                )
            }
        }

        let payload = SharedHandoffPayload(
            text: text.isEmpty ? nil : text,
            url: sharedURL,
            pageTitle: pageTitle
        )
        let fallbackPrompt = SharedHandoffStore.composePrompt(from: payload)
        guard !fallbackPrompt.isEmpty,
              var components = URLComponents(string: "vitro://new") else {
            return .nothingToSend
        }
        components.queryItems = [URLQueryItem(name: "prompt", value: String(fallbackPrompt.prefix(6000)))]
        guard let fallbackURL = components.url else { return .nothingToSend }
        return .ready(url: fallbackURL, persistedInAppGroup: false)
    }

    private enum StageOutcome {
        case success(SharedHandoffStagedFile)
        case skipped(SharedHandoffSkippedAttachment)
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

    /// Memory-safe image staging: prefers file representation + ImageIO passthrough/downsampling
    /// so PNG transparency is preserved and large photos never blow the Share Extension memory cap.
    private static func stageImage(
        from provider: NSItemProvider,
        index: Int,
        stagingDir: URL
    ) async -> StageOutcome {
        let suggestedName = provider.suggestedName
        let fallbackLabel = suggestedName ?? "SharedImage_\(index + 1)"

        let preferredTypeId = provider.registeredTypeIdentifiers.first { id in
            UTType(id)?.conforms(to: .image) == true
        } ?? UTType.image.identifier

        if let fileResult = await loadImageViaFileRepresentation(
            provider: provider,
            typeIdentifier: preferredTypeId,
            suggestedName: suggestedName,
            index: index,
            stagingDir: stagingDir
        ) {
            return fileResult
        }

        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                let outcome: StageOutcome = autoreleasepool {
                    if let url = item as? URL {
                        return Self.stageImageFile(at: url, suggestedName: suggestedName, fallbackIndex: index, stagingDir: stagingDir)
                    }
                    if let data = item as? Data {
                        return Self.stageImageData(data, suggestedName: suggestedName, fallbackIndex: index, stagingDir: stagingDir)
                    }
                    if let image = item as? UIImage {
                        let hasAlpha: Bool = {
                            guard let alpha = image.cgImage?.alphaInfo else { return false }
                            switch alpha {
                            case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: return true
                            default: return false
                            }
                        }()
                        if hasAlpha, let png = image.pngData() {
                            return Self.stageImageData(png, suggestedName: suggestedName, fallbackIndex: index, stagingDir: stagingDir)
                        }
                        if let jpeg = image.jpegData(compressionQuality: 0.88) {
                            return Self.stageImageData(jpeg, suggestedName: suggestedName, fallbackIndex: index, stagingDir: stagingDir)
                        }
                    }
                    return .skipped(SharedHandoffSkippedAttachment(filename: fallbackLabel, reason: .unreadable))
                }
                continuation.resume(returning: outcome)
            }
        }
    }

    private static func loadImageViaFileRepresentation(
        provider: NSItemProvider,
        typeIdentifier: String,
        suggestedName: String?,
        index: Int,
        stagingDir: URL
    ) async -> StageOutcome? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let result = Self.stageImageFile(at: url, suggestedName: suggestedName, fallbackIndex: index, stagingDir: stagingDir)
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func stageImageFile(
        at url: URL,
        suggestedName: String?,
        fallbackIndex: Int,
        stagingDir: URL
    ) -> StageOutcome {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let fallbackName = suggestedName.flatMap { !$0.isEmpty ? $0 : nil } ?? url.lastPathComponent
        let displayName = fallbackName.isEmpty ? "SharedImage_\(fallbackIndex + 1)" : fallbackName

        guard let normalized = SharedImageNormalizer.normalizeFile(
            at: url,
            suggestedName: suggestedName,
            fallbackIndex: fallbackIndex,
            destinationDirectory: stagingDir
        ) else {
            return .skipped(SharedHandoffSkippedAttachment(filename: displayName, reason: .unreadable))
        }

        if let rejection = SharedAttachmentPolicy.validateSingle(
            name: normalized.filename,
            byteCount: normalized.byteSize,
            isImage: true
        ) {
            try? FileManager.default.removeItem(at: normalized.fileURL)
            return .skipped(SharedHandoffSkippedAttachment(filename: normalized.filename, reason: rejection))
        }

        return .success(SharedHandoffStagedFile(
            filename: normalized.filename,
            mimeType: normalized.mimeType,
            sourceURL: normalized.fileURL,
            byteSize: normalized.byteSize,
            isImage: true
        ))
    }

    private nonisolated static func stageImageData(
        _ data: Data,
        suggestedName: String?,
        fallbackIndex: Int,
        stagingDir: URL
    ) -> StageOutcome {
        let fallbackName = suggestedName.flatMap { !$0.isEmpty ? $0 : nil } ?? "SharedImage_\(fallbackIndex + 1)"
        guard let normalized = SharedImageNormalizer.normalizeData(
            data,
            suggestedName: suggestedName,
            fallbackIndex: fallbackIndex,
            destinationDirectory: stagingDir
        ) else {
            return .skipped(SharedHandoffSkippedAttachment(filename: fallbackName, reason: .unreadable))
        }

        if let rejection = SharedAttachmentPolicy.validateSingle(
            name: normalized.filename,
            byteCount: normalized.byteSize,
            isImage: true
        ) {
            try? FileManager.default.removeItem(at: normalized.fileURL)
            return .skipped(SharedHandoffSkippedAttachment(filename: normalized.filename, reason: rejection))
        }

        return .success(SharedHandoffStagedFile(
            filename: normalized.filename,
            mimeType: normalized.mimeType,
            sourceURL: normalized.fileURL,
            byteSize: normalized.byteSize,
            isImage: true
        ))
    }

    private static func stageGenericFile(
        from provider: NSItemProvider,
        index: Int,
        stagingDir: URL
    ) async -> StageOutcome {
        let suggestedName = provider.suggestedName
        let fallbackName = suggestedName ?? "File_\(index + 1)"
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: .skipped(SharedHandoffSkippedAttachment(filename: fallbackName, reason: .unreadable)))
                    return
                }
                let result = stageFile(at: url, suggestedName: suggestedName, fallbackIndex: index, stagingDir: stagingDir)
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func stageFile(
        at url: URL,
        suggestedName: String? = nil,
        fallbackIndex: Int = 0,
        stagingDir: URL
    ) -> StageOutcome {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let rawName = suggestedName.flatMap { !$0.isEmpty ? $0 : nil } ?? url.lastPathComponent
        var resolvedName = rawName.isEmpty ? "File_\(fallbackIndex + 1)" : rawName
        // Some apps suggest a name without its extension ("Notes v1.2"), which would read as an unsupported file.
        if !SharedAttachmentPolicy.isAccepted(resolvedName), SharedAttachmentPolicy.isAccepted("file.\(url.pathExtension)") {
            resolvedName += ".\(url.pathExtension)"
        }
        let ext = SharedAttachmentPolicy.fileExtension(resolvedName)
        let type = UTType(filenameExtension: ext)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        let isImg = mime.hasPrefix("image/") || (type?.conforms(to: .image) == true)

        if isImg {
            return stageImageFile(at: url, suggestedName: resolvedName, fallbackIndex: fallbackIndex, stagingDir: stagingDir)
        }

        guard let sizeValue = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return .skipped(SharedHandoffSkippedAttachment(filename: resolvedName, reason: .unreadable))
        }
        let byteCount = Int64(sizeValue)
        if let rejection = SharedAttachmentPolicy.validateSingle(name: resolvedName, byteCount: byteCount, isImage: false) {
            return .skipped(SharedHandoffSkippedAttachment(filename: resolvedName, reason: rejection))
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let stagedURL = stagingDir.appendingPathComponent("\(UUID().uuidString)-\(resolvedName)")
        do {
            try fm.copyItem(at: url, to: stagedURL)
            return .success(SharedHandoffStagedFile(
                filename: resolvedName,
                mimeType: mime,
                sourceURL: stagedURL,
                byteSize: byteCount,
                isImage: false
            ))
        } catch {
            return .skipped(SharedHandoffSkippedAttachment(filename: resolvedName, reason: .unreadable))
        }
    }
}

private struct ShareComposeView: View {
    @Bindable var model: ShareExtensionModel
    var onCancel: () -> Void
    var onSend: () -> Void
    var onSendTextOnly: () -> Void
    var onFinishAfterSaved: () -> Void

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
                    if model.savedForNextLaunch {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(
                                    model.isChinese ? "内容已安全暂存" : "Saved for Next Launch",
                                    systemImage: "checkmark.circle.fill"
                                )
                                .font(.headline)
                                .foregroundStyle(.green)

                                Text(model.isChinese
                                     ? "未能自动打开 Vitro，内容已保留在共享区。下次手动打开 Vitro 时会自动导入，不会丢失。"
                                     : "Couldn't open Vitro automatically, so your shared content has been saved safely. It will import automatically the next time you open Vitro.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)

                                HStack(spacing: 12) {
                                    Button(model.isChinese ? "重试打开" : "Retry Open", action: onSend)
                                        .buttonStyle(.bordered)
                                    Button(model.isChinese ? "完成" : "Done", action: onFinishAfterSaved)
                                        .buttonStyle(.borderedProminent)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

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

                    if !model.stagedFiles.isEmpty {
                        Section(model.isChinese ? "附件（\(model.stagedFiles.count)）" : "Attachments (\(model.stagedFiles.count))") {
                            ForEach(model.stagedFiles) { file in
                                Label(
                                    file.filename,
                                    systemImage: file.isImage ? "photo" : "doc"
                                )
                                .font(.callout)
                                .lineLimit(1)
                            }
                        }
                    }

                    if !model.skippedFiles.isEmpty {
                        Section(model.isChinese ? "以下附件未导入" : "Skipped Attachments") {
                            ForEach(Array(model.skippedFiles.enumerated()), id: \.offset) { _, skipped in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(skipped.filename)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text(skipped.reason.description(isChinese: model.isChinese))
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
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
                        VStack(alignment: .leading, spacing: 8) {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            if model.containerUnavailableWithAttachments && model.canFallbackToTextOnly {
                                Button(model.isChinese ? "仅发送文字（不含附件）" : "Send Text Only (Without Attachments)", action: onSendTextOnly)
                                    .font(.footnote.weight(.semibold))
                            }
                        }
                    }
                }
            }
            .navigationTitle(model.isChinese ? "问 Vitro" : "Ask Vitro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.savedForNextLaunch {
                        Button(model.isChinese ? "完成" : "Done", action: onFinishAfterSaved)
                    } else {
                        Button(model.isChinese ? "取消" : "Cancel", action: onCancel)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if !model.savedForNextLaunch {
                        Button(model.isChinese ? "发送" : "Send", action: onSend)
                            .disabled(!model.canSend)
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }
}

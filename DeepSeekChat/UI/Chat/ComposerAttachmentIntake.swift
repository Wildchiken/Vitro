import PhotosUI
import SwiftUI
import UIKit

/// Everything that turns photos, files, drops and pastes into draft attachments for one composer.
/// Invalid items are skipped and listed in a toast; valid ones in the same batch are always kept.
@MainActor
struct ComposerAttachmentIntake {
    let container: AppContainer
    let windowSession: WindowSessionController
    let draftKey: String

    private var drafts: DraftStore { container.drafts }
    private var settings: AppSettings { container.settings }

    /// Adds every valid file and reports the ones that were skipped (unsupported, too large, over the count limit),
    /// instead of rejecting the whole batch because of one bad item.
    func add(_ files: [PendingFile], readFailures: Int = 0) {
        guard windowSession.router.ensureAPIKey() else { return }
        let result = files.isEmpty
            ? DraftStore.PartialImportResult(addedCount: 0, rejected: [])
            : drafts.addFilesAllowingPartial(files, to: draftKey)
        var skipped = result.rejected
        skipped += Array(repeating: SharedHandoffSkippedAttachment(filename: tr("attachmentUnnamed"), reason: .unreadable),
                         count: readFailures)
        if skipped.isEmpty { return }
        let summary = SharedAttachmentPolicy.formatSkippedSummary(
            importedCount: result.addedCount,
            skipped: skipped,
            isChinese: settings.locale == .zhCN
        )
        if !summary.isEmpty {
            windowSession.toast.show(summary, style: result.addedCount > 0 ? .info : .error)
        }
    }

    /// Photos: keep PNG/JPEG/GIF/WebP as-is; convert HEIC and others to JPEG (HEIC isn't accepted by the API).
    func addPhotos(_ items: [PhotosPickerItem]) async {
        let (files, _) = await AttachmentProcessor.loadPhotos(items)
        add(files, readFailures: items.count - files.count)
    }

    func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            let (files, _) = await AttachmentProcessor.loadFiles(urls)
            add(files, readFailures: urls.count - files.count)
        }
    }

    /// Drag & drop (iPad / multitasking), like the web drag mask.
    func addDropped(_ providers: [NSItemProvider]) async {
        let (files, _, skippedText) = await AttachmentProcessor.loadDropped(providers)
        add(files, readFailures: providers.count - skippedText - files.count)
    }

    func pasteFromClipboard() async {
        let pasteboard = UIPasteboard.general
        // Type metadata only: reading the content of another app's copy shows the system paste prompt,
        // which is pointless when there is nothing to attach.
        guard AttachmentProcessor.pasteboardHasAttachableContent(pasteboard) else {
            windowSession.toast.show(tr("pasteNothingToAttach"))
            return
        }
        let providers = pasteboard.itemProviders
        let (files, _, skippedText) = await AttachmentProcessor.loadDropped(providers)
        let failures = providers.count - skippedText - files.count
        if files.isEmpty, pasteboard.hasImages {
            // Some apps put only an in-memory image on the pasteboard, with no file representation.
            let images = await AttachmentProcessor.loadPastedImages(pasteboard.images ?? [])
            if !images.isEmpty {
                add(images)
                return
            }
        }
        if files.isEmpty, failures == 0 {
            windowSession.toast.show(tr("pasteNothingToAttach"))
            return
        }
        add(files, readFailures: failures)
    }
}

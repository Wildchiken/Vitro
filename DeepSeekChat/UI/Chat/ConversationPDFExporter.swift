import Foundation
import UIKit

/// Writes temporary `.md` or editorial A4 `.pdf` files for sharing via `ActivityView`.
@MainActor
enum ConversationPDFExporter {
    enum ExportError: Error {
        case emptyConversation
    }

    static func writeMarkdownFile(for session: Session, locale: AppLocale) throws -> URL {
        guard let markdown = ConversationExportBuilder.markdownDocument(for: session, locale: locale) else {
            throw ExportError.emptyConversation
        }
        let filename = ConversationExportBuilder.sanitizedFilename(
            title: session.title,
            fallback: L10n.t("untitledChat", locale: locale),
            ext: "md"
        )
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename)
        try Data(markdown.utf8).write(to: url, options: .atomic)
        return url
    }

    static func writePDFFile(for session: Session, locale: AppLocale) throws -> URL {
        guard let html = ConversationExportBuilder.editorialHTML(for: session, locale: locale) else {
            throw ExportError.emptyConversation
        }
        let filename = ConversationExportBuilder.sanitizedFilename(
            title: session.title,
            fallback: L10n.t("untitledChat", locale: locale),
            ext: "pdf"
        )
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename)

        let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8) // A4 portrait
        let printableRect = pageRect.insetBy(dx: 48, dy: 52)
        let formatter = UIMarkupTextPrintFormatter(markupText: html)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        renderer.setValue(NSValue(cgRect: pageRect), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: printableRect), forKey: "printableRect")

        let pdfData = UIGraphicsPDFRenderer(bounds: pageRect).pdfData { context in
            let pageCount = max(1, renderer.numberOfPages)
            for pageIndex in 0..<pageCount {
                context.beginPage()
                renderer.drawPage(at: pageIndex, in: context.pdfContextBounds)
            }
        }
        try pdfData.write(to: url, options: .atomic)
        return url
    }
}

#if DEBUG
import ImageIO
import UIKit
import UniformTypeIdentifiers

extension PreviewFixtures {
    /// Seeds `UIPasteboard.general` for paste UI tests (`-previewPasteboard mixed|link`).
    /// - mixed: HEIC (when the encoder exists), TIFF, PDF, plain text, and an undecodable "PNG".
    /// - link: a web URL with its plain-text form.
    static func seedPasteboard(_ fixture: String) {
        switch fixture {
        case "mixed":
            var items: [[String: Any]] = []
            if let heic = encodedImage(.heic) { items.append([UTType.heic.identifier: heic]) }
            if let tiff = encodedImage(.tiff) { items.append([UTType.tiff.identifier: tiff]) }
            items.append([UTType.pdf.identifier: samplePDF()])
            items.append([UTType.utf8PlainText.identifier: "just some copied text"])
            items.append([UTType.png.identifier: Data("not really a png".utf8)])
            UIPasteboard.general.setItems(items)
        case "link":
            UIPasteboard.general.setItems([[
                UTType.url.identifier: URL(string: "https://example.com/article")!,
                UTType.utf8PlainText.identifier: "https://example.com/article",
            ]])
        default:
            break
        }
    }

    private static func encodedImage(_ type: UTType) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 48), format: format).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        }
        let data = NSMutableData()
        guard let cgImage = image.cgImage,
              let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func samplePDF() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200)).pdfData { ctx in
            ctx.beginPage()
            ("Vitro paste test" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
        }
    }
}
#endif

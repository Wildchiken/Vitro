import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Reason why a shared attachment could not be imported into a draft.
enum SharedHandoffSkippedReason: Codable, Hashable, Sendable {
    case unsupportedFormat
    case tooLarge(maxMB: Int)
    case tooManyFiles(maxCount: Int)
    case unreadable

    func description(isChinese: Bool) -> String {
        switch self {
        case .unsupportedFormat:
            return isChinese ? "不支持的文件格式" : "unsupported format"
        case let .tooLarge(maxMB):
            return isChinese ? "超过 \(maxMB) MB 限制" : "exceeds \(maxMB) MB limit"
        case let .tooManyFiles(maxCount):
            return isChinese ? "超出最多 \(maxCount) 个附件限制" : "exceeds \(maxCount)-file limit"
        case .unreadable:
            return isChinese ? "无法读取文件" : "unreadable file"
        }
    }
}

/// Records an attachment that was skipped during Share Extension staging or host-app draft import.
struct SharedHandoffSkippedAttachment: Codable, Hashable, Sendable {
    var filename: String
    var reason: SharedHandoffSkippedReason
}

/// Shared UIKit-free attachment limit & partial-batch partition rules used by both the Share Extension
/// and the main app so oversized or unsupported items never cause valid items in the same batch to be dropped.
enum SharedAttachmentPolicy {
    static let maxSizeMB = 64
    static let maxUserDataSizeMB = 32
    static let maxCount = 50
    private static let layoutRecognitionExts: Set<String> = ["pdf", "doc", "docx", "ppt", "pptx"]

    static func fileExtension(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    static func isAccepted(_ name: String) -> Bool {
        UploadExtensions.all.contains(fileExtension(name))
    }

    static func maxSizeMB(name: String, isImage: Bool) -> Int {
        if isImage { return maxSizeMB }
        return layoutRecognitionExts.contains(fileExtension(name)) ? maxSizeMB : maxUserDataSizeMB
    }

    static func maxSizeBytes(name: String, isImage: Bool) -> Int64 {
        Int64(maxSizeMB(name: name, isImage: isImage)) * 1024 * 1024
    }

    static func validateSingle(name: String, byteCount: Int64, isImage: Bool) -> SharedHandoffSkippedReason? {
        if !isAccepted(name) {
            return .unsupportedFormat
        }
        let limitMB = maxSizeMB(name: name, isImage: isImage)
        if byteCount > Int64(limitMB) * 1024 * 1024 {
            return .tooLarge(maxMB: limitMB)
        }
        return nil
    }

    static func partition<T>(
        _ items: [T],
        existingCount: Int,
        name: (T) -> String,
        byteCount: (T) -> Int64,
        isImage: (T) -> Bool
    ) -> (accepted: [T], rejected: [SharedHandoffSkippedAttachment]) {
        var accepted: [T] = []
        var rejected: [SharedHandoffSkippedAttachment] = []
        for item in items {
            let itemName = name(item)
            if let reason = validateSingle(name: itemName, byteCount: byteCount(item), isImage: isImage(item)) {
                rejected.append(SharedHandoffSkippedAttachment(filename: itemName, reason: reason))
                continue
            }
            if existingCount + accepted.count >= maxCount {
                rejected.append(SharedHandoffSkippedAttachment(filename: itemName, reason: .tooManyFiles(maxCount: maxCount)))
                continue
            }
            accepted.append(item)
        }
        return (accepted, rejected)
    }

    static func formatSkippedSummary(
        importedCount: Int,
        skipped: [SharedHandoffSkippedAttachment],
        isChinese: Bool
    ) -> String {
        guard !skipped.isEmpty else { return "" }
        let previewItems = skipped.prefix(3).map { item in
            isChinese
                ? "\(item.filename)（\(item.reason.description(isChinese: true))）"
                : "\(item.filename) (\(item.reason.description(isChinese: false)))"
        }.joined(separator: isChinese ? "、" : ", ")
        let extraCount = skipped.count - min(3, skipped.count)
        let extraSuffix: String = if extraCount > 0 {
            isChinese ? " 等 \(skipped.count) 个文件" : " and \(extraCount) more"
        } else {
            ""
        }
        if importedCount > 0 {
            return isChinese
                ? "已导入 \(importedCount) 个附件，跳过 \(previewItems)\(extraSuffix)"
                : "Imported \(importedCount) attachment(s); skipped \(previewItems)\(extraSuffix)"
        }
        return isChinese
            ? "未导入附件：\(previewItems)\(extraSuffix)"
            : "Skipped attachment(s): \(previewItems)\(extraSuffix)"
    }
}

#if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
/// Memory-safe image normalizer backed by `ImageIO` (`CGImageSource` / `CGImageDestination`).
/// - Web-native formats (`PNG`, `JPEG`, `GIF`, `WebP`) within the size limit are copied byte-for-byte
///   without full-bitmap decoding so PNG transparency and Share Extension memory budgets stay intact.
/// - Non-API formats (such as `HEIC`/`HEIF`/`TIFF`) are downsampled via `CGImageSourceCreateThumbnailAtIndex`
///   and encoded to `PNG` when an alpha channel is present, or `JPEG` only when opaque.
enum SharedImageNormalizer {
    struct Result: Sendable {
        var fileURL: URL
        var filename: String
        var mimeType: String
        var byteSize: Int64
        var hasAlpha: Bool
        var copiedOriginal: Bool
    }

    private static let passthroughTypes: [String: (ext: String, mime: String)] = [
        UTType.png.identifier: ("png", "image/png"),
        UTType.jpeg.identifier: ("jpg", "image/jpeg"),
        UTType.gif.identifier: ("gif", "image/gif"),
        UTType.webP.identifier: ("webp", "image/webp"),
    ]

    /// Whether the image says where it was taken (EXIF GPS or the matching XMP tags).
    static func hasLocation(_ source: CGImageSource) -> Bool {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if properties?[kCGImagePropertyGPSDictionary] != nil { return true }
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return false }
        return CGImageMetadataCopyTagWithPath(metadata, nil, "exif:GPSLatitude" as CFString) != nil
    }

    /// The image without its location. Returns `data` itself when it carries none, and nil when the format can't be
    /// written back (WebP). Orientation and the other metadata stay.
    static func removingLocation(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), hasLocation(source) else { return data }
        // Lossless rewrite first. It writes only the metadata it is handed, so the original's goes back in.
        var options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            options[kCGImageDestinationMetadata] = metadata
        }
        if let clean = rewrite(source, { CGImageDestinationCopyImageSource($0, source, options as CFDictionary, nil) }) {
            return clean
        }
        // Formats without a lossless rewrite (PNG among them) are encoded again without the GPS dictionary.
        return rewrite(source) { destination in
            let drop = [kCGImagePropertyGPSDictionary: kCFNull as Any] as CFDictionary
            for index in 0..<CGImageSourceGetCount(source) {
                CGImageDestinationAddImageFromSource(destination, source, index, drop)
            }
            return CGImageDestinationFinalize(destination)
        }
    }

    /// Writes `source` anew in its own format; nil unless the result is free of location.
    private static func rewrite(_ source: CGImageSource, _ write: (CGImageDestination) -> Bool) -> Data? {
        let output = NSMutableData()
        guard let type = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithData(output, type, CGImageSourceGetCount(source), nil),
              write(destination),
              let check = CGImageSourceCreateWithData(output, nil), !hasLocation(check) else { return nil }
        return output as Data
    }

    /// Inspects whether the image at `url` has an alpha channel without decoding pixels.
    static func imageHasAlpha(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return sourceHasAlpha(source)
    }

    /// Inspects whether raw image `data` has an alpha channel without decoding full pixels.
    static func imageHasAlpha(data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return sourceHasAlpha(source)
    }

    /// Web formats pass through untouched unless they exceed `maxDimension` on the long edge; oversized stills are
    /// downscaled instead (a 48 MP photo or a 9000 px screenshot only slows the upload). GIFs always pass through
    /// so animation survives.
    private static func fitsPassthroughDimension(_ source: CGImageSource, typeId: String, maxDimension: Int) -> Bool {
        if typeId == UTType.gif.identifier { return true }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return true }
        let width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
        return max(width, height) <= maxDimension
    }

    private static func sourceHasAlpha(_ source: CGImageSource) -> Bool {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return false
        }
        return (props[kCGImagePropertyHasAlpha] as? Bool) ?? false
    }

    /// Normalizes an image file on disk into `destinationDirectory` with strict memory control.
    static func normalizeFile(
        at sourceURL: URL,
        suggestedName: String?,
        fallbackIndex: Int,
        destinationDirectory: URL,
        maxDimension: Int = 4096
    ) -> Result? {
        autoreleasepool {
            let fm = FileManager.default
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
                return nil
            }
            let typeId = CGImageSourceGetType(source) as String?
            let hasAlpha = sourceHasAlpha(source)
            let baseStem = resolvedStem(suggestedName: suggestedName, sourceURL: sourceURL, fallbackIndex: fallbackIndex)
            let maxBytes = SharedAttachmentPolicy.maxSizeBytes(name: "\(baseStem).png", isImage: true)
            let rawSize = Int64((try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

            try? fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

            if let typeId, let passthrough = passthroughTypes[typeId], rawSize > 0, rawSize <= maxBytes,
               fitsPassthroughDimension(source, typeId: typeId, maxDimension: maxDimension) {
                let filename = "\(baseStem).\(passthrough.ext)"
                let destURL = destinationDirectory.appendingPathComponent("\(UUID().uuidString)-\(filename)")
                do {
                    var size = rawSize
                    if hasLocation(source) {
                        let original = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
                        guard let clean = removingLocation(from: original) else { throw CocoaError(.fileWriteUnknown) }
                        try clean.write(to: destURL, options: .atomic)
                        size = Int64(clean.count)
                    } else {
                        try fm.copyItem(at: sourceURL, to: destURL)
                    }
                    return Result(
                        fileURL: destURL,
                        filename: filename,
                        mimeType: passthrough.mime,
                        byteSize: size,
                        hasAlpha: hasAlpha,
                        copiedOriginal: true
                    )
                } catch {
                    // Fall through to re-encode (which drops all metadata) if the copy fails.
                }
            }

            return transcode(
                source: source,
                baseStem: baseStem,
                hasAlpha: hasAlpha,
                destinationDirectory: destinationDirectory,
                maxDimension: maxDimension
            )
        }
    }

    /// Normalizes raw image bytes into `destinationDirectory`, keeping PNG/JPEG/GIF/WebP untouched
    /// and preserving transparency whenever re-encoding is needed.
    static func normalizeData(
        _ data: Data,
        suggestedName: String?,
        fallbackIndex: Int,
        destinationDirectory: URL,
        maxDimension: Int = 4096
    ) -> Result? {
        autoreleasepool {
            let fm = FileManager.default
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            let typeId = CGImageSourceGetType(source) as String?
            let hasAlpha = sourceHasAlpha(source)
            let baseStem = resolvedStem(suggestedName: suggestedName, sourceURL: nil, fallbackIndex: fallbackIndex)
            let maxBytes = SharedAttachmentPolicy.maxSizeBytes(name: "\(baseStem).png", isImage: true)

            try? fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

            // A photo whose location can't be removed in place is re-encoded below, which drops all metadata.
            if let typeId, let passthrough = passthroughTypes[typeId], Int64(data.count) <= maxBytes,
               fitsPassthroughDimension(source, typeId: typeId, maxDimension: maxDimension),
               let clean = removingLocation(from: data) {
                let filename = "\(baseStem).\(passthrough.ext)"
                let destURL = destinationDirectory.appendingPathComponent("\(UUID().uuidString)-\(filename)")
                do {
                    try clean.write(to: destURL, options: .atomic)
                    return Result(
                        fileURL: destURL,
                        filename: filename,
                        mimeType: passthrough.mime,
                        byteSize: Int64(clean.count),
                        hasAlpha: hasAlpha,
                        copiedOriginal: true
                    )
                } catch {
                    return nil
                }
            }

            return transcode(
                source: source,
                baseStem: baseStem,
                hasAlpha: hasAlpha,
                destinationDirectory: destinationDirectory,
                maxDimension: maxDimension
            )
        }
    }

    private static func transcode(
        source: CGImageSource,
        baseStem: String,
        hasAlpha: Bool,
        destinationDirectory: URL,
        maxDimension: Int
    ) -> Result? {
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: false,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }

        let effectiveAlpha = hasAlpha || cgImageHasAlpha(cgImage)
        let targetType: UTType = effectiveAlpha ? .png : .jpeg
        let ext = effectiveAlpha ? "png" : "jpg"
        let mime = effectiveAlpha ? "image/png" : "image/jpeg"
        let filename = "\(baseStem).\(ext)"
        let destURL = destinationDirectory.appendingPathComponent("\(UUID().uuidString)-\(filename)")

        guard let destination = CGImageDestinationCreateWithURL(
            destURL as CFURL,
            targetType.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var encodeOptions: [CFString: Any] = [:]
        if !effectiveAlpha {
            encodeOptions[kCGImageDestinationLossyCompressionQuality] = 0.88
        }
        CGImageDestinationAddImage(destination, cgImage, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: destURL)
            return nil
        }

        let outSize = Int64((try? destURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return Result(
            fileURL: destURL,
            filename: filename,
            mimeType: mime,
            byteSize: outSize,
            hasAlpha: effectiveAlpha,
            copiedOriginal: false
        )
    }

    private static func cgImageHasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        default:
            return false
        }
    }

    private static func resolvedStem(suggestedName: String?, sourceURL: URL?, fallbackIndex: Int) -> String {
        let raw = suggestedName.flatMap { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? $0 : nil }
            ?? sourceURL?.lastPathComponent
            ?? ""
        let leaf = (raw as NSString).lastPathComponent
        let stem = (leaf as NSString).deletingPathExtension
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stem.isEmpty || stem == "." || stem == ".." {
            return "SharedImage_\(fallbackIndex + 1)"
        }
        return stem
    }
}
#endif

/// Attachment metadata persisted alongside a Share Extension handoff payload inside the App Group container.
struct SharedHandoffAttachment: Codable, Hashable, Sendable {
    var filename: String
    var mimeType: String
    var relativePath: String
    var isImage: Bool
}

/// Serializable payload written by the Share Extension and imported into an independent new-chat draft by the host app.
struct SharedHandoffPayload: Codable, Hashable, Sendable {
    var id: String
    var createdAt: Date
    var text: String?
    var url: String?
    var pageTitle: String?
    var attachments: [SharedHandoffAttachment]
    var skippedAttachments: [SharedHandoffSkippedAttachment]

    init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        text: String? = nil,
        url: String? = nil,
        pageTitle: String? = nil,
        attachments: [SharedHandoffAttachment] = [],
        skippedAttachments: [SharedHandoffSkippedAttachment] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.text = text
        self.url = url
        self.pageTitle = pageTitle
        self.attachments = attachments
        self.skippedAttachments = skippedAttachments
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, text, url, pageTitle, attachments, skippedAttachments
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.text = try container.decodeIfPresent(String.self, forKey: .text)
        self.url = try container.decodeIfPresent(String.self, forKey: .url)
        self.pageTitle = try container.decodeIfPresent(String.self, forKey: .pageTitle)
        self.attachments = try container.decodeIfPresent([SharedHandoffAttachment].self, forKey: .attachments) ?? []
        self.skippedAttachments = try container.decodeIfPresent([SharedHandoffSkippedAttachment].self, forKey: .skippedAttachments) ?? []
    }
}

struct SharedHandoffFileData: Sendable {
    var filename: String
    var mimeType: String
    var data: Data
    var isImage: Bool
}

/// Disk-backed staged file descriptor used by the Share Extension to avoid holding multiple large files in RAM.
struct SharedHandoffStagedFile: Sendable, Identifiable {
    var id: String = UUID().uuidString
    var filename: String
    var mimeType: String
    var sourceURL: URL
    var byteSize: Int64
    var isImage: Bool
}

/// Manages handoff packages passed from the iOS Share Extension via the configured App Group to the main app.
/// Uses a two-phase `load(id:)` → durable persist → `acknowledge(id:)` protocol so crashing mid-import never loses data.
struct SharedHandoffStore: Sendable {
    /// The group the build was configured with, falling back to `group.<main app bundle id>`.
    static var appGroupIdentifier: String { appGroupCandidates[0] }

    /// Groups to try, in order. A re-signed (sideloaded) build may change the bundle ID and rewrite the
    /// group to `group.<new bundle id>` while Info.plist still names the original group, so the group
    /// derived from the running bundle ID is tried next.
    static var appGroupCandidates: [String] {
        var candidates: [String] = []
        if let configured = Bundle.main.object(forInfoDictionaryKey: "VitroAppGroupIdentifier") as? String {
            let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !trimmed.contains("$(") {
                candidates.append(trimmed)
            }
        }
        if let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            let rootId: String
            if let range = bundleId.range(of: ".ShareExtension", options: [.anchored, .backwards]) {
                rootId = String(bundleId[..<range.lowerBound])
            } else if let range = bundleId.range(of: ".Widgets", options: [.anchored, .backwards]) {
                rootId = String(bundleId[..<range.lowerBound])
            } else {
                rootId = bundleId
            }
            let derived = "group.\(rootId)"
            if !candidates.contains(derived) { candidates.append(derived) }
        }
        if candidates.isEmpty { candidates.append("group.io.github.wildchiken.vitro") }
        return candidates
    }

    private static let directoryName = "ShareHandoffs"
    private static let payloadFileName = "payload.json"
    private static let defaultMaxAge: TimeInterval = 24 * 60 * 60

    private let baseDirectory: URL?

    init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            // containerURL returns nil for a group this signature isn't entitled to, so take the first that resolves.
            self.baseDirectory = Self.appGroupCandidates.lazy
                .compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
                .first
        }
    }

    var isAvailable: Bool { baseDirectory != nil }

    private var handoffsRoot: URL? {
        baseDirectory?.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    private func validatedPackageURL(for id: String) -> URL? {
        guard !id.isEmpty,
              !id.contains("/"),
              !id.contains("\\"),
              !id.contains("..") else { return nil }
        return handoffsRoot?.appendingPathComponent(id, isDirectory: true)
    }

    /// Saves in-memory files + metadata into `<AppGroup>/ShareHandoffs/<id>/` and returns `vitro://share?id=<id>`.
    @discardableResult
    func save(
        id: String = UUID().uuidString,
        text: String? = nil,
        url: String? = nil,
        pageTitle: String? = nil,
        files: [SharedHandoffFileData] = [],
        skippedAttachments: [SharedHandoffSkippedAttachment] = [],
        now: Date = Date()
    ) -> URL? {
        guard let root = handoffsRoot,
              let packageDir = validatedPackageURL(for: id) else { return nil }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            pruneStale(olderThan: Self.defaultMaxAge, now: now)
            try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)

            var savedAttachments: [SharedHandoffAttachment] = []
            for (index, item) in files.enumerated() {
                let sanitized = Self.sanitizeFilename(item.filename, fallbackIndex: index)
                let relative = "\(index)-\(sanitized)"
                let destURL = packageDir.appendingPathComponent(relative)
                try item.data.write(to: destURL, options: .atomic)
                savedAttachments.append(
                    SharedHandoffAttachment(
                        filename: sanitized,
                        mimeType: item.mimeType,
                        relativePath: relative,
                        isImage: item.isImage
                    )
                )
            }

            try writePayload(
                id: id,
                createdAt: now,
                text: text,
                url: url,
                pageTitle: pageTitle,
                attachments: savedAttachments,
                skippedAttachments: skippedAttachments,
                to: packageDir
            )
            return URL(string: "vitro://share?id=\(id)")
        } catch {
            try? fm.removeItem(at: packageDir)
            return nil
        }
    }

    /// Saves disk-staged files via direct file copies (avoiding loading all attachments into RAM at once).
    @discardableResult
    func saveStagedFiles(
        id: String = UUID().uuidString,
        text: String? = nil,
        url: String? = nil,
        pageTitle: String? = nil,
        stagedFiles: [SharedHandoffStagedFile],
        skippedAttachments: [SharedHandoffSkippedAttachment] = [],
        now: Date = Date()
    ) -> URL? {
        guard let root = handoffsRoot,
              let packageDir = validatedPackageURL(for: id) else { return nil }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            pruneStale(olderThan: Self.defaultMaxAge, now: now)
            try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)

            var savedAttachments: [SharedHandoffAttachment] = []
            for (index, item) in stagedFiles.enumerated() {
                let sanitized = Self.sanitizeFilename(item.filename, fallbackIndex: index)
                let relative = "\(index)-\(sanitized)"
                let destURL = packageDir.appendingPathComponent(relative)
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.copyItem(at: item.sourceURL, to: destURL)
                savedAttachments.append(
                    SharedHandoffAttachment(
                        filename: sanitized,
                        mimeType: item.mimeType,
                        relativePath: relative,
                        isImage: item.isImage
                    )
                )
            }

            try writePayload(
                id: id,
                createdAt: now,
                text: text,
                url: url,
                pageTitle: pageTitle,
                attachments: savedAttachments,
                skippedAttachments: skippedAttachments,
                to: packageDir
            )
            return URL(string: "vitro://share?id=\(id)")
        } catch {
            try? fm.removeItem(at: packageDir)
            return nil
        }
    }

    private func writePayload(
        id: String,
        createdAt: Date,
        text: String?,
        url: String?,
        pageTitle: String?,
        attachments: [SharedHandoffAttachment],
        skippedAttachments: [SharedHandoffSkippedAttachment],
        to packageDir: URL
    ) throws {
        let payload = SharedHandoffPayload(
            id: id,
            createdAt: createdAt,
            text: text?.trimmingCharacters(in: .whitespacesAndNewlines),
            url: url?.trimmingCharacters(in: .whitespacesAndNewlines),
            pageTitle: pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
            attachments: attachments,
            skippedAttachments: skippedAttachments
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let jsonData = try encoder.encode(payload)
        try jsonData.write(to: packageDir.appendingPathComponent(Self.payloadFileName), options: .atomic)
    }

    /// Lists all unacknowledged complete handoff package IDs sorted oldest-first so startup recovery
    /// imports any shares that failed to open the host app or were interrupted mid-import.
    func pendingIDs() -> [String] {
        guard let root = handoffsRoot else { return [] }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var items: [(id: String, date: Date)] = []

        for dir in entries {
            let payloadURL = dir.appendingPathComponent(Self.payloadFileName)
            guard fm.fileExists(atPath: payloadURL.path) else { continue }
            let id = dir.lastPathComponent
            guard validatedPackageURL(for: id) != nil else { continue }
            if let data = try? Data(contentsOf: payloadURL),
               let payload = try? decoder.decode(SharedHandoffPayload.self, from: data) {
                items.append((id: id, date: payload.createdAt))
            } else {
                let mtime = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                items.append((id: id, date: mtime))
            }
        }

        return items.sorted { $0.date < $1.date }.map(\.id)
    }

    /// Non-destructively reads the handoff payload and file URLs WITHOUT deleting the package.
    /// Call `acknowledge(id:)` only after the host app has durably persisted the draft.
    func load(id: String) -> (payload: SharedHandoffPayload, files: [(attachment: SharedHandoffAttachment, fileURL: URL)])? {
        guard let packageDir = validatedPackageURL(for: id) else { return nil }
        let fm = FileManager.default
        let payloadURL = packageDir.appendingPathComponent(Self.payloadFileName)
        guard let jsonData = try? Data(contentsOf: payloadURL) else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(SharedHandoffPayload.self, from: jsonData) else {
            return nil
        }

        var fileEntries: [(attachment: SharedHandoffAttachment, fileURL: URL)] = []
        for attachment in payload.attachments {
            guard !attachment.relativePath.contains("/"),
                  !attachment.relativePath.contains("..") else { continue }
            let fileURL = packageDir.appendingPathComponent(attachment.relativePath)
            if fm.fileExists(atPath: fileURL.path) {
                fileEntries.append((attachment: attachment, fileURL: fileURL))
            }
        }
        return (payload: payload, files: fileEntries)
    }

    /// Non-destructively reads the handoff payload and attachment bytes WITHOUT deleting the package.
    func loadData(id: String) -> (payload: SharedHandoffPayload, files: [(attachment: SharedHandoffAttachment, data: Data)])? {
        guard let loaded = load(id: id) else { return nil }
        var loadedFiles: [(attachment: SharedHandoffAttachment, data: Data)] = []
        for entry in loaded.files {
            if let data = try? Data(contentsOf: entry.fileURL) {
                loadedFiles.append((attachment: entry.attachment, data: data))
            }
        }
        return (payload: loaded.payload, files: loadedFiles)
    }

    /// Deletes the shared handoff package after the host app has confirmed durable import.
    func acknowledge(id: String) {
        guard let packageDir = validatedPackageURL(for: id) else { return }
        try? FileManager.default.removeItem(at: packageDir)
    }

    func pruneStale(olderThan maxAge: TimeInterval = 24 * 60 * 60, now: Date = Date()) {
        guard let root = handoffsRoot else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        let cutoff = now.addingTimeInterval(-maxAge)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: entry)
            }
        }
    }

    /// Builds a clean editable prompt string combining shared page title, URL, and excerpted text without duplication.
    static func composePrompt(from payload: SharedHandoffPayload) -> String {
        let title = (payload.pageTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = (payload.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = (payload.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        var parts: [String] = []
        if !title.isEmpty && title != url && !text.contains(title) {
            parts.append(title)
        }
        if !url.isEmpty && !text.contains(url) {
            parts.append(url)
        }
        if !text.isEmpty {
            parts.append(text)
        }
        return parts.joined(separator: "\n\n")
    }

    private static func sanitizeFilename(_ raw: String, fallbackIndex: Int) -> String {
        let leaf = (raw as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if leaf.isEmpty || leaf == "." || leaf == ".." {
            return "SharedItem_\(fallbackIndex + 1)"
        }
        return leaf
    }
}

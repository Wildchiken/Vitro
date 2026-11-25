import Foundation

struct HistoryArchiveError: Error, Sendable {
    var message: LocalMessage

    init(_ key: String, _ params: [String: String]? = nil) {
        self.message = LocalMessage(key, params)
    }
}

/// DeepSeek official history ZIP (`export_format_version: 3`, `deepseek_data-YYYY-MM-DD.zip`)
/// importer and exporter (port of `importArchive.ts` and `exportArchive.ts`).
enum HistoryArchive {
    // MARK: - Import

    /// Validates and converts a DeepSeek export ZIP into local sessions (tree form) and image originals.
    static func importArchive(from url: URL) throws -> (sessions: [Session], files: [StoredFile]) {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw HistoryArchiveError("backupUnrecognized")
        }
        guard ZipReader.isZip(data) else {
            throw HistoryArchiveError("backupUnrecognized")
        }

        var imported = Set<String>()
        var sessions: [Session] = []
        var images: [String: String] = [:]
        var stored: [String: String] = [:] // fileId -> detected MIME
        var files: [StoredFile] = []
        var sawManifest = false
        var index: [Format.SessionIndexEntry]?
        var currentSessionId: String?

        do {
            let reader = try ZipReader(data: data)
            while let item = try reader.next() {
                let path = item.path
                let sessionId = Paths.parseSession(path)

                if !sawManifest {
                    guard path == Paths.manifest else { throw HistoryArchiveError("backupUnrecognized") }
                    try Format.checkManifest(try readJSON(reader, item: item))
                    sawManifest = true
                } else if path == Paths.user && index == nil && imported.isEmpty {
                    // Anonymized account info is skipped.
                    try reader.skip(item)
                } else if let sessionId, index == nil {
                    let parsed = try Format.readSessionFile(try readJSON(reader, item: item))
                    let local = try ToLocal.toLocalSession(parsed)
                    guard local.session.id == sessionId, !imported.contains(sessionId) else {
                        throw HistoryArchiveError("backupIncomplete")
                    }
                    imported.insert(sessionId)
                    currentSessionId = sessionId
                    for (imagePath, fileId) in local.images {
                        images[imagePath] = fileId
                    }
                    sessions.append(local.session)
                } else if path == Paths.index && index == nil {
                    index = try Format.readSessionIndex(try readJSON(reader, item: item))
                } else if isAllowedImageEntry(path, indexLoaded: index != nil, imported: imported, currentSessionId: currentSessionId) {
                    if let fileId = images[path] {
                        if stored[fileId] != nil {
                            try reader.skip(item)
                        } else {
                            let bytes = try reader.read(item)
                            let mime = sniffImageMime(bytes)
                            stored[fileId] = mime
                            files.append(StoredFile(id: fileId, data: bytes))
                        }
                    } else {
                        // Unreferenced file entries are ignored (still CRC-verified by skip).
                        try reader.skip(item)
                    }
                } else {
                    throw HistoryArchiveError("backupIncomplete")
                }
            }
        } catch let error as HistoryArchiveError {
            throw error
        } catch is ZipArchiveError {
            throw HistoryArchiveError("backupIncomplete")
        } catch {
            throw HistoryArchiveError("backupIncomplete")
        }

        guard sawManifest else { throw HistoryArchiveError("backupUnrecognized") }
        guard let index else { throw HistoryArchiveError("backupIncomplete") }

        let listed = Set(index.map(\.id))
        guard listed.count == index.count,
              listed.count == imported.count,
              imported.allSatisfy({ listed.contains($0) }) else {
            throw HistoryArchiveError("backupIncomplete")
        }

        // Backfill concrete MIME types detected from the stored image bytes (without changing isImage).
        if !stored.isEmpty {
            sessions = sessions.map { session in
                var updated = session
                updated.messages = session.messages.map { message in
                    guard case var .user(user) = message else { return message }
                    user.files = user.files.map { file in
                        var f = file
                        if let mime = stored[file.id], !mime.isEmpty { f.mimeType = mime }
                        return f
                    }
                    return .user(user)
                }
                return updated
            }
        }

        sessions.sort { $0.updatedAt > $1.updatedAt }
        return (sessions, files)
    }

    private static func isAllowedImageEntry(
        _ path: String,
        indexLoaded: Bool,
        imported: Set<String>,
        currentSessionId: String?
    ) -> Bool {
        if indexLoaded {
            guard let owner = Paths.parseFilesDirSession(path) else { return false }
            return imported.contains(owner)
        }
        guard let currentSessionId else { return false }
        return Paths.hasPrefix(path, Paths.sessionFilesDir(currentSessionId))
    }

    private static func readJSON(_ reader: ZipReader, item: ZipReader.Item) throws -> Any {
        let data = try reader.read(item)
        do {
            return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw HistoryArchiveError("backupInvalidJson")
        }
    }

    /// Sniffs MIME type from image header bytes; returns "" if unknown (image identity stays `isImage`).
    static func sniffImageMime(_ data: Data) -> String {
        let bytes = Array(data.prefix(16))
        func startsWith(_ prefix: UInt8...) -> Bool {
            bytes.count >= prefix.count && zip(bytes, prefix).allSatisfy(==)
        }
        if startsWith(0xFF, 0xD8, 0xFF) { return "image/jpeg" }
        if startsWith(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) { return "image/png" }
        let ascii = String(bytes: bytes.prefix(12), encoding: .ascii) ?? ""
        if ascii.hasPrefix("GIF87a") || ascii.hasPrefix("GIF89a") { return "image/gif" }
        if ascii.count >= 12, ascii.hasPrefix("RIFF"), ascii.dropFirst(8).hasPrefix("WEBP") { return "image/webp" }
        if startsWith(0x42, 0x4D) { return "image/bmp" }
        if startsWith(0x49, 0x49, 0x2A, 0x00) || startsWith(0x4D, 0x4D, 0x00, 0x2A) { return "image/tiff" }
        if ascii.count >= 12 {
            let ftyp = ascii.dropFirst(4).prefix(4)
            let brand = ascii.dropFirst(8).prefix(4)
            if ftyp == "ftyp" && (brand == "avif" || brand == "avis") { return "image/avif" }
        }
        return ""
    }

    // MARK: - Export

    /// Writes an export ZIP (`STORE`) named `deepseek_data-YYYY-MM-DD.zip` in a temp directory and returns its URL.
    static func exportArchive(
        sessions: [Session],
        loadFile: (String) -> Data?,
        locale: AppLocale
    ) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dateString = exportDateString(Date())
        let zipURL = dir.appendingPathComponent("deepseek_data-\(dateString).zip")

        let writer = try ZipWriter(url: zipURL)
        try writer.add(name: Paths.manifest, data: try Format.encode(Format.manifestJSON()))

        var originals: [String: Data] = [:]
        var missing = Set<String>()
        var indexEntries: [Format.SessionIndexEntry] = []
        var imageEntries: [(path: String, data: Data)] = []

        for session in sessions {
            for message in session.messages {
                guard case let .user(user) = message else { continue }
                for file in user.files where file.isImage && originals[file.id] == nil && !missing.contains(file.id) {
                    if let data = loadFile(file.id) {
                        originals[file.id] = data
                    } else {
                        missing.insert(file.id)
                    }
                }
            }

            var sessionImages: [String: Data] = [:]
            let sessionFile = try ToArchive.toSessionFile(session, locale: locale) { id, name, isImage in
                guard isImage, let data = originals[id] else { return nil }
                let path = Paths.image(sessionId: session.id, fileId: id, fileName: name)
                sessionImages[path] = data
                return path
            }

            try writer.add(name: Paths.session(session.id), data: try Format.encode(sessionFile.json))
            for (path, data) in sessionImages.sorted(by: { $0.key < $1.key }) {
                imageEntries.append((path, data))
            }
            indexEntries.append(Format.indexEntry(sessionFile))
        }

        try writer.add(name: Paths.index, data: try Format.encode(indexEntries.map(\.json)))
        for entry in imageEntries {
            try writer.add(name: entry.path, data: entry.data)
        }
        try writer.finish()
        return zipURL
    }

    private static func exportDateString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

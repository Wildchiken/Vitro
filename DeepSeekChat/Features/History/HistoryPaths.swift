import Foundation

extension HistoryArchive {
    /// ZIP entry names. Fixed order: manifest → user (may be missing) → all session JSON → index → all images.
    /// Matching works on Unicode scalars (like the web's code-unit regexes), not grapheme clusters.
    enum Paths {
        static let manifest = "manifest.json"
        static let user = "user.json"
        static let index = "chat_session_index.json"

        private static let sessionsPrefix = "chat_sessions/"

        static func session(_ sessionId: String) -> String { "chat_sessions/\(sessionId).json" }

        /// The session's own image directory, with trailing slash.
        static func sessionFilesDir(_ sessionId: String) -> String { "chat_sessions/\(sessionId)_files/" }

        /// Session id for a session JSON entry (`^chat_sessions/([^/]+)\.json$`), nil for other entries.
        static func parseSession(_ path: String) -> String? {
            let scalars = Array(path.unicodeScalars)
            let prefix = Array(sessionsPrefix.unicodeScalars), suffix = Array(".json".unicodeScalars)
            guard scalars.count > prefix.count + suffix.count,
                  scalars.starts(with: prefix), scalars.suffix(suffix.count).elementsEqual(suffix) else { return nil }
            let id = scalars[prefix.count ..< scalars.count - suffix.count]
            guard !id.contains("/") else { return nil }
            return string(id)
        }

        /// Session id owning an image entry (`^chat_sessions/([^/]+)_files/`), nil otherwise.
        static func parseFilesDirSession(_ path: String) -> String? {
            let scalars = Array(path.unicodeScalars)
            let prefix = Array(sessionsPrefix.unicodeScalars), marker = Array("_files".unicodeScalars)
            guard scalars.starts(with: prefix) else { return nil }
            let rest = scalars[prefix.count...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            let component = rest[..<slash]
            guard component.count > marker.count, component.suffix(marker.count).elementsEqual(marker) else {
                return nil
            }
            return string(component.dropLast(marker.count))
        }

        /// Scalar-wise prefix test (no grapheme merging across the boundary).
        static func hasPrefix(_ value: String, _ prefix: String) -> Bool {
            value.unicodeScalars.starts(with: prefix.unicodeScalars)
        }

        /// Safe path segment: separators → `_`, empty / `.` / `..` → `unnamed`.
        private static func safeName(_ name: String) -> String {
            var scalars = String.UnicodeScalarView()
            for scalar in name.unicodeScalars {
                scalars.append(scalar == "/" || scalar == "\\" ? "_" : scalar)
            }
            let result = String(scalars)
            return result.isEmpty || result == "." || result == ".." ? "unnamed" : result
        }

        /// `chat_sessions/{session_id}_files/{file_id}_{file_name}`, NFC like the ZIP reader / writer.
        static func image(sessionId: String, fileId: String, fileName: String) -> String {
            nfc("\(sessionFilesDir(sessionId))\(safeName(fileId))_\(safeName(fileName))")
        }

        static func nfc(_ value: String) -> String { value.precomposedStringWithCanonicalMapping }

        private static func string<S: Sequence>(_ scalars: S) -> String where S.Element == Unicode.Scalar {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars)
            return String(view)
        }
    }
}

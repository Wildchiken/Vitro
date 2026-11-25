import Foundation

/// Atomic JSON persistence for unsent per-session draft text (`Application Support/ChatData/drafts.json`).
struct DraftPersistence: Sendable {
    let fileURL: URL

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ChatData", isDirectory: true)
            .appendingPathComponent("drafts.json")
    }

    init(fileURL: URL = defaultURL) {
        self.fileURL = fileURL
    }

    func load() -> [String: String] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func save(_ texts: [String: String]) {
        let nonEmpty = texts.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let fm = FileManager.default
        if nonEmpty.isEmpty {
            try? fm.removeItem(at: fileURL)
            return
        }
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(nonEmpty) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

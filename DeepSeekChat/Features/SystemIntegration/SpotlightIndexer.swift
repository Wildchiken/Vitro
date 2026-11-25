#if canImport(CoreSpotlight)
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Indexes chat titles and recent message excerpts into iOS Spotlight for system-wide lookup.
actor SystemSpotlightIndexer: SpotlightIndexing {
    static let shared = SystemSpotlightIndexer()
    static let domainIdentifier = "\(Bundle.main.bundleIdentifier ?? "io.github.wildchiken.vitro").session"
    private static let itemPrefix = "session:"

    private init() {}

    nonisolated static func itemIdentifier(for sessionId: String) -> String {
        "\(itemPrefix)\(sessionId)"
    }

    nonisolated static func sessionId(from activity: NSUserActivity) -> String? {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              identifier.hasPrefix(itemPrefix) else {
            return nil
        }
        let id = String(identifier.dropFirst(itemPrefix.count))
        return id.isEmpty ? nil : id
    }

    func index(_ session: Session) async {
        guard CSSearchableIndex.isIndexingAvailable(),
              let item = makeSearchableItem(for: session) else { return }
        try? await CSSearchableIndex.default().indexSearchableItems([item])
    }

    func updateTitle(sessionId: String, title: String) async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let attributeSet = CSSearchableItemAttributeSet(contentType: .text)
        attributeSet.title = trimmed
        let item = CSSearchableItem(
            uniqueIdentifier: Self.itemIdentifier(for: sessionId),
            domainIdentifier: Self.domainIdentifier,
            attributeSet: attributeSet
        )
        try? await CSSearchableIndex.default().indexSearchableItems([item])
    }

    func remove(sessionId: String) async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        try? await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [Self.itemIdentifier(for: sessionId)])
    }

    func reindexAll(_ sessions: [Session]) async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let defaultIndex = CSSearchableIndex.default()
        try? await defaultIndex.deleteSearchableItems(withDomainIdentifiers: [Self.domainIdentifier])
        let items = sessions.compactMap(makeSearchableItem(for:))
        guard !items.isEmpty else { return }
        let batchSize = 100
        var offset = 0
        while offset < items.count {
            let end = min(offset + batchSize, items.count)
            try? await defaultIndex.indexSearchableItems(Array(items[offset..<end]))
            offset = end
        }
    }

    private func makeSearchableItem(for session: Session) -> CSSearchableItem? {
        let trimmedTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = latestExcerpt(for: session)
        let resolvedTitle = trimmedTitle.isEmpty ? excerpt.prefix(40).description : trimmedTitle
        guard !resolvedTitle.isEmpty else { return nil }

        let attributeSet = CSSearchableItemAttributeSet(contentType: .text)
        attributeSet.title = resolvedTitle
        if !excerpt.isEmpty {
            attributeSet.contentDescription = excerpt
        }
        attributeSet.contentModificationDate = session.updatedAt

        return CSSearchableItem(
            uniqueIdentifier: Self.itemIdentifier(for: session.id),
            domainIdentifier: Self.domainIdentifier,
            attributeSet: attributeSet
        )
    }

    private func latestExcerpt(for session: Session) -> String {
        for message in session.messages.reversed() {
            let text = SessionSearchIndex.indexableText(for: message)
            let normalized = text
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !normalized.isEmpty {
                return normalized.count > 160 ? String(normalized.prefix(160)) + "…" : normalized
            }
        }
        return ""
    }
}
#endif

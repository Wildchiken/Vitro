import Foundation

// Message tree helpers (port of chat-demo `services/chat/branches.ts`).
// Every message has `parentId`; the selected path follows `rootMessageId` → `selectedChildId`.

struct MessageVersions: Hashable, Sendable {
    var ids: [String]
    var index: Int

    var count: Int { ids.count }
    var previous: String? { index > 0 ? ids[index - 1] : nil }
    var next: String? { index + 1 < ids.count ? ids[index + 1] : nil }
}

enum Branches {
    /// The selected path, shared by display and request context.
    static func visibleMessages(_ session: Session) -> [Message] {
        var byId = Dictionary(session.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var path: [Message] = []
        var id = session.rootMessageId
        while let current = id, let message = byId.removeValue(forKey: current) {
            path.append(message)
            id = message.selectedChildId
        }
        return path
    }

    /// Which way a path moved between sibling versions: +1 to a later version, -1 to an earlier one, nil when
    /// the first difference is not a version switch (a new message, a regeneration still to arrive, a new chat).
    static func switchDirection(from old: [String], to new: [String], versions: [String: MessageVersions]) -> Int? {
        guard let index = zip(old, new).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset,
              let siblings = versions[new[index]]?.ids,
              let from = siblings.firstIndex(of: old[index]),
              let to = siblings.firstIndex(of: new[index]) else { return nil }
        return to > from ? 1 : -1
    }

    /// Sibling versions for every message (siblings share the same parent).
    static func versions(_ session: Session) -> [String: MessageVersions] {
        var groups: [String: [String]] = [:]
        var order: [String] = []
        for message in session.messages {
            let key = message.parentId ?? "<root>"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(message.id)
        }
        var result: [String: MessageVersions] = [:]
        for key in order {
            let ids = groups[key] ?? []
            for (index, id) in ids.enumerated() {
                result[id] = MessageVersions(ids: ids, index: index)
            }
        }
        return result
    }

    /// Appends `messages` as a chain under `parentId` and selects the new branch;
    /// the original node and its follow-ups stay untouched.
    static func appendBranch(_ original: Session, parentId: String?, messages: [Message]) -> Session {
        guard let first = messages.first else { return original }
        var session = original
        if parentId == nil {
            session.rootMessageId = first.id
        }
        session.messages = session.messages.map { message in
            guard message.id == parentId else { return message }
            var updated = message
            updated.selectedChildId = first.id
            return updated
        }
        for (index, message) in messages.enumerated() {
            var item = message
            item.parentId = index == 0 ? parentId : messages[index - 1].id
            item.selectedChildId = index + 1 < messages.count ? messages[index + 1].id : nil
            session.messages.append(item)
        }
        return session
    }

    /// Switches to a sibling version of a node on the current path, restoring that version's own selection.
    static func selectVersion(_ original: Session, messageId: String) -> Session {
        guard let message = original.messages.first(where: { $0.id == messageId }),
              visibleMessages(original).contains(where: { $0.parentId == message.parentId }) else { return original }
        var session = original
        if message.parentId == nil {
            session.rootMessageId = message.id
        } else {
            session.messages = session.messages.map { item in
                guard item.id == message.parentId else { return item }
                var updated = item
                updated.selectedChildId = message.id
                return updated
            }
        }
        return session
    }

    /// Switches ancestor `selectedChildId` pointers (and `rootMessageId` if needed) so `messageId`
    /// appears in `visibleMessages`. Returns `original` unchanged if not found or already visible.
    static func reveal(_ original: Session, messageId: String) -> Session {
        let byId = Dictionary(original.messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard byId[messageId] != nil else { return original }
        if visibleMessages(original).contains(where: { $0.id == messageId }) {
            return original
        }

        var parentToChild: [String: String] = [:]
        var rootNodeId = messageId
        var currentId = messageId
        var visited: Set<String> = [messageId]
        while let parentId = byId[currentId]?.parentId {
            guard visited.insert(parentId).inserted, byId[parentId] != nil else { break }
            parentToChild[parentId] = currentId
            rootNodeId = parentId
            currentId = parentId
        }

        var session = original
        session.rootMessageId = rootNodeId
        session.messages = session.messages.map { message in
            guard let childId = parentToChild[message.id] else { return message }
            var updated = message
            updated.selectedChildId = childId
            return updated
        }
        return session
    }
}

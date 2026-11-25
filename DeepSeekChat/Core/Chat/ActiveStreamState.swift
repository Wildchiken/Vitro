import Foundation
import Observation

/// Live per-turn streaming holder isolated from `ChatStore.sessionCache`.
/// Updating `reply` at 60ms cadence only invalidates the single streaming leaf view
/// instead of re-evaluating the whole session tree and historical message rows.
@MainActor
@Observable
final class ActiveStreamState {
    let sessionId: String
    let messageId: String
    private(set) var reply: AssistantMessage
    private(set) var revision: Int = 0

    init(sessionId: String, initial: AssistantMessage) {
        self.sessionId = sessionId
        self.messageId = initial.id
        self.reply = initial
    }

    func update(_ next: AssistantMessage) {
        self.reply = next
        self.revision &+= 1
    }
}

/// Cached active branch path and sibling version lookup derived from a `Session`.
struct DerivedSessionView: Equatable, Sendable {
    var path: [Message]
    var versions: [String: MessageVersions]
}

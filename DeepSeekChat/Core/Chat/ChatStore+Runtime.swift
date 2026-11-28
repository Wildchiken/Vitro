import Foundation
import Observation

// MARK: - Grouped per-session bookkeeping

/// Non-observable streaming bookkeeping, grouped so every cleanup path clears the same fields.
struct StreamRuntime {
    /// Running SSE tasks by session id.
    var tasks: [String: Task<Void, Never>] = [:]
    /// Tasks cancelled by a soft delete, awaited before the delete commits.
    var cancelling: [String: Task<Void, Never>] = [:]
    /// Live reply buffers read by `session(_:)` while a stream is in flight.
    var liveReplies: [String: () -> AssistantMessage] = [:]
    /// Sessions whose background execution time ran out mid-stream.
    var expiredInBackground: Set<String> = []

    func hasLiveWork(_ id: String) -> Bool {
        tasks[id] != nil || liveReplies[id] != nil
    }

    mutating func discardLiveReply(for id: String) {
        liveReplies[id] = nil
        expiredInBackground.remove(id)
    }

    /// Drops buffers and cancellations for every session; running `tasks` are left to their owners.
    mutating func discardAllLiveState() {
        liveReplies.removeAll()
        cancelling.removeAll()
        expiredInBackground.removeAll()
    }
}

/// Monotonic access stamps for least-recently-used cache trimming.
struct CacheRecency {
    private var stamps: [String: Int] = [:]
    private var counter = 0

    mutating func touch(_ id: String) {
        counter += 1
        stamps[id] = counter
    }

    mutating func forget(_ id: String) {
        stamps[id] = nil
    }

    mutating func removeAll() {
        stamps.removeAll()
    }

    func isOlder(_ lhs: String, than rhs: String) -> Bool {
        (stamps[lhs] ?? 0) < (stamps[rhs] ?? 0)
    }
}

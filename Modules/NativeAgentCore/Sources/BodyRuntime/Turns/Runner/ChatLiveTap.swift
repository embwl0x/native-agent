import Synchronization
import Foundation
// Blueprint: | `ChatLiveTap.swift` | DeviceSync's live relay for its root's turn events and saved answers |

public final class ChatLiveTap: Sendable {
    public enum Kind: Sendable {
        case delta(String)
        case progress(TurnStreamEvent)
        case answered(String)
        case incomplete(String, status: String)
        case failed(String)
        case cancelled
    }

    public struct Event: Sendable {
        public let sessionId: String
        public let surface: String
        public let runId: String
        public let kind: Kind
        public let savedPartial: String?
    }

    private let relay = Mutex<MacLiveTurnRelay?>(nil)
    private let ownedRuns = Mutex<Set<String>>([])

    func connect(_ next: MacLiveTurnRelay?) {
        relay.withLock { $0 = next }
    }

    func own(sessionId: String, runId: String) {
        _ = ownedRuns.withLock { $0.insert(runId + " " + sessionId) }
    }

    func release(sessionId: String, runId: String) {
        _ = ownedRuns.withLock { $0.remove(runId + " " + sessionId) }
    }

    @discardableResult
    func emit(sessionId: String, surface: String, runId: String, _ kind: Kind, savedPartial: String? = nil) -> Bool {
        guard !ownedRuns.withLock({ $0.contains(runId + " " + sessionId) }),
              let current = relay.withLock({ $0 }) else { return false }
        current.enqueue(Event(sessionId: sessionId, surface: surface, runId: runId, kind: kind, savedPartial: savedPartial))
        return true
    }
}

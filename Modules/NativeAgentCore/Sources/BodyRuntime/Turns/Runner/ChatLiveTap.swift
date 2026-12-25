import Synchronization
import Foundation
// Blueprint: | `ChatLiveTap.swift` | Its root's turns as they happen, each event naming the row its reply is saved as, given to whoever shows them on the phone |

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
        public let answer: String
        public let kind: Kind
    }

    private let listener = Mutex<AsyncStream<Event>.Continuation?>(nil)

    func listen(_ next: AsyncStream<Event>.Continuation?) {
        listener.withLock { held in
            held?.finish()
            held = next
        }
    }

    func emit(sessionId: String, surface: String, runId: String, answer: String, _ kind: Kind) {
        let event = Event(sessionId: sessionId, surface: surface, runId: runId, answer: answer, kind: kind)
        _ = listener.withLock { $0?.yield(event) }
    }
}

import Synchronization
// Blueprint: | `WaitingArrival.swift` | `WaitingArrival`: what waits at the next boundary of a session's open turn, published by turn steering for synchronous readers in any module (the dispatch round, the door batch, the Mac hands) |

public enum WaitingArrival: Sendable {
    case personMessage, cardAnswer, message

    public var subject: String {
        switch self {
        case .personMessage: "message from the user"
        case .cardAnswer: "card answer"
        case .message: "message"
        }
    }

    private static let sessions = Mutex<[String: WaitingArrival?]>([:])

    package static func publish(boundary: Bool, blocking arrival: WaitingArrival?, in session: String) {
        sessions.withLock {
            if boundary { _ = $0.updateValue(arrival, forKey: session) } else { _ = $0.removeValue(forKey: session) }
        }
    }

    public static func hasBoundary(in session: String) -> Bool {
        sessions.withLock { $0.keys.contains(session) }
    }

    public static func blocking(in session: String) -> WaitingArrival? {
        sessions.withLock { $0[session] ?? nil }
    }
}

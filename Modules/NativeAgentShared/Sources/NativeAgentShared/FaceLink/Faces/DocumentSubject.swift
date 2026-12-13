// Blueprint: | `DocumentSubject.swift` | Typed identity of a requested document |

public enum DocumentSubject: Codable, Sendable, Equatable {
    case pageItem(page: String, item: String)
    case memory(id: String, rejected: Bool)
    case proposal(String)
    case message(session: String, message: String)
    case helperEntry(String)
    case dream(date: String)
    case run(String)
    case context(session: String)

    public var documentFormat: String {
        switch self {
        case .message, .run, .context: "code"
        case .pageItem, .memory, .proposal, .helperEntry, .dream: "plain"
        }
    }
}

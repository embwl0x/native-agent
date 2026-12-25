// Blueprint: | `DocumentSubject.swift` | Typed identity of a requested document, and the one a page row opens: a helper run opens that run |

public enum DocumentSubject: Codable, Sendable, Equatable {
    case pageItem(page: String, item: String)
    case memory(id: String, rejected: Bool)
    case proposal(String)
    case message(session: String, message: String)
    public struct ArchivedPassage: Codable, Sendable, Hashable {
        public let session: String
        public let message: String
        public let transcript: String
        public let ending: Int
        public let hash: String

        public init(session: String, message: String, transcript: String, ending: Int, hash: String) {
            self.session = session
            self.message = message
            self.transcript = transcript
            self.ending = ending
            self.hash = hash
        }
    }

    case archivedMessage(ArchivedPassage)
    case helperEntry(String)
    case dream(date: String)
    case run(String)
    case context(session: String)

    public static func opened(page: String, item: String) -> Self {
        if page == "bots", let run = helperRun(item) { return .helperEntry(run) }
        return .pageItem(page: page, item: item)
    }

    public static func helperRunItem(_ entry: String) -> String { entry + "/run" }

    public static func helperRun(_ item: String) -> String? {
        item.hasSuffix("/run") ? String(item.dropLast(4)) : nil
    }

    public var documentFormat: String {
        switch self {
        case .message, .run, .context: "code"
        case .archivedMessage, .pageItem, .memory, .proposal, .helperEntry, .dream: "plain"
        }
    }
}

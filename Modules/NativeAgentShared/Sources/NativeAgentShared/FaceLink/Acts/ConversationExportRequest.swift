// Blueprint: | `ConversationExportRequest.swift` | Conversation identity and export destination |

public struct ConversationExportRequest: Codable, Sendable, Equatable {
    public var session: String
    public var format: String
    public var destination: ResourceGrant
    public init(session: String, format: String, destination: ResourceGrant) {
        self.session = session
        self.format = format
        self.destination = destination
    }
}

// Blueprint: | `ChatMessageOriginMetadata.swift` | Message provenance and recorded user identity |

public struct ChatMessageOriginMetadata: Codable, Hashable, Sendable {
    public var surface: String?
    public var agent: String?
    public var authored: String?
    public var replyTo: String?
    public var peerSources: [String]?
    public var elevatedPeerSources: [String]?
    public var verifiedUserId: String?

    public init(surface: String? = nil, agent: String? = nil) {
        self.surface = surface
        self.agent = agent
    }
}

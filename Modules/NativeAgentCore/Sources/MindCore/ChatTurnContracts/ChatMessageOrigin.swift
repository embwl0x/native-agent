// Blueprint: | `ChatMessageOrigin.swift` | Ingress provenance, authorship and peer steering carried on message rows |

public struct ChatMessageOrigin: Sendable, Equatable, Codable {
    public let surface: String
    public let agent: String?
    public let authored: ChatMessageAuthorship?
    public var replyTo: String? = nil
    public var peerSources: [String]? = nil
    public var elevatedPeerSources: [String]? = nil

    public init(
        surface: String,
        agent: String? = nil,
        authored: ChatMessageAuthorship? = nil,
        replyTo: String? = nil
    ) {
        self.surface = surface
        self.agent = agent
        self.authored = authored
        self.replyTo = replyTo
    }
}

public enum ChatMessageAuthorship: String, Sendable, Equatable, Codable {
    case agent
    case human
}

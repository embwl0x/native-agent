// Blueprint: | `ChatMessageOrigin.swift` | Ingress provenance, authorship and peer steering carried on message rows |

/// Out-of-band provenance cannot be forged by typing an in-band sender prefix.
public struct ChatMessageOrigin: Sendable, Equatable, Codable {
    public let surface: String
    /// The route is authenticated; a shared bridge bearer does not attest the calling process. Nil means unattributed.
    public let agent: String?
    /// Only a lane transcribing its own agent's output sets authorship; forwarding leaves nil, interpreted as human.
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

/// A closed enum keeps this trust input from accidentally spelling the authority-granting `agent` case.
public enum ChatMessageAuthorship: String, Sendable, Equatable, Codable {
    case agent
    case human
}

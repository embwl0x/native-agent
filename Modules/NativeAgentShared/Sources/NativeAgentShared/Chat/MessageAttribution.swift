import Foundation
// Blueprint: | `MessageAttribution.swift` | Recorded author, delivery evidence and reported sender thread for one message |

public struct MessageAttribution: Codable, Hashable, Sendable {
    public enum Speaker: Codable, Hashable, Sendable {
        case owner
        case person(account: String)
        case peer(id: String)
        case myself
        case helper(id: String)
        case body
        case unknown

        private enum CodingKeys: String, CodingKey {
            case owner, person, peer, myself, helper, body, unknown
        }
    }

    public struct Relay: Codable, Hashable, Sendable {
        public let surface: String
        public let via: String?
        public let contactID: String?
        public let conversationID: String?
        public let replyTo: String?
        public let reportedCodexThread: UUID?

        public init(surface: String, via: String? = nil, contactID: String? = nil,
                    conversationID: String? = nil, replyTo: String? = nil, reportedCodexThread: UUID? = nil) {
            self.surface = surface
            self.via = via
            self.contactID = contactID
            self.conversationID = conversationID
            self.replyTo = replyTo
            self.reportedCodexThread = reportedCodexThread
        }
    }

    public enum Evidence: String, Codable, Sendable {
        case admitted, recorded, reported, unknown
    }

    public let speaker: Speaker
    public let relay: Relay
    public let evidence: Evidence
    public let displayName: String?

    public static let unknown = Self(.unknown, relay: .init(surface: "unknown"), evidence: .unknown)

    public init(_ speaker: Speaker, relay: Relay, evidence: Evidence = .admitted, displayName: String? = nil) {
        self.relay = relay
        self.evidence = evidence
        switch speaker {
        case .peer(id: ""), .helper(id: ""), .person(account: ""):
            self.speaker = .unknown
        default:
            self.speaker = evidence == .admitted || evidence == .recorded ? speaker : .unknown
        }
        self.displayName = self.speaker == .unknown ? nil : InHand.writer(displayName)
    }

    private enum CodingKeys: String, CodingKey { case speaker, relay, evidence, displayName }

    public init(from decoder: Decoder) throws {
        guard let fields = try? decoder.container(keyedBy: CodingKeys.self),
              let relay = try? fields.decode(Relay.self, forKey: .relay), !relay.surface.isEmpty else {
            self = .unknown
            return
        }
        guard let speaker = try? fields.decode(Speaker.self, forKey: .speaker),
              let evidence = try? fields.decode(Evidence.self, forKey: .evidence) else {
            self = Self(.unknown, relay: relay, evidence: .unknown)
            return
        }
        self = Self(speaker, relay: relay, evidence: evidence, displayName: try? fields.decode(String.self, forKey: .displayName))
    }
}

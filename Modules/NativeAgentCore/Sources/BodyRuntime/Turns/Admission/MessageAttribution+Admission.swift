import Foundation
import NativeAgentCore
import NativeAgentShared
import MindCore
import PersistenceCore
// Blueprint: | `MessageAttribution+Admission.swift` | Bind verified senders and answering doors to incoming words |

extension MessageAttribution {
    static func direct(_ envelope: TurnEnvelope?, surface: String, team: String? = nil, name: String? = nil) -> Self {
        let relay = Relay(surface: surface)
        let unknown = Self(.unknown, relay: relay, evidence: .unknown)
        guard let envelope, envelope.surface == surface, envelope.agent == nil else { return unknown }
        switch surface {
        case "chat" where envelope.declaredRemote == false, "ios" where envelope.commandSignatureVerified == true:
            return Self(.owner, relay: relay)
        case "telegram":
            guard let account = envelope.verifiedUserId, let id = Int64(account), id > 0 else { return unknown }
            if envelope.senderIsNotOwner == false { return Self(.owner, relay: relay) }
            return Self(.person(account: account), relay: relay, displayName: name)
        case "slack":
            guard let user = envelope.verifiedUserId, let team = team.trimmedNonEmpty, team != "slack" else { return unknown }
            return Self(.person(account: team + ":" + user), relay: relay, displayName: name)
        default: return unknown
        }
    }

    static func contact(credential: String?, through route: String? = nil, via: String?, conversationID: String?,
                        replyTo: String?, identity: AgentContactIdentity?, reportedCodexThread: UUID? = nil, speakingAs: String? = nil) -> Self {
        let door = credential ?? route
        let peer = identity?.peers.first { $0["id"] == door }
        let relay = Relay(surface: AgentBridgeSurface.id, via: via ?? peer?["transport"], contactID: door,
                          conversationID: conversationID, replyTo: replyTo,
                          reportedCodexThread: via == "mcp" && credential != nil && peer != nil ? reportedCodexThread : nil)
        guard let credential, !credential.isEmpty, peer != nil else {
            return Self(.unknown, relay: relay, evidence: .unknown)
        }
        return Self(.peer(id: credential), relay: relay, displayName: speakingAs)
    }

    static func reply(from source: String?, through door: String, conversationID: String?, to replyID: String,
                      identity: AgentContactIdentity?) -> Self {
        let respondent = source.flatMap { $0.hasPrefix("peer:") ? String($0.dropFirst(5)).trimmedNonEmpty : nil }
        return contact(credential: respondent, through: door, via: nil, conversationID: conversationID,
                       replyTo: replyID, identity: identity)
    }

    var isCorrespondent: Bool {
        switch speaker {
        case .owner, .peer, .helper: true
        case .person, .unknown, .body, .myself: false
        }
    }

    var heardFrom: String {
        switch speaker {
        case .owner: "person"
        case .person: "person"
        case .peer(let id): "agent:peer:" + id
        case .helper(let id): "agent:bot:" + id
        case .myself: "self"
        case .body: "self"
        case .unknown: relay.surface == AgentBridgeSurface.id ? "agent:unknown" : "unknown"
        }
    }
}

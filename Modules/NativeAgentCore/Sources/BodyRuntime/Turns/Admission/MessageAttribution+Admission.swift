import Foundation
import NativeAgentCore
import NativeAgentShared
import MindCore
import PersistenceCore
// Blueprint: | `MessageAttribution+Admission.swift` | Bind verified senders and answering doors to incoming words |

extension MessageAttribution {
    static func direct(turn: Turn, surface: String) -> Self? {
        guard ["chat", "ios", "telegram"].contains(surface), let session = turn.session,
              let envelope = turn.envelope, envelope.surface == surface,
              turn.origin == nil, envelope.agent == nil else { return nil }
        let relay = Relay(surface: surface)
        if TurnRunner.isUsersTurn(surface: surface, sessionId: session, dataRoot: turn.dataRoot, turn: turn) {
            return Self(.owner, relay: relay)
        }
        if surface == "telegram", let account = envelope.verifiedUserId {
            if account.trimmingCharacters(in: .whitespacesAndNewlines) == TurnRunner.telegramOwnerId(dataRoot: turn.dataRoot) {
                return nil
            }
            return Self(.person(account: account), relay: relay)
        }
        return nil
    }

    static func contact(credential: String?, through route: String? = nil, via: String?, conversationID: String?,
                        replyTo: String?, identity: AgentContactIdentity?, reportedCodexThread: UUID? = nil) -> Self {
        let door = credential ?? route
        let peer = identity?.peers.first { $0["id"] == door }
        let relay = Relay(surface: AgentBridgeSurface.id, via: via ?? peer?["transport"], contactID: door,
                          conversationID: conversationID, replyTo: replyTo,
                          reportedCodexThread: via == "mcp" && credential != nil && peer != nil ? reportedCodexThread : nil)
        guard let credential, !credential.isEmpty, peer != nil else {
            return Self(.unknown, relay: relay, evidence: .unknown)
        }
        return Self(.peer(id: credential), relay: relay)
    }

    static func reply(from source: String?, through door: String, conversationID: String?, to replyID: String,
                      identity: AgentContactIdentity?) -> Self {
        let respondent = source.flatMap { $0.hasPrefix("peer:") ? String($0.dropFirst(5)).trimmedNonEmpty : nil }
        return contact(credential: respondent, through: door, via: nil, conversationID: conversationID,
                       replyTo: replyID, identity: identity)
    }

    static func recorded(in metadata: [String: JSONValue]) -> Self? {
        guard let value = metadata["attribution"], value != .null else { return nil }
        guard let recorded = try? value.decoded(as: Self.self) else { return .unknown }
        if recorded.speaker == .owner, metadata["origin"] != nil { return .unknown }
        return recorded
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

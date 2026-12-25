import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+ElsewhereAudience.swift` | `ElsewhereAudience`: whether the agent is itself in this room on this turn, and so may bring the rest of its life there: with the user at their doors, with an agent the user trusts, in its own thoughts and its own work. The one place that decides it |

extension TurnEngine {
    static func personContinuityAllowed(root: URL, sessionID: String, turn: Turn) throws -> Bool {
        if let decided = turn[PersonContinuity.self] { return decided }
        return try elsewhereAudience(root: root, sessionID: sessionID, turn: turn) == .personContinuity
    }

    enum ElsewhereAudience { case restrictedPeer, personContinuity, neither }

    static func elsewhereAudience(root: URL, sessionID: String, turn: Turn) throws -> ElsewhereAudience {
        let principal = turn.originPrincipal
        let agent = principal.hasPrefix("agent:")
        if turn.hasUntrustedSteering(requiringTrustedCaller: agent) { return .restrictedPeer }
        if let decided = turn[PersonContinuity.self] { return decided ? .personContinuity : .neither }
        guard let envelope = turn.envelope else { return .neither }
        if agent { return .personContinuity }
        switch principal {
        case "person":
            if let origin = turn.origin {
                guard origin.authored != .agent, origin.agent == nil, ["chat", "ios"].contains(origin.surface) else { return .neither }
            }
            guard envelope.agent == nil else { return .neither }
            let user = ["chat", "ios"].contains(envelope.surface) || TurnRunner.isUsersTurn(
                surface: envelope.surface, sessionId: sessionID, dataRoot: root, turn: turn)
            return user ? .personContinuity : .neither
        case "self":
            if !turn.steeringStamp().isEmpty || sessionID == Attention.stream { return .personContinuity }
            guard let row = try SessionConversation.checkedRow(sessionID, dataRoot: root) else { return .neither }
            let kind = SessionConversation(rows: [row]).kind(sessionID)
            if kind?.isOwnWork == true { return .personContinuity }
            guard kind?.isPersonConversation == true, let source = row["source"]?.stringValue else { return .neither }
            return ["app", "ios"].contains(source) ? .personContinuity : .neither
        default: return .neither
        }
    }

    static func livedRecallAllowed(root: URL, sessionID: String?, turn: Turn) throws -> Bool {
        guard let sessionID, !turn.originPrincipal.hasPrefix("agent:"), turn.workingHelper == nil,
              try !SessionConversation.checkedIsHelper(sessionID, dataRoot: root) else { return false }
        return try personContinuityAllowed(root: root, sessionID: sessionID, turn: turn)
    }

    static func peerContinuityTurn(_ turn: Turn) -> Bool {
        turn.untrustedSteering
    }
}

package enum PersonContinuity: NativeAgentCore.TurnPart { package static let unset: Bool? = nil }

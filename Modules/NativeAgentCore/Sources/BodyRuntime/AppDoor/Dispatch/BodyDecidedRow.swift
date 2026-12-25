import Foundation
import NativeAgentShared
import NativeAgentCore
import MindCore
// Blueprint: | `BodyDecidedRow.swift` | Record what kind of decision the agent made on its own, for whom, and how many times |

public enum BodyDecidedRow {
    static let source = "body_decided"

    public enum Act: String, Sendable { case did, ran, allowed, kept, improved, reenabled }

    public static func kind(of matter: Experience) -> String? {
        guard let from = matter.face?.from, Matter.ownDecisions.contains(from), matter.id.hasPrefix(from + ".") else { return nil }
        let parts = matter.id.dropFirst(from.count + 1).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 2 else { return nil }
        return parts.dropLast(2).joined(separator: ".")
    }

    public static func post(turn: Turn, requester: String, tool: String, sessionID: String?, dataRoot: URL, act: Act = .did) {
        Task { [turn] in _ = await record(turn: turn, requester: requester, tool: tool, sessionID: sessionID, dataRoot: dataRoot, act: act) }
    }

    public static func record(turn: Turn,
        requester: String, tool: String, sessionID: String?, dataRoot: URL, act: Act = .did
    ) async -> (id: String, decisions: Int)? {
        let envelope = TurnEnvelope.current(turn: turn, surface: "")
        let requester: String = {
            guard let work = turn.envelope?.workIdentity,
                  work.hasPrefix("carry."), work.count > 6 else { return requester }
            return "house." + work.dropFirst(6)
        }()
        guard requester.hasPrefix("house.") && envelope.agent == "self"
            || (!PeerDataTaint.trustedTurn(turn) && !PeerDataTaint.ownerTrusts(turn.dataRoot, requester)) else { return nil }
        let peerID = requester.hasPrefix("peer:") ? String(requester.dropFirst(5)) : envelope.verifiedUserId
        let contactRead: Result<[AgentPeerContact], any Error> = Result { try AgentPeerStore(dataRoot: dataRoot).list() }
        let peer: AgentPeerContact?
        let displayName: String
        let contactFailure: (any Error)?
        switch contactRead {
        case .success(let peers):
            peer = peers.first { $0.id == peerID || $0.name.caseInsensitiveCompare(requester) == .orderedSame }
            displayName = peer?.name ?? requester
            contactFailure = nil
        case .failure(let error):
            peer = nil
            displayName = requester
            contactFailure = error
        }
        let key = "\(source).\(act.rawValue):\(requester).\(tool)"
        let title = "I \(act == .allowed ? "allowed" : "ran"): \(displayName) → \(tool)"
        var words = sessionID.map { "Session: " + $0 } ?? ""
        if let contactFailure { words += "\nContact lookup unavailable: " + contactFailure.localizedDescription }
        do {
            return try await BodyDecisionRollups.shared.tell(key: key, title: String(title.prefix(200)), words: words,
                                                                dataRoot: dataRoot)
        } catch {
            FileHandle.standardError.write(Data("BodyDecidedRow: \(key) not recorded: \(error)\n".utf8))
            return nil
        }
    }
}

import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationReader.swift` | Choose the human or agent conversation reader |

public enum ConversationReader {
    static func basedOn(_ metadata: [String: JSONValue]?, dataRoot: URL) -> JSONValue? {
        let read = basis(metadata, dataRoot: dataRoot)
        return read.isUnread ? .null : read.outcomes.map { .array($0.map(JSONValue.string)) }
    }

    static func basis(_ metadata: [String: JSONValue]?, dataRoot: URL) -> TurnBasis {
        guard let turnID = OutcomeTraceIdentity.normalized(metadata?["turnTraceId"]?.stringValue) else { return .none }
        let root = TurnTracePersistLane(dataRootOverride: dataRoot).resolvedDataRoot()
        do {
            let outcomes = try ExperienceStore.at(root).recordedDispatchOutcomes(turnID: turnID)
            return TurnBasis(turnID: turnID, outcomes: outcomes.isEmpty ? nil : outcomes, isUnread: false)
        } catch { return TurnBasis(turnID: turnID, outcomes: nil, isUnread: true) }
    }

    @concurrent public static func open(turn: Turn, id: String, limit: Int?, dataRoot: URL) async -> JSONValue {
        do {
            guard let owner = try AgentConversationStore(dataRoot: dataRoot).resolveConversation(id, scope: turn.verifiedSessionID) else {
                throw ToolFailureError("This conversation is not in the saved session or contact records. Read chat.list or agent.contacts again.",
                    effects: .none, code: "conversation_not_found")
            }
            switch owner {
            case .session(let row):
                guard let session = row["id"]?.stringValue else { throw CocoaError(.fileReadCorruptFile) }
                let snapshot = try await HumanConversationReader.readSnapshot(sessionID: session, row: row, dataRoot: dataRoot, surface: nil)
                return try HumanConversationReader.open(turn: turn, snapshot: snapshot, limit: min(128, max(1, limit ?? 8)), dataRoot: dataRoot)
            case .agent(let row):
                let peer = row.agent.hasPrefix("peer:") ? try AgentPeerStore(dataRoot: dataRoot).list().first { "peer:" + $0.id == row.agent } : nil
                return ContactStory(agent: row.agent, name: row.name, dataRoot: dataRoot, turn: turn, limit: min(100, max(1, limit ?? 100)),
                                    conversation: row.agent.hasPrefix("peer:") ? row : nil).told(AgentConversationView.storyHead(row, peer: peer, dataRoot: dataRoot))
            }
        } catch { return ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none) }
    }
}

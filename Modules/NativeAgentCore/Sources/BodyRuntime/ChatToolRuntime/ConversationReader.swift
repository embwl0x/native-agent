import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationReader.swift` | Choose the human or agent conversation reader |

public enum ConversationReader {
    static func basedOn(_ metadata: [String: JSONValue]?, dataRoot: URL) -> JSONValue? {
        guard let turnID = OutcomeTraceIdentity.normalized(metadata?["turnTraceId"]?.stringValue) else { return nil }
        let root = TurnTracePersistLane(dataRootOverride: dataRoot).resolvedDataRoot()
        do {
            let outcomes = try ExperienceStore.at(root).recordedDispatchOutcomes(turnID: turnID)
            return outcomes.isEmpty ? nil : .array(outcomes.map(JSONValue.string))
        } catch {
            return .null
        }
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
                return AgentConversationView.view(row, details: false, read: true, dataRoot: dataRoot, historyLimit: limit ?? 8)
            }
        } catch { return ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none) }
    }
}

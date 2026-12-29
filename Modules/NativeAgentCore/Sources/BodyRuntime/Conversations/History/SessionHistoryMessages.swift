import MacNerves
import Foundation
import CryptoKit
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `SessionHistoryMessages.swift` | Project the held slice by room and role and shared delivered identities. Add each row's held width; the text is never walked again to size it |

package enum SessionHistoryMessages {
    package struct Result: Sendable {
        package let messages: [LLMMessage]
        package var characters = 0
        package let replayedRunIds: Set<String>
        package let historyIdentities: Set<String>
        package var contextWindow: String = "0:"

        package static let empty = Result(
            messages: [], replayedRunIds: [], historyIdentities: []
        )
    }

    static func project(_ admitted: ArraySlice<SessionHistoryPromptRenderer.Renderable>, destination: String?) -> Result {
        guard let first = admitted.first else { return .empty }
        var messages: [LLMMessage] = []
        var groupRole: LLMMessage.Role?
        var room: String?
        var groupText = "", characters = 0
        var historyIdentities = Set<String>()
        var replayedRunIds = Set<String>()

        func finishGroup() {
            if let groupRole { messages.append(LLMMessage(role: groupRole, content: [.text(groupText)])) }
        }

        func separate(_ role: LLMMessage.Role) {
            messages.append(.separating(role))
            characters += LLMMessage.roomBreak.count
        }

        for row in admitted where !row.replayed.isEmpty {
            let role: LLMMessage.Role = row.isTool || row.role == "assistant" ? .assistant : .user, text = row.wire
            if groupRole == nil, role == .assistant {
                let opening = "[Earlier conversation; your retained replies and call results follow.]"
                messages.append(.user(opening))
                characters += opening.count
            }
            characters += row.width
            if !row.isTool, row.role == "user", let runId = row.runId { replayedRunIds.insert(runId) }
            historyIdentities.insert(row.historyIdentity)
            if role == groupRole, room == row.conversation {
                characters += 2
                groupText.append("\n\n")
                groupText.append(text)
            } else {
                finishGroup()
                if role == groupRole { separate(role) }
                room = row.conversation
                groupRole = role
                groupText = text
            }
        }
        finishGroup()
        if groupRole == .user, let destination, room != destination { separate(.user) }

        return Result(
            messages: messages, characters: characters,
            replayedRunIds: replayedRunIds,
            historyIdentities: historyIdentities,
            contextWindow: first.historyIdentity
        )
    }

    package static func sealedCount(_ context: TurnContext) -> Int {
        let history = context.historyMessages
        return context.historyReplaySpec?.currentUser != nil || history.last?.role != .assistant ? history.count : history.count - 1
    }
}

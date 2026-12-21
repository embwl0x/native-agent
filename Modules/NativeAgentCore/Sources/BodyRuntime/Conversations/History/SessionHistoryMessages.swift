import MacNerves
import Foundation
import CryptoKit
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `SessionHistoryMessages.swift` | Project the held slice into adjacent roles and shared delivered identities. Measure individual rows in their replay form only for a budget cut |

package enum SessionHistoryMessages {
    package struct Result: Sendable {
        package let messages: [LLMMessage]
        package var characters: Int {
            LLMMessage.inputCharacters(messages, system: nil, tools: [])
        }
        package let replayedRunIds: Set<String>
        package let historyIdentities: Set<String>
        package var contextWindow: String = "0:"

        package static let empty = Result(
            messages: [], replayedRunIds: [], historyIdentities: []
        )
    }

    package struct Admission: Sendable {
        let renderables: [SessionHistoryPromptRenderer.Renderable]
        package var heldRows: Int { renderables.count }
    }

    package static func admission(
        messages: [HistoryChatMessage], dataRoot: URL,
        historyLimit: Int,
        budget: ContextBudgetPolicy.Resolved
    ) async -> Admission? {
        admission(
            renderables: await SessionHistoryPromptRenderer.renderables(messages, dataRoot: dataRoot, cacheableOnly: false),
            historyLimit: historyLimit
        )
    }

    package static func admission(
        renderables: [SessionHistoryPromptRenderer.Renderable],
        historyLimit: Int
    ) -> Admission? {
        guard historyLimit > 0, !renderables.isEmpty else { return nil }
        return Admission(renderables: renderables)
    }

    private static func message(_ row: SessionHistoryPromptRenderer.Renderable) -> (role: LLMMessage.Role, text: String) {
        if row.isTool || row.role == "assistant" { return (.assistant, row.replayed) }
        if row.role == "user" { return (.user, row.replayedUserText) }
        return (.user, "[\(row.role)] " + row.replayed)
    }

    static func prefixCharacters(_ admission: Admission) -> [Int] {
        var widths: [String: Int] = [:]
        widths.reserveCapacity(admission.heldRows)
        for row in admission.renderables where !row.replayed.isEmpty {
            widths[row.historyIdentity] = message(row).text.count
        }
        var prefix = [0]
        prefix.reserveCapacity(admission.heldRows + 1)
        for (index, row) in admission.renderables.enumerated() {
            prefix.append(prefix[index] + (widths[row.historyIdentity] ?? 0))
        }
        return prefix
    }

    static func project(_ admitted: ArraySlice<SessionHistoryPromptRenderer.Renderable>) -> Result {
        guard let first = admitted.first else { return .empty }
        var messages: [LLMMessage] = []
        var groupRole: LLMMessage.Role?
        var groupText = ""
        var historyIdentities = Set<String>()
        var replayedRunIds = Set<String>()

        func finishGroup() {
            if let groupRole { messages.append(LLMMessage(role: groupRole, content: [.text(groupText)])) }
        }

        for row in admitted where !row.replayed.isEmpty {
            let (role, text) = message(row)
            if groupRole == nil, role == .assistant {
                messages.append(.user("[Earlier conversation; your retained replies and call results follow.]"))
            }
            if !row.isTool, row.role == "user", let runId = row.runId { replayedRunIds.insert(runId) }
            historyIdentities.insert(row.historyIdentity)
            if role == groupRole {
                groupText.append("\n\n")
                groupText.append(text)
            } else {
                finishGroup()
                groupRole = role
                groupText = text
            }
        }
        finishGroup()

        return Result(
            messages: messages,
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

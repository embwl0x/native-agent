import MacNerves
import Foundation
import CryptoKit
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `SessionHistoryMessages.swift` | `admission`, `project`, `sealedCount`: the held messages no later row can join. |

package enum SessionHistoryMessages {
    package struct Result: Sendable {
        package let messages: [LLMMessage]
        package var characters: Int {
            LLMMessage.inputCharacters(messages, system: nil, tools: [])
        }
        package let replayedRunIds: Set<String>
        package var historyIdentities: Set<String> = []
        package var rowCharacters: [String: Int] = [:]
        package var contextWindow: String = "0:"

        package static let empty = Result(
            messages: [], replayedRunIds: []
        )
    }

    package struct Admission: Sendable {
        let renderables: [(row: SessionHistoryPromptRenderer.Renderable, body: String)]
        package var heldRows: Int { renderables.count }
    }

    package static func admission(
        messages: [HistoryChatMessage], dataRoot: URL,
        historyLimit: Int,
        budget: ContextBudgetPolicy.Resolved
    ) async -> Admission? {
        admission(
            renderables: await SessionHistoryPromptRenderer.renderables(messages, dataRoot: dataRoot, cacheableOnly: false),
            historyLimit: historyLimit, budget: budget
        )
    }

    package static func admission(
        renderables: [SessionHistoryPromptRenderer.Renderable],
        historyLimit: Int,
        budget: ContextBudgetPolicy.Resolved
    ) -> Admission? {
        guard max(0, historyLimit) > 0 else { return nil }
        guard !renderables.isEmpty else { return nil }
        return Admission(renderables: renderables.map { (row: $0, body: $0.replayed) })
    }

    package static func project(
        messages: [HistoryChatMessage], dataRoot: URL,
        historyLimit: Int,
        budget: ContextBudgetPolicy.Resolved
    ) async -> Result {
        guard let admission = await admission(
            messages: messages, dataRoot: dataRoot,
            historyLimit: historyLimit,
            budget: budget
        ) else { return .empty }
        return project(admission)
    }

    package static func project(
        _ admission: Admission
    ) -> Result {
        let admitted = admission.renderables
        guard !admitted.isEmpty else { return .empty }

        var out: [(role: LLMMessage.Role, texts: [String], identities: Set<String>)] = []
        var rowCharacters: [String: Int] = [:]
        var replayedRunIds = Set<String>()

        func append(_ role: LLMMessage.Role, _ text: String, identity: String?) {
            let identities: Set<String> = identity.map { [$0] } ?? []
            if out.last?.role == role {
                out[out.count - 1].texts.append(text)
                out[out.count - 1].identities.formUnion(identities)
            } else {
                out.append((role, [text], identities))
            }
        }

        for (row, body) in admitted {
            if body.isEmpty { continue }
            if out.isEmpty, row.isTool || row.role == "assistant" {
                append(.user, "[Earlier conversation; your retained replies and call results follow.]", identity: nil)
            }
            if row.isTool {
                rowCharacters[row.historyIdentity] = body.count
                append(.assistant, body, identity: row.historyIdentity)
                continue
            }
            switch row.role {
            case "user":
                let text = row.replayedUserText
                rowCharacters[row.historyIdentity] = text.count
                append(.user, text, identity: row.historyIdentity)
                if let runId = row.runId {
                    replayedRunIds.insert(runId)
                }
            case "assistant":
                rowCharacters[row.historyIdentity] = body.count
                append(.assistant, body, identity: row.historyIdentity)
            default:
                let text = "[\(row.role)] " + body
                rowCharacters[row.historyIdentity] = text.count
                append(.user, text, identity: row.historyIdentity)
            }
        }

        let delivered = out.reduce(into: Set<String>()) { $0.formUnion($1.identities) }
        return Result(
            messages: out.map { LLMMessage(role: $0.role, content: [.text($0.texts.joined(separator: "\n\n"))]) },
            replayedRunIds: replayedRunIds,
            historyIdentities: delivered,
            rowCharacters: rowCharacters.filter { delivered.contains($0.key) },
            contextWindow: admitted.first?.row.historyIdentity ?? "0:"
        )
    }

    package static func sealedCount(_ context: TurnContext) -> Int {
        let history = context.historyMessages
        return context.historyReplaySpec?.currentUser != nil || history.last?.role != .assistant ? history.count : history.count - 1
    }
}

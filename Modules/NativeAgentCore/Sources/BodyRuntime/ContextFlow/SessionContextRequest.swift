import Dispatch
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import ProviderRouting
// Blueprint: | `SessionContextRequest.swift` | Size the request from checked history, reuse earlier leads for the same delivered rows within a replay, narrow the lineage to what the replay carries, and hold whole-turn boundaries for the live request |

public struct SessionContextRequest: Sendable {
    public let characters: Int
    public let historyCharacters: Int
    public init(messages: [LLMMessage], system: String?, tools: [LLMToolSchema],
                historyCharacters: Int) throws {
        try self.init(messages: messages,
            systemAndToolsCharacters: LLMMessage.inputCharacters([], system: system, tools: tools),
            historyCharacters: historyCharacters)
    }
    package init(messages: [LLMMessage], systemAndToolsCharacters: Int,
                 historyCharacters: Int) throws {
        let body = LLMMessage.inputCharacters(messages, system: nil, tools: [], toolResultContent: providerToolResultContent)
        try self.init(base: body, adding: systemAndToolsCharacters, historyCharacters: historyCharacters)
    }

    func includingReasoning(_ replay: Int) throws -> Self {
        try Self(base: characters, adding: replay, historyCharacters: historyCharacters)
    }

    private init(base: Int, adding extra: Int, historyCharacters: Int) throws {
        let (count, overflow) = base.addingReportingOverflow(extra)
        guard !overflow, extra >= 0 else {
            throw ProviderRoutingError.configurationFailed("The built request size is not representable.")
        }
        characters = count
        self.historyCharacters = historyCharacters
    }
}

package struct SessionReplaySpec: Sendable {
    final class EarlierLeads: Sendable {
        private struct State {
            var delivered: Set<String>?
            var leads: (text: String?, runs: Set<String>) = (nil, [])
            var renders: Int64 = 0
            var reuses: Int64 = 0
            var renderUs: Int64 = 0
        }

        private let state = Mutex(State())
        private let render: @Sendable (Set<String>) -> (text: String?, runs: Set<String>)

        init(_ render: @escaping @Sendable (Set<String>) -> (text: String?, runs: Set<String>)) {
            self.render = render
        }

        func select(excluding delivered: Set<String>) -> (text: String?, runs: Set<String>) {
            state.withLock { last in
                if last.delivered == delivered {
                    last.reuses += 1
                    return last.leads
                }
                let start = DispatchTime.now().uptimeNanoseconds
                last.leads = render(delivered)
                last.renderUs += Int64((DispatchTime.now().uptimeNanoseconds - start) / 1_000)
                last.renders += 1
                last.delivered = delivered
                return last.leads
            }
        }

        var totals: (renders: Int64, reuses: Int64, renderUs: Int64) {
            state.withLock { ($0.renders, $0.reuses, $0.renderUs) }
        }
    }

    package let replacementUserMessageID: String?
    package var historySnapshot: SessionHistoryTail? = nil
    package var historyReceipts: (@Sendable (Set<String>) -> (text: String, historyIdentities: Set<String>, runs: Set<String>)?)? = nil
    var historyLeads: EarlierLeads? = nil
    package var currentUser: SessionHistoryPromptRenderer.Renderable? = nil
    package var strand: SessionStrand.Lineage? = nil
    var heldBoundary: Result<Int?, any Error>? = nil

    func carrying(_ held: Set<String>, retaining runs: Set<String>) -> SessionReplaySpec {
        guard let strand else { return self }
        let receipts = historyReceipts?(held)
        let leads = historyLeads?.select(excluding: held.union(receipts?.historyIdentities ?? [])).runs ?? []
        var carried = self
        carried.strand = strand.carrying(runs.union(receipts?.runs ?? []).union(leads))
        return carried
    }
    package init(replacementUserMessageID: String?) {
        self.replacementUserMessageID = replacementUserMessageID
    }
}

package enum SessionRequestMessages {
    package struct Seed: Sendable {
        package let messages: [LLMMessage]
        package let sent: SentTurnContext
        package let currentUserIndex: Int
    }
    package static func seed(history: [LLMMessage], block: String, liveBlocks: [LLMContentBlock]? = nil,
        model: String, provider: String?, userText: String, replayText: String? = nil, images: [LLMContentBlock]) -> Seed {
        let sent = SentTurnContext(block: block, model: model, provider: provider, userText: userText)
        let spoken = replayText ?? userText
        var blocks: [LLMContentBlock] = []
        if let liveBlocks { blocks += liveBlocks }
        else if !sent.block.isEmpty { blocks.append(.text(sent.block)) }
        blocks += images.isEmpty ? [.text(spoken)] : LLMMessage.userWithImages(spoken, images: images).content
        var messages = history
        let index: Int
        if let last = messages.last, last.role == .user {
            index = messages.count - 1
            if replayText != nil, blocks.count == 1, case .text(let words)? = blocks.first,
               last.content.count == 1, case .text(let held)? = last.content.first {
                messages[index] = LLMMessage(role: .user, content: [.text(held + "\n\n" + words)])
            } else {
                messages[index] = LLMMessage(role: .user, content: last.content + blocks)
            }
        } else {
            index = messages.count
            messages.append(LLMMessage(role: .user, content: blocks))
        }
        return Seed(messages: messages, sent: sent, currentUserIndex: index)
    }
}

import Dispatch
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import ProviderRouting
// Blueprint: | `SessionContextRequest.swift` | Size the request from checked history, reuse earlier leads for the same delivered rows within a replay, carry what the opening is told beside its history, and hold whole-turn boundaries for the live request |

public struct SessionContextRequest: Sendable {
    public let characters: Int
    public let historyCharacters: Int
    public let pictureTokens: Int
    public init(messages: [LLMMessage], system: String?, tools: [LLMToolSchema],
                historyCharacters: Int, model: String, settled: (messages: Int, characters: Int) = (0, 0)) throws {
        try self.init(messages: messages,
            systemAndToolsCharacters: LLMMessage.inputCharacters([], system: system, tools: tools),
            historyCharacters: historyCharacters, model: model, settled: settled)
    }
    package init(messages: [LLMMessage], systemAndToolsCharacters: Int,
                 historyCharacters: Int, model: String, settled: (messages: Int, characters: Int) = (0, 0)) throws {
        let body = settled.characters + LLMMessage.inputCharacters(Array(messages.dropFirst(settled.messages)), system: nil, tools: [],
            toolResultContent: providerToolResultContent)
        let (count, overflow) = body.addingReportingOverflow(systemAndToolsCharacters)
        guard !overflow, systemAndToolsCharacters >= 0 else {
            throw ProviderRoutingError.configurationFailed("The built request size is not representable.")
        }
        characters = count
        self.historyCharacters = historyCharacters
        pictureTokens = LLMMessage.pictureTokens(messages, model: model)
    }
}

package struct SessionReplaySpec: Sendable {
    final class EarlierLeads: Sendable {
        typealias Selection = SessionHistoryPromptRenderer.Earlier
        private struct State {
            var delivered: Set<String>?
            var leads: Selection?
            var renders: Int64 = 0
            var reuses: Int64 = 0
            var renderUs: Int64 = 0
        }

        private let state = Mutex(State())
        private let render: @Sendable (Set<String>) -> Selection?

        init(_ render: @escaping @Sendable (Set<String>) -> Selection?) {
            self.render = render
        }

        func select(excluding delivered: Set<String>) -> Selection? {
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
    var told: String? = nil
    var historyLeads: EarlierLeads? = nil
    package var currentUser: SessionHistoryPromptRenderer.Renderable? = nil
    var hiddenHand: String? = nil
    package var strand: SessionStrand.Lineage? = nil {
        didSet { contributors.formUnion(strand?.conversations ?? []) }
    }
    private(set) var contributors: Set<String> = []
    let hold = SessionRequestHold()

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
        model: String, provider: String?, userText: String,
        hand: String? = nil, replayText: String? = nil, images: [LLMContentBlock]) -> Seed {
        let sent = SentTurnContext(model: model, provider: provider, userText: userText)
        let spoken = replayText ?? SessionHistoryPromptRenderer.Renderable.held(hand, userText)
        var blocks: [LLMContentBlock] = []
        if let liveBlocks { blocks += liveBlocks }
        else if !block.isEmpty { blocks.append(.text(block)) }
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

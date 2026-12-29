import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import ProviderRouting
// Blueprint: | `SessionContextRequest.swift` | Size the request from checked history, set the turn's notes apart from the message they stand before, carry what the opening is told beside its history, and hold whole-turn boundaries for the live request |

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
    package let replacementUserMessageID: String?
    package var historySnapshot: SessionHistoryTail? = nil
    var told: String? = nil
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
    package static let notesOpen = "[My notes for this turn: what I know beside the conversation. Nobody is saying this to me.]\n\n"
    package static let notesClose = "\n\n[End of my notes. The message I am answering now:]\n\n"

    package struct Seed: Sendable {
        package let messages: [LLMMessage]
        package let sent: SentTurnContext
        package let currentUserIndex: Int
    }
    package static func seed(history: [LLMMessage], block: String, liveBlocks: [LLMContentBlock]? = nil,
        model: String, provider: String?, userText: String,
        address: String? = nil, hand: String? = nil, replayText: String? = nil, images: [LLMContentBlock]) -> Seed {
        let sent = SentTurnContext(model: model, provider: provider, userText: userText)
        let spoken = replayText ?? ((address ?? "") + SessionHistoryPromptRenderer.Renderable.held(hand, userText))
        var blocks: [LLMContentBlock] = liveBlocks ?? (block.isEmpty ? [] : [.text(block)])
        if !blocks.isEmpty { blocks = [.text(notesOpen)] + blocks + [.text(notesClose)] }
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

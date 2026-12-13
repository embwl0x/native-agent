import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import ProviderRouting
// Blueprint: | `SessionContextRequest.swift` | Request sizing and replay inputs; current public evidence stays separate from live private context |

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
        let (count, overflow) = LLMMessage.inputCharacters(messages, system: nil, tools: [], toolResultContent: providerToolResultContent)
            .addingReportingOverflow(systemAndToolsCharacters)
        guard !overflow, systemAndToolsCharacters >= 0 else {
            throw ProviderRoutingError.configurationFailed("The built request size is not representable.")
        }
        characters = count
        self.historyCharacters = historyCharacters
    }
    public typealias Builder = @Sendable ([JSONValue], Int, Data?) async throws -> SessionContextRequest

    package static func transcript(_ rows: [JSONValue]) throws -> Data {
        var bytes = Data()
        for row in rows {
            bytes.append(try row.serializedData(pretty: false))
            bytes.append(10)
        }
        return bytes
    }
}

package struct SessionReplaySpec: Codable, Sendable {
    package let historyLimit: Int
    package let excludedRunID: String?
    package let replacementUserMessageID: String?
    package var historySnapshot: SessionHistoryTail? = nil
    package var historyReceipts: (@Sendable (Set<String>) -> (text: String, historyIdentities: Set<String>)?)? = nil
    package var historyLeads: (@Sendable (Set<String>) -> String?)? = nil
    package var currentUser: SessionHistoryPromptRenderer.Renderable? = nil
    private enum CodingKeys: String, CodingKey { case historyLimit, excludedRunID, replacementUserMessageID }
    package init(historyLimit: Int, excludedRunID: String?, replacementUserMessageID: String?) {
        self.historyLimit = historyLimit; self.excludedRunID = excludedRunID
        self.replacementUserMessageID = replacementUserMessageID
    }

    package func messages(_ rows: [JSONValue], dataRoot: URL) throws -> [HistoryChatMessage] {
        let selected = SessionHistoryReader(dataRoot: dataRoot).promptMessagesWithStats(
            transcript: try SessionContextRequest.transcript(rows))
        return SessionHistoryTail.select(
            try selected.checkedMessages(), beforeQuestionID: replacementUserMessageID, excludingRunID: excludedRunID)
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

package struct SessionContextPlan: Codable, Sendable {
    let replay: SessionReplaySpec
    let currentRunID: String
    let currentUserMessageID: String?
    let systemAndToolsCharacters: Int
    let additionalCharacters: Int
    let model: String
    let provider: String?

    package init(replay: SessionReplaySpec, currentRunID: String, currentUserMessageID: String?,
                 systemAndToolsCharacters: Int, additionalCharacters: Int, model: String, provider: String?) {
        self.replay = replay; self.currentRunID = currentRunID; self.currentUserMessageID = currentUserMessageID
        self.systemAndToolsCharacters = systemAndToolsCharacters; self.additionalCharacters = additionalCharacters; self.model = model; self.provider = provider
    }
    package var encoded: Data { get throws { try JSONEncoder().encode(self) } }
    package func build(_ rows: [JSONValue], dataRoot: URL, heldWindow: String?,
                       windowTokens: Int, outputTokens: Int, charactersPerToken: Double) async throws -> SessionContextRequest {
        guard systemAndToolsCharacters >= 0, additionalCharacters >= 0, !currentRunID.isEmpty,
              let row = rows.last(where: {
                  guard let fields = $0.objectValue else { return false }
                  return SentTurnContext.matches(fields, runID: currentRunID, userMessageID: currentUserMessageID)
              })?.objectValue,
              let sent = SentTurnContext(metadata: row["metadata"]?.objectValue),
              sent.model == model, sent.provider == provider, sent.userText != nil else {
            throw ProviderRoutingError.configurationFailed(
                "The admitted request's exact user context is unavailable. Repair its saved user-row delivery before measuring this conversation.")
        }
        let nextReplay = SessionReplaySpec(historyLimit: replay.historyLimit,
            excludedRunID: nil, replacementUserMessageID: nil)
        let messages = try nextReplay.messages(rows, dataRoot: dataRoot)
        let admission = try await SessionHistoryMessages.admission(messages: messages, dataRoot: dataRoot, historyLimit: replay.historyLimit,
            budget: ContextBudgetPolicy.resolve(windowTokens: windowTokens))
        let (fixedCharacters, overflow) = systemAndToolsCharacters.addingReportingOverflow(additionalCharacters)
        guard !overflow else { throw ProviderRoutingError.configurationFailed("The admitted request size is not representable.") }
        func request(_ history: SessionHistoryMessages.Result) throws -> SessionContextRequest {
            let seed = SessionRequestMessages.seed(history: history.messages, block: sent.block,
                model: model, provider: provider, userText: "", images: [])
            return try SessionContextRequest(messages: seed.messages, systemAndToolsCharacters: fixedCharacters,
                historyCharacters: history.characters)
        }
        guard let admission else { return try request(.empty) }
        let history = SessionHistoryMessages.project(admission)
        let tail = SessionHistoryTail(admission, rowCharacters: history.rowCharacters)
        let anchor = tail.boundary(at: heldWindow) ?? 0
        var built = try request(anchor > 0 ? tail.project(from: anchor) : history)
        let inputBudget = Double(ContextBudgetPolicy.inputTokens(windowTokens: windowTokens, outputTokens: outputTokens)) * charactersPerToken
        if Double(built.characters) > inputBudget {
            let halfBudget = try SessionHistoryTail.halfBudgetCharacters(windowTokens: windowTokens, outputTokens: outputTokens,
                charactersPerToken: charactersPerToken)
            let fixed = built.characters - built.historyCharacters
            for checkpoint in tail.fittingCheckpoints(halfBudgetCharacters: halfBudget,
                maximumRetainedCharacters: inputBudget - Double(fixed), after: anchor) {
                built = try request(tail.project(after: checkpoint))
                if Double(built.characters) <= inputBudget { break }
            }
        }
        return built
    }
}

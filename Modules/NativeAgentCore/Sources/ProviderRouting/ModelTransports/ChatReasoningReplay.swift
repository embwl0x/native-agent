import CryptoKit
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatReasoningReplay.swift` | Call-bound reasoning replay, request sizing and required assistant reasoning fields |

protocol ChatReasoningProfile: HTTPProviderProfile {
    var reasoningMode: ChatCompletionsStreamDecoder.ReasoningMode { get }
    var reasoningLedger: ToolCallReplayLedger<JSONValue> { get }
    var extendsWholeRequest: Bool { get }
    var owesReasoningOnEveryAssistantRow: Bool { get }
}

extension ChatReasoningProfile {
    var extendsWholeRequest: Bool { false }
    var owesReasoningOnEveryAssistantRow: Bool { false }
}

package enum AdmittedReasoningCharacters: LLMCallPart { package static let unset: Int? = nil }

struct ChatReasoningReplay: Sendable {
    let mode: ChatCompletionsStreamDecoder.ReasoningMode
    private let ledger: ToolCallReplayLedger<JSONValue>
    private var prefix: Data?
    private var sent: (key: String, next: SentConversation, root: URL)?
    private(set) var characters = 0

    init(_ profile: any ChatReasoningProfile, body: inout [String: Any], input: ProviderStreamInput) async throws {
        mode = profile.reasoningMode
        ledger = profile.reasoningLedger
        let owesReasoning = profile.owesReasoningOnEveryAssistantRow && mode == .content
        let call = input.call
        let session = call.cacheScope ?? call.session
        let localTurn = call.turn?.session == nil ? call.turn?.id : nil
        guard session?.isEmpty == false || localTurn?.isEmpty == false else {
            var rows = try OpenAITransport.chatMessages(messages: input.messages, system: input.system)
            if owesReasoning { Self.fillMissingReasoning(in: &rows) }
            body["messages"] = rows
            return
        }
        let messages = try OpenAITransport.chatMessages(messages: [], system: input.system)
        let identity: [String: Any] = ["provider": profile.providerId, "session": session ?? "", "localTurn": localTurn ?? "",
            "verified": call.cacheScope ?? call.turn?.verifiedSessionID ?? "", "scope": session ?? "", "root": call.turn?.dataRoot.path ?? "",
            "model": input.model, "tools": body["tools"] ?? [], "system": messages]
        var hash = SHA256()
        let identityBytes = try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys])
        hash.update(data: identityBytes)
        var perMessage: [[[String: Any]]] = []
        var unsigned: [[[String: Any]]] = []
        for message in input.messages {
            var rows = try chatCompletionsMessages(from: message)
            unsigned.append(rows)
            if message.role == .assistant, rows.first?["tool_calls"] != nil {
                let calls = message.content.compactMap { block -> LLMStreamToolCall? in
                    guard case .toolUse(let id, let name, let args) = block else { return nil }
                    return .init(id: id, name: name, inputJSON: args)
                }
                let keys = try Self.keys(Data(hash.finalize()), calls)
                if mode == .callExtra {
                    let kept = await ledger.payload(forAny: keys)?.objectValue ?? [:]
                    var toolCalls = rows[0]["tool_calls"] as? [[String: Any]] ?? []
                    for index in toolCalls.indices {
                        let id = toolCalls[index]["id"] as? String ?? ""
                        if let extra = kept[id] {
                            toolCalls[index]["extra_content"] = extra.foundationObject
                            characters += try extra.serializedData(pretty: false).count
                        } else if index == 0 {
                            toolCalls[index]["extra_content"] = Self.unsignedCall
                        }
                    }
                    if let limit = call[AdmittedReasoningCharacters.self], characters > limit {
                        throw ProviderFailure.Diagnostic(cause: .requestRejected, detail: "Reasoning replay grew after admission. Fit the request again.")
                    }
                    rows[0]["tool_calls"] = toolCalls
                } else if let value = await ledger.payload(forAny: keys) {
                    let field = [mode.rawValue: value.foundationObject]
                    let bytes = try JSONSerialization.data(withJSONObject: field, options: [.sortedKeys])
                    characters += String(decoding: bytes, as: UTF8.self).count - 1
                    if let limit = call[AdmittedReasoningCharacters.self], characters > limit {
                        throw ProviderFailure.Diagnostic(cause: .requestRejected, detail: "Reasoning replay grew after admission. Fit the request again.")
                    }
                    rows[0][mode.rawValue] = field[mode.rawValue]
                }
            }
            if owesReasoning { Self.fillMissingReasoning(in: &rows) }
            for row in rows { hash.update(data: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])) }
            perMessage.append(rows)
        }
        prefix = Data(hash.finalize())
        guard profile.extendsWholeRequest, session?.isEmpty == false else {
            body["messages"] = messages + perMessage.flatMap { $0 }
            return
        }
        let key = Data(SHA256.hash(data: identityBytes)).base64EncodedString()
        let rendered = try perMessage.map { try $0.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) } }
        let agreed = try unsigned.map { try $0.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) } }
        let root = call.turn?.dataRoot ?? PersistenceCore.defaultDataRoot()
        let window = FirstPartyModelCatalog.descriptor(for: input.model, providerID: profile.providerId, dataRoot: root)?.contextLength ?? 0
        let prior = try await SentConversation.ledger.read(key, root: root)
        let plan = SentConversation.plan(after: prior, rendered: rendered, agreed: agreed,
                                         messages: input.messages, limit: window)
        characters += plan.grown
        if let limit = call[AdmittedReasoningCharacters.self], characters > limit {
            throw ProviderFailure.Diagnostic(cause: .requestRejected, detail: "Reasoning replay grew after admission. Fit the request again.")
        }
        var rows: [Any] = messages
        for row in plan.next.wire { rows.append(try JSONSerialization.jsonObject(with: row)) }
        body["messages"] = rows
        sent = (key, plan.next, root)
    }

    private static func fillMissingReasoning(in rows: inout [[String: Any]]) {
        for index in rows.indices where rows[index]["role"] as? String == "assistant" && rows[index]["reasoning_content"] == nil {
            rows[index]["reasoning_content"] = ""
        }
    }

    private static let unsignedCall: [String: [String: String]] = ["google": ["thought_signature": "skip_thought_signature_validator"]]

    private static func keys(_ prefix: Data, _ calls: [LLMStreamToolCall]) throws -> [String] {
        let siblings: [[Any]] = try calls.map { [$0.id, $0.name, try JSONSerialization.jsonObject(with: $0.inputJSON)] }
        let bytes = prefix + (try JSONSerialization.data(withJSONObject: siblings, options: [.sortedKeys]))
        let group = Data(SHA256.hash(data: bytes)).base64EncodedString()
        return calls.map { group + ":" + $0.id }
    }

    func settle(reply: String?) async {
        guard let sent else { return }
        var kept = sent.next
        let words = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        kept.reply = words.isEmpty ? nil : words
        await SentConversation.ledger.write(sent.key, kept, root: sent.root)
    }

    func record(_ value: JSONValue?, calls: [LLMStreamToolCall]) async throws {
        guard let prefix, !calls.isEmpty else { return }
        let keys = try Self.keys(prefix, calls)
        if let value { await ledger.record(value, callIDs: keys) }
        else { await ledger.forget(callIDs: keys) }
    }
}

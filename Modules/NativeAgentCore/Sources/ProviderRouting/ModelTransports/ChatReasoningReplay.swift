import CryptoKit
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatReasoningReplay.swift` | Chat Completions rows with each reply's own reasoning put back, required reasoning fields and the whole request a cache holds |

protocol ChatReasoningProfile: HTTPProviderProfile {
    var reasoningMode: ChatCompletionsStreamDecoder.ReasoningMode { get }
    var extendsWholeRequest: Bool { get }
    var owesReasoningOnEveryAssistantRow: Bool { get }
}

extension ChatReasoningProfile {
    var extendsWholeRequest: Bool { false }
    var owesReasoningOnEveryAssistantRow: Bool { false }
}

struct ChatReasoningReplay: Sendable {
    let mode: ChatCompletionsStreamDecoder.ReasoningMode
    private let provider: String
    private let model: String
    private let prefix: Data?
    private var sent: (key: String, next: SentConversation, root: URL)?
    private(set) var grown = 0
    var keepsReply: Bool { sent != nil }

    init(_ profile: any ChatReasoningProfile, body: inout [String: Any], input: ProviderStreamInput) async throws {
        mode = profile.reasoningMode
        provider = profile.providerId
        model = input.model
        let system = try OpenAITransport.chatMessages(messages: [], system: input.system)
        var signed = try input.messages.map { try chatCompletionsMessages(from: $0) }
        let call = input.call
        let session = call.cacheScope ?? call.session ?? ""
        var agreed: [[Data]]? = profile.extendsWholeRequest && !session.isEmpty ? [] : nil
        func matches(_ thought: LLMReasoning) -> Bool { thought.provider == profile.providerId && thought.model == input.model }
        let needsThread = mode != .content || input.messages.indices.contains { index in
            guard signed[index].first?["tool_calls"] != nil else { return false }
            return input.messages[index].content.contains {
                guard case .reasoning(let thought) = $0 else { return false }
                return thought.prefix != nil && matches(thought)
            }
        }
        var thread = needsThread ? try ReasoningThread(opening: ["system": system, "tools": body["tools"] ?? []]) : nil
        var thoughts: [(row: Int, thought: LLMReasoning, value: JSONValue, agrees: Bool)] = []
        for (index, message) in input.messages.enumerated() {
            if signed[index].first?["tool_calls"] != nil {
                for case .reasoning(let thought) in message.content {
                    thoughts.append((index, thought, try JSONValue.parse(thought.item), matches(thought)
                        && (thought.prefix == nil || thought.prefix == thread?.digest)))
                }
            }
            guard thread != nil else { continue }
            agreed?.append([])
            for row in signed[index] {
                let bytes = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
                try thread?.add(bytes, role: message.role.rawValue)
                agreed?[index].append(bytes)
            }
        }
        prefix = mode == .content ? nil : thread?.digest
        var run = ReasoningRun()
        for held in thoughts.reversed() {
            guard run.admits(held.thought, agrees: held.agrees) else { break }
            if mode == .callExtra {
                Self.sign(&signed[held.row][0], with: held.value.objectValue ?? [:])
            } else {
                signed[held.row][0][mode.rawValue] = held.value.foundationObject
            }
        }
        LLMCallTraceRecorder.recordReasoningSent(run.sent)
        for index in signed.indices {
            if mode == .callExtra, signed[index].first?["tool_calls"] != nil { Self.sign(&signed[index][0], with: [:]) }
            if mode == .content, profile.owesReasoningOnEveryAssistantRow { Self.fillMissingReasoning(in: &signed[index]) }
        }
        guard let agreed else {
            body["messages"] = system + signed.flatMap { $0 }
            return
        }
        let localTurn = call.turn?.session == nil ? call.turn?.id : nil
        let identity: [String: Any] = ["provider": profile.providerId, "session": session, "localTurn": localTurn ?? "",
            "verified": call.cacheScope ?? call.turn?.verifiedSessionID ?? "", "scope": session, "root": call.turn?.dataRoot.path ?? "",
            "model": input.model, "tools": body["tools"] ?? [], "system": system]
        let key = Data(SHA256.hash(data: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]))).base64EncodedString()
        var rendered = agreed
        for index in signed.indices where signed[index].first?["tool_calls"] != nil {
            rendered[index][0] = try JSONSerialization.data(withJSONObject: signed[index][0], options: [.sortedKeys])
        }
        let root = call.turn?.dataRoot ?? PersistenceCore.defaultDataRoot()
        let window = FirstPartyModelCatalog.descriptor(for: input.model, providerID: profile.providerId, dataRoot: root)?.contextLength ?? 0
        let prior = input.thoughtsRefused ? nil : try await SentConversation.ledger.read(key, root: root)
        let plan = SentConversation.plan(after: prior, rendered: rendered, agreed: agreed,
                                         messages: input.messages, limit: window)
        grown = plan.grown
        var rows: [Any] = system
        for row in plan.next.wire { rows.append(try JSONSerialization.jsonObject(with: row)) }
        body["messages"] = rows
        sent = (key, plan.next, root)
    }

    private static func sign(_ row: inout [String: Any], with extras: [String: JSONValue]) {
        var calls = row["tool_calls"] as? [[String: Any]] ?? []
        for index in calls.indices where calls[index]["extra_content"] == nil {
            if let extra = extras[calls[index]["id"] as? String ?? ""] {
                calls[index]["extra_content"] = extra.foundationObject
            } else if index == 0, extras.isEmpty {
                calls[index]["extra_content"] = unsignedCall
            }
        }
        row["tool_calls"] = calls
    }

    private static func fillMissingReasoning(in rows: inout [[String: Any]]) {
        for index in rows.indices where rows[index]["role"] as? String == "assistant" && rows[index]["reasoning_content"] == nil {
            rows[index]["reasoning_content"] = ""
        }
    }

    private static let unsignedCall: [String: [String: String]] = ["google": ["thought_signature": "skip_thought_signature_validator"]]

    func settle(reply: String?) async {
        guard let sent else { return }
        var kept = sent.next
        let words = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        kept.reply = words.isEmpty ? nil : words
        await SentConversation.ledger.write(sent.key, kept, root: sent.root)
    }

    func thought(_ value: JSONValue) throws -> LLMReasoning {
        LLMReasoning(provider: provider, model: model, item: try value.serializedData(pretty: false), prefix: prefix)
    }
}

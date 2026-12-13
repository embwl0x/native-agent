import MacNerves
import PersistenceCore
import Foundation
import MindCore
import CryptoKit
import NativeAgentCore
import ProviderRouting
import Synchronization
// Blueprint: | `ConversationPrefixSeeding.swift` | Thought, body, capsule, private choice, then the world; private words stay out of sent evidence; on a whole-input-cache route that live text ends the instructions and the user words go out in their replay form |

enum ConversationPrefixSeeding {
    private struct PreviewKey: Hashable, Sendable {
        let bytes: Data
        let limit: Int
    }
    private static let previews = Mutex<(rows: [PreviewKey: String], bytes: Int)>(([:], 0))
    private static let previewMaximumBytes = 8 * 1024 * 1024
    enum VolatileDelivery: String, Sendable, Equatable {
        case userLeadingBlock
        case instructionsTail
        case none
    }

    struct Seed: Sendable {
        let context: TurnContext
        let messages: [LLMMessage]
        let delivery: VolatileDelivery
        let instructionsTail: String
        let currentUserIndex: Int
        let textToolCatalogRidesVolatileBlock: Bool
        let sentContext: SentTurnContext
    }

    static func seed(_ ctx: TurnContext, textToolCatalogAppendix: String? = nil, providerSchemaNotice: String? = nil) -> Seed {
        let held = Set(ctx.historyRowCharacters.keys)
        let receipts = ctx.historyReplaySpec?.historyReceipts?(held)
        let historyLeads = ctx.historyReplaySpec?.historyLeads?(held.union(receipts?.historyIdentities ?? []))
        let catalog = textToolCatalogAppendix
            ?? ctx.toolSchemas.map(\.volatileCatalogAppendix).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let trailing = [receipts?.text, historyLeads, catalog, providerSchemaNotice].compactMap { $0 }.joined(separator: "\n\n")
        let split = ctx.splittingVolatileBlock(appending: trailing)
        let block = split.turnVolatileBlock ?? ""
        let liveBlocks: [LLMContentBlock]?
        var live = block
        if split.privateWorkingMemory.isEmpty { liveBlocks = nil }
        else {
            let inner = split.innerStream.filter { !$0.isEmpty }.joined(separator: "\n\n")
            var rest = block
            var blocks: [LLMContentBlock] = []
            if !inner.isEmpty {
                rest = String(rest.dropFirst(inner.count))
                blocks.append(.text(inner + (rest.isEmpty ? "" : "\n\n")))
                if !rest.isEmpty { rest = String(rest.dropFirst(2)) }
            }
            blocks.append(.text(split.privateWorkingMemory))
            if !rest.isEmpty { blocks.append(.text(rest)) }
            liveBlocks = blocks
            live = [inner, split.privateWorkingMemory, rest].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        let wholeInputs = ChatGPTTransport.cachesOnlyWholeEarlierInputs(split.providerId)
        let request = SessionRequestMessages.seed(history: split.historyMessages, block: block,
            liveBlocks: wholeInputs ? [] : liveBlocks, model: split.modelId, provider: split.providerId, userText: split.userMessage,
            replayText: wholeInputs ? split.historyReplaySpec?.currentUser?.replayedUserText(words: split.userMessage) : nil,
            images: split.imageBlocks)
        let delivery: VolatileDelivery = wholeInputs
            ? (live.isEmpty ? .none : .instructionsTail) : (request.sent.block.isEmpty ? .none : .userLeadingBlock)
        return Seed(context: split, messages: request.messages, delivery: delivery,
            instructionsTail: delivery == .instructionsTail ? live : "",
            currentUserIndex: request.currentUserIndex,
            textToolCatalogRidesVolatileBlock: textToolCatalogAppendix != nil,
            sentContext: request.sent)
    }

    struct Request: Sendable {
        let seed: Seed
        let system: String?
        let segments: SystemPromptSegments?
        let tools: [LLMToolSchema]?
        var additionalMessages: [LLMMessage] = []
        var messages: [LLMMessage] {
            var result = seed.messages
            for message in additionalMessages {
                if let last = result.last, last.role == message.role {
                    result[result.count - 1] = LLMMessage(role: last.role, content: last.content + message.content)
                } else { result.append(message) }
            }
            return result
        }
        func appending(_ messages: [LLMMessage]) -> Self {
            var result = self
            result.additionalMessages = messages
            return result
        }
        func plan(runID: String, userMessageID: String?, additionalCharacters: Int = 0) throws -> SessionContextPlan {
            guard let replay = seed.context.historyReplaySpec else {
                throw ProviderRoutingError.configurationFailed("This conversation's request has no replay builder.")
            }
            let (additional, overflow) = additionalCharacters.addingReportingOverflow(seed.context.privateWorkingMemory.count)
            guard !overflow else { throw ProviderRoutingError.configurationFailed("The private context size is not representable.") }
            return SessionContextPlan(replay: replay, currentRunID: runID, currentUserMessageID: userMessageID,
                systemAndToolsCharacters: LLMMessage.inputCharacters([], system: seed.instructionsTail.isEmpty ? system : segments?.stable,
                    tools: tools ?? []),
                additionalCharacters: additional, model: seed.context.modelId, provider: seed.context.providerId)
        }
        var measurement: SessionContextRequest {
            get throws { try SessionContextRequest(messages: messages, system: system, tools: tools ?? [],
                historyCharacters: LLMMessage.inputCharacters(seed.context.historyMessages, system: nil, tools: [])) }
        }
    }

    static func additionalMessages(in messages: [LLMMessage], after seed: Seed) throws -> [LLMMessage] {
        let index = seed.currentUserIndex
        guard messages.indices.contains(index), seed.messages.indices.contains(index),
              messages[index].content.count >= seed.messages[index].content.count else {
            throw ProviderRoutingError.configurationFailed("The request no longer contains its built user block.")
        }
        let added = Array(messages[index].content.dropFirst(seed.messages[index].content.count))
        var additional = added.isEmpty ? [] : [LLMMessage(role: .user, content: added)]
        additional.append(contentsOf: messages.dropFirst(index + 1))
        return additional
    }

    static func request(_ context: TurnContext, codec: ToolCallCodec) throws -> Request {
        let providerSchemaNotice: String?
        if context.providerId == "openrouter", let app = context.toolSchemas.first(where: { $0.name == "app" }) {
            let parameters = try app.checkedParameters().serialize(pretty: false)
            providerSchemaNotice = """
                OpenRouter does not report which tool schema keywords survive endpoint translation.
                Use the canonical app input schema below for native app calls.
                \(parameters)
                """
        } else {
            providerSchemaNotice = nil
        }
        let seed = seed(context, textToolCatalogAppendix: codec == .textMarkers
            ? try TextMarkerCodec.volatileCatalogAppendix(for: context) : nil, providerSchemaNotice: providerSchemaNotice)
        let built = codec == .textMarkers
            ? try TextMarkerCodec.systemLayout(baseSystem: seed.context.systemPrompt,
                segments: seed.context.systemSegments, context: seed.context)
            : (system: seed.context.systemPrompt ?? "", segments: seed.context.systemSegments)
        let layout = seed.instructionsTail.isEmpty ? built : withInstructionsTail(seed, stable: built.segments?.stable ?? built.system)
        let names = ProviderToolNameMap(seed.context.toolSchemas)
        return Request(seed: seed, system: layout.system, segments: layout.segments,
            tools: codec.requestTools(names.schemas))
    }

    private static func withInstructionsTail(_ seed: Seed, stable: String) -> (system: String, segments: SystemPromptSegments?) {
        let segments = SystemPromptSegments(stable: stable, dynamic: seed.instructionsTail)
        return (segments.combined, segments)
    }

    static func appendUserText(_ text: String, to conversation: inout [LLMMessage]) {
        appendUser([.text(text)], to: &conversation)
    }

    static func appendUser(_ blocks: [LLMContentBlock], to conversation: inout [LLMMessage]) {
        if let last = conversation.last, last.role == .user {
            conversation[conversation.count - 1] = LLMMessage(role: .user, content: last.content + blocks)
        } else { conversation.append(LLMMessage(role: .user, content: blocks)) }
    }

    static func messageDigest(_ message: LLMMessage) -> String {
        var hasher = SHA256()
        TurnEngine.updateFingerprint(&hasher, label: "role", data: Data(message.role.rawValue.utf8))
        for (index, block) in message.content.enumerated() {
            TurnEngine.updateFingerprint(&hasher, label: "b\(index)", block: block)
        }
        return String(hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(12))
    }

    static let messageDigestCount = 6

    static func prefixFingerprint(
        stable: String,
        toolSchemaFingerprint: String,
        messagesBeforeVolatile: [LLMMessage]
    ) -> String {
        var hasher = SHA256()
        TurnEngine.updateFingerprint(&hasher, label: "stable", data: Data(stable.utf8))
        TurnEngine.updateFingerprint(&hasher, label: "stableSuffix", data: Data())
        TurnEngine.updateFingerprint(&hasher, label: "tools", data: Data(toolSchemaFingerprint.utf8))
        for (index, message) in messagesBeforeVolatile.enumerated() {
            TurnEngine.updateFingerprint(&hasher, label: "m\(index).role", data: Data(message.role.rawValue.utf8))
            for (blockIndex, block) in message.content.enumerated() {
                TurnEngine.updateFingerprint(&hasher, label: "m\(index).b\(blockIndex)", block: block)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func componentFingerprint(_ label: String, _ parts: [String]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("\(label.utf8.count):\(label)".utf8))
        for part in parts {
            let bytes = Data(part.utf8)
            hasher.update(data: Data("\(bytes.count):".utf8))
            hasher.update(data: bytes)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func tracePreview(_ text: String, limit: Int) -> String {
        let key = PreviewKey(bytes: Data(text.utf8), limit: limit)
        if let kept = previews.withLock({ $0.rows[key] }) { return kept }
        let preview = String(
            NativeAgentSecretRedactor.redactText(text)
                .replacingOccurrences(of: "\n", with: " ")
                .prefix(limit)
        )
        if key.bytes.count <= previewMaximumBytes {
            previews.withLock { memo in
                guard memo.rows[key] == nil else { return }
                if memo.rows.count >= 64 || memo.bytes + key.bytes.count > previewMaximumBytes {
                    memo = ([:], 0)
                }
                memo.rows[key] = preview
                memo.bytes += key.bytes.count
            }
        }
        return preview
    }

    static func telemetry(
        _ seed: Seed,
        toolSchemaFingerprint: String
    ) -> ConversationPrefixTelemetrySnapshot {
        let before = Array(seed.messages.prefix(seed.currentUserIndex))
        let digests = seed.messages.prefix(max(messageDigestCount, before.count)).map(messageDigest)
        let segments = seed.context.systemSegments
        let prefixToolFingerprint = seed.textToolCatalogRidesVolatileBlock
            ? TurnEngine.toolSchemaFingerprint(
                seed.context.toolSchemas.filter {
                    ToolDispatcher.alwaysOnCoreNames.contains($0.name)
                }
            )
            : toolSchemaFingerprint
        return ConversationPrefixTelemetrySnapshot(
            shapeVersion: "v2Prefix",
            prefixFingerprintSHA256: prefixFingerprint(
                stable: segments?.stable ?? seed.context.systemPrompt ?? "",
                toolSchemaFingerprint: prefixToolFingerprint,
                messagesBeforeVolatile: before
            ),
            historyMessageCount: seed.context.historyMessages.count,
            historyMessageChars: seed.context.historyMessages.reduce(0) { total, message in
                total + message.content.reduce(0) {
                    if case .text(let text) = $1 { return $0 + text.count }
                    return $0
                }
            },
            volatileBlockChars: seed.context.turnVolatileBlock?.count ?? 0,
            volatileDelivery: seed.delivery.rawValue,
            historyContextWindow: seed.context.historyContextWindow,
            messageCount: seed.messages.count,
            messageDigests: Array(digests.prefix(messageDigestCount)),
            prefixMessageDigests: Array(digests.prefix(before.count)),
            stablePrefixFingerprintSHA256: Self.componentFingerprint(
                "stablePrefix",
                [segments?.stable ?? seed.context.systemPrompt ?? "", ""]
            ),
            toolsFingerprintSHA256: prefixToolFingerprint,
            historyHeadFingerprintSHA256: Self.componentFingerprint(
                "historyHead", Array(digests.prefix(min(4, before.count)))),
            headPreviews: (before.prefix(4).map { message in
                let text = message.content.compactMap { block -> String? in
                    if case .text(let t) = block { return t }
                    return nil
                }.joined(separator: " ")
                return "\(message.role.rawValue): " + Self.tracePreview(text, limit: 64)
            }) + (before.count > 1 ? before[1].content.prefix(16).enumerated().map { index, block -> String in
                if case .text(let t) = block {
                    return "m1.\(index)[\(t.count)]: " + Self.tracePreview(t, limit: 48)
                }
                return "m1.\(index): <non-text>"
            } : []) + [],
        )
    }
}

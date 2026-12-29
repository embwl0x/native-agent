import MacNerves
import PersistenceCore
import Foundation
import MindCore
import CryptoKit
import NativeAgentCore
import NativeAgentShared
import ProviderRouting
// Blueprint: | `ConversationPrefixSeeding.swift` | Thought, body, capsule, private choice, then the world; private words stay out of sent evidence; on ChatGPT live text follows a hidden work input or ends the opening instructions |

enum ConversationPrefixSeeding {
    enum VolatileDelivery: String, Sendable, Equatable {
        case userLeadingBlock
        case instructionsTail
        case developerAfterUser
        case none
    }

    struct Additional: Sendable {
        var opening: [LLMContentBlock] = []
        var messages: [LLMMessage] = []

        static func beforeSeeding(_ messages: [LLMMessage]) -> Self {
            guard let first = messages.first, first.role == .user else { return .init(messages: messages) }
            return .init(opening: first.content, messages: Array(messages.dropFirst()))
        }
    }

    struct Seed: Sendable {
        let context: TurnContext
        let messages: [LLMMessage]
        let delivery: VolatileDelivery
        let instructionsTail: String
        let currentUserIndex: Int
        let textCatalog: TextMarkerCodec.CatalogSections?
        let sentContext: SentTurnContext

        func following(_ additional: Additional) -> [LLMMessage] {
            var result = messages
            if !additional.opening.isEmpty {
                let user = messages[currentUserIndex]
                result[currentUserIndex] = LLMMessage(role: user.role, content: user.content + additional.opening)
            }
            result.append(contentsOf: additional.messages)
            return result
        }

        func opening(with pictures: [LLMContentBlock]) -> Seed {
            var context = context, messages = messages
            var content = messages[currentUserIndex].content
            for (given, held) in zip(context.imageBlocks, pictures) where given != held {
                if let at = content.firstIndex(of: given) { content[at] = held }
            }
            messages[currentUserIndex] = LLMMessage(role: messages[currentUserIndex].role, content: content)
            context.imageBlocks = pictures
            return Seed(context: context, messages: messages, delivery: delivery, instructionsTail: instructionsTail,
                currentUserIndex: currentUserIndex, textCatalog: textCatalog,
                sentContext: sentContext)
        }

        func requireReplay() throws {
            guard context.historyReplaySpec != nil else {
                throw ProviderRoutingError.configurationFailed("This conversation's request has no replay builder.")
            }
        }
    }

    static func seed(_ ctx: TurnContext, textCatalog: TextMarkerCodec.CatalogSections? = nil) -> Seed {
        let catalog = textCatalog?.appended
            ?? ctx.toolSchemas.map(\.volatileCatalogAppendix).filter { !$0.isEmpty }.joined(separator: "\n\n")
        let trailing = [ctx.readOnLine, ctx.historyReplaySpec?.told, ctx.brought, catalog].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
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
            address: split.historyReplaySpec?.strand?.here,
            hand: split.historyReplaySpec.flatMap { $0.currentUser.map(\.hand) ?? $0.hiddenHand },
            replayText: wholeInputs ? split.historyReplaySpec?.currentUser?.replayedUserText(words: split.userMessage) : nil,
            images: split.imageBlocks)
        let delivery: VolatileDelivery
        if live.isEmpty { delivery = .none }
        else if !wholeInputs { delivery = .userLeadingBlock }
        else if split.opensWithoutReplayRow, textCatalog == nil, !split.toolSchemas.isEmpty,
                split.systemSegments?.stable.isEmpty == false { delivery = .developerAfterUser }
        else { delivery = .instructionsTail }
        return Seed(context: split, messages: request.messages, delivery: delivery,
            instructionsTail: wholeInputs ? live : "",
            currentUserIndex: request.currentUserIndex,
            textCatalog: textCatalog,
            sentContext: request.sent)
    }

    struct Request: Sendable {
        let seed: Seed
        let system: String?
        let segments: SystemPromptSegments?
        let tools: [LLMToolSchema]?
        func measurement(of messages: [LLMMessage]) throws -> SessionContextRequest {
            try SessionContextRequest(messages: messages, system: system, tools: tools ?? [],
                historyCharacters: seed.context.heldCharacters, model: seed.context.modelId, settled: seed.context.settledHistory)
        }
    }

    static func additionalMessages(in messages: [LLMMessage], after seed: Seed) throws -> Additional {
        let index = seed.currentUserIndex
        guard messages.indices.contains(index), seed.messages.indices.contains(index),
              messages[index].content.count >= seed.messages[index].content.count else {
            throw ProviderRoutingError.configurationFailed("The request no longer contains its built user block.")
        }
        let added = Array(messages[index].content.dropFirst(seed.messages[index].content.count))
        return Additional(opening: added, messages: Array(messages.dropFirst(index + 1)))
    }

    static func request(_ context: TurnContext, codec: ToolCallCodec) throws -> Request {
        let catalog = codec == .textMarkers
            ? try TextMarkerCodec.catalogSections(schemas: context.toolSchemas, names: context.toolsAvailable) : nil
        let seed = seed(context, textCatalog: catalog)
        let built = if let catalog { try TextMarkerCodec.systemLayout(seed.context, catalog: catalog) }
            else { try nativeLayout(seed.context) }
        let layout = seed.instructionsTail.isEmpty ? built : withInstructionsTail(seed, stable: built.segments?.stable ?? built.system)
        let names = ProviderToolNameMap(seed.context.toolSchemas)
        return Request(seed: seed, system: layout.system, segments: layout.segments,
            tools: codec.requestTools(names.schemas))
    }

    private static func nativeLayout(_ context: TurnContext) throws -> (system: String, segments: SystemPromptSegments?) {
        let system = context.systemPrompt ?? ""
        guard context.providerId == "openrouter", let app = context.toolSchemas.first(where: { $0.name == "app" }) else {
            return (system, context.systemSegments)
        }
        let notice = "OpenRouter can drop parts of a tool's schema on the way. This is app's input schema, whole:\n"
            + (try app.checkedParameters().serialize(pretty: false))
        guard let segments = context.systemSegments else {
            return ([system, notice].filter { !$0.isEmpty }.joined(separator: "\n\n"), nil)
        }
        let whole = SystemPromptSegments(stable: [segments.stable, notice].filter { !$0.isEmpty }.joined(separator: "\n\n"),
            dynamic: segments.dynamic)
        return (whole.combined, whole)
    }

    private static func withInstructionsTail(_ seed: Seed, stable: String) -> (system: String, segments: SystemPromptSegments?) {
        let segments = SystemPromptSegments(stable: stable, dynamic: seed.instructionsTail)
        return (segments.combined, segments)
    }

    static func appendUserText(_ text: String, to conversation: inout [LLMMessage]) {
        appendUser([.text(text)], to: &conversation)
    }

    static func appendUser(_ blocks: [LLMContentBlock], to conversation: inout [LLMMessage]) {
        conversation.appendUser(blocks)
    }

    static func messageDigest(_ message: LLMMessage) -> String {
        var hasher = SHA256()
        TurnEngine.updateFingerprint(&hasher, label: "role", data: Data(message.role.rawValue.utf8))
        for (index, block) in message.content.enumerated() {
            TurnEngine.updateFingerprint(&hasher, label: "b\(index)", block: block)
        }
        return SHA256Hex.encode(hasher.finalize().prefix(6))
    }

    static func prefixFingerprint(
        stable: String,
        toolSchemaFingerprint: String,
        messagesBeforeVolatile: ArraySlice<LLMMessage>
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
        return SHA256Hex.encode(hasher.finalize())
    }

    static func componentFingerprint(_ label: String, _ parts: [String]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("\(label.utf8.count):\(label)".utf8))
        for part in parts {
            let bytes = Data(part.utf8)
            hasher.update(data: Data("\(bytes.count):".utf8))
            hasher.update(data: bytes)
        }
        return SHA256Hex.encode(hasher.finalize())
    }

    static func telemetry(
        _ seed: Seed,
        toolSchemaFingerprint: @autoclosure () -> String
    ) -> ConversationPrefixTelemetrySnapshot {
        let before = seed.messages.prefix(seed.currentUserIndex)
        let digests = before.map(messageDigest)
        let segments = seed.context.systemSegments
        let prefixToolFingerprint = seed.textCatalog != nil
            ? TurnEngine.toolSchemaFingerprint(
                seed.context.toolSchemas.filter {
                    ToolDispatcher.alwaysOnCoreNames.contains($0.name)
                }
            )
            : toolSchemaFingerprint()
        return ConversationPrefixTelemetrySnapshot(
            shapeVersion: "v2Prefix",
            prefixFingerprintSHA256: prefixFingerprint(
                stable: segments?.stable ?? seed.context.systemPrompt ?? "",
                toolSchemaFingerprint: prefixToolFingerprint,
                messagesBeforeVolatile: before
            ),
            historyMessageCount: seed.context.historyMessages.count,
            historyMessageChars: seed.context.heldCharacters,
            volatileBlockChars: seed.context.turnVolatileBlock?.count ?? 0,
            volatileDelivery: seed.delivery.rawValue,
            historyContextWindow: seed.context.historyContextWindow,
            messageCount: seed.messages.count,
            prefixMessageDigests: digests,
            stablePrefixFingerprintSHA256: Self.componentFingerprint(
                "stablePrefix",
                [segments?.stable ?? seed.context.systemPrompt ?? "", ""]
            ),
            toolsFingerprintSHA256: prefixToolFingerprint,
            historyHeadFingerprintSHA256: Self.componentFingerprint(
                "historyHead", Array(digests.prefix(4)))
        )
    }
}

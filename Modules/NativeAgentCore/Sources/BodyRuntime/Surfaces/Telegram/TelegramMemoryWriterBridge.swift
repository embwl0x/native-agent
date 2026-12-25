import Foundation
import NativeAgentShared
import NativeAgentCore
import ProviderRouting
import MindCore
import DeskCore
import PersistenceCore
// Blueprint: | `TelegramMemoryWriterBridge.swift` | Telegram memory-write bridge through the canonical memory owner |

public struct TelegramMemoryWriterBridge: Sendable {
    let memory: MemoryStore
    let dataRoot: URL

    public init(dataRoot: URL) {
        self.memory = MemoryStore.resolvedOwner(dataRoot: dataRoot)
        self.dataRoot = dataRoot
    }

    public func remember(text: String, source: String, turn: Turn) async throws -> String {
        try await store(text: text, source: source, command: "/remember", extra: [:], turn: turn)
    }

    public func note(text: String, kind: String, source: String, turn: Turn) async throws -> String {
        try await store(text: text, source: source, command: "/note", extra: [
            "note_kind": .string(kind.isEmpty ? "telegram_note" : kind),
            "tags": .array([.string("telegram")]),
            "confidence": .double(0.8),
            "importance": .double(0.5),
        ], turn: turn)
    }

    private func store(text: String, source: String, command: String, extra: [String: JSONValue], turn: Turn) async throws -> String {
        let sender = try TelegramCommandSender(turn: turn, dataRoot: dataRoot)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TelegramBotError.invalidRequest }
        var metadata = extra
        metadata["surface"] = .string("telegram")
        metadata["command"] = .string(command)
        let author = turn.messageAttribution ?? .unknown
        metadata["evidence"] = .object(["speaker": .string(author.speakerKey)])
        let record = try await memory.store(
            content: trimmed,
            source: source,
            metadata: .object(metadata),
            context: MemoryWriteContext(turn: sender.turn, senseReads: nil, telling: author.telling(dataRoot: dataRoot))
        )
        return record.id
    }
}

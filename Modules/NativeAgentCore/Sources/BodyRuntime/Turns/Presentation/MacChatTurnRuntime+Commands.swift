import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MindCore
import SenseCore
// Blueprint: | `MacChatTurnRuntime+Commands.swift` | Bind native chat turn commands to the runtime |


public extension MacChatTurnRuntime {
    @concurrent nonisolated func storeMacChatMemoryFact(_ text: String, reply: Bool?) async throws -> String {
        let telling: MemoryRoot.Telling = switch reply {
        case true?: .init(how: .keptReply, quoted: true)
        case false?: MemoryDataProvenance.toldByPerson(dataRoot: dataRoot)
        case nil: .init(how: .kept)
        }
        let saved = try await MemoryStore.resolvedOwner(dataRoot: dataRoot).storeWithOutcome(
            content: text, source: reply == false ? "mac.slash-remember" : "mac.remember", metadata: nil,
            supersedes: [], corrects: nil, correctionReason: nil,
            context: MemoryWriteContext(turn: nil, senseReads: nil, telling: telling))
        return switch saved.disposition {
        case .saved: "Memory saved"
        case .pendingVector: "I saved it, but I can’t find it in memory search yet."
        case .archived: "I saved it in the archive."
        }
    }

    @concurrent nonisolated func storeMacChatNote(_ text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "NativeAgentNotes", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "text is required"])
        }
        _ = try await MemoryStore.resolvedOwner(dataRoot: dataRoot).store(
            content: trimmed, source: "mac.note",
            metadata: .object([
                "note_kind": .string("user_note"), "tags": .array([]),
                "confidence": .double(0.8), "importance": .double(0.5),
                "surface": .string("chat"), "command": .string("/note"),
            ]),
            context: MemoryWriteContext(turn: nil, senseReads: nil, telling: MemoryDataProvenance.toldByPerson(dataRoot: dataRoot))
        )
    }

    @concurrent nonisolated func writeMacChatScratch(
        key: String, value: String, sessionId: String?
    ) async throws -> (succeeded: Bool, message: String) {
        guard let sessionId, !sessionId.isEmpty else {
            return (false, "Scratch write failed: scratch requires a session")
        }
        guard let safeSid = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            return (false, "Scratch write failed: invalid session id for scratch")
        }
        try await ChatSessionScratch.write(dataRoot: dataRoot, sessionID: safeSid, key: key, value: value)
        return (true, "Scratch \(key) set")
    }

}

import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `UndoEndings.swift` | `UndoEndings`: the one writer of how an undo ended onto the saved row of the change it took back, found by the receipt that change is drawn with: unconfirmed before the undo runs, so one cut short says so, then taken back, or as it was when nothing was written; a change whose row is not saved yet (undone in the script that made it) gets its ending as that row is saved, and it waits in memory until the append that carries it has committed; a row that cannot be written says so to its caller, and the undo does not run |

enum UndoEndings {
    @discardableResult
    @concurrent static func set(_ ending: UndoEnding?, of step: UndoStep, session: String, dataRoot: URL, turn: Turn, publishes: Bool) async throws -> UndoEnding? {
        guard NativeAgentChatSessionID.normalizedPathComponent(session) == session else { throw CocoaError(.fileWriteInvalidFileName) }
        let receipt = step.id, file = file(session, dataRoot)
        let saved = try await DurableFiles.withFileLock(file) { () async throws -> (found: Bool, was: UndoEnding?) in
            let read = try await StandingTranscripts.saved(at: file)
            for row in read.rows.reversed() where row.role == "tool" {
                guard var metadata = try row.opened()["metadata"]?.objectValue, holds(receipt, metadata) else { continue }
                guard let savedStep = metadata["undoSteps"]?.arrayValue?.first(where: { $0.objectValue?["id"] == .string(receipt) }),
                      try savedStep.decoded(as: UndoStep.self) == step else { throw CocoaError(.fileReadCorruptFile) }
                var endings = metadata[UndoEnding.key]?.objectValue ?? [:]
                let was = try endings[receipt]?.decoded(as: UndoEnding.self)
                if let was, was.outcome != .unknown { throw CocoaError(.fileWriteFileExists) }
                endings[receipt] = try ending.map(json)
                metadata[UndoEnding.key] = endings.isEmpty ? nil : .object(endings)
                let marked = metadata
                try await read.note(over: row) { $0["metadata"] = .object(marked) }
                return (true, was)
            }
            guard let holder = turn[TurnUndo.self] else { throw CocoaError(.fileReadNoSuchFile) }
            return (false, try holder.pending.withLock { held in
                guard let i = held[file.path]?.firstIndex(where: { $0.step == step }) else { throw CocoaError(.fileReadNoSuchFile) }
                let was = held[file.path]?[i].ending
                if let was, was.outcome != .unknown { throw CocoaError(.fileWriteFileExists) }
                held[file.path]?[i].ending = ending
                return was
            })
        }
        if saved.found, publishes { await ApprovalChatCards.publishTranscriptChanges(sessionID: session, dataRoot: dataRoot) }
        return saved.was
    }

    static func join(_ row: JSONValue, at path: URL, turn: Turn?) throws -> JSONValue {
        guard let holder = turn?[TurnUndo.self], var fields = row.objectValue, var metadata = fields["metadata"]?.objectValue,
              metadata["undoSteps"] != nil else { return row }
        let held = holder.pending.withLock { $0[path.path] ?? [] }
        var endings: [String: JSONValue] = [:]
        for item in held where holds(item.step.id, metadata) {
            endings[item.step.id] = try item.ending.map(json)
        }
        if !endings.isEmpty { metadata[UndoEnding.key] = .object(endings) }
        fields["metadata"] = .object(metadata)
        return .object(fields)
    }

    static func committed(_ row: JSONValue, at path: URL, turn: Turn?) {
        guard let metadata = row.objectValue?["metadata"]?.objectValue, metadata["undoSteps"] != nil else { return }
        turn?[TurnUndo.self]?.pending.withLock { held in
            held[path.path]?.removeAll { holds($0.step.id, metadata) }
        }
    }

    static func file(_ session: String, _ dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("chat/messages", isDirectory: true).appendingPathComponent(session + ".jsonl")
    }

    private static func json(_ ending: UndoEnding) throws -> JSONValue { try JSONValue.parse(JSONEncoder().encode(ending)) }

    private static func holds(_ receipt: String, _ metadata: [String: JSONValue]) -> Bool {
        metadata["undoSteps"]?.arrayValue?.contains { $0.objectValue?["id"] == .string(receipt) } == true
    }
}

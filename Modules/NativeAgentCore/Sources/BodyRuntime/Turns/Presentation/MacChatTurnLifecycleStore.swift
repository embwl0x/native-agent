import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacChatTurnLifecycleStore.swift` | `MacChatTurnLifecycleStore`; Exact-turn durable lifecycle |

public actor MacChatTurnLifecycleStore {
    private struct Envelope: Codable, Sendable, Equatable {
        var schemaVersion = 1
        var turns: [MacChatPersistedTurnLifecycle] = []
    }

    private let saved: Kept<Envelope>

    public static var liveFileURL: URL {
        PersistenceCore.defaultDataRoot()
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("mac_turn_lifecycle.json")
    }

    private let maximumRecords: Int

    public init(fileURL: URL = MacChatTurnLifecycleStore.liveFileURL, maximumRecords: Int = 64) {
        let maximumRecords = max(1, maximumRecords)
        self.maximumRecords = maximumRecords
        saved = .at(fileURL, empty: Envelope(), form: .json([.prettyPrinted, .sortedKeys]) { saved in
            guard saved.schemaVersion == 1 else { throw MacChatTurnLifecycleStoreError.unsupportedSchema }
            guard saved.turns.count <= maximumRecords,
                  saved.turns.allSatisfy(\.isValidRecord),
                  Set(saved.turns.map(\.sessionId)).count == saved.turns.count else {
                throw MacChatTurnLifecycleStoreError.invalidRecord
            }
        })
    }

    public func hasCheckpoint(dataRoot: URL, identity: MacChatTurnIdentity) throws -> Bool {
        try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: identity.sessionId, turnId: identity.turnId) != nil
    }

    public func begin(_ state: MacChatTurnLifecycleState) async throws {
        guard let record = MacChatPersistedTurnLifecycle(state: state),
              !record.isTerminal else {
            throw MacChatTurnLifecycleStoreError.invalidRecord
        }
        try saved.edit { saved in
            if !saved.turns.contains(where: { $0.sessionId == record.sessionId }), saved.turns.count >= maximumRecords {
                guard let terminalIndex = saved.turns.firstIndex(where: \.isTerminal) else {
                    throw MacChatTurnLifecycleStoreError.capacityExceeded(maximumRecords)
                }
                saved.turns.remove(at: terminalIndex)
            }
            saved.turns.removeAll { $0.sessionId == record.sessionId }
            saved.turns.append(record)
            Self.sort(&saved.turns)
        }
    }

    @discardableResult
    public func update(_ state: MacChatTurnLifecycleState) async throws -> Bool {
        guard let record = MacChatPersistedTurnLifecycle(state: state) else {
            throw MacChatTurnLifecycleStoreError.invalidRecord
        }
        return try saved.edit { saved -> Bool in
            guard let index = saved.turns.firstIndex(where: {
                $0.sessionId == record.sessionId && $0.turnId == record.turnId
            }) else { return false }
            if saved.turns[index].isTerminal { return saved.turns[index] == record }
            saved.turns[index] = record
            Self.sort(&saved.turns)
            return true
        }
    }

    public func remove(sessionId: String, turnId: String? = nil) async throws {
        try saved.edit {
            $0.turns.removeAll { record in
                record.sessionId == sessionId && (turnId == nil || record.turnId == turnId)
            }
        }
    }

    public func records() async throws -> [MacChatPersistedTurnLifecycle] {
        try saved.read().turns
    }

    private static func sort(_ records: inout [MacChatPersistedTurnLifecycle]) {
        records.sort {
            if $0.updatedAt == $1.updatedAt { return $0.sessionId < $1.sessionId }
            return $0.updatedAt < $1.updatedAt
        }
    }
}

public enum MacChatTurnLifecycleStoreError: Error, Sendable, Equatable {
    case capacityExceeded(Int)
    case invalidRecord
    case missingExactTurn
    case unsupportedSchema
}

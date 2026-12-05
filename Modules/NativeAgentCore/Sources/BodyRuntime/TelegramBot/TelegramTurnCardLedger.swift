import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramTurnCardLedger.swift` | Durable Telegram turn-card state and unchanged-write detection. |

struct TelegramPersistedTurnCard: Sendable, Codable, Equatable {
    let turnId: UUID
    let chatId: Int
    let messageId: Int
    let phase: TelegramTurnPresentationPhase
    let updatedAt: TimeInterval
    let terminalText: String?

    init(
        turnId: UUID,
        chatId: Int,
        messageId: Int,
        phase: TelegramTurnPresentationPhase,
        updatedAt: TimeInterval,
        terminalText: String? = nil
    ) {
        self.turnId = turnId
        self.chatId = chatId
        self.messageId = messageId
        self.phase = phase
        self.updatedAt = updatedAt
        self.terminalText = terminalText
    }

}

enum TelegramTurnCardLedgerError: Error, Sendable, Equatable {
    case capacityExceeded(Int)
}

actor TelegramTurnCardLedger {
    private static let owners = Mutex<[String: TelegramTurnCardLedger]>([:])

    static func shared(fileURL: URL) -> TelegramTurnCardLedger {
        let path = fileURL.standardizedFileURL.resolvingSymlinksInPath()
        return owners.withLock { owners in
            if let owner = owners[path.path] { return owner }
            let owner = TelegramTurnCardLedger(fileURL: path)
            owners[path.path] = owner
            return owner
        }
    }

    private struct Envelope: Sendable, Codable {
        let schemaVersion: Int
        let cards: [TelegramPersistedTurnCard]
    }

    private let fileURL: URL

    private func load() throws -> [TelegramPersistedTurnCard] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard envelope.schemaVersion == 1 else {
            throw TelegramBotError.underlying("unsupported Telegram work-card ledger schema")
        }
        return envelope.cards
    }

    private func save(_ records: [TelegramPersistedTurnCard]) async throws {
        let envelope = Envelope(schemaVersion: 1, cards: records)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(envelope)
        try await SwiftNativePersistenceCore.writeDataAtomicDurableAsync(data, to: fileURL)
    }

    private let maximumRecords: Int
    private var loadedRecords: [TelegramPersistedTurnCard]?
    private var storageOwned = false
    private var storageWaiters: [ScopedWaiter] = []

    init(fileURL: URL, maximumRecords: Int = 64) {
        self.fileURL = fileURL
        self.maximumRecords = max(1, maximumRecords)
    }

    func upsert(_ record: TelegramPersistedTurnCard) async throws {
        await acquireStorage()
        defer { releaseStorage() }
        // Terminal outcomes persist under the storage lock even after cancellation.
        if !record.phase.isTerminal {
            try Task.checkCancellation()
        }
        var records = try currentRecords()
        let safeRecord = TelegramPersistedTurnCard(
            turnId: record.turnId,
            chatId: record.chatId,
            messageId: record.messageId,
            phase: record.phase,
            updatedAt: record.updatedAt,
            terminalText: record.terminalText.flatMap {
                TurnPresentationReducer.sanitized(
                    TelegramRichMessageRenderer.sanitize($0)
                )
            }
        )
        let replacesExisting = records.contains { $0.turnId == safeRecord.turnId }
        // A heartbeat changes presentation time, not durable identity. Preserve the timestamp of the last real change.
        if let prior = records.first(where: { $0.turnId == safeRecord.turnId }),
           prior.chatId == safeRecord.chatId, prior.messageId == safeRecord.messageId,
           prior.phase == safeRecord.phase, prior.terminalText == safeRecord.terminalText { return }
        if !replacesExisting, records.count >= maximumRecords {
            throw TelegramTurnCardLedgerError.capacityExceeded(maximumRecords)
        }
        records.removeAll { $0.turnId == safeRecord.turnId }
        records.append(safeRecord)
        records.sort {
            if $0.updatedAt == $1.updatedAt {
                return $0.turnId.uuidString < $1.turnId.uuidString
            }
            return $0.updatedAt < $1.updatedAt
        }
        try await save(records)
        loadedRecords = records
    }

    func remove(turnId: UUID) async throws {
        await acquireStorage()
        defer { releaseStorage() }
        try Task.checkCancellation()
        var records = try currentRecords()
        let priorCount = records.count
        records.removeAll { $0.turnId == turnId }
        guard records.count != priorCount else { return }
        try await save(records)
        loadedRecords = records
    }

    func records() async throws -> [TelegramPersistedTurnCard] {
        await acquireStorage()
        defer { releaseStorage() }
        try Task.checkCancellation()
        return try currentRecords()
    }

    // Actor isolation alone does not own the transaction while storage awaits. Readers participate too, including the initial load and cache publication.
    private func acquireStorage() async {
        if !storageOwned {
            storageOwned = true
            return
        }
        let done = ScopedWaiter()
        storageWaiters.append(done)
        await Task { await done.park() }.value
    }

    private func releaseStorage() {
        if storageWaiters.isEmpty {
            storageOwned = false
        } else {
            storageWaiters.removeFirst().resume()
        }
    }

    private func currentRecords() throws -> [TelegramPersistedTurnCard] {
        if let loadedRecords { return loadedRecords }
        let records = try load()
        loadedRecords = records
        return records
    }
}

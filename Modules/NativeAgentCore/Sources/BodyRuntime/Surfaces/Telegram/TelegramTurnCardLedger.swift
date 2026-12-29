import Foundation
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
    private struct Envelope: Sendable, Codable, Equatable {
        var schemaVersion = 1
        var cards: [TelegramPersistedTurnCard] = []
    }

    private let saved: Kept<Envelope>
    private let maximumRecords: Int
    private var changed = false

    init(fileURL: URL, maximumRecords: Int = 64) {
        saved = .at(fileURL, empty: Envelope(), form: .json([.prettyPrinted, .sortedKeys]) {
            guard $0.schemaVersion == 1 else { throw TelegramBotError.underlying("unsupported Telegram work-card ledger schema") }
        })
        self.maximumRecords = max(1, maximumRecords)
    }

    func upsert(_ record: TelegramPersistedTurnCard) throws {
        if !record.phase.isTerminal {
            try Task.checkCancellation()
        }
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
        changed = true
        try saved.edit { ledger in
            let prior = ledger.cards.first { $0.turnId == safeRecord.turnId }
            if let prior, prior.chatId == safeRecord.chatId, prior.messageId == safeRecord.messageId,
               prior.phase == safeRecord.phase, prior.terminalText == safeRecord.terminalText { return }
            if prior == nil, ledger.cards.count >= maximumRecords {
                throw TelegramTurnCardLedgerError.capacityExceeded(maximumRecords)
            }
            ledger.cards.removeAll { $0.turnId == safeRecord.turnId }
            ledger.cards.append(safeRecord)
            ledger.cards.sort {
                if $0.updatedAt == $1.updatedAt {
                    return $0.turnId.uuidString < $1.turnId.uuidString
                }
                return $0.updatedAt < $1.updatedAt
            }
        }
    }

    func takeChange() -> Bool {
        defer { changed = false }
        return changed
    }

    func remove(turnId: UUID) throws {
        try Task.checkCancellation()
        try saved.edit { $0.cards.removeAll { $0.turnId == turnId } }
    }

    func records() throws -> [TelegramPersistedTurnCard] {
        try Task.checkCancellation()
        return try saved.read().cards
    }
}

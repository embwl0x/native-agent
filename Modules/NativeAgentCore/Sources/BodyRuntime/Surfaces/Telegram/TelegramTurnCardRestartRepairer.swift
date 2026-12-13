import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramTurnCardRestartRepairer.swift` | Telegram turn-card restart recovery and repair-flight ownership. |

struct TelegramTurnCardRepairResult: Sendable, Equatable {
    let failures: [String]
}

actor TelegramTurnCardRestartRepairer {
    typealias EditCard = @Sendable (
        _ token: String,
        _ chatId: Int,
        _ messageId: Int,
        _ text: String,
        _ replyMarkup: JSONValue?
    ) async throws -> Void

    static let interruptedText = """
    Outcome unknown · interrupted
    The prior process stopped before reply delivery could be confirmed.
    """

    typealias DeleteCard = @Sendable (_ token: String, _ chatId: Int, _ messageId: Int) async throws -> Void

    private enum Attempt {
        case attempted
        case retryAfter(ContinuousClock.Instant)
    }

    private let ledger: TelegramTurnCardLedger
    private let clock = ContinuousClock()
    private var attempts: [UUID: Attempt] = [:]
    private var repairTask: Task<Void, Never>?
    private var isShuttingDown = false

    init(ledger: TelegramTurnCardLedger) {
        self.ledger = ledger
    }

    func scheduleRepair(_ operation: @escaping @Sendable () async -> Void) {
        guard !Task.isCancelled, !isShuttingDown, repairTask == nil else { return }
        repairTask = Task {
            await operation()
            repairTask = nil
        }
    }

    func shutdown() async {
        isShuttingDown = true
        repairTask?.cancel()
        await repairTask?.value
        isShuttingDown = false
    }

    func repairOnce(
        token: String,
        editCard: @escaping EditCard,
        deleteCard: @escaping DeleteCard,
        isActive: @Sendable (UUID) async -> Bool
    ) async -> TelegramTurnCardRepairResult {
        let records: [TelegramPersistedTurnCard]
        do {
            records = try await ledger.records()
        } catch {
            return TelegramTurnCardRepairResult(failures: [safe(error)])
        }

        func edit(_ record: TelegramPersistedTurnCard, _ text: String) async throws {
            do {
                try await editCard(
                    token,
                    record.chatId,
                    record.messageId,
                    text,
                    TelegramTurnControlCallback.clearedReplyMarkup
                )
            } catch let failure as TelegramAPIFailure
                where failure.telegramDescription?
                    .localizedCaseInsensitiveContains("message to edit not found") == true {}
        }

        var failures: [String] = []
        let recordedIDs = Set(records.map(\.turnId))
        attempts = attempts.filter { recordedIDs.contains($0.key) }
        for record in records {
            let active = await isActive(record.turnId)
            guard !Task.isCancelled else { break }
            guard !active else { continue }
            switch attempts[record.turnId] {
            case .attempted?: continue
            case .retryAfter(let deadline)? where clock.now < deadline: continue
            default: break
            }
            attempts[record.turnId] = .attempted
            if record.phase.isTerminal {
                do {
                    if record.phase == .completed {
                        do {
                            try await deleteCard(token, record.chatId, record.messageId)
                        } catch let failure as TelegramAPIFailure
                            where failure.telegramDescription?
                                .localizedCaseInsensitiveContains("message to delete not found") == true {}
                    } else if let terminalText = record.terminalText, !terminalText.isEmpty {
                        try await edit(record, terminalText)
                    }
                    try await ledger.remove(turnId: record.turnId)
                } catch {
                    failures.append(safe(error))
                }
                continue
            }
            do {
                try await edit(record, Self.interruptedText)
            } catch {
                if let failure = error as? TelegramAPIFailure, failure.isKnownNotDelivered,
                   failure.httpStatus == 429 || failure.errorCode == 429 {
                    let seconds = max(5, failure.parameters?.retryAfter ?? 0)
                    attempts[record.turnId] = .retryAfter(clock.now.advanced(by: .seconds(seconds)))
                } else if error is URLError, TelegramAPIFailure.isKnownNotDelivered(error) {
                    attempts[record.turnId] = .retryAfter(clock.now.advanced(by: .seconds(5)))
                }
                failures.append(safe(error))
                continue
            }
            do { try await ledger.remove(turnId: record.turnId) }
            catch { failures.append(safe(error)) }
        }
        return TelegramTurnCardRepairResult(failures: failures)
    }

    private func safe(_ error: Error) -> String {
        TurnTraceRedactor.redactText(String(describing: error))
    }
}

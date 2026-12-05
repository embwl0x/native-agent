import MindCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `TurnCheckpointWriter.swift` | Serialize continuation checkpoint writes and advance retained receipts |

/// Serialize with receipts so checkpoints never claim unrecorded effects. Failed writes owe repair; the next committed write settles it.
actor TurnCheckpointWriter {
    private var record: TurnCheckpoint
    private let dataRoot: URL
    private var pendingCalls = 0
    private var owesSettle = true
    private(set) var admitsWithdrawal = true

    init(record: TurnCheckpoint, dataRoot: URL) {
        self.record = record
        self.dataRoot = dataRoot
        pendingCalls = record.runningStep == nil ? 0 : 1
    }

    func capture(prose: String, commentaryCharacters: Int, log: [JSONValue],
                 startingCalls: Int = 0, turn: Turn) {
        record.log = log
        record.keptProse = prose
        record.workingCommentaryCharacters = commentaryCharacters
        pendingCalls += startingCalls
        record.runningStep = pendingCalls > 0 ? 1 : nil
        record.peerSources = turn.peerSteering?.checkpointSources ?? record.peerSources
        record.answeredPeers = turn.peerSteering?.elevatedSources ?? record.answeredPeers
        persist()
    }

    func receiptWritten(turn: Turn) {
        pendingCalls = max(0, pendingCalls - 1)
        record.runningStep = pendingCalls > 0 ? 1 : nil
        record.replyChoices = turn.replyChoices?.paths(for: turn) ?? record.replyChoices
        record.peerSources = turn.peerSteering?.checkpointSources ?? record.peerSources
        record.answeredPeers = turn.peerSteering?.elevatedSources ?? record.answeredPeers
        persist()
    }

    var withdrawsUnstarted: Bool { record.withdrawsUnstarted == true }

    func withdrawUnstarted() throws -> Bool {
        guard admitsWithdrawal else { return false }
        record.withdrawsUnstarted = true
        if let failure = persist() {
            throw WireFailure(code: "withdrawal_checkpoint", message: "Withdrawal could not be confirmed.", cause: failure, effects: .unknown)
        }
        return true
    }

    func endWithdrawalAdmission() { admitsWithdrawal = false }

    @discardableResult private func persist() -> String? {
        if let failure = Self.persist(record, dataRoot: dataRoot) { owesSettle = true; return failure }
        if owesSettle {
            RepairOwed.settle(dataRoot, operation: Self.operation(record),
                              evidence: .init(source: "chat/session_state", id: record.turnId))
            owesSettle = false
        }
        return nil
    }

    private static func operation(_ record: TurnCheckpoint) -> String { "turn.checkpoint:" + record.sessionId }

    /// Checkpoint write failures retain their path and cause as owed repair, without ending the turn.
    static func persist(_ record: TurnCheckpoint, dataRoot: URL) -> String? {
        do {
            try record.write(dataRoot: dataRoot)
            return nil
        } catch {
            let owner = "chat/session_state/\(record.sessionId)/turn-\(record.turnId).json"
            let words = "This turn's checkpoint was not written to \(owner): \(error.localizedDescription). "
                + "The turn runs; a relaunch before it finishes will not resume it."
            RepairOwed.owe(dataRoot, id: "turn-checkpoint:" + record.turnId, kind: .run,
                operation: operation(record), owner: owner, words: words)
            return words
        }
    }
}

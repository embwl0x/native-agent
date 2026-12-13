import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `TurnCheckpointWriter.swift` | Serialize continuation checkpoint writes and advance retained receipts |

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

    @discardableResult
    func receiptWritten(turn: Turn) -> Bool {
        pendingCalls = max(0, pendingCalls - 1)
        record.runningStep = pendingCalls > 0 ? 1 : nil
        record.replyChoices = turn.replyChoices?.selections(for: turn) ?? record.replyChoices
        record.peerSources = turn.peerSteering?.checkpointSources ?? record.peerSources
        record.answeredPeers = turn.peerSteering?.elevatedSources ?? record.answeredPeers
        return persist() == nil
    }

    func confirmAttentionDelivery(_ runs: Set<String>) throws -> Set<String> {
        let ids = Set(try record.attentionArrivals().filter { runs.contains($0.runID) }.map { $0.id })
        guard !ids.isEmpty else { return [] }
        let delivered = record.attentionDeliveries ?? []
        var proposed = record
        proposed.attentionDeliveries = delivered.union(ids)
        if proposed.attentionDeliveries != record.attentionDeliveries {
            if let failure = persist(proposed) { throw ChatOrchestrationError.underlying(failure) }
        }
        guard let saved = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: record.sessionId, turnId: record.turnId),
              saved.runId == record.runId, ids.isSubset(of: saved.attentionDeliveries ?? []) else {
            throw ChatOrchestrationError.underlying("The reader's attention receipt could not be confirmed.")
        }
        _ = try saved.attentionBatchIDs()
        return ids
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

    @discardableResult private func persist(_ proposed: TurnCheckpoint? = nil) -> String? {
        let written = proposed ?? record
        if let failure = Self.persist(written, dataRoot: dataRoot) { owesSettle = true; return failure }
        record = written
        if owesSettle {
            RepairOwed.settle(dataRoot, operation: Self.operation(record),
                              evidence: .init(source: "chat/session_state", id: record.turnId))
            owesSettle = false
        }
        return nil
    }

    private static func operation(_ record: TurnCheckpoint) -> String { "turn.checkpoint:" + record.sessionId }

    static func retainAdmission(_ admission: ModelAdmission, sessionID: String, turn: Turn, dataRoot: URL?) throws {
        guard let dataRoot, var record = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionID, turnId: turn.id) else { return }
        guard record.runId == turn.run, record.modelAdmission == nil || record.modelAdmission == admission else {
            throw DeskContinuationError.conflict
        }
        if record.modelAdmission == admission { return }
        record.modelAdmission = admission
        _ = persist(record, dataRoot: dataRoot)
    }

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

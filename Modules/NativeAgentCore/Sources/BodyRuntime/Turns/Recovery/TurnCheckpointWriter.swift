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
    private(set) var admitsWithdrawal = true

    init(record: TurnCheckpoint, dataRoot: URL) {
        self.record = record
        self.dataRoot = dataRoot
        pendingCalls = record.runningStep == nil ? 0 : 1
    }

    private func captureTurn(_ turn: Turn) {
        let jobs = turn.outstandingJobs
        record.outstandingJobs = jobs.isEmpty ? nil : jobs
        record.peerSources = turn.peerSteering?.checkpointSources ?? record.peerSources
        record.answeredPeers = turn.peerSteering?.elevatedSources ?? record.answeredPeers
        record.answeringCards = turn.peerSteering?.grants ?? record.answeringCards
    }

    @discardableResult
    func capture(prose: String, commentaryCharacters: Int, log: [JSONValue],
                 startingCalls: Int = 0, turn: Turn) -> (saved: TurnCheckpoint, unsaved: String?) {
        record.log = log
        record.keptProse = prose
        record.workingCommentaryCharacters = commentaryCharacters
        pendingCalls += startingCalls
        record.runningStep = pendingCalls > 0 ? 1 : nil
        captureTurn(turn)
        let unsaved = persist()
        return (record, unsaved)
    }

    @discardableResult
    func receiptWritten(turn: Turn) -> Bool {
        pendingCalls = max(0, pendingCalls - 1)
        record.runningStep = pendingCalls > 0 ? 1 : nil
        record.replyChoices = turn.replyChoices?.selections(for: turn) ?? record.replyChoices
        captureTurn(turn)
        return persist() == nil
    }

    func confirmDelivery(_ runs: Set<String>) throws -> (ids: Set<String>, saved: TurnCheckpoint) {
        let attention = try record.attentionArrivals().filter { runs.contains($0.runID) }
        let ids = Set(attention.map { $0.id })
        let ordinary = runs.subtracting(attention.map { $0.runID })
        var proposed = record
        guard record.pendingMessageRuns == nil || record.pendingMessageRuns == ordinary else {
            throw ChatOrchestrationError.underlying("The previous delivery has not been saved in the conversation.")
        }
        if !ordinary.isEmpty, record.pendingMessageRuns == nil {
            proposed.pendingMessageRuns = ordinary
            proposed.messagesConfirmedAt = Date()
        }
        if !ids.isEmpty { proposed.attentionDeliveries = (record.attentionDeliveries ?? []).union(ids) }
        _ = try proposed.attentionBatchIDs()
        if let failure = persist(proposed) { throw ChatOrchestrationError.underlying(failure) }
        return (ids, record)
    }

    func messagesBound() throws {
        var proposed = record
        proposed.pendingMessageRuns = nil
        proposed.messagesConfirmedAt = nil
        if let failure = persist(proposed) { throw ChatOrchestrationError.underlying(failure) }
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
        if let failure = Self.persist(written, dataRoot: dataRoot) { return failure }
        record = written
        return nil
    }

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
            nativeLog("[turns] %@", words)
            return words
        }
    }
}

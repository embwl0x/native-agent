import MindCore
import MacNerves
import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationSession+Settlement.swift` | Retained contact send outcomes, the default wait a contact's record sets, inline wait and authored reply settlement. |

extension AgentConversationSession {
    static let defaultWaitSeconds = 20
    static let admissionWaitSeconds = 2
    private static let ended: Set<String> = ["failed", "refused", "cancelled", "canceled", "denied", "interrupted", "stopped"]

    static func awaitsAnswer(_ exchange: AgentConversationExchange, held: HeldSends) -> Bool {
        guard exchange.reply == nil, exchange.expectsReply == true, exchange.phase != "stopped", !ended.contains(exchange.status),
              !AgentConversationRecord.approvalWaits(exchange.status) else { return false }
        let record = held.read(exchange.id)
        return record.answered == nil && record.withdrawn == nil
    }

    static func lateToAnswer(_ peer: AgentPeerContact?, rows: [AgentConversationRecord], dataRoot: URL) -> Bool {
        guard let peer, AgentConversationDelivery.answersLive(peer: peer) else { return false }
        let held = HeldSends(dataRoot: dataRoot)
        let now = Date()
        let window = Double(defaultWaitSeconds)
        let sends = rows.filter { $0.agent == "peer:" + peer.id }
            .flatMap { $0.exchanges ?? [] }
            .sorted { $0.sentAt > $1.sentAt }
        var late = 0
        for exchange in sends where exchange.approvalId == nil && exchange.phase != "stopped" && !ended.contains(exchange.status) {
            let heldLane = AgentConversationStore.retainsHeldDelivery(exchange.status) || exchange.status == "delivered"
            let record = heldLane ? held.read(exchange.id) : nil
            let heldSend = record?.sent != nil
            let answeredAt = heldSend ? record?.answered?.at : exchange.reply == nil ? nil : exchange.settledAt
            guard exchange.expectsReply ?? (answeredAt != nil || heldSend), exchange.sentAt <= now else { continue }
            if let answeredAt {
                guard answeredAt >= exchange.sentAt, answeredAt <= now else { continue }
                if answeredAt.timeIntervalSince(exchange.sentAt) <= window { return false }
            } else {
                let open = heldSend ? record?.owed == true : exchange.settledAt == nil
                guard open, now.timeIntervalSince(exchange.sentAt) > window else { continue }
            }
            late += 1
            if late == 3 { return true }
        }
        return false
    }

    static func messageReceipt(_ receipt: JSONValue, live: Bool, late: Bool = false) -> JSONValue {
        guard case .object(var fields) = receipt else { return receipt }
        let queuedOrHeld = fields["queued"] == .bool(true) || fields["state"] == .string("queued") || fields["status"] == .string("held")
        if fields["status"] == .string("failed") || fields["delivery"] == .string("failed") || fields["sent"] == .bool(false) && !queuedOrHeld {
            fields["delivery"] = .string("failed")
        } else if fields["delivery"] == .string("answered")
                    || fields["message_facts"]?.objectValue?["read"]?.objectValue?["state"] == .string("observed") {
            fields["delivery"] = .string("answered")
        } else if fields["message_facts"]?.objectValue?["reached"]?.objectValue?["state"] == .string("observed") {
            fields["delivery"] = .string("delivered")
        } else if queuedOrHeld || fields["state"] == .string("waiting") || fields["state"] == .string("working")
                    || ["held", "queued", "accepted", "running", "waiting", "enqueued"].contains(fields["status"]?.nonblankString ?? "") {
            fields["delivery"] = .string(fields["status"] == .string("held") ? "held" : "queued")
        } else if fields["delivery"] == .string("delivered") {
            fields["delivery"] = .string("unconfirmed")
        }
        fields["wait_ignored"] = live ? nil : .string("lane_is_async")
        if late, !["answered", "failed"].contains(fields["delivery"]?.nonblankString ?? "") {
            fields["wait_detail"] = .string("""
                Not held for a reply: this contact's last three counted sends got no answer within \(defaultWaitSeconds) seconds. Its reply \
                returns to this conversation when it arrives; pass wait_seconds to hold for it.
                """)
        }
        return .object(fields)
    }

    package static func heldSend(_ row: AgentConversationRecord) -> Bool {
        guard row.agent.hasPrefix("peer:"), row.phase == "ready", row.awaitsReply, case .object(let receipt)? = row.receipt else { return false }
        let status = receipt["status"]?.nonblankString ?? ""
        return AgentConversationStore.retainsHeldDelivery(status) || status == "delivered"
    }

    package static func heldReplyPending(_ row: AgentConversationRecord, dataRoot: URL) -> Bool {
        heldSend(row) && row.exchanges?.last(where: { $0.id == row.operationID })?.reply == nil
            && HeldSends(dataRoot: dataRoot).read(row.operationID).owed
    }

    static func waitInline(row: AgentConversationRecord, store: AgentConversationStore, until deadline: Date) async throws {
        let running = AgentConversationRunning.shared
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                let seen = running.seen
                guard let current = try store.records().first(where: { $0.id == row.id }),
                      current.operationID == row.operationID,
                      current.phase == "sending" || current.phase == "waiting" || heldReplyPending(current, dataRoot: store.held.dataRoot),
                      Date() < deadline else { return }
                await running.change(after: seen, until: deadline)
            }
        } onCancel: { running.cancel(row: row.id, operation: row.operationID) }
    }

    static func conclude(turn: Turn, mac: MacOperationContext, conversation: AgentConversationContext, workspace: WorkspaceOperation,
        _ send: Task<JSONValue, Error>, row: AgentConversationRecord, store: AgentConversationStore,
                                 peer: AgentPeerContact?, live: AgentConversationLiveTarget, reservation: String?,
                                 background: Bool, dataRoot: URL, dispatch: @escaping Dispatch) async throws -> JSONValue {
        let outcome = await withTaskCancellationHandler { await send.result } onCancel: {
            AgentConversationRunning.shared.cancel(row: row.id, operation: row.operationID)
        }
        let result: Result<JSONValue, Error> = await settle {
            defer { AgentConversationRunning.shared.end(row: row.id, operation: row.operationID) }
            let hub = AgentConversationLiveHub.shared
            switch outcome {
            case .success(let receipt):
                let firstActivity = await hub.firstActivity(live)
                let saved: AgentConversationRecord
                do {
                    let retained = try await store.retainReply(receipt, for: row)
                    saved = try record(retained, for: row, store: store, peer: peer, firstActivity: firstActivity,
                                       inline: reservation == nil && !background, background: background, queued: reservation != nil,
                                       stopped: AgentConversationRunning.shared.stopped(row: row.id, operation: row.operationID))
                } catch {
                    let retentionError = error
                    if retentionError is AgentConversationStore.Failure {
                        do {
                            if let current = try store.records().first(where: { $0.id == row.id }),
                               current.operationID != row.operationID {
                                let refused = AgentConversationRecord.hasPeerRefusal(AgentConversationRecord.sendEvidence(receipt))
                                await hub.settle(live, state: refused ? "failed" : "finished")
                                if case .object(var fields) = receipt {
                                    AgentConversationView.addMessageFacts(to: &fields, row: current, id: row.operationID, dataRoot: dataRoot)
                                    return .success(.object(fields))
                                }
                                return .success(receipt)
                            }
                        } catch {
                            nativeLog("Conversation retention reread failed: %@", error.localizedDescription)
                        }
                    }
                    let failure = await oweSettlement(retentionError, turn: turn, stage: "retain reply", original: receipt,
                        row: row, store: store, dataRoot: dataRoot)
                    await hub.settle(live, state: "failed", note: failure.localizedDescription)
                    return .failure(failure)
                }
                await hub.settle(live, state: saved.sendFailed ? "failed" : saved.phase == "waiting" ? "waiting" : "finished")
                return .success(AgentConversationView.compact(AgentConversationView.view(saved, details: false, dataRoot: dataRoot,
                    includeHistory: false), row: saved))
            case .failure(let error):
                await hub.settle(live, state: AgentConversationRunning.shared.stopped(row: row.id, operation: row.operationID) ? "finished" : "failed",
                                 note: error.localizedDescription)
                let stopped: AgentConversationRecord
                do { stopped = try store.update(id: row.id, operationID: row.operationID) {
                    guard $0.exchanges?.last(where: { $0.id == row.operationID })?.reply == nil else { return }
                    if AgentConversationRunning.shared.stopped(row: row.id, operation: row.operationID) {
                        let detail = Self.stoppedDetail(row.name)
                        $0.stop = AgentConversationStop(outcome: .stopped, operationID: row.operationID, at: Date(), detail: detail)
                        $0.phase = "ready"
                        $0.receipt = .object(["status": .string("cancelled"), "terminal": .bool(true), "completed": .bool(false),
                            "detail": .string(detail)])
                        return
                    }
                    $0.phase = "attention"
                    $0.automaticRead = false; $0.nextReadAt = nil
                    $0.receipt = .object(Self.sendFailure(error, row: row))
                    $0.shownInline = reservation == nil && !background ? $0.operationID + ":" + $0.phase : nil
                    if background, $0.personInitiated != true, $0.phase != "waiting", !$0.automaticRead,
                       !stoppedOrReleased($0), !AgentConversationRunning.shared.watched($0.id) {
                        $0.deliveryState = "delivering"; $0.automaticRead = true; $0.nextReadAt = Date()
                    }
                }
                } catch let storageError {
                    return .failure(await oweSettlement(storageError, turn: turn, stage: "settle failure or Stop",
                        original: operationEvidence(outcome), row: row, store: store, dataRoot: dataRoot))
                }
                if stopped.stop?.state == "stopped" {
                    return .success(AgentConversationView.compact(AgentConversationView.view(stopped, details: false, dataRoot: dataRoot,
                        includeHistory: false), row: stopped))
                }
                if var failure = error as? AgentConversationStore.Failure { failure.effects = .unknown; return .failure(failure) }
                if !(error is ToolFailureError || error is AutonomyGateError || error is CancellationError) {
                    let said = Self.sendFailure(error, row: row)
                    return .failure(ToolFailureError(said["detail"]?.nonblankString ?? error.localizedDescription,
                        effects: said["sent"] == .bool(false) ? .none : .unknown, code: "agent_send_failed", status: .failed))
                }
                return .failure(error)
            }
        }
        do {
            guard let saved = try store.records().first(where: { $0.id == row.id }) else {
                throw AgentConversationStore.Failure(message: "The accepted conversation row is missing while reading its queued work.")
            }
            if saved.queued?.contains(where: { $0.id == row.operationID && ($0.waitingForMac == true || $0.held == nil) }) == true {
                resumeQueued(turn: turn, mac: mac, conversation: conversation, workspace: workspace, saved, dataRoot: dataRoot, liveOperation: row.operationID,
                    perform: dispatch)
            }
        } catch {
            throw await oweSettlement(error, turn: turn, stage: "read queued work", original: .object(["operation": operationEvidence(outcome),
                "settlement": operationEvidence(result)]),
                row: row, store: store, dataRoot: dataRoot)
        }
        return try result.get()
    }

    static func sendFailure(_ error: Error, row: AgentConversationRecord) -> [String: JSONValue] {
        var fields: [String: JSONValue]
        let nothingLeft: Bool
        if let refusal = error as? ToolFailureError {
            fields = refusal.failureEvidence(defaultCode: "agent_send_failed", defaultOwner: refusal.tap == nil ? nil : row.agent)
            nothingLeft = refusal.effects == .none
            fields["status"] = .string(!nothingLeft ? "failed" : refusal.argumentPath != nil ? "invalid_arguments" : refusal.status.rawValue)
            fields["detail"] = .string(refusal.message)
        } else {
            nothingLeft = error is AutonomyGateError || error is AgentCommunicationError
                || (error as? AgentConversationStore.Failure).map { $0.effects == .none } == true
            fields = ["status": .string("failed"), "detail": .string(error.localizedDescription)]
        }
        var next = nothingLeft
            ? " Nothing was sent to \(row.name). Fix the cause above, then send again."
            : " If it reached \(row.name), the answer arrives in this conversation; nothing was resent. Send again if you still want it answered."
        if let gate = error as? AutonomyGateError, gate.notRunStatus == .approvalUnavailable {
            next = " Nothing was sent to \(row.name): this needs the user's approval, and a turn another agent started cannot ask for one. "
                + "Send it from your own chat or your own thought, where the user can approve it."
        }
        fields["detail"] = .string((fields["detail"]?.nonblankString ?? "The send failed.") + next)
        fields["sent"] = nothingLeft ? .bool(false) : .null
        if nothingLeft { fields["execution"] = .string("not_run") }
        fields["delivery"] = .string("failed")
        return fields
    }

    package static func mayHaveReached(_ evidence: [String: JSONValue]) -> Bool {
        evidence["status"] == .string("outcome_unknown") || evidence["status"] == .string("failed") && evidence["sent"] == .null
    }

    static func stoppedDetail(_ name: String) -> String {
        "Stopped here. If the message had reached \(name), its answer arrives in this conversation; nothing was resent."
    }

    private static func operationEvidence(_ outcome: Result<JSONValue, Error>) -> JSONValue {
        switch outcome {
        case .success(let receipt): return receipt
        case .failure(let error):
            if let failure = error as? ToolFailureError {
                var fields = failure.failureEvidence(defaultCode: "agent_send_failed")
                fields["detail"] = .string(failure.message)
                return .object(fields)
            }
            return .object(["status": .string("failed"), "detail": .string(error.localizedDescription)])
        }
    }

    static func oweSettlement(_ error: Error, turn: Turn, stage: String, original: JSONValue,
                                      row: AgentConversationRecord, store: AgentConversationStore, dataRoot: URL) async -> ToolFailureError {
        let words = "Conversation \(row.id), operation \(row.operationID), \(stage): " + error.localizedDescription
            + ". Original operation outcome: " + NativeAgentSecretRedactor.redactText(String(describing: original))
        let next = ToolFailureError.call("app", ["action": .string("agent.read"),
            "args": .object(["agent": .string(row.agent), "conversation": .string(row.id)])])
        await RepairOwed.owe(dataRoot, id: row.operationID + ":" + stage, kind: .message, steeredBy: turn.steeringStamp(),
            operation: "agent.settlement:" + row.operationID + ":" + stage, owner: store.fileURL.path,
            words: words, lever: "Repair conversation storage, then reconcile this exact operation; never resend it to repair bookkeeping.",
            nextCall: next).value
        return ToolFailureError(words, effects: .unknown, owner: store.fileURL.path, nextCall: next,
            code: "agent_conversation_settlement_owed",
                instruction: "Repair the named saved source, then inspect the original outcome before any new send.", recovery: .reconcile)
    }

    package static func answer(part: String?, agent: String?, exchange: String?, text: String, done: Bool,
                               dataRoot: URL) async throws -> JSONValue {
        let peers = try AgentPeerStore(dataRoot: dataRoot).list().filter {
            $0.ability != nil && $0.ability == part && (agent == nil || "peer:" + $0.id == agent)
        }
        guard let part, peers.count == 1, let peer = peers.first else {
            throw AgentConversationStore.Failure(message: part == nil
                ? "Only the ability a contact is reached through answers as it (agent.connect {agent, ability}). Nothing landed."
                : peers.isEmpty ? "No contact\(agent.map { " " + $0 } ?? "") is reached through \(part). Nothing landed."
                : "\(part) reaches several contacts; name one with agent (peer:<id>). Nothing landed.")
        }
        let store = AgentConversationStore(dataRoot: dataRoot)
        let rows = try store.records().filter { $0.agent == "peer:" + peer.id }
        let held = HeldSends(dataRoot: dataRoot)
        let unanswered = rows.flatMap { row in
            (row.exchanges ?? []).filter { sent in
                sent.reply == nil && (exchange.map { sent.id == $0 } ?? Self.awaitsAnswer(sent, held: held))
            }.map { (row, $0) }
        }
        guard let found = unanswered.first, unanswered.count == 1 else {
            throw AgentConversationStore.Failure(message: exchange.map { "Exchange \($0) is not an unanswered message to \(peer.name). Nothing landed." }
                ?? (unanswered.isEmpty ? "Nothing sent to \(peer.name) is unanswered. Nothing landed."
                    : "\(unanswered.count) messages to \(peer.name) await an answer (\(unanswered.map { $0.1.id }.joined(separator: ", "))); "
                        + "name the one this answers with exchange. Nothing landed."))
        }
        let (row, settling) = (found.0, found.1.id)
        let result: JSONValue = .object(["status": .string(done ? "landed" : "progress"), "agent": .string("peer:" + peer.id),
                                         "thread": .string(row.id), "exchange": .string(settling)])
        guard done else {
            if settling == row.operationID { await AgentConversationLiveHub.shared.text(.record(row, dataRoot: dataRoot), replace: text) }
            return result
        }
        var receipt = try await store.retainReply(answered(peer, text), for: row, exchange: settling)
        if case .object(var fields) = receipt,
           let id = fields["reply_location"]?.objectValue?["input"]?.objectValue?["args"]?.objectValue?["history_exchange"]?.nonblankString {
            fields["reply_evidence_id"] = .string(id)
            receipt = .object(fields)
        }
        try store.settleExchange(id: row.id, exchange: settling, reply: text, receipt: receipt)
        return result
    }

    static func answered(_ peer: AgentPeerContact, _ text: String) -> JSONValue {
        .object(["status": .string("answered"), "agent": .string("peer:" + peer.id), "sent": .bool(true), "completed": .bool(true),
                 "reply": .string(text), "untrusted_remote_data": .bool(true)])
    }
}

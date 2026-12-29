import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import MacNerves
import DeskCore
import ProviderRouting
// Blueprint: | `ApprovalExecution+Settlement.swift` | Provenance checks precede spend; receipts precede continuation. |
extension ApprovalInbox {
    @discardableResult
    func recordReplayOutcome(_ id: String, executedAction: JSONValue, detail: String, onlyIfMissing: Bool = false) async -> Bool {
        do {
            try await annotateExecution(id, executedAction: executedAction, detail: detail, onlyIfMissing: onlyIfMissing)
            return true
        } catch {
            nativeLog("[approvals] execution record write failed for \(id): \(TurnSecretRedactor.redactText(error.localizedDescription))")
            return false
        }
    }
}

extension ApprovalExecution {
    static let saveDeskReceiptAction = "save_desk_receipt"

    func settleApprovalExecution(_ id: String, dataRoot: URL,
        settlement: ApprovalExecutionOwners.Settlement) async -> Result<ApprovalRecord, Error> {
        await ApprovalExecutionOwners.settleExecution(id, inbox: ApprovalInbox(root: dataRoot), settlement: settlement)
    }

    static func runDeskClickApproval(_ id: String, tool: String, surface: String, turn: Turn, dataRoot: URL,
        operation: () async throws -> JSONValue) async throws -> JSONValue {
        guard ApprovalExecutionOwners.shared.acquire(root: dataRoot, approvalID: id) else {
            throw ToolFailureError("The execution of approval \(id) is already held.", effects: .unknown, code: "approval_execution_held")
        }
        let outcome: Result<JSONValue, Error>
        let result: JSONValue
        do {
            result = try await operation()
            outcome = .success(result)
        } catch {
            result = ChatToolOutcome.failure(error: error, tool: tool)
            outcome = .failure(error)
        }
        let receipt = Self.toolApprovalExecutionReceipt(toolName: tool, surface: surface, result: result, turn: turn,
            operation: ApprovalRecord.deskClickReceiptOperation)
        let inbox = ApprovalInbox(root: dataRoot)
        if case .failure(let error) = await ApprovalExecutionOwners.settleExecution(id, inbox: inbox,
            settlement: .init(action: receipt.action, detail: "", result: result)) {
            let outcomeLabel = ToolResult(result).outcome.receipt.label
            let recordedEffects = receipt.action.objectValue?["effects"]?.stringValue.flatMap(ToolFailureError.Effects.init(rawValue:))
            let effects: FaceEffects = switch recordedEffects {
            case .occurred?, .partial?: .known
            case .none?: .none
            case .unknown?, nil: .unknown
            }
            throw WireFailure(code: "desk_approval_receipt_unsaved",
                message: "Desk reported “\(outcomeLabel)”. The receipt for approval \(id) could not be saved. Open Inbox → Earlier and choose Save receipt on this approval before closing the app.",
                cause: NativeAppSecretRedactor.redactText(error.localizedDescription), effects: effects)
        }
        return try outcome.get()
    }

    static func hasRetainedDeskClickReceipt(_ record: ApprovalRecord, dataRoot: URL) -> Bool {
        guard record.status == "resolved", record.decision == "approved", record.decidedBy == "local_desk_click",
              let receipt = ApprovalExecutionOwners.shared.settlement(root: dataRoot, approvalID: record.id),
              receipt.action.objectValue?["op"] == .string(ApprovalRecord.deskClickReceiptOperation) else { return false }
        return record.executedAction == nil || record.executedAction == receipt.action
    }

    static func saveRetainedDeskClickReceipt(_ id: String, dataRoot: URL) async throws {
        let inbox = ApprovalInbox(root: dataRoot)
        let record = try await inbox.get(id)
        guard hasRetainedDeskClickReceipt(record, dataRoot: dataRoot),
              let retained = try ApprovalExecutionOwners.shared.acquireRetained(root: dataRoot, approvalID: id) else {
            throw ToolFailureError("This Desk approval has no retained receipt to save.", effects: .none, code: "desk_approval_receipt_unavailable")
        }
        _ = try await ApprovalExecutionOwners.settleExecution(id, inbox: inbox, settlement: retained).get()
    }

    func applyResolvedChatToolApproval(
        from rec: ApprovalRecord, replay: ChatToolApprovalReplay, dataRoot: URL,
        reportInBackground: Bool = false
    ) async {
        let owners = ApprovalExecutionOwners.shared
        guard owners.acquire(root: dataRoot, approvalID: rec.id) else { return }
        var receiptOwnsRelease = false
        defer { if !receiptOwnsRelease { owners.release(root: dataRoot, approvalID: rec.id) } }
        if let retained = owners.settlement(root: dataRoot, approvalID: rec.id) {
            receiptOwnsRelease = true
            await finishChatApproval(rec.id, dataRoot: dataRoot, settlement: retained, reportInBackground: reportInBackground)
            return
        }
        guard rec.state.isTerminal, !rec.takenBack, let decision = rec.approvalDecision else { return }
        guard decision == .approved else {
            let op = decision == .denied
                ? "chat_tool_approval_denied"
                : "chat_tool_approval_canceled"
            let outcome: ToolNotRunStatus = decision == .denied ? .personDenied : .approvalCanceled
            if replay.toolName == "agent_message" {
                do {
                    _ = try AgentConversationStore(dataRoot: dataRoot).records()
                } catch {
                    nativeLog("[approvals] conversation decision write failed for \(rec.id): \(error)")
                    return
                }
            }
            await ApprovalInbox(root: dataRoot).recordReplayOutcome(
                rec.id,
                executedAction: outcome.reporting(.object([
                    "op": .string(op),
                    "tool": .string(replay.toolName),
                    "surface": .string(replay.surface),
                ])),
                detail: outcome.sentence())
            await ensureChatToolApprovalOutcomeReceipt(approvalID: rec.id, dataRoot: dataRoot, reportInBackground: reportInBackground)
            return
        }
        let carried: (sources: [String], elevated: [String])
        do { carried = try PeerDataTaint.steer(in: rec.payload.objectValue?["peer"]) }
        catch {
            receiptOwnsRelease = true
            let refused = ApprovalExecutionOwners.Settlement(action: .object([
                "op": .string("chat_tool_approval_replay"), "tool": .string(replay.toolName), "surface": .string(replay.surface),
                "status": .string("blocked"), "effects": .string("none"),
                "error": .string(error.localizedDescription),
            ]), detail: "This card's record of who asked for it cannot be read, so it did not run. Asking again makes a new card.")
            await finishChatApproval(rec.id, dataRoot: dataRoot, settlement: refused, reportInBackground: reportInBackground)
            return
        }
        if !MacInjectionToolNames.isInjectionTool(replay.toolName) {
            let inbox = ApprovalInbox(root: dataRoot)
            let digest = ApprovalInboxApprovedReplayVerifier.effectDigest(rec.payload)
            switch await inbox.consumeApprovedEffect(
                id: rec.id,
                digest: digest,
                action: replay.toolName,
                surface: replay.surface
            ) {
            case .spent:
                break
            case .alreadySpent:
                let interrupted = Self.interruptedSettlement(action: replay.toolName, op: "chat_tool_approval_replay",
                    fields: ["tool": .string(replay.toolName), "surface": .string(replay.surface),
                             "error": .string("execution already started; automatic replay refused")])
                await inbox.recordReplayOutcome(rec.id, executedAction: interrupted.action, detail: interrupted.detail, onlyIfMissing: true)
                await ensureChatToolApprovalOutcomeReceipt(approvalID: rec.id, dataRoot: dataRoot, reportInBackground: reportInBackground)
                return
            case .unavailable:
                await inbox.recordReplayOutcome(
                    rec.id,
                    executedAction: .object([
                        "op": .string("chat_tool_approval_replay"),
                        "tool": .string(replay.toolName),
                        "surface": .string(replay.surface),
                        "status": .string("blocked"),
                        "error": .string("durable execution fence unavailable"),
                    ]),
                    detail: "\(replay.toolName) was blocked before execution because its durable replay fence was unavailable.",
                    onlyIfMissing: true
                )
                await ensureChatToolApprovalOutcomeReceipt(approvalID: rec.id, dataRoot: dataRoot, reportInBackground: reportInBackground)
                return
            }
        }
        try? await ApprovalInbox(root: dataRoot).markRunning(rec.id)
        let settlement = await replayApprovedTool(rec, replay: replay, dataRoot: dataRoot, carried: carried)
        receiptOwnsRelease = true
        await finishChatApproval(rec.id, dataRoot: dataRoot, settlement: settlement, reportInBackground: reportInBackground)
    }

    private func finishChatApproval(_ id: String, dataRoot: URL, settlement: ApprovalExecutionOwners.Settlement,
                                    reportInBackground: Bool) async {
        if case .success = await settleApprovalExecution(id, dataRoot: dataRoot, settlement: settlement), !Task.isCancelled {
            await ensureChatToolApprovalOutcomeReceipt(approvalID: id, dataRoot: dataRoot, reportInBackground: reportInBackground)
        }
    }

    private func replayApprovedTool(_ rec: ApprovalRecord, replay: ChatToolApprovalReplay, dataRoot: URL,
                                    carried: (sources: [String], elevated: [String])) async -> ApprovalExecutionOwners.Settlement {
        do {
            let ceiling = try replay.fileAccessCeiling.get()
            let tools = effects.toolDispatchClient(
                enforceAppAutonomy: false
            )
            let host = await ApprovalLifecycleBus.shared.hostContext(rec)
            let gated = makeGatedToolDispatchClient(
                tools: tools, jobStore: jobStore,
                fileAccess: replay.fileAccess,
                approvalFiler: nil,
                dataRoot: dataRoot,
                verifiedSessionId: replay.sessionId,
                approvedReplay: ApprovedChatToolReplay(
                    approvalID: rec.id,
                    tool: replay.toolName,
                    surface: replay.surface,
                    input: replay.input,
                    verifiedSessionID: replay.sessionId,
                    verifiedChatID: replay.envelope.verifiedChatId,
                    verifiedUserID: replay.envelope.verifiedUserId
                ),
                tracePeerTurn: true,
                work: ChatTurnWork(admissionOnly: host?.effectOptions.admissionOnly ?? false)
            )
            let envelope = replay.envelope.replaying(.init(card: rec.id, decidedAt: rec.resolutionProvenance?.door,
                senderSigned: rec.payload.objectValue?["origin"]?.objectValue?["senderSigned"]?.boolValue))
            let base = host?.turn ?? TurnRequest(message: "", sessionID: replay.sessionId, fileAccess: replay.fileAccess,
                surface: replay.surface, envelope: envelope, verifiedSessionID: .some(replay.sessionId))
                .turn(dataRoot: dataRoot, id: rec.cause ?? rec.id)
            let steer = base.peerSteering ?? PeerDataTaint()
            for source in carried.sources + carried.elevated { steer.mark(dataRoot: base.dataRoot, peer: source) }
            if host != nil, rec.decision == "approved", rec.scope == "task" {
                for source in carried.sources where !PeerDataTaint.ownerTrusts(dataRoot, source) && !carried.elevated.contains(source) {
                    steer.elevate(dataRoot: base.dataRoot, peer: source, card: rec.id)
                }
            }
            let turn = base.with(\.envelope, envelope)
                .with(\.verifiedSessionID, replay.sessionId)
                .with(\.fileAccess, replay.fileAccess)
                .with(\.fileAccessCeiling, ceiling)
                .with(\.peerSteering, steer)
                .with(\.offeredTools, [replay.toolName])
            let invocation = ChatToolInvocation().with(\.authoredCall, host?.effectExecutor?.call)
            let send: @Sendable (Turn, AgentConversationContext, MacOperationContext) async throws -> JSONValue = { turn, conversation, mac in
                try await gated.dispatch(tool: replay.toolName, input: replay.input, surface: replay.surface, turn: turn,
                    invocation: invocation.serving(conversation: conversation).serving(mac: mac))
            }
            let result: JSONValue
            if replay.toolName == "agent_message" {
                let hostReply = await ApprovalLifecycleBus.shared.awaitsHostReply(rec)
                result = try await AgentConversationApproval.replay(turn: turn, mac: invocation.macContext(dataRoot: dataRoot),
                    conversation: invocation.conversation, workspace: ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: jobStore),
                    id: rec.id, dataRoot: dataRoot,
                    awaitingHostReply: hostReply, dispatch: { tool, input, turn, conversation, mac in
                        try await gated.dispatch(tool: tool, input: input, surface: replay.surface, turn: turn,
                            invocation: invocation.serving(conversation: conversation).serving(mac: mac))
                    }, perform: send)
            } else if replay.toolName == "move_file", let saved = rec.payload.objectValue?["undoReceipt"] {
                let args = replay.input.filter { !$0.key.hasPrefix("__") }
                let call: [String: JSONValue] = ["action": .string("files.move"), "args": .object(args)]
                result = try await AppToolExecutor.replayUndo(saved, input: call, turn: turn, root: dataRoot, host: nil) { serving, _ in
                    try await send(serving, invocation.conversation, invocation.macContext(dataRoot: dataRoot))
                }
            } else {
                result = try await send(turn, invocation.conversation, invocation.macContext(dataRoot: dataRoot))
            }
            let receipt = Self.toolApprovalExecutionReceipt(toolName: replay.toolName, surface: replay.surface, result: result, turn: turn,
                operation: "chat_tool_approval_replay")
            return .init(action: receipt.action,
                detail: "", result: result)
        } catch {
            nativeLog("[approvals] approved chat tool replay failed for \(rec.id): \(error)")
            return .init(action: .object([
                    "op": .string("chat_tool_approval_replay"),
                    "tool": .string(replay.toolName),
                    "surface": .string(replay.surface),
                    "status": .string("failed"),
                    "error": .string("\(error)"),
                ]),
                detail: "\(replay.toolName) approved replay FAILED: \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func ensureChatToolApprovalOutcomeReceipt(
        approvalID: String,
        dataRoot requestedRoot: URL? = nil,
        reportInBackground: Bool = false
    ) async -> Bool {
        let dataRoot = requestedRoot ?? self.dataRoot
        if reportInBackground {
            Task { await ensureChatToolApprovalOutcomeReceipt(approvalID: approvalID, dataRoot: dataRoot) }
            return true
        }
        let owners = ApprovalExecutionOwners.continuations
        guard owners.acquire(root: dataRoot, approvalID: approvalID) else { return true }
        defer { owners.release(root: dataRoot, approvalID: approvalID) }
        let inbox = ApprovalInbox(root: dataRoot)
        let rec: ApprovalRecord
        do {
            rec = try await inbox.get(approvalID)
        } catch {
            nativeLog("[approvals] continuation record read failed: \(error)")
            return false
        }
        guard rec.status == "resolved", !rec.takenBack,
              let decision = rec.decision,
              let replay = Self.chatToolApprovalReplay(from: rec),
              let safeSessionID = NativeAgentChatSessionID.normalizedPathComponent(replay.sessionId)
        else { return true }
        let executedAction: JSONValue
        if let saved = rec.executedAction { executedAction = saved }
        else if decision != "approved" {
            executedAction = .object(["status": .string(decision == "denied" ? "refused" : "cancelled")])
        } else { return true }
        if ApprovalInbox.continuationOutcomeIsUnknown(rec)
            || rec.chatContinuation?.objectValue?["settlement"] == .string("host_reply") { return true }
        if replay.surface == "connector_action",
           safeSessionID.hasPrefix("ephemeral:connector_action:") { return true }
        let continueConversation = ApprovalInbox.continuationIsPending(rec)
        let resultClass = rec.executedAction == nil ? ToolResult(executedAction).outcome : rec.executionResultClass
        func projectedStatus(_ key: String) -> String? {
            guard let status = executedAction.objectValue?[key]?.stringValue else { return nil }
            if resultClass == .unknown,
               ChatToolOutcome.successStatuses.contains(status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) { return nil }
            return status
        }
        let ok = resultClass.receipt.ok
        let resultPreview = (executedAction.objectValue?["resultPreview"]?.stringValue
            ?? executedAction.objectValue?["error"]?.stringValue).map(TurnTraceRedactor.redactText)
        let outcomeDescription = resultClass.receipt.label
        let prose = rec.decisionWords
        var envelope: [String: JSONValue] = ["detail": .string(prose)]
        envelope["card"] = .string(TurnTraceRedactor.redactText(rec.title) + " (" + rec.id + ")")
        if let decider = rec.decider { envelope["decided_by"] = .string(decider) }
        if let approvedBy = rec.approvedBy { envelope["approved_by"] = .string(approvedBy) }
        if case .object(let execution) = executedAction,
           let notRun = execution["not_run_status"] {
            envelope["not_run_status"] = notRun
        }
        let failureDetail = JSONValue.string(resultPreview ?? outcomeDescription)
        envelope.merge(resultClass.receiptFields(recordedStatus: projectedStatus("status"), failureDetail: failureDetail)) { _, value in value }
        let summary = (try? JSONValue.object(envelope).serialize(pretty: false)) ?? prose
        let payload: [String: JSONValue] = if case .object(let fields) = rec.payload { fields } else { [:] }
        let carried = PeerDataTaint.steerOrUnrecorded(in: payload["peer"])
        let abandonedClaim = ApprovalInbox.continuationClaimIsOpen(rec)
        @Sendable func retainUncertainHandoff(_ reason: String) async throws {
            _ = try await inbox.annotateChatContinuation(approvalID, done: true, settlement: ApprovalInbox.unknownContinuationOutcome,
                                                         reason: TurnSecretRedactor.redactText(reason))
        }
        let fileAccess: String? = if case .string(let mode)? = payload["fileAccess"] { mode } else { nil }
        do {
            try await inbox.writeChatReceipt(
                approvalID: rec.id, sessionID: safeSessionID, toolName: replay.toolName,
                surface: replay.surface, summary: summary, resultClass: resultClass.rawValue,
                resultStatus: projectedStatus("resultStatus"), ok: ok, resultPreview: resultPreview,
                returnedID: executedAction.objectValue?["returned_id"]?.stringValue,
                effects: executedAction.objectValue?["effects"]?.stringValue,
                undoSteps: executedAction.objectValue?["undoSteps"], recoveredAt: continueConversation ? nil : (rec.resolvedAt ?? rec.createdAt))
            if abandonedClaim {
                try await retainUncertainHandoff("The app closed while the continuation held its claim.")
                return true
            }
            let continuationCeiling = try? replay.fileAccessCeiling.get()
            let resume = try await DurableFiles.withFileLock(DeskStore(dataRoot: dataRoot).opsPath) {
                () -> (text: String, sources: [String], handoff: [MyQueue.Entry])? in
                if continueConversation, !(try await inbox.annotateChatContinuation(rec.id, done: false)) { return nil }
                return await AgentScreen.resume(card: rec.id, decision: decision, completed: resultClass == .succeeded,
                                               handOff: continueConversation, fileAccessCeiling: continuationCeiling, dataRoot: dataRoot)
            }
            if continueConversation, let resume {
                let answered = rec.decision == "approved" && rec.scope == "task"
                    ? carried.sources.filter { !PeerDataTaint.ownerTrusts(dataRoot, $0) } : []
                let steer = PeerDataTaint(dataRoot: dataRoot, restoring: carried.sources + carried.elevated + resume.sources,
                                          elevated: carried.elevated + answered,
                                          grants: PeerDataTaint.grants(in: payload["peer"]).merging(answered.map { ($0, rec.id) }) { first, _ in first })
                do {
                    let turn = TurnRequest(message: "", sessionID: safeSessionID, surface: replay.surface,
                        envelope: replay.envelope, verifiedSessionID: .some(safeSessionID)).turn(dataRoot: dataRoot)
                        .with(\.peerSteering, steer).with(\.fileAccess, fileAccess)
                        .with(\.fileAccessCeiling, try replay.fileAccessCeiling.get())
                    try await continueChatToolApproval(dataRoot: dataRoot, sessionID: safeSessionID, turn: turn, prompt: """
                            The approval for \(replay.toolName) was decided. This is its receipt, not a new user request:
                            \(summary)\(resume.text.isEmpty ? "" : "\n" + resume.text)
                            Verify the outcome as needed, then briefly tell the user what happened, including any failure or uncertainty. \
                            Do not repeat the approved action or ask to approve this card again.
                            """)
                    await MyQueue.acknowledgeCardHandoff(resume.handoff, dataRoot: dataRoot)
                } catch {
                    let unfinished = error as? TurnContinuationRuntime.CardFollowUpUnfinished
                    guard unfinished != nil || (error is CancellationError && Task.isCancelled) else {
                        try await inbox.releaseUnadmittedChatContinuation(rec.id, reason: TurnSecretRedactor.redactText(error.localizedDescription))
                        await effects.chatTurnCompleted(sessionID: replay.sessionId)
                        return false
                    }
                    if unfinished?.stopped == true, resume.handoff.isEmpty {
                        _ = try await settle { try await inbox.annotateChatContinuation(approvalID, done: true, settlement: "stopped") }
                    } else { try await settle { try await retainUncertainHandoff(error.localizedDescription) } }
                    await effects.chatTurnCompleted(sessionID: replay.sessionId)
                    return true
                }
                _ = try await inbox.annotateChatContinuation(rec.id, done: true, settlement: "completed")
                _ = await AgentScreen.resume(card: rec.id, decision: decision, completed: resultClass == .succeeded,
                    handOff: false, excluding: resume.handoff, dataRoot: dataRoot)
            }
        } catch {
            nativeLog("[approvals] outcome receipt or continuation failed for \(rec.id): \(error)")
            return false
        }
        await effects.chatTurnCompleted(sessionID: replay.sessionId)
        return true
    }
    public func continueChatToolApproval(dataRoot: URL, sessionID: String, turn: Turn, prompt: String) async throws {
        let fileAccess = turn.fileAccess ?? "auto"
        try await effects.continueChatToolApproval(
            dataRoot: dataRoot, sessionID: sessionID, turn: turn, prompt: prompt, fileAccess: fileAccess)
    }
    static func toolApprovalExecutionReceipt(
        toolName: String,
        surface: String,
        result: JSONValue,
        turn: Turn,
        operation: String
    ) -> (action: JSONValue, preview: String) {
        var receipt = result
        if toolName == "trash_file" {
            let undo = UndoEndings.remember(&receipt, action: "files.trash", session: turn.verifiedSessionID, root: turn.dataRoot, turn: turn)
            if var fields = receipt.objectValue {
                fields["undo"] = undo
                receipt = .object(fields)
            }
        }
        let redactedResult = MacInjectionResultRedaction.redacted(tool: toolName, result: receipt, turn: turn)
        let returnedID = ChatTranscriptEvidenceRendering.returnedIdentifier(redactedResult)
            .map(TurnTraceRedactor.redactText)
        let resultEffects = ChatTranscriptEvidenceRendering.receiptField("effects", in: redactedResult).map {
            String(ChatTranscriptEvidenceRendering.receiptValue(TurnTraceRedactor.redactValue($0)).prefix(512))
        }
        let preview = Self.approvalResultPreview(redactedResult)
        let reply = ToolResult(result)
        let resultClass = reply.outcome
        var action: [String: JSONValue] = [
            "op": .string(operation),
            "tool": .string(toolName),
            "surface": .string(surface),
            "status": .string(result.objectValue?["status"]?.stringValue ?? resultClass.receipt.status),
            "resultClass": .string(resultClass.rawValue),
            "resultPreview": .string(preview),
        ]
        if let session = turn.verifiedSessionID, let id = receipt.objectValue?["undo"]?.objectValue?["args"]?.objectValue?["receipt"]?.stringValue {
            do { try UndoEndings.attach([id], to: &action, session: session, root: turn.dataRoot, turn: turn) }
            catch { action["undo_unavailable"] = .string("I couldn't save the receipt for that change.") }
        }
        if let said = ChatToolOutcome.explanation(redactedResult) { action["detail"] = .string(said) }
        if let recorded = result.objectValue?["status"]?.stringValue { action["resultStatus"] = .string(recorded) }
        if let returnedID { action["returned_id"] = .string(returnedID) }
        if let resultEffects { action["effects"] = .string(resultEffects) }
        if toolName == "agent_connect" || toolName == "agent_message" {
            action["contactResult"] = Self.agentContactReceipt(TurnTraceRedactor.redactValue(result))
        }
        return (.object(action), preview)
    }
    public static func agentContactReceipt(_ result: JSONValue) -> JSONValue {
        guard case .object(let value) = result else { return .null }
        var display: [String: JSONValue] = [:]
        for key in ["status", "reply", "detail", "reason", "error", "connection_check", "connection_reply_received",
                    "sent", "completed", "terminal", "needs_input", "needs_authentication", "task_id",
                    "message_id", "conversation_id", "run_id", "local_request_id", "read_with"] {
            if case .string(let text)? = value[key] {
                display[key] = .string(String(text.prefix(4096)) + (text.count > 4096 ? "\nAnswer shortened." : ""))
            } else if let item = value[key] { display[key] = item }
        }
        if let probe = value["probe"] { display["probe"] = agentContactReceipt(probe) }
        if let remote = value["remote_evidence"] { display["remote_evidence"] = agentContactReceipt(remote) }
        return .object(display)
    }
    private static func approvalResultPreview(_ value: JSONValue, limit: Int = 1400) -> String {
        let redacted = TurnTraceRedactor.redactValue(value)
        let raw = (try? redacted.serialize(pretty: false)) ?? String(describing: redacted)
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "..."
    }
}

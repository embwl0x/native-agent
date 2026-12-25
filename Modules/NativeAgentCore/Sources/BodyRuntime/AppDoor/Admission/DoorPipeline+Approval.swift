import SenseCore
import MacNerves
import MindCore
import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `DoorPipeline+Approval.swift` | Call settlement, approval filing and replay resolution |

extension DoorPipeline {
    private func holdsAuthoredCall(turn: Turn, work: ChatTurnWork) -> Bool {
        turn.partID != nil && work.authoredCall != nil && !work.handsBack
    }

    func dispatchHeld(tool: String, input: [String: JSONValue], surface: String, turn: Turn,
                              invocation: ChatToolInvocation) async throws -> JSONValue {
        var work = self.policy.work.with(\.toolInvocation, invocation)
        work.handsBack = work.handsBack || invocation.handsBack
        if turn.doorPreview != nil {
            return try await dispatchNormalized(tool: tool, input: input, surface: surface, turn: turn, work: work)
        }
        if let wait = invocation[HostInteractionWait.self] {
            work.waitForInteraction = { need, tool, input in await wait(need, tool, input, turn) }
        }
        guard holdsAuthoredCall(turn: turn, work: work) else {
            let result = try await dispatchNormalized(tool: tool, input: input, surface: surface, turn: turn, work: work)
            guard input["preview"] != .bool(true), let need = InlineInteractionNeed.interaction(in: result),
                  let session = policy.verifiedSessionId else { return result }
            var held = input
            if tool == "move_file", let putBack = turn[TrashReturn.self] { held["__undo_receipt"] = .string(putBack.receipt) }
            let arguments = try JSONValue.object(held).serialize(pretty: false)
            let blocked = ToolNameAliases.ranTool(tool, input: input) != InlineInteractionWire.toolName
            let filed = try await TurnRunner.fileInlineInteraction(
                need, sessionID: session, toolName: blocked ? tool : nil,
                toolArgumentsJSON: blocked && TurnRunner.redactedPersistedToolInput(tool: tool, json: arguments,
                    turn: turn) == arguments
                    ? arguments : nil,
                requestingTool: tool, origin: TurnEnvelope.current(turn: turn, surface: surface), dataRoot: securityCenter.dataRoot,turn: turn)
            let retained = filed.card
            if blocked, PermissionLaw.personDecided(tool: tool, input: input, turn: turn) {
                PersonParkedCalls.park(retained.id, dataRoot: securityCenter.dataRoot, tool: tool, input: input)
            }
            if filed.changed { InlineInteractionDelivery.notify(sessionID: session, dataRoot: securityCenter.dataRoot) }
            guard case .object(var fields) = result,
                  let encoded = InlineInteractionNeed.encode(retained) else {
                throw ToolFailureError("The retained card could not be returned.", effects: .none, code: "card_encoding_failed")
            }
            fields[InlineInteractionWire.needsKey] = encoded
            fields["card_id"] = .string(retained.id)
            return .object(fields)
        }
        let id = UUID()
        let events = await ApprovalLifecycleBus.shared.events(forHostCall: id,
            context: .init(turn: turn,
                effectOptions: .init(admissionOnly: work.admissionOnly),
                effectExecutor: work.authoredCall.map { .init(tool: $0.tool, perform: $0.perform) }))
        let settlement = SettlementTicket("held host call")
        let outcome: Result<JSONValue, Error>
        do {
            var result = try await dispatchNormalized(tool: tool, input: input, surface: surface, turn: turn.with(\.hostCallID, id), work: work)
            let reply = ToolResult(result)
            if let approval = (ChatTranscriptEvidenceRendering.receiptField("approvalId", in: result))?.scalarText.flatMap({ $0.trimmingCharacters(in:
                .whitespacesAndNewlines).isEmpty ? nil : $0 })
                ?? (ChatTranscriptEvidenceRendering.receiptField("approval_id", in: result))?.scalarText.flatMap({ $0.trimmingCharacters(in:
                    .whitespacesAndNewlines).isEmpty ? nil : $0 }),
               ChatToolOutcome.isWaitingOnPerson(reply.payload, verdict: reply.outcome) {
                var event = try await work.deadlines.withHumanWait {
                    for await event in events where event.record.id == approval { return event }
                    throw CancellationError()
                }
                if event.phase != .executed, event.record.decision == "approved" {
                    for await settled in events where settled.phase == .executed && settled.record.id == approval {
                        event = settled
                        break
                    }
                }
                try Task.checkCancellation()
                result = event.record.decision == "approved" ? event.result
                    ?? .object(["status": .string("unknown"), "reason": .string("card_outcome_unavailable"),
                        "effects": .string("unknown"), "approval_id": .string(approval),
                        "detail": .string("Approved card \(approval) returned no outcome; approval alone does not prove the action completed."),
                        "remedy": Repair.reconcile(
                            instruction: "Read this exact card's retained execution record, then inspect the affected state before repeating the action.",
                            nextCall: .object(["tool": .string("app"), "input": .object([
                                "action": .string("files.read"), "args": .object(["path": .string(securityCenter.dataRoot
                                    .appendingPathComponent("workflows/approvals/requests.json").path)])])]))])
                    : .object(["status": .string("failed"), "reason": .string("declined"),
                        "detail": .string("""
                            workflows/approvals/requests.json card \(approval): status=\(event.record.status), \
                            decision=\(event.record.decision ?? "unanswered"). Nothing ran; the part is no longer waiting.
                            """), "effects": .string("none")])
            }
            if let need = InlineInteractionNeed.interaction(in: result) {
                guard let wait = work.waitForInteraction else {
                    throw ToolFailureError("Card \(need.id) cannot resume because the originating conversation is not bound to this call.",
                        effects: .unknown, owner: "originating conversation",
                        nextCall: (try? TurnEngine.dispatchReceiptCall(turn: turn).serialize(pretty: false)),
                        code: "card_conversation_unavailable",
                        instruction: """
                            Read this turn's receipts to locate the conversation for this card, then resolve the existing card there. Check its \
                            outcome before requesting the action again.
                            """, recovery: .reconcile)
                }
                result = await wait(need, tool, input)
            }
            outcome = .success(result)
        } catch {
            outcome = .failure(error)
        }
        await settlement.settle { [dataRoot = securityCenter.dataRoot] in
            let inbox = ApprovalInbox(root: dataRoot)
            for cardID in await ApprovalLifecycleBus.shared.finish(id) {
                do { try await inbox.resolve(cardID, decision: .canceled, decidedBy: "host call ended") }
                catch ApprovalInboxError.alreadyResolved { continue }
                catch {
                    nativeLog("Host call %@ ended; card %@ still waits for the user because it could not be cancelled: %@", id.uuidString, cardID,
                              error.localizedDescription)
                }
            }
        }
        return try outcome.get()
    }

    func requestApproval(_ judged: inout JudgedCall, gateReason: String) async throws -> JSONValue? {
        let tool = judged.tool, input = judged.input, surface = judged.surface, turn = judged.turn, work = judged.work,
            envelope = judged.envelope, namedConnect = judged.namedConnect, securityAsked = judged.securityAsked,
            peerWorded = judged.peerWorded, groupedArgumentRefusal = judged.groupedArgumentRefusal
        let root = dataRoot
        if let refusal = try await MacAppActGate.requestRefusal(tool: tool, input: input, dataRoot: root,
            turn: turn, context: work.invocation.macContext(dataRoot: root)) {
            return ChatToolOutcome.refusedBeforeRunning(owner: .object(refusal.fields))
        }
        if let gate = try ToolDispatcher.integrationGate(tool: tool, input: input, turn: turn) {
            let root = dataRoot
            let store = root == defaultDataRoot() ? MacIntegrationPermissionStore.shared : MacIntegrationPermissionStore(dataRoot: root)
            if let refusal = try await ToolDispatcher.switchRefusal(integration: gate.integration, mode: gate.mode, store: store) {
                return ChatToolOutcome.refusedBeforeRunning(owner: refusal)
            }
        }
        if work.handsBack, !work.admissionOnly {
            return groupedArgumentRefusal ?? SkillRunContext.handBack(ApprovalActionText.reason(gateReason, tool: tool, input: input))
        }
        var reason = ApprovalActionText.reason(gateReason, tool: tool, input: input)
        if !peerWorded, let cause = envelope.autonomyReason, !reason.contains(cause) { reason += " " + cause }
        if tool.hasPrefix("fetch."), case .string(let raw)? = input["url"], let url = URL(string: raw) {
            let method = input["method"]?.scalarText.flatMap({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 })?.uppercased()
                ?? "GET"
            reason = "\(method) \(url.host ?? "")\(url.path) through \(tool). \(reason)"
        } else if let disclosed = try await work.invocation[ActionDescriptor.Bound.self]?.approvalReason?(dataRoot, endpoint.includeAppOwnedTools) {
            reason = disclosed + " " + reason
        }
        let ownsACPConnectCard: Bool
        if namedConnect, case .string(let name)? = input["name"] {
            ownsACPConnectCard = AgentHostDirectory.row(named: name)?.acp != nil
        } else { ownsACPConnectCard = false }
        if !securityAsked, envelope.capabilities.contains(.approvalStage) || ownsACPConnectCard {
            if let groupedArgumentRefusal { return groupedArgumentRefusal }
            return try await runInner(
                admission: Self.securityEnvelope(judged.admission, decision: .allow, reason: "the call raises its own card", why: .ownCard),
                tool: tool,
                input: input,
                surface: surface,
                injectionApprovalID: nil,
             turn: turn, work: work)
        }
        if judged.theirs, let words = await personsAsk(tool: tool, input: input, turn: turn) {
            judged.wordTurn = turn.with(\.personAct, PersonAct(by: .word(quote: words), tool: tool, input: input, spent: [.call]))
            if turn.doorPreview == nil, !work.admissionOnly { judged.cardsSettled = await settleCards(decidedBy: words, tool: tool, input: input, turn: turn) }
            judged.admission = Self.securityEnvelope(envelope, decision: .allow,
                reason: "The user asked for this in their own message in this conversation: “\(words)”.",
                why: .yourWord, over: judged.objection)
            judged.theirs = false
            judged.decision = .allow
            return nil
        }
        if let groupedArgumentRefusal { return groupedArgumentRefusal }
        guard let filer = policy.approvalFiler, !work.admissionOnly || filer is any NonBlockingApprovalFiler else {
            await audit(Self.securityEnvelope(envelope, decision: .ask, reason: reason, why: judged.objection, cardUnavailable: true), turn: turn)
            return ToolNotRunStatus.approvalUnavailable.reporting(.object([
                "status": .string("refused"), "reason": .string("approval_unavailable"), "checker": .string("approval_admission"),
                "effects": .string("none"), "remedy": Repair.why(owner: "approval for this call", tap: "NativeAgent chat on Mac, phone or Telegram",
                    instruction: "Make this request in a conversation with an approval inbox; no card was filed here and policy edits cannot grant it.")]))
        }
        if turn.doorPreview != nil {
            return .object(["status": .string("preview"), "execution": .string("preview"), "effects": .string("none"),
                "would_card": .bool(true), "approver": .string("owner"), "detail": .string(reason)])
        }
        let approvalPayloadInput = MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn)
        let injectionSecrets = try MacInjectionArgRedaction.extractSecrets(tool: tool, input: input, turn: turn)
        let filed: FiledApproval
        do {
            filed = try await filer.fileApprovalRequest(toolName: tool, surface: surface,
                payload: .object(approvalPayloadInput), reason: reason, turn: filingTurn(turn))
        } catch {
            await audit(Self.securityEnvelope(envelope, decision: .ask, reason: reason, why: judged.objection, cardUnavailable: true), turn: turn)
            if error is CancellationError { throw error }
            throw error as? AutonomyGateError ?? AutonomyGateError.approvalFilingFailed(String(describing: error))
        }
        if !injectionSecrets.isEmpty {
            await MacInjectionSecretVault.shared.store(approvalID: filed.id, secrets: injectionSecrets)
        }
        switch filed {
        case .pending(let id, let location):
            await audit(Self.securityEnvelope(envelope, decision: .ask, reason: reason, why: judged.objection, card: id), turn: turn)
            var fields: [String: JSONValue] = [
                "approvalId": .string(id), "tool": .string(tool), "surface": .string(surface), "reason": .string(reason)
            ]
            fields["remedy"] = envelope.remedy
            if judged.ownerAsked || judged.theirs {
                let card = ApprovalWords.call(tool: tool, input: .object(approvalPayloadInput)).act
                fields["card"] = .string("The user's card \"\(card)\" (\(id)) is up in Mac chat and on their phone, and they decide: "
                    + "their Approve runs this exact call as theirs, their Decline leaves everything as it is; do not call it again.")
            }
            let pending = ToolNotRunStatus.approvalFiled.reporting(.object(fields), location: location)
            if StandingBotContinuity.isHelperTurn(turn: turn), !holdsAuthoredCall(turn: turn, work: work) {
                turn.execution?.keepApproval(id: id, pending)
            }
            return pending
        case .resolved(let id, let decision):
            guard filer is DeskClickApprovalFiler else { throw AutonomyGateError.notRun(.approvalResolutionFailed) }
            return try await ApprovalExecution.runDeskClickApproval(id, tool: tool, surface: surface, turn: turn, dataRoot: root) { [judged] in
                try await runResolvedApproval(judged, id: id, decision: decision)
            }
        }
    }

    private func runResolvedApproval(_ judged: JudgedCall, id: String, decision: ApprovalDecision) async throws -> JSONValue {
        let tool = judged.tool, input = judged.input, surface = judged.surface, turn = judged.turn, work = judged.work
        guard decision == .approved else {
            let status: ToolNotRunStatus = decision == .denied ? .personDenied : .approvalCanceled
            let reason = decision == .denied ? "approval denied" : "approval canceled"
            await audit(Self.securityEnvelope(judged.envelope, decision: .block, reason: reason,
                why: decision == .denied ? .declined : .unanswered, card: id), turn: turn)
            return status.reporting(.object([
                "status": .string("refused"), "reason": .string(reason), "gate_reason": .string(reason),
                "checker": .string("approval_admission"), "effects": .string("none"), "approvalId": .string(id),
                "remedy": Repair.terminal(instruction: "Respect the reported approval outcome. Inspect the retained card before another request; "
                    + "do not repeat prior effects to answer an unresolved outcome.")
            ]))
        }
        try Task.checkCancellation()
        if MacInjectionToolNames.isInjectionTool(tool) {
            let verdict = try await injectionApprovalVerifier.verifyInjectionApproval(
                approvalID: id, tool: tool, surface: surface, input: input, turn: turn)
            guard verdict == .verified else {
                let reason = "injection_approval_unverified: \(verdict.rawValue) (\(tool) resolved approval \(id))"
                await audit(Self.securityEnvelope(judged.envelope, decision: .block, reason: reason, why: .unproven, card: id), turn: turn)
                throw AutonomyGateError.toolDenied(reason: reason)
            }
        }
        let current = await securityCenter.evaluateTool(tool: tool,
            input: MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn),
            origin: .currentTurn(turn: turn.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID), surface: surface),
            enforceAutonomy: false, turn: turn)
        work.invocation[ChatToolDispatchTracer.CheckedRisk.self]?(turn.act, tool, current)
        if current.decision == .block {
            await audit(current, turn: turn)
            throw AutonomyGateError.toolDenied(reason: current.primaryReason, remedy: current.remedy)
        }
        turn.cardCause?.approved(by: id)
        return try await runInner(
            admission: Self.securityEnvelope(current, decision: .allow, reason: "The user approved this call.",
                why: .yourCard, over: judged.objection, card: id),
            tool: tool, input: input, surface: surface, injectionApprovalID: id, userApprovedHost: judged.namedConnect,
            turn: turn.with(\.personAct, PersonAct(by: .card(id: id), tool: tool, input: input, spent: [.call])),
            work: work)
    }

    private func filingTurn(_ turn: Turn) -> Turn {
        turn.with(\.fileAccess, policy.fileAccess).with(\.verifiedSessionID, turn.verifiedSessionID ?? policy.verifiedSessionId)
    }
}

import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
import MacNerves
// Blueprint: | `TurnEngine+DispatchRound.swift` | Collect whole results for attention and helpers; the model reads its receipt, or the whole one with a handle when even that passes the inline limit |

extension TurnEngine {
    struct PreparedToolCall: Sendable {
        private(set) var invocationID = UUID().uuidString
        let pairedId: String
        let requestedName: String
        let internalName: String
        let dispatchInput: [String: JSONValue]
        let ranCall: (tool: String, input: [String: JSONValue])
        var held: String? = nil
    }

    func dispatchIterationCalls(
        stem: TurnStem,
        providerCalls: [ParsedToolCall], invocationIDs: [String], holds: [String?],
        pairedIds: [String],
        providerTools: ProviderToolNameMap,
        priorDispatches: [TurnEngineResult.ToolDispatchRecord],
        modelId: String,
        surface: String,
        sessionId: String?,
        arrivalSessionId: String?,
        personaID: String? = nil,
        fluidContextTurn: ContextPreparedTurn? = nil,
        tools: any ToolDispatchClient,
        progress: ToolProgress?,
        cancelFlagPath: URL? = nil,
        turn: Turn, work: ChatTurnWork
    ) async throws -> (blocks: [LLMContentBlock], records: [TurnEngineResult.ToolDispatchRecord], expected: Set<String>) {
        let turnNotice = turn.notices
        let turn = turn.with(\.runtime, .init(model: modelId, surface: surface, personaID: personaID, providerID: turn.admission?.provider))
            .with(\.cancelFlagPath, cancelFlagPath)
            .with(\.notices, { kind, text in
                if kind == TurnSettle.dispatchWriteFailedNotice, let turnNotice {
                    await turnNotice(kind, text)
                } else {
                    await progress?(.notice(kind: kind, text: text))
                }
            })
        let work = work.with(\.preparedContext, fluidContextTurn)
        let planned = prepareIterationCalls(
            providerCalls: providerCalls, invocationIDs: invocationIDs, holds: holds,
            pairedIds: pairedIds, providerTools: providerTools, sessionId: sessionId, turn: turn, previous: priorDispatches.last
        )
        let claimed = claimIterationApprovals(planned, priorDispatches: priorDispatches, turn: turn)
        let prepared = planned.filter { $0.refusal == nil && claimed[$0.call.pairedId] == nil }.map(\.call)
        let expected = Set(prepared.map(\.invocationID))
        stem.part.planReceipts(invocationIDs, expected: expected)
        try await capture(stem, starting: expected)
        let slots = await dispatchUnclaimedIterationCalls(
            prepared, priorDispatches: priorDispatches, arrivalSessionId: arrivalSessionId, surface: surface,
            tools: tools, progress: progress, cancelFlagPath: cancelFlagPath, turn: turn, work: work
        )
        let results = await collectIterationResults(
            planned, claimed: claimed, slots: slots, providerTools: providerTools, priorDispatches: priorDispatches,
            tools: tools, surface: surface, cancelFlagPath: cancelFlagPath, turn: turn, work: work
        )
        return (results.blocks, results.records, expected)
    }

    private typealias PlannedToolCall = (call: PreparedToolCall, refusal: JSONValue?)

    private func prepareIterationCalls(
        providerCalls: [ParsedToolCall], invocationIDs: [String], holds: [String?], pairedIds: [String], providerTools: ProviderToolNameMap,
        sessionId: String?, turn: Turn, previous: TurnEngineResult.ToolDispatchRecord?
    ) -> [PlannedToolCall] {
        return providerCalls
            .enumerated().compactMap { i, call in
                guard !ToolCallParser.isIgnorableToolName(call.name) else { return nil }
                var requestedName = providerTools.internalName(forProviderName: call.name)
                var internalName = CanonicalToolNameDispatcher.canonical(requestedName)
                var callInput = call.input
                var undeclared = call.undeclaredKeys
                if providerTools.providerName(forInternalName: internalName) == nil, providerTools.providerName(forInternalName: "app") != nil {
                    let id = requestedName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let args = callInput.filter { !$0.key.hasPrefix("__") }
                    var folded = ToolNameAliases.appCall(internalName, input: callInput)
                    if folded == nil, (try? AppActionBinding.binding(id, turn: turn)) != nil {
                        folded = args.isEmpty ? ["action": .string(id)] : ["action": .string(id), "args": .object(args)]
                    }
                    if let folded {
                        requestedName = "app"
                        internalName = "app"
                        callInput = folded
                        undeclared = []
                    }
                }
                if i == 0, internalName == "app", previous?.name == "app", let previous, turn.personAct == nil,
                   let correction = DoorCorrection(previous.input, result: previous.result, turn: turn) {
                    callInput = correction.answering(callInput)
                }
                let input = ChatToolSessionInjection.apply(toolName: internalName, input: callInput, sessionId: sessionId)
                let prepared = PreparedToolCall(
                    invocationID: invocationIDs[i],
                    pairedId: i < pairedIds.count ? pairedIds[i] : call.id,
                    requestedName: requestedName,
                    internalName: internalName,
                    dispatchInput: input,
                    ranCall: ToolNameAliases.ranCall(internalName, input: input),
                    held: holds[i]
                )
                let refusal = prepared.held == nil
                    ? call.declarationFailure ?? Self.modelCallRefusal(name: internalName, input: callInput,
                        undeclaredKeys: undeclared, providerTools: providerTools) : nil
                return (prepared, refusal)
            }
    }

    private func claimIterationApprovals(
        _ planned: [PlannedToolCall], priorDispatches: [TurnEngineResult.ToolDispatchRecord], turn: Turn
    ) -> [String: JSONValue] {
        var approvalRecords: Result<[ApprovalRecord], Error>?
        func cardClaim(on call: PreparedToolCall) -> JSONValue? {
            guard let held = priorDispatches.last(where: {
                $0.ranCall.tool == call.ranCall.tool && $0.ranCall.input == call.ranCall.input
                    && !PersistedToolReceipt.isNerveRefusal($0.result)
            }), ChatToolOutcome.isWaitingApproval(held.result), case .string(let card)? = ChatTranscriptEvidenceRendering.receiptField("approvalId",
                in: held.result)
                ?? ChatTranscriptEvidenceRendering.receiptField("approval_id", in: held.result) else { return nil }
            let path = (remPinsDataRoot ?? defaultDataRoot()).appendingPathComponent("workflows/approvals/requests.json")
            let record: ApprovalRecord
            do {
                let records = approvalRecords ?? Result {
                    try ApprovalInbox(root: remPinsDataRoot ?? defaultDataRoot()).recordsUnlocked()
                }
                approvalRecords = records
                guard let found = try records.get().first(where: { $0.id == card }) else {
                    return .object(["status": .string("unknown"), "effects": .string("unknown"), "card": .string(card),
                        "not_run_status": .string("claimed_by_card"), "reason": .string("claimed_card_missing"),
                        "detail": .string("""
                            The loaded approval queue has no card \(card) for this exact call. This proposal did not run again; the earlier outcome \
                            is unknown.
                            """),
                        "remedy": Repair.reconcile(instruction: """
                            Read the prior dispatch receipts and inspect the affected state before proposing new work; a missing card does not prove \
                            the earlier action did not run.
                            """,
                            nextCall: Self.dispatchReceiptCall(turn: turn))])
                }
                record = found
            } catch {
                return .object(["status": .string("unknown"), "effects": .string("unknown"), "card": .string(card),
                    "not_run_status": .string("claimed_by_card"),
                    "reason": .string("claimed_card_unreadable"),
                    "detail": .string("""
                        Card \(card) for this exact call could not be read: \(error.localizedDescription). This proposal did not run again; the \
                        earlier outcome is unknown.
                        """),
                    "remedy": Repair.reconcile(instruction: "Read the approval store for this card before relying on its decision or repeating the action.",
                        nextCall: .object(["tool": .string("app"), "input": .object([
                            "action": .string("files.read"), "args": .object(["path": .string(path.path)])])]))])
            }
            guard record.status != "pending" else {
                guard case .object(var waiting) = held.result else { return held.result }
                waiting["claimed_by_card"] = .string(card)
                waiting["detail"] = .string("This exact call already waits on card \(card); answering the card runs it once. It was not run again.")
                return .object(waiting)
            }
            let approved = record.decision == "approved"
            return .object(["status": .string(record.executionIsStopped ? "stopped" : approved ? record.executionResultClass.rawValue : "skipped"),
                "effects": .string(approved ? "unknown" : "none"), "card": .string(card),
                "decision": .string(record.decision ?? record.status), "receipt": record.executedAction ?? .null,
                "not_run_status": .string("claimed_by_card"),
                "reason": .string(record.executionIsStopped ? DataRootLife.stoppedReason : approved && record.executedAction == nil
                    ? "card_outcome_unavailable" : "card_already_decided"),
                "detail": .string("""
                    This exact call was already decided on card \(card) (\(record.decision ?? record.status)); its receipt is the card's, and it was \
                    not run again.
                    """),
                "remedy": approved && record.executedAction == nil
                    ? Repair.reconcile(
                        instruction: "Read this card's execution record, then inspect the affected state before repeating an action whose outcome is missing.",
                        nextCall: .object(["tool": .string("app"), "input": .object([
                            "action": .string("files.read"), "args": .object(["path": .string(path.path)])])]))
                    : Repair.terminal(instruction: "Use the retained card decision and receipt; this proposal did not run again.")])
        }
        var answered: Set<String> = []
        let claimed: [String: JSONValue] = planned.reduce(into: [:]) { claims, entry in
            guard entry.refusal == nil, entry.call.held == nil, let receipt = cardClaim(on: entry.call) else { return }
            if case .object(let fields) = receipt, fields["decision"] != nil, case .string(let card)? = fields["card"] {
                guard answered.insert(card).inserted else { return }
            }
            claims[entry.call.pairedId] = receipt
        }
        return claimed
    }

    private func dispatchUnclaimedIterationCalls(
        _ prepared: [PreparedToolCall], priorDispatches: [TurnEngineResult.ToolDispatchRecord],
        arrivalSessionId: String?,
        surface: String, tools: any ToolDispatchClient, progress: ToolProgress?, cancelFlagPath: URL?,
        turn: Turn, work: ChatTurnWork
    ) async -> [DispatchedSlot] {
        await Self.runIterationDispatchGroups(
            prepared: prepared,
            priorDispatches: priorDispatches,
            sessionId: arrivalSessionId,
            surface: surface,
            tools: tools,
            cancelFlagPath: cancelFlagPath,
            onToolUse: { p in
                await progress?(.toolUse(id: p.invocationID, name: p.internalName,
                    input: .object(MacInjectionArgRedaction.redacted(tool: p.internalName, input: p.dispatchInput, turn: turn))),
                    invocationID: p.invocationID)
            },
            onOutcome: { [root = remPinsDataRoot ?? defaultDataRoot()] p, result, publishedStart in
                await turn.replyChoices?.show(madeBy: p.ranCall.tool, p.ranCall.input, result, dataRoot: root, turn: turn)
                let reply = ToolResult(result)
                let receipt = ToolReceipt(turn: turn.with(\.invocationID, p.invocationID),
                    checkpoint: work.checkpoint, invocationID: p.invocationID,
                    toolName: p.internalName, input: ChatSecretRedactor.redactValue(.object(p.dispatchInput)),
                    ranCall: p.ranCall, output: ChatSecretRedactor.redactValue(result),
                    ok: ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome), cognitiveOutput: reply.payload)
                let event: TurnStreamEvent
                if surface == "chat", !publishedStart,
                   let disposition = MacChatTurnActivityBoundary.unstartedDisposition(reply) {
                    event = .unstartedStep(id: p.pairedId, name: Self.spokenName(p), disposition: disposition)
                } else {
                    event = .toolResult(id: p.invocationID, name: p.internalName, output: result)
                }
                await progress?(event, receipt: receipt,
                    invocationID: p.invocationID)
            },
            turn: turn, work: work)
    }

    private func collectIterationResults(
        _ planned: [PlannedToolCall], claimed: [String: JSONValue], slots: [DispatchedSlot],
        providerTools: ProviderToolNameMap, priorDispatches: [TurnEngineResult.ToolDispatchRecord],
        tools: any ToolDispatchClient, surface: String, cancelFlagPath: URL?, turn: Turn, work: ChatTurnWork
    ) async -> (blocks: [LLMContentBlock], records: [TurnEngineResult.ToolDispatchRecord]) {
        var pending: [JSONValue] = []
        let lastPending = slots.last { LocalToolImage.pending($0.result) != nil }?.prepared.pairedId
        var slotIterator = slots.makeIterator()
        let appDoor = providerTools.providerName(forInternalName: "app") != nil
        var blocks: [LLMContentBlock] = []
        var records = priorDispatches
        var images: [LLMContentBlock] = []
        blocks.reserveCapacity(planned.count)
        records.reserveCapacity(priorDispatches.count + planned.count)
        for entry in planned {
            var prepared = entry.call
            let result: JSONValue, isError: Bool
            if let refusal = entry.refusal {
                let traced = await ChatToolDispatchTracer.traceUndispatched(turn: turn, tool: entry.call.internalName,
                    input: entry.call.dispatchInput, surface: surface, result: refusal, dataRoot: remPinsDataRoot ?? defaultDataRoot())
                let followed = await Self.followingRead(entry.call, result: traced, isError: true, priorDispatches: records,
                    tools: tools, surface: surface, cancelFlagPath: cancelFlagPath, turn: turn, work: work)
                result = followed.0
                isError = followed.1
            } else if let receipt = claimed[entry.call.pairedId] {
                let reply = ToolResult(receipt)
                let followed = await Self.followingRead(entry.call, result: reply.payload, isError: reply.carriesFailureEvidence,
                    priorDispatches: records, tools: tools, surface: surface, cancelFlagPath: cancelFlagPath, turn: turn, work: work)
                result = followed.0
                isError = followed.1
            } else {
                guard let slot = slotIterator.next() else { continue }
                images.append(contentsOf: slot.images)
                prepared = slot.prepared
                if prepared.pairedId == lastPending, !pending.isEmpty {
                    var fields = LocalToolImage.collecting(slot.result, into: &pending).objectValue ?? [:]
                    LocalToolImage.continuing(pending, in: &fields)
                    result = .object(fields)
                } else if prepared.pairedId != lastPending {
                    result = LocalToolImage.collecting(slot.result, into: &pending)
                } else { result = slot.result }
                isError = slot.isError
            }
            let out = await Self.makeSlotOutputs(prepared: prepared, result: result, isError: isError,
                priorDispatches: records, dataRoot: remPinsDataRoot,
                appDoor: appDoor, turn: turn, canAnswer: entry.call.invocationID == planned.last?.call.invocationID)
            records.append(out.record)
            blocks.append(out.block)
        }
        blocks.append(contentsOf: images)
        return (blocks, Array(records.dropFirst(priorDispatches.count)))
    }

    nonisolated static func dispatchCancelSignalled(_ cancelFlagPath: URL?) -> Bool {
        if Task.isCancelled { return true }
        if ChatCancelFlag.isRaised(cancelFlagPath) { return true }
        return false
    }

    nonisolated static func spokenName(_ prepared: PreparedToolCall) -> String {
        guard prepared.internalName == "app", case .string(let action)? = prepared.dispatchInput["action"] else {
            return prepared.internalName
        }
        return "app " + action
    }

    nonisolated static func cancelledToolResult(_ name: String) -> JSONValue {
        let message = "tool '\(name)' was not run: the turn was stopped."
        return .object([
            "status": .string("cancelled"),
            "execution": .string("not_run"),
            "error": .string(message),
            "reason": .string("cancelled_before_start"),
            "effects": .string("none"),
            "remedy": Repair.terminal(instruction: "Stop cancelled this call before it started. Leave it stopped unless the user requests new work."),
        ])
    }

    nonisolated static func interruptedToolResult(_ name: String, turn: Turn, committedID: String? = nil,
        abandonedCall: PreparedToolCall? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "status": .string("cancelled"), "execution": .string("attempted"),
            "reason": .string("interrupted_after_start"),
        ]
        if let abandonedCall {
            fields["invocationID"] = .string(abandonedCall.invocationID)
            fields["callID"] = .string(abandonedCall.pairedId)
        }
        if let committedID {
            fields["effects"] = .string("occurred")
            fields["id"] = .string(committedID)
            fields["detail"] = .string("\(name) committed.")
            return .object(fields)
        }
        let message = "tool '\(name)' was stopped: the turn was stopped after "
            + "the call had already started, so whether it took effect is unknown. "
            + "Check before repeating it."
        fields["error"] = .string(message)
        fields["effects"] = .string("unknown")
        fields["remedy"] = Repair.reconcile(
            instruction: abandonedCall == nil
                ? "Read this turn's dispatch receipts, then inspect the affected state for any unconfirmed effect before repeating the action."
                : "Read the saved result for this invocation if it has arrived, then inspect the affected state before repeating the action.",
            nextCall: abandonedCall == nil ? dispatchReceiptCall(turn: turn) : settledDispatchRead(turn: turn))
        return .object(fields)
    }

    nonisolated static func dispatchReceiptCall(turn: Turn) -> JSONValue {
        .object(["tool": .string("app"), "input": .object([
            "action": .string("trace.receipts"), "args": .object(["turn_id": .string(turn.id)])])])
    }

    nonisolated static func settledDispatchRead(turn: Turn) -> JSONValue {
        var args: [String: JSONValue] = [
            "kind": .string(TurnTraceEvent.dispatchSettledKind), "turn_id": .string(turn.id),
            "fields": .array(["invocationID", "callID", "result_recovery", "result_retention_failed"].map(JSONValue.string)),
        ]
        args["session_id"] = ChatToolSessionInjection.currentSession(turn: turn).map(JSONValue.string)
        return .object(["tool": .string("app"), "input": .object([
            "action": .string("trace.recent"), "args": .object(args)])])
    }

    nonisolated static func modelCallRefusal(
        name: String, input: [String: JSONValue], undeclaredKeys: [String] = [],
        providerTools: ProviderToolNameMap
    ) -> JSONValue? {
        if name == "app" {
            let call = Dictionary(undeclaredKeys.map { ($0, JSONValue.bool(true)) }, uniquingKeysWith: { first, _ in first })
                .merging(["action": input["action"] ?? .null]) { _, action in action }
            if let refused = AppToolExecutor.doorRetired(ToolNameAliases.retiredKeys(in: call)) { return refused }
        }
        if !undeclaredKeys.isEmpty { return undeclaredFieldsResult(name, keys: undeclaredKeys) }
        guard providerTools.providerName(forInternalName: name) != nil else {
            return notOfferedToolResult(name, input: input)
        }
        return nil
    }

    nonisolated static func notOfferedToolResult(_ name: String, input: [String: JSONValue] = [:]) -> JSONValue {
        let call = ToolNameAliases.appCall(name, input: input)
        return .object([
            "status": .string("refused"),
            "reason": .string("tool_not_offered"),
            "error": .string("tool '\(name)' is not offered in this conversation, so it was not run. "
                + ToolNameAliases.foldedToolHint(name, input: input)),
            "not_offered": .bool(true),
            "effects": .string("none"),
            "remedy": .object([
                "kind": .string(call == nil ? "none" : "correct_route"),
                "instruction": .string(call == nil
                    ? "Nothing ran, and app has no call by that name; don't retry it. Tell the user why if the work needs it."
                    : "Nothing ran. Make next_call instead."),
                "next_call": call.map { .object(["tool": .string("app"), "input": .object($0)]) } ?? .null,
            ]),
        ])
    }

    nonisolated static func undeclaredFieldsResult(_ name: String, keys: [String]) -> JSONValue {
        let app = name == "app"
        return .object([
            "error": .string("\(name) takes no \(keys.joined(separator: ", ")), so this block was not run. "
                + (app ? "An action's own arguments go inside args: put them there and send it again."
                       : "To call \(name), use only its own parameters.")),
            "status": .string("skipped"),
            "reason": .string("undeclared_call_fields"),
            "effects": .string("none"),
            "remedy": .object(["kind": .string("correct_arguments"),
                "instruction": .string(app ? "Move \(keys.joined(separator: ", ")) into args and call again."
                                           : "Find the action's accepted parameters, then remove the undeclared fields."),
                "next_call": app ? .null : .object(["tool": .string("app"), "input": .object(["find": .string(name)])])]),
        ])
    }

    struct DispatchedSlot: Sendable {
        let prepared: PreparedToolCall
        let result: JSONValue
        let isError: Bool
        let images: [LLMContentBlock]
        var record: TurnEngineResult.ToolDispatchRecord {
            .init(id: prepared.pairedId, name: prepared.internalName, input: prepared.dispatchInput, ranCall: prepared.ranCall, result: result)
        }
    }

    nonisolated static func arrivalSkipped(_ name: String, arrival: WaitingArrival) -> JSONValue {
        .object([
            "status": .string("skipped"), "execution": .string("not_run"), "effects": .string("none"),
            "reason": .string("person_arrival"),
            "detail": .string("\(name) did not start because a \(arrival.subject) is waiting. Read it before deciding on another call."),
        ])
    }

    nonisolated private static func ownerWithdrawalSkipped(_ name: String) -> JSONValue {
        .object([
            "status": .string("skipped"), "execution": .string("not_run"), "effects": .string("none"),
            "reason": .string("owner_withdrawal"),
            "detail": .string("\(name) did not start. The user withdrew unstarted work for this turn. Finish the reply without proposing more calls."),
        ])
    }

    private nonisolated static func unstarted(_ call: PreparedToolCall, sessionId: String?, surface: String,
                                             cancelFlagPath: URL?, turn: Turn) async -> (result: JSONValue, isError: Bool)? {
        let withdrawn = if surface == "chat", let sessionId {
            await ChatTurnSteering.shared.withdrawsUnstarted(in: sessionId, turn: turn)
        } else { false }
        if dispatchCancelSignalled(cancelFlagPath) { return (cancelledToolResult(spokenName(call)), true) }
        if let arrival = sessionId.flatMap(ChatTurnSteering.waitingArrival) {
            return (arrivalSkipped(spokenName(call), arrival: arrival), false)
        }
        return withdrawn ? (ownerWithdrawalSkipped(spokenName(call)), false) : nil
    }

    private nonisolated static func dispatchGroups(_ prepared: [PreparedToolCall], turn: Turn) -> [ParallelToolDispatch.ExecutionGroup] {
        guard prepared.count > 1, !StandingBotContinuity.isHelperTurn(turn: turn) else {
            return prepared.indices.map { .sequential($0) }
        }
        let changesParts = prepared.contains { call in
            if call.internalName == "app", !ParallelToolDispatch.isFind(call.dispatchInput),
               ParallelToolDispatch.singleAppAction(call.dispatchInput) == nil { return true }
            return (try? PermissionLaw.toolClass(call.ranCall.tool, input: call.ranCall.input, turn: turn)) != .read
        }
        return ParallelToolDispatch.plan(prepared.map {
            guard $0.held == nil else { return false }
            if ToolNameAliases.canonical($0.ranCall.tool) == "read_file", LocalToolImage.readMayDraw($0.ranCall.input) { return false }
            let certifiedByPart = $0.internalName == "app" || ToolNameAliases.canonical($0.ranCall.tool) == "mac_reminders_list_due_today"
            return (!certifiedByPart || !changesParts)
                && Self.connectorID($0.ranCall.tool) == nil
                && ParallelToolDispatch.isParallelSafe(internalToolName: $0.ranCall.tool, input: $0.ranCall.input, turn: turn)
        })
    }

    nonisolated static func runIterationDispatchGroups(
        prepared: [PreparedToolCall],
        priorDispatches: [TurnEngineResult.ToolDispatchRecord],
        sessionId: String?,
        surface: String,
        tools: any ToolDispatchClient,
        cancelFlagPath: URL? = nil,
        onToolUse: @escaping @Sendable (PreparedToolCall) async -> Void,
        onOutcome: @escaping @Sendable (PreparedToolCall, JSONValue, Bool) async -> Void,
        turn: Turn,
        work: ChatTurnWork) async -> [DispatchedSlot] {
        let groups = dispatchGroups(prepared, turn: turn)

        var slots: [DispatchedSlot] = []
        slots.reserveCapacity(prepared.count)
        let imageIndices = Set(prepared.indices.filter {
            LocalToolImage.pixelCapableTools.contains(ToolNameAliases.canonical(prepared[$0].ranCall.tool))
        })
        let imageRound = work.imageRound
        for group in groups {
            switch group {
            case .sequential(let idx):
                let p = prepared[idx]
                if let words = p.held {
                    let refusal = ChatToolOutcome.refusedBeforeRunning(code: "turn_nerve", detail: words)
                    let result = ChatToolOutcome.normalizedFailure(refusal, tool: p.internalName)
                    await settle {
                        await onToolUse(p)
                        await onOutcome(p, result, true)
                    }
                    slots.append(DispatchedSlot(prepared: p, result: result, isError: true, images: []))
                    continue
                }
                if let skip = await Self.unstarted(p, sessionId: sessionId, surface: surface, cancelFlagPath: cancelFlagPath, turn: turn) {
                    await onOutcome(p, skip.result, false)
                    slots.append(DispatchedSlot(prepared: p, result: skip.result, isError: skip.isError, images: []))
                    continue
                }
                await onToolUse(p)
                if let connector = Self.connectorID(p.ranCall.tool), slots.contains(where: {
                    guard let need = InlineInteractionNeed.interaction(in: $0.result) else { return false }
                    return need.kind == .connector && need.target == connector
                }) {
                    let result = ChatToolOutcome.normalizedFailure(.object([
                        "status": .string("skipped"),
                        "outcome": .string("unmet"), "effects": .string("none"),
                        "detail": .string("\(connector) is not connected. This action did not run."),
                        "fix": .string("The owner can sign in to \(connector) by requesting a setup card in chat or opening Connectors in Advanced view."),
                    ]), tool: p.ranCall.tool)
                    await onOutcome(p, result, true)
                    slots.append(DispatchedSlot(prepared: p,
                                                result: result, isError: true, images: []))
                    continue
                }
                let imageSink = imageIndices.contains(idx)
                    ? imageRound.map { LocalToolImage.Sink(round: $0, turn: turn, dataRoot: defaultDataRoot()) } : nil
                let (raw, rawError) = await Self.runResidentDispatch(
                    prepared: p, surface: surface, tools: tools, imageSink: imageSink,
                    cancelFlagPath: cancelFlagPath, turn: turn, work: work)
                let (result, isError) = await Self.followingRead(p, result: raw, isError: rawError,
                    priorDispatches: priorDispatches + slots.map(\.record), tools: tools, surface: surface,
                    cancelFlagPath: cancelFlagPath, turn: turn, work: work)
                await onOutcome(p, result, true)
                if let imageRound, p.dispatchInput["actions"] == nil, let size = try? result.receiptText().utf8.count { imageRound.include(textBytes: size) }
                let images = imageSink?.finish(success: !Task.isCancelled && !ChatToolOutcome.wasCancelled(raw)) ?? []
                slots.append(DispatchedSlot(prepared: p, result: result, isError: isError, images: images))

            case .concurrent(let indices):
                let earlier = priorDispatches + slots.map(\.record)
                var outcomes: [Int: (result: JSONValue, isError: Bool, images: [LLMContentBlock], publishedStart: Bool)] = [:]
                await withTaskGroup(
                    of: (Int, JSONValue, Bool, [LLMContentBlock]).self
                ) { taskGroup in
                    var iterator = indices.makeIterator()
                    func addNext(turn: Turn) async -> Bool {
                        while let idx = iterator.next() {
                            let p = prepared[idx]
                            if let skip = await Self.unstarted(p, sessionId: sessionId, surface: surface, cancelFlagPath: cancelFlagPath, turn: turn) {
                                outcomes[idx] = (skip.result, skip.isError, [], false)
                                continue
                            }
                            await onToolUse(p)
                            taskGroup.addTask {
                                let imageSink = imageIndices.contains(idx)
                                    ? imageRound.map { LocalToolImage.Sink(round: $0, turn: turn, dataRoot: defaultDataRoot()) } : nil
                                let (raw, rawError) = await Self.runResidentDispatch(
                                    prepared: p, surface: surface, tools: tools, imageSink: imageSink,
                                    cancelFlagPath: cancelFlagPath, turn: turn, work: work)
                                let (result, isError) = await Self.followingRead(p, result: raw, isError: rawError,
                                    priorDispatches: earlier, tools: tools, surface: surface, cancelFlagPath: cancelFlagPath, turn: turn, work: work)
                                let images = imageSink?.finish(success: !Task.isCancelled && !ChatToolOutcome.wasCancelled(raw)) ?? []
                                return (idx, result, isError, images)
                            }
                            return true
                        }
                        return false
                    }
                    var started = 0
                    while started < ParallelToolDispatch.maxConcurrentPerIteration, await addNext(turn: turn) {
                        started += 1
                    }
                    while let (idx, result, isError, images) = await taskGroup.next() {
                        outcomes[idx] = (result, isError, images, true)
                        _ = await addNext(turn: turn)
                    }
                }
                for idx in indices {
                    let outcome = outcomes[idx] ?? (
                        result: JSONValue.object([
                            "status": .string("unknown"),
                            "reason": .string("dispatch_result_missing"),
                            "effects": .string("unknown"),
                            "error": .string("parallel dispatch produced no result"),
                            "remedy": Repair.reconcile(
                                instruction: """
                                    Read this turn's dispatch receipts and inspect the affected state; a missing result does not prove the call \
                                    did not run.
                                    """,
                                nextCall: Self.dispatchReceiptCall(turn: turn)),
                        ]),
                        isError: true, images: [LLMContentBlock](), publishedStart: true
                    )
                    let p = prepared[idx]
                    await onOutcome(p, outcome.result, outcome.publishedStart)
                    if let imageRound, let size = try? outcome.result.receiptText().utf8.count { imageRound.include(textBytes: size) }
                    slots.append(DispatchedSlot(
                        prepared: p,
                        result: outcome.result, isError: outcome.isError, images: outcome.images
                    ))
                }
            }
        }
        return slots
    }

    nonisolated static func localTimes(_ payload: JSONValue) -> JSONValue {
        let zone = TimeZone.current
        return payload.mapStrings(preservingField: { key, object in
            key == "input" && object["tool"]?.stringValue != nil && object["input"]?.objectValue != nil
        }) { NativeTimestampFormat.localInstant($0, in: zone) }
    }

    nonisolated static func makeSlotOutputs(
        prepared: PreparedToolCall,
        result: JSONValue,
        isError: Bool,
        priorDispatches: [TurnEngineResult.ToolDispatchRecord],
        dataRoot: URL?,
        appDoor: Bool, turn: Turn, canAnswer: Bool = false
    ) async -> (record: TurnEngineResult.ToolDispatchRecord, block: LLMContentBlock) {
        let judged = await judgingSay(result, call: prepared, turn: turn)
        let offered = appDoor && !priorDispatches.contains(where: { $0.result.objectValue?[Hand.offered] != nil })
            ? await Hand.offering(judged, input: prepared.dispatchInput, turn: turn, dataRoot: dataRoot) : judged
        let translated = appDoor ? ToolNameAliases.appCallPointers(offered) : offered
        var reply = ToolResult(translated)
        let presented = reply.payload
        func source(_ receipt: JSONValue) throws -> ProviderToolResultPage.Source {
            var payload = receipt
            if let card = InlineInteractionNeed.interaction(in: presented),
               !InlineInteractionNeed.blocksTurn(card),
               case .object(let object) = presented,
               object["repeat"] == nil,
               case .string(let detail)? = object["detail"] {
                payload = .string(detail)
            }
            return try ProviderToolResultPage.Source(receipt: appDoor ? localTimes(payload) : payload)
        }
        let answer: ProviderToolResultPage.Source
        do {
            let shown = modelReceipt(presented, name: prepared.internalName, input: prepared.dispatchInput, priorDispatches: priorDispatches)
            let shownCall = canAnswer && prepared.internalName == "app" && turn.personAct == nil
                ? DoorCorrection(prepared.dispatchInput, result: reply.payload, turn: turn)?.asking(in: shown) ?? shown : shown
            let saved = prepared.dispatchInput["action"] == .string("ability.save")
                || prepared.dispatchInput["actions"]?.arrayValue?.contains(where: { $0.objectValue?["action"] == .string("ability.save") }) == true
            let projected = saved ? await Parts.showingComparison(shownCall, turn: turn) : shownCall
            let short = try source(projected)
            answer = short.content.utf8.count <= ProviderToolResultPage.defaultMaxUTF8Bytes || shown == presented ? short : try source(presented)
        } catch {
            let failure = ToolFailureError("""
                \(prepared.internalName) returned a receipt that cannot be encoded: \(error.localizedDescription). Inspect its effect before \
                repeating it and repair its result producer.
                """,
                effects: reply.effects ?? .unknown, owner: prepared.ranCall.tool, code: "tool_result_encoding_failed", recovery: .reconcile)
            reply = ToolResult(ChatToolOutcome.failure(error: failure, tool: prepared.internalName))
            answer = .init(failure.message)
        }
        let providerResultStr = await ProviderToolResultPage.project(
            toolName: prepared.ranCall.tool,
            source: answer,
            dataRoot: dataRoot,
            turn: turn,
            originalResultClass: reply.outcome,
            appDoor: appDoor, call: (prepared.internalName, prepared.dispatchInput), batchActions: prepared.dispatchInput["actions"]?.arrayValue, receipt: reply.payload
        )
        let readBack = !isError && BotRunConversation.openedCheck(
            tool: prepared.ranCall.tool, result: reply.payload) != nil && priorDispatches.contains { $0.ranCall.tool == "bot_run_once" }
        var record = TurnEngineResult.ToolDispatchRecord(id: prepared.pairedId, name: prepared.internalName,
            input: prepared.dispatchInput, ranCall: prepared.ranCall, result: reply.payload,
            allowsReadBack: readBack && !providerResultStr.failed && providerResultStr.recovery == nil
                && providerResultStr.content.utf8.elementsEqual(answer.content.utf8))
        let failed = isError || reply.carriesFailureEvidence || providerResultStr.failed
        var content = providerResultStr.content
        if !failed, !readBack, providerResultStr.recovery == nil {
            let chrome = ChromeLooks(record, content: content)
            if chrome != nil || Self.wholeRead(record, shown: answer.parsed) {
                if let difference = Self.repeatedReceipt(content, call: record, prior: priorDispatches, turn: turn, chrome: chrome) {
                    content = difference
                } else {
                    record.wholeLook = content
                }
            }
        }
        let block = LLMContentBlock.toolResult(
            toolUseId: prepared.pairedId, content: content,
            isError: failed
        )
        return (record, block)
    }

    private nonisolated static func connectorID(_ name: String) -> String? {
        name.hasPrefix("mail_") ? "mail" : nil
    }
}

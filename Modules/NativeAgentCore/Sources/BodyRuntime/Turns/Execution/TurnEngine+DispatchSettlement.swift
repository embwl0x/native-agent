import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import MindCore
import MacNerves
// Blueprint: | `TurnEngine+DispatchSettlement.swift` | Retain execution, write checkpoints and settle even on Stop |

extension TurnEngine {
    nonisolated private static let dispatchSettlements = Mutex<[UUID: (call: String, settled: Task<Void, Never>)]>([:])

    nonisolated public static func joinDispatchSettlements() async {
        while true {
            let pending = dispatchSettlements.withLock { Array($0.values) }
            guard !pending.isEmpty else { return }
            ModuleLog.app("[quit] waiting for %@ to settle", pending.map(\.call).joined(separator: ", "))
            for entry in pending { await entry.settled.value }
        }
    }

    nonisolated static func runSingleDispatch<Value: Sendable>(
        prepared: PreparedToolCall, watchName: String, surface: String, tools: any ToolDispatchClient,
        imageSink: LocalToolImage.Sink?, turn: Turn, work: ChatTurnWork,
        executing: @escaping @Sendable (Turn, @escaping @Sendable () async throws -> JSONValue) async throws -> Value
    ) async throws -> Value {
        var notice: (@Sendable (String) async -> Void)?
        if let show = turn.notices { notice = { await show("call.stalled", $0) } }
        return try await CallBound.run(name: watchName, declared: CallBound.declaredSeconds(input: prepared.ranCall.input),
            deadlines: work.deadlines, enclosing: turn.enclosingCall, notice: notice) { deadlines, watch in
            let callTurn = StepSights.watching(turn.with(\.enclosingCall, watch).with(\.invocationID, prepared.invocationID).with(\.reach, .mind)
                .with(\.outerInvocationID, prepared.invocationID))
            let invocation = work.with(\.deadlines, deadlines).with(\.imageSink, imageSink).invocation
            return try await executing(callTurn) {
                let result = try await tools.dispatch(tool: prepared.requestedName, input: prepared.dispatchInput,
                    surface: surface, turn: callTurn, invocation: invocation)
                return callTurn.macRoom?.telling(result, turn: callTurn) ?? result
            }
        }
    }

    nonisolated static func runResidentDispatch(
        prepared: PreparedToolCall,
        surface: String,
        tools: any ToolDispatchClient,
        imageSink: LocalToolImage.Sink? = nil,
        cancelFlagPath: URL? = nil,
        turn: Turn,
        work: ChatTurnWork
    ) async -> (JSONValue, Bool) {
        if Self.dispatchCancelSignalled(cancelFlagPath) {
            return (Self.cancelledToolResult(Self.spokenName(prepared)), true)
        }
        turn[HeldSends.Carries.self]?.admit(prepared.invocationID)
        let outcomes = ContinuationOnce<Result<(JSONValue, Bool), Error>>()
        let body = TurnBodyLifetime<(JSONValue, Bool)>()
        let committedID = Mutex<String?>(nil)
        let stopped: @Sendable () -> (JSONValue, Bool) = {
            (Self.interruptedToolResult(Self.spokenName(prepared), turn: turn,
                committedID: committedID.withLock { $0 }, abandonedCall: prepared), true)
        }
        let dispatchTool = prepared.ranCall.tool
        var invocation = work.toolInvocation
        invocation.reportCommittedID = { tool, id in
            if tool == dispatchTool { committedID.withLock { $0 = id } }
        }
        let dispatchWork = work.with(\.toolInvocation, invocation)
        let watcher = cancelFlagPath.map { flag in
            FileChangeWatcher(paths: [flag]) { _ in
                if ChatCancelFlag.isRaised(flag) {
                    body.cancel()
                    outcomes.resume(.success(stopped()))
                }
            }
        }
        let dispatch = Task { () -> Bool in
            do {
                let actual = try await Self.runSingleDispatch(prepared: prepared, watchName: Self.spokenName(prepared),
                    surface: surface, tools: tools, imageSink: imageSink, turn: turn, work: dispatchWork) { callTurn, dispatch in
                    do {
                        return try await body.run {
                            defer { watcher?.cancel() }
                            return await Self.runSettlingDispatch(prepared: prepared, cancelFlagPath: cancelFlagPath,
                                turn: callTurn, journal: dispatchWork.journal, dispatch: dispatch,
                                committedID: { committedID.withLock { $0 } })
                        }
                    } catch {
                        watcher?.cancel()
                        throw error
                    }
                }
                return outcomes.resume(.success(actual))
            } catch {
                guard var receipt = AppToolExecutor.endedDispatch(error, name: Self.spokenName(prepared), tool: prepared.requestedName,
                    input: prepared.dispatchInput, nextCall: Self.settledDispatchRead(turn: turn)) else {
                    outcomes.resume(.failure(error))
                    return false
                }
                body.cancel()
                if case .object(var fields) = receipt {
                    fields["invocationID"] = .string(prepared.invocationID)
                    fields["callID"] = .string(prepared.pairedId)
                    receipt = .object(fields)
                }
                outcomes.resume(.success((receipt, true)))
                return false
            }
        }
        let settlementID = UUID()
        Self.dispatchSettlements.withLock { pending in
            pending[settlementID] = (Self.spokenName(prepared), Task {
                let delivered = await dispatch.value
                let finished = await body.finish()
                watcher?.cancel()
                if !delivered, case .success(let actual)? = finished {
                    await TurnSettle.recordDispatch(prepared, result: actual.0, surface: surface, turn: turn)
                }
                Self.dispatchSettlements.withLock { $0[settlementID] = nil }
            })
        }
        if Self.dispatchCancelSignalled(cancelFlagPath) {
            body.cancel()
            outcomes.resume(.success(stopped())) { dispatch.cancel() }
        }
        let result = await withTaskCancellationHandler {
            await outcomes.wait()
        } onCancel: {
            body.cancel()
            outcomes.resume(.success(stopped())) { dispatch.cancel() }
        }
        var returned: JSONValue?
        defer { turn[HeldSends.Carries.self]?.finish(prepared.invocationID, result: returned) }
        switch result {
        case .success(let actual):
            returned = actual.0
            return actual
        case .failure(let error) where error is CancellationError:
            return stopped()
        case .failure(let error):
            var result = ChatToolOutcome.failure(error: error, tool: prepared.internalName)
            if case .object(var fields) = result {
                fields["invocationID"] = .string(prepared.invocationID)
                fields["callID"] = .string(prepared.pairedId)
                result = .object(fields)
            }
            return (result, true)
        }
    }

    nonisolated private static func runSettlingDispatch(
        prepared: PreparedToolCall,
        cancelFlagPath: URL?, turn: Turn, journal: DeskContinuationTurn?,
        dispatch: @Sendable () async throws -> JSONValue, committedID: @Sendable () -> String?
    ) async -> (JSONValue, Bool) {
        var step: DeskContinuation.Step
        do { step = try Self.checkpointStep(prepared, turn: turn) }
        catch {
            return (ChatToolOutcome.failure(error: ToolFailureError(
                """
                    The action's input cannot be encoded for its continuation: \(error.localizedDescription). Correct its producing call before \
                    execution.
                    """, effects: .none,
                owner: prepared.ranCall.tool, code: "tool_input_encoding_failed", recovery: .repair), tool: prepared.internalName), true)
        }
        do {
            step = try await journal?.begin(step, peerSources: turn.peerSteering?.checkpointSources ?? []) ?? step
        } catch {
            return (.object(["status": .string("failed"), "effects": .string("none"),
                "not_run_status": .string("continuation_refused"), "reason": .string("continuation_begin_failed"),
                "stage": .string("begin"), "proposed_step_id": .string(step.id),
                "detail": .string("The continuation journal could not admit this call: \(error.localizedDescription). The action did not start."),
                "remedy": Repair.reconcile(
                    instruction: "Read the Desk continuation and its journal error before proposing more work; this call has no effects to repeat.",
                    nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("desk")])]))]), true)
        }
        var outcome = await runCheckpointedDispatchBody(prepared: prepared, cancelFlagPath: cancelFlagPath,
            turn: turn, dispatch: dispatch)
        var reply = ToolResult(outcome.0)
        if reply.outcome == .cancelled, reply.effects == .unknown, let id = committedID() {
            outcome = (Self.interruptedToolResult(Self.spokenName(prepared), turn: turn, committedID: id), true)
            reply = ToolResult(outcome.0)
        }
        guard let journal else { return outcome }
        let object = outcome.0.objectValue ?? [:]
        let owner: String?
        let ran = prepared.ranCall.tool
        if ran == "bot_run_once", object["bot_id"]?.stringValue != nil, object["id"]?.stringValue != nil { owner = "helper" }
        else { owner = nil }
        let settled = ChatToolOutcome.neverRan(reply.payload) || reply.effects == ToolFailureError.Effects.none
            || (owner == nil && !ChatToolOutcome.isWaitingOnPerson(reply.payload, verdict: reply.outcome)
                && !DeskContinuation.receiptIsUnresolved(outcome.0)
                && ![.running, .timedOut, .effectUnconfirmed].contains(MacControlReceiptOutcome.projecting(envelope: outcome.0)))
        do {
            let json = try outcome.0.serialize(pretty: false)
            let savedResult = String(TurnRunner.redactedPersistedToolResult(tool: ran, json: json, turn: turn).prefix(512))
            let savedStep = step, ownerID = object[owner == nil ? "id" : "bot_id"]?.stringValue, requestID = owner == nil ? nil : object["id"]?.stringValue
            let peerSources = turn.peerSteering?.checkpointSources ?? []
            try await settle {
                try await journal.settle(savedStep, result: savedResult, settled: settled,
                    owner: owner, ownerID: ownerID, requestID: requestID, peerSources: peerSources)
            }
        } catch {
            return (.object(["status": .string("failed"),
                "effects": object["effects"] ?? .string(ChatToolOutcome.neverRan(outcome.0) ? "none" : "unknown"),
                "reason": .string("continuation_settlement_failed"), "stage": .string("settlement"),
                "step_id": .string(step.id), "receipt": outcome.0,
                "detail": .string("""
                    The action returned, but its continuation journal could not record settlement: \(error.localizedDescription). The returned \
                    receipt remains evidence of its effects.
                    """),
                "remedy": Repair.reconcile(instruction: """
                    Use the retained receipt and inspect the affected state before repeating the action; read the Desk continuation to resolve its \
                    journal error.
                    """,
                    nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("desk")])]))]), true)
        }
        return outcome
    }

    nonisolated private static func checkpointStep(_ prepared: PreparedToolCall, turn: Turn) throws -> DeskContinuation.Step {
        let json = try JSONValue.object(prepared.dispatchInput).serialize(pretty: false)
        let input = String(TurnRunner.redactedPersistedToolInput(
            tool: prepared.internalName, json: json, turn: turn).prefix(512))
        let ran = prepared.ranCall.tool
        let ranInput = prepared.ranCall.input
        var reference: [String: JSONValue]?
        if ran == "write_file", ranInput["append"] != .bool(true),
           case .string(let path)? = ranInput["path"],
           case .string(let content)? = ranInput["content"] {
            reference = ["path": .string(path), "bytes": .int(Int64(content.utf8.count)),
                         "sha256": .string(SHA256Hex.of(Data(content.utf8)))]
        }
        let exact = try JSONValue.object(ranInput).serializedData(pretty: false)
        return DeskContinuation.Step(id: UUID().uuidString, tool: ran, input: input, reference: reference,
            effect: SHA256Hex.of(Data((ran + "\n").utf8) + exact))
    }

    nonisolated static func runCheckpointedDispatchBody(
        prepared: PreparedToolCall, cancelFlagPath: URL?, turn: Turn,
        dispatch: @Sendable () async throws -> JSONValue
    ) async -> (JSONValue, Bool) {
        if Self.dispatchCancelSignalled(cancelFlagPath) {
            return (Self.cancelledToolResult(Self.spokenName(prepared)), true)
        }
        do {
            let result = try await dispatch()
            let reply = ToolResult(result)
            if InlineInteractionNeed.isWaiting(result) { return (result, false) }
            if ChatToolOutcome.isToolHandBack(result) { return (result, false) }
            return (ChatToolOutcome.normalizedFailure(reply.payload, tool: prepared.internalName),
                !ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome))
        } catch is CancellationError {
            return (Self.interruptedToolResult(Self.spokenName(prepared), turn: turn), true)
        } catch {
            return (ChatToolOutcome.failure(error: error, tool: prepared.internalName), true)
        }
    }
}

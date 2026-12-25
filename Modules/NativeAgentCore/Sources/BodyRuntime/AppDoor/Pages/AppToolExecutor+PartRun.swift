import SenseCore
import MindCore
import MacNerves
import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
// Blueprint: | `AppToolExecutor+PartRun.swift` | Part admission, previews, stopped-run checkpoints from the private journal, Desk reservations and settlement |

extension AppToolExecutor {
    static let unresumable = """
        This run used a host primitive it can't replay. Only files.query, files.mime, files.names and ax.query can replay, each with no recorded effects. \
        Run the ability again and give it your answer as an input.
        """

    static func usedOutside(_ journal: [JSONValue]) -> Bool {
        journal.contains { entry in
            let fields = JSONValue.objectOrEmpty(entry)
            guard case .array(let call)? = fields["call"], call.first == .string("primitive") else { return false }
            let read = call.count > 1 && OwnedProgramRunner.hostFilePrimitives.union([MacAXQuery.operation]).contains(call[1].stringValue ?? "")
            return !(read && JSONValue.objectOrEmpty(fields["row"])["effects"] == .string("none"))
        }
    }

    @concurrent static func savedPart(_ named: String, root: URL) async throws -> [String: JSONValue]? {
        try Parts(root: root).row(named)
    }

    @concurrent private static func unknownPart(_ named: String, root: URL) async throws -> Parts.Outcome {
        try Parts(root: root).unknown(named)
    }

    static let partHandBacks: Set<String> = ["decide", "would_card"]

    @MainActor
    func doorPart(_ action: AppAction, call: [String: JSONValue], input: [String: JSONValue], surface: String, root: URL,
                  turn: Turn, execution: AppActionExecution, observeOwnerResult: ((JSONValue) -> Void)?) async throws -> JSONValue {
        let given = call.filter { !$0.key.hasPrefix("__") }
        if let path = NativeAgentSecretRedactor.secretPath(.object(given)) {
            return Self.doorRefusal("secret_in_input", "\(path) carries a key or token, and an ability's input never does. Nothing ran.",
                remedy: "use_actions", "Pass a key as a single app action, not to an ability.")
        }
        let session = input["__session_id"]?.scalarText ?? turn.verifiedSessionID
        let inFlight = session.flatMap { session in ChatCancelFlag.inFlightTurns(dataRoot: root).first {
            $0.sessionId == session && $0.turnId == turn.id } }
        var execution = execution
        execution.arrived = inFlight.map { held in { @Sendable () -> Parts.Arrival? in
            ChatCancelFlag.isRaised(held.stop) ? .stop : ChatTurnSteering.hasPending(held.sessionId) ? .message : nil } }
        let result = try await runFolded(action, input: call, surface: surface, turn: turn, execution: execution,
                                         observeOwnerResult: observeOwnerResult)
        return await Self.afterPartRun(result, id: action.tool, input: given, surface: surface, root: root,
                                      turn: turn, execution: execution)
    }

    @MainActor
    func doorPartPreview(_ action: AppAction, args: [String: JSONValue], input: [String: JSONValue], surface: String, root: URL,
                         turn: Turn, execution: AppActionExecution) async -> JSONValue {
        do {
            var out = JSONValue.objectOrEmpty(try await Parts(root: root).run(id: action.tool, input: .object(args),
                requiredFingerprint: execution.valueCall.flatMap { $0.id == action.tool ? $0.version : nil }, preview: true,
                invocation: execution.partInvocation(turn: turn, surface: surface, preview: true)))
            _ = OwnedProgramRunner.journal(out.removeValue(forKey: "journal_ref"))
            if case .array(let calls)? = out["calls"] {
                out["would"] = .array(calls.compactMap { row -> JSONValue? in
                    guard case .object(let fields) = row, fields["would_card"] == .bool(true) else { return nil }
                    return .object(fields.filter { ["n", "step", "call", "would_card"].contains($0.key) })
                })
            }
            let called = if case .array(let rows)? = out["calls"] { !rows.isEmpty } else { false }
            if action.input["verb"] != nil, !called, case .object(let answer)? = out["returned"], answer["status"] == .string("failed"),
               case .string(let reason)? = answer["reason"] {
                out["would_refuse"] = .string(reason)
                out["detail"] = answer["message"] ?? answer["detail"] ?? answer["fix"] ?? .string(reason)
            }
            return .object(out)
        } catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
    }

    static func afterPartRun(_ result: JSONValue, id: String, input given: [String: JSONValue], surface: String,
        root: URL, turn: Turn, execution: AppActionExecution, replacing predecessor: PartRunStore.Claim? = nil) async -> JSONValue {
        guard case .object(var out) = result else { return result }
        out["id"] = .string(id)
        let input = if case .object(let last)? = out["ran_on"] { last } else { given }
        let reference = out.removeValue(forKey: "journal_ref")
        let row: [String: JSONValue]?
        do { row = try await savedPart(id, root: root) }
        catch {
            _ = OwnedProgramRunner.journal(reference)
            return .object(partSettlementFailure(out, error: error, operation: "ability.metadata", id: id, root: root))
        }
        let calls = OwnedProgramRunner.journal(reference)
        let name = row.flatMap { Parts.fields(.object($0))["name"] }?.scalarText ?? id
        let voices = row.map(Parts(root: root).voices) ?? []
        out["name"] = .string(name)
        if case .string(let upgrade)? = out["upgrade"] {
            let parts = upgrade.split(separator: "@", maxSplits: 1).map(String.init)
            do {
                guard let target = parts.first, !target.isEmpty else {
                    throw ToolFailureError("""
                        The run's upgrade evidence has no target. Inspect its result before creating the upgrade intention.
                        """, effects: .none, code: "upgrade_target_unavailable")
                }
                var step = DeskStep(words: "\(name) stopped on \(target)\(parts.count > 1 && !parts[1].isEmpty ? " at \(parts[1])" : "") "
                    + "in 2 of its last 3 runs; upgrade it?", when: "own_turn", peers: voices, origin: "self")
                step.ownWork = turn.ownWork
                _ = try await MyQueue.add(step, store: DeskStore(dataRoot: root))
                out.removeValue(forKey: "upgrade")
            } catch { out = partSettlementFailure(out, error: error, operation: "ability.upgrade_queue", id: id, root: root) }
        }
        let reason = JSONValue.trimmedScalarTextOrEmpty(out["reason"])
        let outside = calls.map(usedOutside) ?? false
        let reply = ToolResult(.object(out))
        if reply.effects == .some(.none), reason == "state_changed" || (partHandBacks.contains(reason) && outside) {
            out["remedy"] = .object(["kind": .string("run_again"), "instruction": .string(reason == "state_changed"
                ? """
                    Something it read before it stopped reads differently now, so nothing more ran and the run is closed. Read what changed; if the ability \
                    still fits, run it again from the start.
                    """
                : unresumable), "next_call": .object(["tool": .string("app"), "input": .object(["action": .string("authored." + id), "args": .object(
                    input)])])])
        }
        guard out["status"] == .string("stopped"), partHandBacks.contains(reason), let calls,
              !outside, let digest = out["version"]?.scalarText else { return .object(out) }
        let runID = "run-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
        let back = JSONValue.objectOrEmpty(out["hand_back"])
        let question = [back["question"], JSONValue.objectOrEmpty(out["stopped"])["detail"]].lazy
            .map(JSONValue.trimmedScalarTextOrEmpty).first { !$0.isEmpty } ?? reason
        var sealed: [String: JSONValue] = [
            "run_id": .string(runID), "skill": .string(id), "name": .string(name), "digest": .string(digest),
            "input": .object(input), "journal": .array(calls), "question": .string(question), "reason": .string(reason),
            "version": .string(digest), "hostRevision": .string(OwnedProgramStore.hostRevision),
            "at": .string(NativeTimestampFormat.plainZulu(Date())),
            "steer": PeerDataTaint.carriedRecord(turn: turn, surface: surface),
        ]
        sealed["wake"] = execution.wake
        do { try await PartRunStore.save(sealed, id: runID, root: root, replacing: predecessor) }
        catch {
            out["resume_failure"] = ChatToolOutcome.failure(error: error, tool: "ability.run_checkpoint")
            if let code = (error as? ToolFailureError)?.code, ["run_capacity_full", "run_checkpoint_too_large"].contains(code) { return .object(out) }
            return .object(partSettlementFailure(out, error: error, operation: "ability.run_checkpoint", id: runID, root: root))
        }
        var held: [String] = []
        do {
            held = try await DeskStore(dataRoot: root).hold(try deskRefs(calls, root: root, turn: turn), run: runID,
                session: turn.verifiedSessionID ?? turn.session)
        }
        catch {
            out["saved_run_id"] = .string(runID)
            return .object(partSettlementFailure(out, error: error, operation: "ability.run_holds", id: runID, root: root))
        }
        out["resume"] = .object(["run_id": .string(runID), "question": .string(question), "held": .array(held.map(JSONValue.string))])
        let took = out["changed"] == nil ? "" : "The calls in changed took effect; don't run them again. "
        let notebook = switch out["notebook_changed"] {
        case .bool(true): "The ability's notebook changed. Do not repeat its completed writes. "
        case .null: "A notebook write has an unconfirmed result. Check the ability's notebook before repeating a write. "
        default: ""
        }
        out["remedy"] = .object([
            "kind": .string("resume"),
            "instruction": .string(took + notebook + (reason == "decide"
                ? "It stopped to ask you hand_back.question: answer with ability.resume {run_id, answer}, and app.decide returns your answer."
                : "It handed hand_back's step back before it ran: do it yourself as its own app call if you still want it, "
                    + "then ability.resume {run_id, answer} goes on, the step returning your answer.")
                + " A resume verifies its earlier reads against current state, accounting for its own later writes."),
            "next_call": .object(["tool": .string("app"), "input": .object([
                "action": .string("ability.resume"), "args": .object(["run_id": .string(runID)]),
            ])]),
        ])
        return .object(out)
    }

    static func partSettlementFailure(_ result: [String: JSONValue], error: Error, operation: String, id: String, root: URL) -> [String: JSONValue] {
        var out = result
        var failure = JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: error, tool: operation))
        if failure["remedy"] == nil || failure["remedy"] == .null {
            failure["remedy"] = Repair.remedy(owner: root.appendingPathComponent("abilities").path + " > " + id,
                nextCall: .object(["tool": .string("app"), "input": .object(["page": .string("tools")])]), tap: nil,
                instruction: "Read the saved runs and address the reported cause before continuing \(id).")
        }
        var failures = out["settlement_failures"]?.arrayValue ?? []
        failures.append(.object(failure))
        out["settlement_failures"] = .array(failures)
        out["settlement_note"] = .string("The run's result is retained, but \(operation) failed: \(error.localizedDescription) "
            + "Repair this owner and reconcile the saved run and Desk holds before continuing. Do not repeat completed effects.")
        return out
    }

    @MainActor
    func doorPartResume(_ args: [String: JSONValue], preview: Bool = false, surface: String, root: URL,
                        turn: Turn, execution: AppActionExecution) async -> JSONValue {
        let runID = JSONValue.trimmedScalarTextOrEmpty(args["run_id"])
        if runID.range(of: "^run-[0-9a-f]{8}$", options: .regularExpression) == nil {
            return Self.doorRefusal("invalid_run_id", "run_id must be run- followed by eight lowercase hex digits. Nothing ran.",
                remedy: "select_run", "Read the saved run ids and pass the exact run_id.", next: ["page": .string("tools")])
        }
        switch await readResumeRequest(args, runID: runID, preview: preview, root: root) {
        case .refused(let result): return result
        case .ready(let run, let claim, let requestedAbility):
            let resume = PartResumeCheckpoint(runID: runID, root: root, claim: claim)
            return await resumeClaimedPart(run, requestedAbility: requestedAbility, args: args, preview: preview, surface: surface,
                                           turn: turn, execution: execution, resume: resume)
        }
    }

    private enum PartResumeRequest {
        case refused(JSONValue)
        case ready([String: JSONValue], PartRunStore.Claim?, String?)
    }

    @MainActor private final class PartResumeCheckpoint {
        let runID: String
        let root: URL
        let claim: PartRunStore.Claim?
        let store: DeskStore
        var passed: [String: DeskHold] = [:]
        var closeFailure: Error?

        init(runID: String, root: URL, claim: PartRunStore.Claim?) {
            self.runID = runID
            self.root = root
            self.claim = claim
            store = DeskStore(dataRoot: root)
        }
    }

    @MainActor
    private func readResumeRequest(_ args: [String: JSONValue], runID: String, preview: Bool, root: URL) async -> PartResumeRequest {
        var requestedAbility: String?
        if let named = args["id"]?.scalarText {
            do {
                guard let row = try await Self.savedPart(named, root: root), let id = row["id"]?.scalarText else {
                    let refusal = try await Self.unknownPart(named, root: root)
                    return .refused(.object(refusal.fields.merging(["status": .string("refused")]) { $1 }))
                }
                requestedAbility = id
                let waiting = try await PartRunStore.read(runID, root: root)
                if JSONValue.trimmedScalarTextOrEmpty(waiting["skill"]) != id {
                    return .refused(Self.doorRefusal("wrong_ability", "\(runID) is not a stopped run of \(id). Nothing was claimed or run.",
                        remedy: "select_run", "Read the saved run ids and choose this ability's run_id.",
                        next: ["page": .string("tools")], extra: ["id": .string(id), "run_id": .string(runID)]))
                }
            } catch { return .refused(ChatToolOutcome.failure(error: error, tool: "ability.resume")) }
        }
        let run: [String: JSONValue]
        let claim: PartRunStore.Claim?
        do {
            if preview { claim = nil; run = try await PartRunStore.read(runID, root: root) }
            else {
                let taken = try await PartRunStore.take(runID, root: root)
                claim = taken; run = taken.run
            }
        } catch { return .refused(ChatToolOutcome.failure(error: error, tool: "ability.resume")) }
        return .ready(run, claim, requestedAbility)
    }

    @MainActor
    private func resumeClaimedPart(_ run: [String: JSONValue], requestedAbility: String?, args: [String: JSONValue],
                                   preview: Bool, surface: String, turn: Turn, execution: AppActionExecution,
                                   resume: PartResumeCheckpoint) async -> JSONValue {
        let (runID, root, store) = (resume.runID, resume.root, resume.store)
        if let requestedAbility, JSONValue.trimmedScalarTextOrEmpty(run["skill"]) != requestedAbility {
            return await checkpoint(Self.failure("wrong_ability", "\(runID) is not a stopped run of \(requestedAbility). Nothing ran.",
                extra: ["id": .string(requestedAbility), "run_id": .string(runID), "remedy": .object(["kind": .string("select_run"),
                    "instruction": .string("Read the saved run ids and choose this ability's run_id."),
                    "next_call": .object(["tool": .string("app"), "input": .object(["page": .string("tools")])])])]), consume: false, resume: resume)
        }
        if run["status"] == .string("stopped"), run["reason"] == .string(DataRootLife.malformedStampReason) {
            let refusal = Self.doorRefusal(DataRootLife.malformedStampReason, "Run \(runID) has a malformed data-root life stamp. Nothing ran.",
                remedy: "inspect", "Inspect the retained checkpoint before resuming.", extra: ["run_id": .string(runID)])
            return await checkpoint(refusal, consume: false, resume: resume)
        }
        let steer: (sources: [String], elevated: [String])
        do { steer = try PeerDataTaint.steer(in: run["steer"]) }
        catch {
            let failure = JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: error, tool: "ability.resume", effects: ToolFailureError.Effects.none))
            if preview { return .object(failure) }
            return await checkpoint(.object(Self.partSettlementFailure(failure, error: error, operation: "ability.resume_provenance", id: runID, root: root)),
                consume: false, resume: resume)
        }
        let heldTurn = turn
        var execution = execution
        execution.wake = run["wake"]
        let name = JSONValue.trimmedScalarTextOrEmpty(run["name"]), id = JSONValue.trimmedScalarTextOrEmpty(run["skill"])
        if !preview {
            do { resume.passed = try await store.passHolds(run: runID) }
            catch {
                return await checkpoint(.object(Self.partSettlementFailure(JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: error, tool: "ability.resume")),
                    error: error, operation: "ability.resume_holds", id: runID, root: root)), consume: false, resume: resume)
            }
        }
        if run["status"] == .string("stopped"), run["reason"] == .string(DataRootLife.stoppedReason) {
            let input = JSONValue.objectOrEmpty(run["input"])
            if preview { return .object(["status": .string("stopped"), "reason": .string(DataRootLife.stoppedReason),
                "execution": .string("not_run"), "effects": .string("none"), "resume_mode": .string("fresh"),
                "run_id": .string(runID), "id": .string(id), "ability": .string(id), "input": .object(input)]) }
            return await runResume(run, name: name, id: id, input: input, surface: surface, turn: resumedTurn(heldTurn, steer: steer),
                                   execution: execution, resume: resume)
        }
        if !preview {
            do {
                guard case .array(let heldJournal)? = run["journal"] else {
                    throw ToolFailureError("""
                        The stopped run has no readable journal for Desk ownership. Inspect its checkpoint before resuming.
                        """, effects: .none, code: "run_journal_unavailable")
                }
                if let conflict = try await store.runHold(try Self.deskRefs(heldJournal, root: root, turn: turn)) {
                    var refusal = JSONValue.objectOrEmpty(conflict.refusal("Run \(runID)'s Desk work"))
                    refusal["run_id"] = .string(runID)
                    return await checkpoint(.object(refusal), consume: false, resume: resume)
                }
            }
            catch {
                var failure = JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: error, tool: "ability.resume", effects: ToolFailureError.Effects.none))
                failure["run_id"] = .string(runID)
                return await checkpoint(.object(Self.partSettlementFailure(failure, error: error, operation: "ability.resume_holds", id: runID, root: root)),
                    consume: false, resume: resume)
            }
        }
        return await replayPartResume(run, name: name, id: id, args: args, preview: preview, surface: surface,
                                      heldTurn: heldTurn, steer: steer, execution: execution, resume: resume)
    }

    @MainActor
    private func replayPartResume(_ run: [String: JSONValue], name: String, id: String, args: [String: JSONValue],
                                  preview: Bool, surface: String, heldTurn: Turn, steer: (sources: [String], elevated: [String]),
                                  execution: AppActionExecution, resume: PartResumeCheckpoint) async -> JSONValue {
        let (runID, root) = (resume.runID, resume.root)
        let row: [String: JSONValue]?
        do { row = try await Self.savedPart(id, root: root) }
        catch {
            let failure = JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: error, tool: "ability.resume", effects: ToolFailureError.Effects.none))
            return await checkpoint(.object(Self.partSettlementFailure(failure, error: error, operation: "ability.resume_metadata", id: runID, root: root)),
                consume: false, resume: resume)
        }
        guard let row, row["status"] == .string("active"), row["codeFingerprint"] == run["digest"],
              run["hostRevision"] == .string(OwnedProgramStore.hostRevision), case .array(let journal)? = run["journal"] else {
            await settleStep(preview: preview, resume: resume)
            return await closed("script_changed", "\(name) changed or was switched off since run \(runID) stopped.", preview: preview, id: id, resume: resume)
        }
        let input = JSONValue.objectOrEmpty(run["input"])
        if Self.usedOutside(journal) {
            await settleStep(preview: preview, resume: resume)
            return await closed("not_resumable", Self.unresumable, preview: preview, id: id, resume: resume)
        }
        if preview {
            let last = JSONValue.objectOrEmpty(journal.last), row = JSONValue.objectOrEmpty(last["row"])
            var at = row.filter { ["n", "line", "step", "call"].contains($0.key) }
            if at.isEmpty, case .array(let call)? = last["call"], call.count == 4 { at = ["call": call[0], "id": call[1], "line": call[3]] }
            return .object([
                "status": .string("preview"), "effects": .string("none"), "execution": .string("not_run"),
                "run_id": .string(runID), "id": .string(id), "name": .string(name),
                "ability": .string(id), "question": run["question"] ?? .null, "reason": run["reason"] ?? .null,
                "input": .object(input), "wake": run["wake"] ?? .null, "stopped_at": .object(at),
                "detail": .string("Resuming would run \(name) from the top on this input: each call it made before it stopped "
                    + "answers as it did (earlier reads are verified against current state, accounting for its own later writes), "
                    + "the call at stopped_at returns your answer, and its code goes on live from there. Nothing was claimed or run."),
            ])
        }
        return await runResume(run, name: name, id: id, input: input, surface: surface, turn: resumedTurn(heldTurn, steer: steer),
                               execution: execution, resume: resume, replay: .init(journal: journal, answer: args["answer"] ?? .null))
    }

    @MainActor
    private func runResume(_ run: [String: JSONValue], name: String, id: String, input: [String: JSONValue], surface: String, turn: Turn,
                           execution: AppActionExecution, resume: PartResumeCheckpoint, replay: OwnedProgramRunner.Replay? = nil) async -> JSONValue {
        do {
            let result = try await Parts(root: resume.root).run(id: id, input: .object(input),
                requiredFingerprint: replay == nil ? nil : JSONValue.trimmedScalarTextOrEmpty(run["digest"]),
                replay: replay, invocation: execution.partInvocation(turn: turn, surface: surface))
            if Self.resumeDidNotStart(result) {
                var out = JSONValue.objectOrEmpty(result)
                out["id"] = .string(id)
                out["name"] = .string(name)
                return await checkpoint(.object(out), consume: false, resume: resume, waitingQuestion: run["question"] ?? .null)
            }
            let out = await settle { @MainActor in
                await self.settleStep(preview: false, resume: resume)
                let receipt = await Self.afterPartRun(result, id: id, input: input, surface: surface, root: resume.root,
                                                     turn: turn, execution: execution, replacing: resume.claim)
                return self.settled(receipt, resume: resume)
            }
            return await checkpoint(out, consume: true, resume: resume)
        } catch {
            let failure = JSONValue.objectOrEmpty(ChatToolOutcome.failure(error: error, tool: replay == nil ? id : "ability.resume"))
            let out = Self.partSettlementFailure(failure, error: error, operation: "ability.resume_result", id: resume.runID, root: resume.root)
            return await checkpoint(.object(out), consume: true, resume: resume)
        }
    }

    private static func resumeDidNotStart(_ result: JSONValue) -> Bool {
        if case .int(let runs)? = result.objectValue?["runs"], runs > 1 { return false }
        return result.objectValue?["execution"] == .string("not_run") || OwnedProgramRunner.turnedAway(result)
    }

    @MainActor
    private func checkpoint(_ result: JSONValue, consume: Bool, resume: PartResumeCheckpoint, waitingQuestion: JSONValue? = nil) async -> JSONValue {
        let (runID, root, store, passed) = (resume.runID, resume.root, resume.store, resume.passed)
        guard let claim = resume.claim else { return result }
        return await settle { [passed] in
            var result = result
            var restored: [String] = []
            if !consume || JSONValue.objectOrEmpty(result)["settlement_failures"] != nil {
                do { restored = try await store.returnHolds(passed) }
                catch {
                    result = .object(Self.partSettlementFailure(JSONValue.objectOrEmpty(result), error: error,
                        operation: "ability.return_holds", id: runID, root: root))
                }
            }
            if consume, JSONValue.objectOrEmpty(result)["settlement_failures"] != nil {
                var out = JSONValue.objectOrEmpty(result)
                out["unsettled_checkpoint"] = .string(claim.path)
                return .object(out)
            }
            if let waitingQuestion, let name = result.objectValue?["name"]?.stringValue, result.objectValue?["settlement_failures"] == nil {
                let words = MyQueue.skillRunWords(skill: name, run: runID, question: waitingQuestion.stringValue ?? "", held: restored)
                await self.settleStep(preview: false, resume: resume, waitingWords: words)
                result = await self.settled(result, resume: resume)
            }
            do {
                if consume { try claim.consume() } else { try claim.release() }
                if consume, var out = result.objectValue {
                    out["consumed_run_id"] = .string(runID)
                    return .object(out)
                }
                if let waitingQuestion, var out = result.objectValue, out["settlement_failures"] == nil {
                    out["resume"] = .object(["run_id": .string(runID), "question": waitingQuestion,
                                             "held": .array(restored.map(JSONValue.string))])
                    out["resume_note"] = .string("Run \(runID) still waits. Resume it again after resolving the reported refusal.")
                    return .object(out)
                }
                return result
            } catch {
                var failure = Self.partSettlementFailure(JSONValue.objectOrEmpty(result), error: error,
                    operation: consume ? "ability.consume_checkpoint" : "ability.release_checkpoint", id: runID, root: root)
                if consume {
                    do { try await store.returnHolds(passed) }
                    catch {
                        failure = Self.partSettlementFailure(failure, error: error, operation: "ability.return_holds", id: runID, root: root)
                    }
                }
                return .object(failure)
            }
        }
    }

    @MainActor
    private func resumedTurn(_ heldTurn: Turn, steer: (sources: [String], elevated: [String])) -> Turn {
        let taint = heldTurn.peerSteering ?? PeerDataTaint()
        for source in steer.sources + steer.elevated { taint.mark(dataRoot: heldTurn.dataRoot, peer: source) }
        return heldTurn.with(\.peerSteering, taint)
    }

    @MainActor
    private func settleStep(preview: Bool, resume: PartResumeCheckpoint, waitingWords: String? = nil) async {
        guard !preview else { return }
        do {
            try await MyQueue.settleResumeStep(resume.runID, waitingWords: waitingWords, store: resume.store)
        } catch { resume.closeFailure = error }
    }

    @MainActor
    private func settled(_ result: JSONValue, resume: PartResumeCheckpoint) -> JSONValue {
        let (runID, root) = (resume.runID, resume.root)
        guard let closeFailure = resume.closeFailure else { return result }
        return .object(Self.partSettlementFailure(JSONValue.objectOrEmpty(result), error: closeFailure,
            operation: "ability.resume_queue", id: runID, root: root))
    }

    @MainActor
    private func closed(_ reason: String, _ why: String, preview: Bool, id: String, resume: PartResumeCheckpoint) async -> JSONValue {
        let runID = resume.runID
        return await checkpoint(settled(Self.failure(reason, why + (preview ? " Resuming run \(runID) would close it; nothing was claimed or run."
            : " Run \(runID) is closed; nothing ran."), extra: ["id": .string(id),
                "effects": .string(preview ? "none" : "occurred"), "remedy": .object(["kind": .string("none"), "instruction": .string("""
                Read the ability and affected state before choosing what remains; do not repeat completed effects.
                """), "next_call": .null])]), resume: resume), consume: true, resume: resume)
    }

    @concurrent
    private static func peerApproval(turn: Turn, surface: String, protectedAction: Bool) async -> (requester: String?, required: Bool) {
        PeerDataTaintDispatcher.peerApproval(turn: turn, surface: surface, protectedAction: protectedAction)
    }

    @MainActor
    func doorWouldCard(_ action: AppAction, call: [String: JSONValue], input: [String: JSONValue], surface: String,
                       turn: Turn, execution: AppActionExecution, delegated: ContextExpandRoute.Target? = nil) async throws -> Bool {
        let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let tool = delegated?.tool ?? (action.isFold ? action.tool : "app")
        let args = delegated?.input ?? (action.isFold ? call : input.filter { $0.key != "preview" })
        let center = SecurityCenter(dataRoot: root)
        let origin = AppActionEnvironment.securityOrigin(turn: turn, surface: surface)
        let redacted = MacInjectionArgRedaction.redacted(tool: tool, input: args, turn: turn)
        let envelope = await center.evaluateTool(tool: tool, input: redacted, origin: origin, turn: turn)
        guard envelope.decision != .block else { return false }
        if envelope.requiresApproval {
            let security = await center.evaluateTool(tool: tool, input: redacted, origin: origin, enforceAutonomy: false, turn: turn)
            guard security.decision == .allow else { return true }
            let requester = await Self.peerApproval(turn: turn, surface: surface, protectedAction: false).requester
            return await AgentMade.undoing(tool: tool, input: args, origin: origin, security: security, turn: turn,
                securityCenter: center, peerRequester: requester) == nil
        }
        if action.tool == "request_interaction",
           InlineInteractionNeed.interaction(in: await ToolDispatcher.requestedInteraction(invocation: execution.invocation, input: call,
               dataRoot: root)) != nil {
            return true
        }
        let protectedAction = try PeerTurnEffectPolicy.requiresPeerApproval(tool, input: args, turn: turn)
        return await Self.peerApproval(turn: turn, surface: surface, protectedAction: protectedAction).required
    }
}

extension AppToolExecutor {
    static func deskRefs(_ journal: [JSONValue], root: URL, turn: Turn?) throws -> [String] {
        var catalogue: ActionCatalogue?
        return try journal.flatMap { entry -> [String] in
            guard case .object(let fields) = entry, case .array(let call)? = fields["call"], call.count > 1,
                  call[0] == .string("action"), case .string(let id) = call[1] else { return [] }
            if catalogue == nil, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                catalogue = try ActionCatalogue.read(dataRoot: root, turn: turn)
            }
            guard let action = catalogue?.action(id) else {
                throw ToolFailureError("""
                    Stopped-run action \(id) is not in the checked catalog. Read its journal before reconciling Desk holds.
                    """, effects: .none, code: "run_action_unavailable")
            }
            let queueItem = action.tool == "my_queue" && action.subject.contains("id")
            guard action.page == "desk", !action.read, action.subject.contains("handle") || queueItem,
                  case .object(let row)? = fields["row"], row["read_only"] != .bool(true),
                  row["effects"] != .string("none"),
                  row["status"] == .string("ok") || row["effects"] == .string("occurred") else { return [] }
            guard case .string(let raw)? = fields["out"],
                  case .object(let reply) = try JSONValue.parse(Data(raw.utf8)) else {
                throw ToolFailureError("Stopped-run Desk receipt is unreadable. Repair its journal before reconciling holds.", effects: .none,
                    code: "run_receipt_unavailable")
            }
            let receipt = JSONValue.objectOrEmpty(reply["value"] ?? reply["receipt"].map(ToolResult.stepAnswer))
            if let handle = receipt["handle"]?.nonblankString { return [handle] }
            if queueItem, let name = receipt["id"]?.nonblankString { return [name] }
            return []
        }
    }
}

import SenseCore
import MindCore
import MacNerves
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `PartWakeCoordinator+Execution.swift` | Admit and run parts and habits, retain receipts and pass on a request for judgment from any wake |

extension PartWakeCoordinator {
    static func run(_ file: AbilityStore.File, input: [String: JSONValue], dataRoot: URL, origin: AbilityStore.WakeOrigin,
                            delivery: UUID) async {
        let wake = "wake-" + UUID().uuidString.lowercased()
        let taint = PeerDataTaint()
        for peer in Self.signalPeers(input) { taint.mark(dataRoot: dataRoot, peer: peer) }
        let work = "wake:" + file.id
        let turn = Turn(dataRoot: dataRoot, id: wake, run: wake, session: Self.session)
            .with(\.envelope, .native(work)).with(\.verifiedSessionID, Self.session)
            .with(\.partID, file.id).with(\.peerSteering, taint)
            .with(\.abilityRunSource, .wake(part: file.id, origin: origin, delivery: delivery))
        let readOnly: Bool
        do {
            readOnly = try taint.hasUnansweredEffectSources(dataRoot: turn.dataRoot) && Self.readsOnly(file, dataRoot: dataRoot)
        }
        catch {
            let refused: JSONValue = .object(["status": .string(file.kind == .part ? "refused" : "unavailable"),
                "checker": .string("wake_admission"),
                "reason": .string("action_catalog_unavailable"), "detail": .string(error.localizedDescription), "effects": .string("none"),
                "remedy": Repair.remedy(owner: "action catalog", nextCall: nil, tap: nil,
                    instruction: "Repair the reported catalog source before this part handles another peer-steered wake.")])
            let result = if file.kind == .part {
                await receipt(refused, call: ["action": .string("authored." + file.id)], turn: turn, dataRoot: dataRoot)
            } else { refused }
            await settleWake(file.id, origin: origin, delivery: delivery, result: result, dataRoot: dataRoot)
            TurnTraceBus.fire(TurnTraceEvent(turnId: wake, kind: "part.wake", sessionId: Self.session, surface: "chat",
                payload: .object(["part": .string(file.id), "result": result]), turn: turn))
            return
        }
        if taint.hasUnansweredEffectSources(dataRoot: turn.dataRoot), !readOnly {
            let peer = taint.sourceDescription(dataRoot: turn.dataRoot)
            let sources = Self.signalPeers(input)
            let names = sources.map { PeerDataTaint.sourceName(turn.dataRoot, $0) }
            let tap = !names.isEmpty && names.allSatisfy({ $0 != nil })
                ? names.compactMap { $0 }.map { "Trust > Connected agents > " + $0 }.joined(separator: "; ") : nil
            let failure = CapabilityLifecycle.peerRefusal(peer, tap: tap)
            nativeLog("[wake] %@ skipped a tainted %@ signal: it can write", file.id, String(describing: input["signal"]))
            let refused: JSONValue = .object(["status": .string(file.kind == .part ? "refused" : "skipped"), "reason": .string("tainted_signal"),
                "checker": .string("wake_peer_admission"), "effects": .string("none"),
                "detail": .string(failure.message), "remedy": Repair.why(owner: failure.owner ?? "peer \(peer) (not elevated)",
                    tap: failure.tap ?? "Trust > Connected agents (steering peer unidentified)")])
            let result = if file.kind == .part {
                await receipt(refused, call: ["action": .string("authored." + file.id)], turn: turn, dataRoot: dataRoot)
            } else { refused }
            await settleWake(file.id, origin: origin, delivery: delivery, result: result, dataRoot: dataRoot)
            TurnTraceBus.fire(TurnTraceEvent(turnId: wake, kind: "part.wake",
                sessionId: Self.session, surface: "chat",
                payload: .object(["part": .string(file.id), "input": .object(input), "result": result]), turn: turn))
            return
        }
        let result = await throughOwnDoor(work: work, turn: turn, engine: NativeAgentEngine.forRoot(dataRoot), wake: .object(input)) { door in
            if file.kind == .sense { return try await sense(file.id, input: .object(["wake": .object(input)]), turn: door.turn) }
            let call: [String: JSONValue] = ["action": .string("authored." + file.id), "args": .object([:])]
            return try await door.perform("app", call)
        }
        await settleWake(file.id, origin: origin, delivery: delivery, result: result, dataRoot: dataRoot)
        if file.kind == .part {
            _ = await receipt(result, call: ["action": .string("authored." + file.id)], turn: turn, dataRoot: dataRoot)
            if let request = PersistedToolReceipt.judgmentRequest(result) {
                let part = "part:" + file.id
                let key = part + ":asks:" + delivery.uuidString.lowercased()
                let shown = try? ProviderToolResultPage.redactedText(request.serialize(pretty: false))
                let evidence = shown?.replacingOccurrences(of: "``", with: "`\\`", options: .literal)
                let happening = Happening(.body, subject: part, door: part, who: "self",
                    words: "\(file.id) needs your judgment on what its \(input["signal"]?.stringValue ?? "own") wake found. The request grants no permission.",
                    once: key, peers: turn.peerSteering?.checkpointSources, elevated: turn.peerSteering?.elevatedSources,
                    shows: evidence.map { String($0.prefix(2_600)) })
                await settle {
                    do { try await Attention.postChecked(happening, dataRoot: dataRoot) }
                    catch { nativeLog("[wake] %@ judgment handoff failed: %@", key, error.localizedDescription) }
                }
            }
        }
        TurnTraceBus.fire(TurnTraceEvent(turnId: wake, kind: "part.wake",
            sessionId: Self.session, surface: "chat",
            payload: .object(["part": .string(file.id), "input": .object(input), "result": Self.outcome(result)]), turn: turn))
    }

    static func settleWake(_ part: String, origin: AbilityStore.WakeOrigin, delivery: UUID, result: JSONValue, dataRoot: URL) async {
        await settle {
            do { try await AbilityStore(dataRoot: dataRoot).settleWake(part: part, origin: origin, delivery: delivery, receipt: result) }
            catch { nativeLog("[wake] what %@'s wake came to was not recorded: %@", part, error.localizedDescription) }
        }
    }

    static func runCarried(_ entry: MyQueue.Entry, engine: NativeAgentEngine, read: LiveFaces.Read? = nil) async -> JSONValue {
        let dataRoot = engine.dataRoot, step = entry.step, handle = entry.item.handle
        guard var planned = DeskStep.plannedAction(step.action)?.objectValue else {
            return .object(["status": .string("refused"), "reason": .string("invalid_action"), "effects": .string("none"),
                "detail": .string("The stored habit is not {action,args?}; repair or drop it with queue.update.")])
        }
        let watching = planned.removeValue(forKey: "watch") != nil
        planned["news"] = nil
        let call: [String: JSONValue]
        if let read {
            call = ["action": .string(read.action), "args": .object(read.args)]
        } else { call = planned }
        let action = call["action"]?.stringValue ?? ""
        let part = action.hasPrefix("authored.") ? String(action.dropFirst(9)) : nil
        let taint = PeerDataTaint(dataRoot: dataRoot, restoring: step.peers + step.elevated)
        taint.keep(line: step.words)
        let run = "habit-" + UUID().uuidString.lowercased()
        let work = "carry." + handle
        var turn = Turn(dataRoot: dataRoot, id: run, run: run, session: Self.session)
            .with(\.envelope, .native(work)).with(\.verifiedSessionID, Self.session)
            .with(\.partID, part).with(\.peerSteering, taint)
            .with(\.ownWork, entry.item.isOwnWork)
            .with(\.fileAccessCeiling, step.fileAccessCeiling ?? .init())
        turn[Unasked.Scheduled.self] = .init(action: ToolNameAliases.actionKey(action), requested: step.actionRequested ?? step.owedToPerson)
        if let refusal = await UnattendedWork.refusal(dataRoot: dataRoot) {
            return await receipt(refusal, call: call, turn: turn, dataRoot: dataRoot)
        }
        let result = await throughOwnDoor(work: work, turn: turn, engine: engine) { door in
            if watching, let refusal = SchedulerJobNormalizer.watchRefusal(action: action,
                input: call["args"]?.objectValue ?? [:], turn: door.turn) {
                throw PartCallError(code: "not_a_read", message: refusal)
            }
            return try await door.perform("app", call)
        }
        let retained = await receipt(result, call: call, turn: turn, dataRoot: dataRoot)
        TurnTraceBus.fire(TurnTraceEvent(turnId: run, kind: "habit.run", sessionId: Self.session, surface: "chat",
            payload: .object(["workIdentity": .string(work), "call": .object(call), "result": Self.outcome(result)]), turn: turn))
        return retained
    }

    static func receipt(_ result: JSONValue, call: [String: JSONValue], turn: Turn, dataRoot: URL) async -> JSONValue {
        guard ToolResult(result).outcome.isFailure, result.objectValue?["dispatch_receipt_id"] == nil else { return result }
        return await ChatToolDispatchTracer.traceUndispatched(turn: turn, tool: "app", input: call, surface: "chat", result: result,
            dataRoot: dataRoot)
    }

    private static func throughOwnDoor(work: String, turn: Turn, engine: NativeAgentEngine, wake: JSONValue? = nil,
        operation: @escaping @Sendable (PartDoor) async throws -> JSONValue) async -> JSONValue {
        let dataRoot = engine.dataRoot
        let client = engine.chatClient(profile: .background)
        AgentOpened.shared.began(turn.id)
        let result = await TurnTraceContext.$turnId.withValue(turn.id) {
            do {
                return try await client.withCurrentChatModel(turn: turn) { turn, admit in
                    try await engine.withPartDoor(envelope: .native(work), turn: turn,
                        wake: wake, admitModel: { turn in
                            guard let turn else { throw PartError.invalid("The model call has no originating turn.") }
                            return try await admit(turn)
                        }) { door in
                        try Task.checkCancellation()
                        return try await operation(door)
                    }
                }
            } catch { return ChatToolOutcome.failure(error: error, tool: "app") }
        }
        await settle { AgentOpened.shared.ended(turn.id, dataRoot: dataRoot) }
        return result
    }

    private static func readsOnly(_ file: AbilityStore.File, dataRoot: URL) throws -> Bool {
        if file.kind == .part, let own = try AppActions.authored(dataRoot: dataRoot, turn: nil).first(where: { $0.id == "authored." + file.id }) {
            return own.read
        }
        let capabilities = JSONValue.stringArray(file.metadata["reach"]?.objectValue?["capabilities"])
        let actions = JSONValue.stringArray(file.metadata["record"]?.objectValue?["actions"])
        let capabilitiesRead = capabilities.allSatisfy { ["app_data_read", "computer_files"].contains($0) || $0.hasPrefix("app_read:") }
        return try capabilitiesRead && actions.allSatisfy { try AppActions.action($0, dataRoot: dataRoot, turn: nil)?.read == true }
    }

    package static func signalPeers(_ payload: [String: JSONValue]) -> [String] {
        switch payload["agent"] {
        case .string(let agent)?:
            return agent.components(separatedBy: ", ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        case .array(let items)?:
            return items.compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        default:
            return []
        }
    }

    package static func habitReadsOnly(_ step: DeskStep, dataRoot: URL) -> Bool {
        if let question = step.question {
            guard let reads = try? LiveFaces.Read.declaration(question["reads"] ?? .null, watching: true), !reads.isEmpty else { return false }
            return reads.values.allSatisfy { read in
                (try? AppActions.action(read.action, dataRoot: dataRoot, turn: nil)?.readOnly(args: read.args)) == true
            }
        }
        guard let call = DeskStep.plannedAction(step.action)?.objectValue,
              let action = call["action"]?.stringValue, !action.isEmpty else { return false }
        let args: [String: JSONValue] = if case .object(let values)? = call["args"] { values } else { [:] }
        do { return try AppActions.action(action, dataRoot: dataRoot, turn: nil)?.readOnly(args: args) == true }
        catch { return false }
    }

    private static func outcome(_ result: JSONValue) -> JSONValue {
        guard case .object(let fields) = result else { return result }
        return .object(fields.filter { ["status", "reason", "detail", "effects", "log", "remedy"].contains($0.key) })
    }

    private static func sense(_ id: String, input: JSONValue, turn: Turn) async throws -> JSONValue {
        let hub = SensesHub.shared
        try await hub.waitUntilReady()
        guard let receiver = hub.runner, let source = hub.source,
              let record = try await hub.registry?.all().first(where: { $0.id == id && $0.status == .on }) else {
            throw SenseFailure(code: "unavailable", message: "Sense \(id) is off, or the senses are not installed.")
        }
        try Task.checkCancellation()
        if case .failed(let failure) = await receiver.run(record, request: .event(input), source: source,
            operation: .init(turn: turn, passive: true)) {
            throw failure
        }
        return .object(["status": .string("ok")])
    }

}

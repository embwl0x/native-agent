import SenseCore
import Synchronization
import MindCore
import ProviderRouting
import Foundation
import NativeAgentShared
import DeskCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import Dispatch
// Blueprint: | `ChatToolDispatchTracer.swift` | One receipt for a call: an action and the tool it stands for, known before anything runs, are one act, and a call made to prepare it is its own; its no keeps owner, words and next step in the receipt, redacted |

package enum ChatToolDispatchTracer {
    private static let running = Mutex<[String: String]>([:])

    static var liveCalls: [String: String] { running.withLock { $0 } }

    enum CheckedRisk: ToolInvocationPart {
        static let unset: (@Sendable (_ act: String?, _ tool: String, _ envelope: SecurityToolEnvelope) -> Void)? = nil
    }

    struct LaunchAct: NativeAgentCore.TurnPart, Sendable {
        let receipt: String, cause: String
        static let unset: LaunchAct? = nil
    }

    final class DoorAct: NativeAgentCore.TurnPart, Sendable {
        typealias Ran = (tool: String, input: [String: JSONValue])
        static let unset: DoorAct? = nil
        let receipt: String?, tool: String
        private let held = Mutex<Ran?>(nil)
        init(receipt: String?, tool: String) {
            self.receipt = receipt
            self.tool = tool
        }

        var ran: Ran? { held.withLock { $0 } }
        func runs(_ tool: String, _ input: [String: JSONValue]) -> Bool {
            held.withLock { ran in
                guard ran == nil else { return false }
                ran = (tool, input)
                return true
            }
        }
        func runsAgain() { held.withLock { $0 = nil } }
    }

    enum OwnCall: ToolInvocationPart { static let unset = false }

    static func isOwnCall(_ tool: String, _ input: [String: JSONValue], turn: Turn) -> Bool {
        guard tool != "app", let door = turn[DoorAct.self], door.receipt == turn.act else { return false }
        return CanonicalToolNameDispatcher.canonical(tool) == door.tool || abilityName(tool: tool, input: input) == door.tool
    }

    private static func ownTool(_ tool: String, _ input: [String: JSONValue], ability: String?, bound: BoundDoorAction?) -> String? {
        guard tool == "app" else { return ability }
        if let bound { return bound.tool.isEmpty || bound.plural != nil && ability == nil ? nil : bound.tool }
        let ran = ToolNameAliases.ranTool(tool, input: input)
        return ran == tool ? ability : ran
    }

    package static func isPreview(tool: String, input: [String: JSONValue]) -> Bool {
        tool == "app" && input["preview"] == .bool(true)
    }

    static func trace(_ pipeline: DoorPipeline, tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        let dataRoot = pipeline.dataRoot
        let turn = turn.with(\.cardCause, turn.cardCause ?? CardCause())
        let ability = Self.abilityName(tool: tool, input: input)
        if turn[DreamPart.Key.self] != nil {
            return try await pipeline.checkProvenance(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        }
        if turn.doorPreview != nil {
            let result = try await pipeline.checkProvenance(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
            if tool == "app", let fields = result.objectValue, let execution = fields["execution"]?.stringValue {
                let page = fields["page"]?.stringValue.map { page in
                    fields["item"]?.stringValue.map { page + "/" + $0 } ?? page
                }
                if let action = invocation[BoundDoorAction.self]?.previewRead?.id ?? (input["find"]?.stringValue == nil ? page : "find") {
                    await TurnTracePersistLane(dataRootOverride: dataRoot).previewRead(action, execution: execution,
                        status: fields["status"], surface: surface, turn: turn)
                }
            }
            return result
        }
        if invocation[Hand.Body.self], turn.act != nil {
            turn[DoorAct.self]?.runsAgain()
            return try await pipeline.checkProvenance(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        }
        if invocation[OwnCall.self], let door = turn[DoorAct.self], door.receipt == turn.act, door.runs(tool, input) || ability != nil {
            return try await pipeline.checkProvenance(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        }
        let hand = invocation[Hand.Run.self]
        let actionID = invocation[BoundDoorAction.self]?.actionID
        let launchTool = AppRelaunch.receiptTool(tool, action: actionID)
        if pipeline.policy.traceOnlyAbilities, ability == nil, launchTool == nil {
            return try await pipeline.checkProvenance(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        }
        if let value = invocation.valueCall, value.id == ability, turn.act == nil {
            return await bodyCall(value.id, pipeline, tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        }
        let startNs = DispatchTime.now().uptimeNanoseconds
        let startedAt = Date()
        let receiptID = UUID().uuidString.lowercased()
        let target: Result<AbilityTarget?, Error>
        do { target = .success(try await Self.abilityTarget(named: ability, input: input, turn: turn, dataRoot: dataRoot)) }
        catch { target = .failure(error) }
        let parent = turn.act
        running.withLock { $0[receiptID] = turn.id }
        defer { running.withLock { $0[receiptID] = nil } }
        await Self.fireBusEvent(dataRoot: dataRoot, turn: turn,
            tool: tool, input: input, surface: surface,
            phase: "begin", status: "running", durationMs: nil, result: nil, resultView: nil,
            evidence: Self.dispatchEvidence(turn: turn, tool: tool, input: input, status: "running", result: nil, receiptID: receiptID, actionID: actionID),
            parent: parent
        )
        var inner = turn.with(\.act, receiptID)
        inner[AbilityStore.RunSteering.self] = (try? target.get()).map { .init(id: $0.id, steeredBy: turn.steeringStamp()) }
        let steps = ActSteps(turnID: turn.id, id: receiptID, script: tool == "app" && input["script"] != nil)
        inner[ActSteps.self] = steps
        let own = ownTool(tool, input, ability: ability, bound: invocation[BoundDoorAction.self]).map { DoorAct(receipt: receiptID, tool: $0) }
        inner[DoorAct.self] = own
        let door = tool == "app" ? own : nil
        let binding = try? AppActionBinding.action(tool: tool, input: input, turn: turn)
        let asked = ActDid.asked(tool, input: input, ability: ability, binding: binding)
        let codeRead = turn.reach.isCode && binding?.readOnly(args: input["args"]?.objectValue ?? [:]) == true
        if launchTool != nil { inner[LaunchAct.self] = .init(receipt: receiptID, cause: parent ?? turn.id) }
        let held = inner
        let checkedRisk = Mutex<(id: String, risk: String)?>(nil)
        var tracedInvocation = invocation
        tracedInvocation[CheckedRisk.self] = { act, checkedTool, envelope in
            if act == receiptID, checkedTool == tool || checkedTool == door?.ran?.tool { checkedRisk.withLock { $0 = (envelope.id, envelope.risk) } }
        }
        let dispatched: JSONValue
        do {
            dispatched = ChatToolOutcome.normalizedFailure(try await pipeline.checkProvenance(
                tool: tool, input: input, surface: surface, turn: held,
                invocation: tracedInvocation), tool: tool,
                throughAppDoor: invocation.appDoor != nil)
        } catch {
            let given = hand?.given(for: input) ?? input
            let failure = await settleTrace {
                let failure = await Self.settleAbilityRefusal(ChatToolOutcome.failure(error: error, tool: tool), target: target,
                    turn: turn, receiptID: receiptID, at: startedAt, dataRoot: dataRoot)
                let reply = ToolResult(failure)
                let verdict = reply.outcome
                let status = Self.terminalStatus(failure, verdict: verdict, threw: true)
                let act = ActSaid(asked, result: failure)
                let evidence = Self.dispatchEvidence(turn: turn, tool: tool, input: given, status: status, result: failure, act: act,
                    receiptID: receiptID, actionID: actionID, verdict: verdict)
                await Self.recordCompletion(dataRoot: dataRoot, turn: turn,
                    tool: tool, input: given, surface: surface,
                    status: status, startNs: startNs,
                    receiptID: receiptID, evidence: evidence,
                    result: failure, act: act, verdict: verdict, parent: parent,
                    ran: door?.ran, checkedRisk: checkedRisk.withLock { $0 }, hand: hand?.hand,
                    errorClass: "dispatch_threw",
                    errorDetail: ChatToolOutcome.failureDetail(error: error)
                )
                return failure
            }
            if ability != nil, case .object(var fields) = failure {
                fields["dispatch_receipt_id"] = .string(receiptID)
                fields["dispatch_receipt_source"] = .string("detail")
                ActSaid(asked, result: failure).write(on: &fields)
                return .object(fields)
            }
            throw error
        }
        let given = hand?.given(for: input) ?? input
        return await settleTrace {
            let result = await Self.settleAbilityRefusal(dispatched, target: target, turn: turn, receiptID: receiptID, at: startedAt, dataRoot: dataRoot)
            let reply = ToolResult(result)
            let verdict = reply.outcome
            let ok = ChatToolOutcome.outputLooksSuccessful(result, verdict: verdict)
            let status = Self.terminalStatus(result, verdict: verdict)
            let failureShaped = !ok && status != "waiting"
            let act = ActSaid(asked, result: result)
            var evidence = Self.dispatchEvidence(turn: turn, tool: tool, input: given, status: status, result: result, act: act,
                receiptID: receiptID, actionID: actionID, verdict: verdict)
            if codeRead { evidence["reader"] = .string("code") }
            await Self.recordCompletion(dataRoot: dataRoot, turn: turn,
                tool: tool, input: given, surface: surface,
                status: status, startNs: startNs,
                receiptID: receiptID, evidence: evidence,
                result: result, act: act, verdict: verdict, parent: parent, steps: steps,
                ran: door?.ran, checkedRisk: checkedRisk.withLock { $0 }, hand: hand?.hand,
                errorClass: failureShaped ? ChatToolOutcome.receiptFailureClass(result, verdict: verdict) : nil,
                errorDetail: failureShaped ? ChatToolOutcome.failureDetail(result) : nil
            )
            guard case .object(var output) = reply.payload else { return reply.payload }
            output["dispatch_receipt_id"] = .string(receiptID)
            output["dispatch_receipt_source"] = .string("detail")
            act.write(on: &output)
            return .object(output)
        }
    }

    static func settleTrace(_ completion: @escaping @Sendable () async -> JSONValue) async -> JSONValue {
        let turnID = TurnTraceContext.turnId, bus = TurnTraceContext.bus, origin = TurnTraceContext.automaticOrigin
        let destination = TurnTraceContext.destinationId, thread = TurnTraceContext.threadId
        return await settle {
            await TurnTraceContext.$turnId.withValue(turnID) {
                await TurnTraceContext.$bus.withValue(bus) {
                    await TurnTraceContext.$automaticOrigin.withValue(origin) {
                        await TurnTraceContext.$destinationId.withValue(destination) {
                            await TurnTraceContext.$threadId.withValue(thread, operation: completion)
                        }
                    }
                }
            }
        }
    }

    package static func abilityName(tool: String, input: [String: JSONValue]) -> String? {
        let action = tool == "app" ? input["action"]?.stringValue : tool
        guard let action else { return nil }
        if action == "ability.resume" { return action }
        if let id = ToolNameAliases.authoredTool(action) { return id }
        let declared = AppActionBinding.declaredBinding(action)
        if declared == nil, tool == "app" { return action }
        let target = declared?.tool ?? action
        guard !target.isEmpty, !target.contains("."), !ToolDispatcher.nativeCanonicalToolNames.contains(target) else { return nil }
        return target
    }

    private struct AbilityTarget: Sendable { let id: String; let version: String }

    @concurrent private static func abilityTarget(named: String?, input: [String: JSONValue], turn: Turn, dataRoot: URL) async throws -> AbilityTarget? {
        guard let named else { return nil }
        if named == "ability.resume" {
            let args = input["args"]?.objectValue ?? input
            guard let runID = args["run_id"]?.stringValue,
                  runID.range(of: "^run-[0-9a-f]{8}$", options: .regularExpression) != nil else { return nil }
            let run = try await PartRunStore.read(runID, root: dataRoot)
            guard let id = run["skill"]?.stringValue, let version = run["digest"]?.stringValue else {
                throw ToolFailureError("The refused resume has no ability identity in its saved checkpoint.", effects: .none)
            }
            return AbilityTarget(id: id, version: version)
        }
        let binding = try AppActionBinding.action(input: ["action": .string(named)], turn: turn)
        let reference: String
        if let binding, !binding.tool.isEmpty { reference = binding.tool } else { reference = named }
        guard let row = try Parts(root: dataRoot).row(reference) else { return nil }
        guard let id = row["id"]?.stringValue, let version = row["codeFingerprint"]?.stringValue else {
            throw ToolFailureError("Ability \(reference) has no selected version for this refusal's accounting.", effects: .none)
        }
        return AbilityTarget(id: id, version: version)
    }

    @concurrent private static func settleAbilityRefusal(_ result: JSONValue, target: Result<AbilityTarget?, Error>, turn: Turn,
        receiptID: String, at: Date, dataRoot: URL) async -> JSONValue {
        guard ToolResult(result).outcome.isFailure else { return result }
        var fields = result.objectValue ?? [:]
        if fields["ability_run"]?.objectValue != nil { return result }
        if fields["result"]?.objectValue?["ability_run"]?.objectValue != nil { return result }
        if fields["accounting_error"] != nil { return result }
        fields["checker"] = fields["checker"] ?? .string("dispatch")
        do {
            guard let target = try target.get(), target.id != DreamPart.id else { return .object(fields) }
            fields["dispatch_receipt_id"] = .string(receiptID)
            return await AbilityStore(dataRoot: dataRoot).settleRun(id: target.id, version: target.version,
                receipt: .object(fields), input: nil, turn: turn, at: at)
        } catch {
            fields["accounting_error"] = .string(error.localizedDescription)
            return .object(fields)
        }
    }

    @discardableResult
    package static func traceUndispatched(turn: Turn, tool: String, input: [String: JSONValue], surface: String, result: JSONValue,
        dataRoot: URL, at: Date = Date(), startNs: UInt64 = DispatchTime.now().uptimeNanoseconds, threw: Bool = true) async -> JSONValue {
        if turn.doorPreview != nil || isPreview(tool: tool, input: input) || turn[DreamPart.Key.self] != nil { return result }
        let receiptID = UUID().uuidString.lowercased()
        let ability = abilityName(tool: tool, input: input)
        if ability == nil {
            let verdict = ToolResult(result).outcome
            let status = terminalStatus(result, verdict: verdict, threw: true)
            let view = await resultView(turn: turn, tool: tool, input: input, result: result, receiptID: receiptID, dataRoot: dataRoot)
            var evidence = dispatchEvidence(turn: turn, tool: tool, input: input, status: status, result: result, act: ActSaid(nil, result: result),
                receiptID: receiptID, verdict: verdict)
            if view.failed { evidence["result_retention_failed"] = .bool(true) }
            await fireBusEvent(dataRoot: dataRoot, turn: turn, tool: tool, input: input, surface: surface, phase: "end", status: status, durationMs: nil,
                result: result, resultView: view, evidence: evidence, parent: nil)
            return result
        }
        let target: Result<AbilityTarget?, Error>
        do { target = .success(try await abilityTarget(named: ability, input: input, turn: turn, dataRoot: dataRoot)) }
        catch { target = .failure(error) }
        let result = await settleAbilityRefusal(result, target: target, turn: turn, receiptID: receiptID, at: at, dataRoot: dataRoot)
        let verdict = ToolResult(result).outcome
        let status = terminalStatus(result, verdict: verdict, threw: threw)
        let act = ActSaid(nil, result: result)
        let evidence = dispatchEvidence(turn: turn, tool: tool, input: input, status: status, result: result, act: act, receiptID: receiptID,
            verdict: verdict)
        await recordCompletion(dataRoot: dataRoot, turn: turn, tool: tool, input: input, surface: surface, status: status, startNs: startNs,
            receiptID: receiptID, evidence: evidence, result: result, act: act, verdict: verdict, parent: turn.act,
            errorClass: ChatToolOutcome.receiptFailureClass(result, verdict: verdict),
            errorDetail: ChatToolOutcome.failureDetail(result))
        var fields = result.objectValue ?? [:]
        fields["dispatch_receipt_id"] = .string(receiptID)
        fields["dispatch_receipt_source"] = .string("detail")
        act.write(on: &fields)
        return .object(fields)
    }

    @concurrent static func resultView(turn: Turn, tool: String, input: [String: JSONValue], result: JSONValue,
        receiptID: String?, dataRoot: URL) async -> ProviderToolResultPage.View {
        await retainedResult(turn: turn, tool: tool, input: input, result: result, receiptID: receiptID, dataRoot: dataRoot).view
    }

    @concurrent private static func retainedResult(turn: Turn, tool: String, input: [String: JSONValue], result: JSONValue,
        receiptID: String?, dataRoot: URL, keeping: Int = ProviderToolResultRecoveryStore.maxBodyUTF8Bytes)
        async -> (view: ProviderToolResultPage.View, retained: JSONValue?) {
        do {
            let ran = ToolNameAliases.ranTool(tool, input: input)
            func redact(_ result: JSONValue) -> JSONValue {
                ChatToolJSONRedaction.redactedAnswer(MacInjectionResultRedaction.redacted(tool: ran,
                    result: MacScreenViewResultRedaction.redacted(tool: ran, result: result), turn: turn), tool: tool, input: input)
            }
            var redacted = redact(result)
            if case .object(var fields) = redacted {
                if let receiptID {
                    fields["dispatch_receipt_id"] = .string(receiptID)
                    fields["dispatch_receipt_source"] = .string("detail")
                } else if fields["reason"] == .string("continuation_settlement_failed"),
                          let receipt = result.objectValue?["receipt"] {
                    fields["receipt"] = redact(receipt)
                }
                redacted = .object(fields)
            }
            let source = ProviderToolResultPage.Source(ChatSecretRedactor.redactText(try redacted.serialize(pretty: false)))
            let view = await ProviderToolResultPage.project(toolName: tool, source: source,
                dataRoot: dataRoot, turn: turn,
                originalResultClass: ChatToolOutcome.exactResultClass(result), appDoor: true,
                inlineLimit: TurnTraceEvent.toolResultInlineUTF8Bytes, includeSections: false, call: (tool, input), receipt: result, keeping: keeping)
            return (view, source.parsed)
        } catch {
            let cause = String(error.localizedDescription.prefix(300))
            return (.init(content: "The result could not be encoded for retention: \(cause). Inspect its effect before repeating it.",
                recovery: nil, failed: true), nil)
        }
    }

    private static func fireBusEvent(dataRoot: URL, turn: Turn,
        tool: String,
        input: [String: JSONValue],
        surface: String,
        phase: String,
        status: String,
        durationMs: Int?,
        result: JSONValue?,
        resultView: ProviderToolResultPage.View?,
        evidence: [String: JSONValue],
        parent: String?,
        ran: DoorAct.Ran? = nil,
        account: JSONValue? = nil,
        recordedAt: Date = Date()
    ) async {
        var payload: [String: JSONValue] = [
            "name": .string(tool),
            "phase": .string(phase),
            "status": .string(status),
            "receipt": .object(evidence),
            "argKeys": .array(input.keys.sorted().map { .string($0) }),
            "args": .string(Self.argumentPreview(
                .object(MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn))
            )),
        ]
        payload["callID"] = evidence["id"]
        if let durationMs { payload["durationMs"] = .int(Int64(durationMs)) }
        if let ran { payload["ran"] = .string(ran.tool) }
        if let parent { payload["parentId"] = .string(parent) }
        if let invocationID = turn.invocationID { payload["invocationID"] = .string(invocationID) }
        if let origin = TurnTraceContext.automaticOrigin { payload["automaticOrigin"] = .string(origin) }
        let shown = ToolNameAliases.shown(tool, input: .object(input)).name
        if shown != tool { payload["shown"] = .string(shown) }
        if let step = MacChatTurnActivityBoundary.sanitized(ToolNameAliases.stepWords(tool, input: .object(input))) { payload["step"] = .string(step) }
        if phase == "end", status == "ok", let place = AppActionBinding.faceLink(tool, input: .object(input)) { payload["face"] = .string(place) }
        else if phase == "end", let host = (ran?.input ?? input)["url"]?.stringValue.flatMap(URL.init(string:))?.host { payload["target"] = .string(host) }
        if (ran?.tool ?? tool) == "act", case .object(let answer)? = result,
           case .object(let detail)? = (ran == nil ? answer : answer["result"]?.objectValue ?? answer)["detail"],
           let changed = detail["owner_front_changed"] {
            payload["user_front_changed"] = changed
        }
        if let result {
            if status == "failed" || status == "cancelled" {
                payload.merge(Self.failureFields(result)) { _, field in field }
                payload["errorDetail"] = ChatToolOutcome.failureDetail(result).map(JSONValue.string)
            }
            payload["result"] = resultView.map { JSONValue.string($0.content) }
            payload["result_recovery"] = resultView?.recovery
        }
        if phase == "end" {
            payload[TurnTraceEvent.calledKey] = Self.called(turn: turn, tool: tool, input: input, payload: payload, dataRoot: dataRoot)
        }
        var event = TurnTraceEvent(
            turnId: turn.id, ts: recordedAt, kind: "tool.dispatch",
            sessionId: traceSessionID(turn: turn, input), surface: surface, payload: .object(payload), turn: turn
        )
        event.actAccount = account
        if TurnTraceContext.turnId != nil { TurnTraceBus.fire(event, on: TurnTraceContext.bus ?? .shared) }
        else if phase == "end" { await TurnTracePersistLane(dataRootOverride: dataRoot).append(event) }
        if phase == "end", status == "ok" {
            Self.fireFileTouchEvent(turn: turn, tool: ran?.tool ?? tool, input: ran?.input ?? input, surface: surface, status: status)
        }
    }

    private static let fileToolModes: [String: String] = [
        "read_file": "read",
        "file_excerpt": "read",
        "list_dir": "read",
        "list_directory": "read",
        "grep": "read",
        "git_status": "read",
        "git_diff": "read",
        "git_log": "read",
        "repo_dirty_summary": "read",
        "write_file": "write",
        "move_file": "write",
        "copy_file": "write",
        "file_write": "write",
        "apply_patch": "write",
    ]

    private static let pathArgKeys: [String] = ["path", "destination", "dir", "directory", "file", "filepath", "file_path"]

    private static func fireFileTouchEvent(turn: Turn,
        tool: String,
        input: [String: JSONValue],
        surface: String,
        status: String
    ) {
        guard TurnTraceContext.turnId != nil else { return }
        guard let mode = fileToolModes[tool] else { return }
        var paths: [String] = []
        for key in pathArgKeys {
            if case .string(let p)? = input[key], !p.isEmpty {
                paths.append(ChatSecretRedactor.redactText(p))
            }
        }
        var payload: [String: JSONValue] = [
            "tool": .string(tool),
            "mode": .string(mode),
            "status": .string(status),
            "paths": .array(paths.map { .string($0) }),
        ]
        payload["pathCount"] = .int(Int64(paths.count))
        TurnTraceBus.fireFromContext(
            kind: "file.touch",
            sessionId: traceSessionID(turn: turn, input),
            surface: surface,
            payload: .object(payload),
            turn: turn
        )
    }

    private static func traceSessionID(turn: Turn, _ input: [String: JSONValue]) -> String? {
        if turn.origin?.surface == AgentBridgeSurface.id { return ChatToolSessionInjection.currentSession(turn: turn) }
        let sessionID = ChatToolSessionInjection.explicitSessionId(in: input)
        return sessionID.isEmpty ? turn.session : sessionID
    }

    private static func failureFields(_ result: JSONValue) -> [String: JSONValue] {
        guard case .object(let object) = result else { return [:] }
        var fields: [String: JSONValue] = [:]
        for key in ["status", "failure_code", "code", "reason", "checker", "remedy", "argument_path", "error", "detail", "message"] {
            guard let original = object[key] else { continue }
            let value = TurnTraceRedactor.redactValue(original)
            let target = key == "status" ? "result_status" : key
            switch value {
            case .null, .bool, .int, .double: fields[target] = value
            default:
                let raw: String?
                if case .string(let text) = value { raw = text }
                else { raw = try? value.serialize(pretty: false) }
                guard let raw else { continue }
                let redacted = ChatSecretRedactor.redactText(raw)
                fields[target] = .string(redacted.count <= 300 ? redacted : String(redacted.prefix(299)) + "…")
            }
        }
        return fields
    }

    static func terminalStatus(_ result: JSONValue, verdict: ChatToolOutcome.ExactResultClass, threw: Bool = false) -> String {
        if verdict == .cancelled { return verdict.rawValue }
        if threw { return "failed" }
        if ChatToolOutcome.isWaitingOnPerson(result, verdict: verdict) || ChatToolOutcome.permissionCardIsUp(result) { return "waiting" }
        return ChatToolOutcome.statusWord(result, verdict: verdict)
    }

    private static func dispatchEvidence(turn: Turn,
        tool: String, input: [String: JSONValue], status: String, result: JSONValue?, act: ActSaid? = nil, receiptID: String,
        actionID: String? = nil, verdict: ChatToolOutcome.ExactResultClass? = nil
    ) -> [String: JSONValue] {
        let action = actionID ?? (tool == "app" ? input["action"]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            : ToolNameAliases.appAction(tool))
        let label = action ?? input["action"]?.stringValue ?? tool
        var fields: [String: JSONValue] = [
            "id": .string(receiptID),
            "source": .string("detail"),
            "action": .string(ChatSecretRedactor.redactText(String(label.prefix(512)))),
            "preview": .bool(input["preview"] == .bool(true)),
            "status": .string(status),
        ]
        fields["model"] = (turn.admission?.model).map(JSONValue.string)
        act?.write(on: &fields)
        fields[ActCame.key] = fields[ActCame.key]?.stringValue.map { .string(ChatSecretRedactor.redactText(String($0.prefix(300)))) }
        if let card = turn.cardCause?.card { fields["cause"] = .object(["card": .string(card)]) }
        fields["reasoningEffort"] = (turn.admission?.reasoningEffort).map(JSONValue.string)
        if let result {
            let reply = ToolResult(result)
            if status == "failed" || status == "cancelled" { fields.merge(failureFields(result)) { _, field in field } }
            let preview = if case .object(let object) = result { (reply.said("preview") && reply.status == object["status"]?.stringValue)
                || object["execution"] == .string("preview") } else { false }
            fields["resultClass"] = .string(preview ? "preview" : (verdict ?? reply.outcome).rawValue)
            if status == "ok", let detail = ChatToolOutcome.explanation(result) {
                fields["outcomeDetail"] = .string(String(detail.prefix(160)))
            }
            var evidence = receiptFields(result)
            if let action, let resultFields = result.objectValue, resultFields["world_evidence"]?.objectValue?["action"] == .string(action),
               let world = resultFields["world"]?.stringValue, ["observed", "mismatch", "unknown"].contains(world),
               var compact = evidence.objectValue {
                fields["world"] = .string(world)
                compact["world"] = .string(world)
                evidence = .object(compact)
            }
            var truncated: [String: JSONValue] = ["_truncated": .bool(true)]
            truncated["world"] = fields["world"]
            truncated["message_facts"] = evidence.objectValue?["message_facts"] ?? evidence.objectValue?["result"]?.objectValue?["message_facts"]
            fields["resultReceipt"] = (try? evidence.serializedData(pretty: false).count).map { $0 <= 6_144 } == true
                ? evidence : .object(truncated)
        }
        return fields
    }

    static func receiptFields(_ value: JSONValue, forAccount: Bool = false) -> JSONValue {
        switch value {
        case .object(let object):
            var fields: [String: JSONValue] = [:]
            for key in ["world", "id", "receipt_id", "run_id", "runId", "job_id", "message_id", "session_id", "handle",
                        "status", "outcome", "final_status", "preview", "effects", "execution", "read_only", "skill", "would_card", "approver",
                        "ability", "version", "at", "reason", "checker", "detail", "message", "dispatch_receipt_id",
                            "preview_scope", "exit_code", "timed_out",
                        "result_handle", "result_ref", "read_ref", "digest", "sha256", "has_more", "next_offset", "next", "runsPath", "report_id",
                        "index", "model", "model_id", "reasoning_effort", "reasoningEffort", "provider"] {
                if forAccount, case .string(let text)? = object[key] { fields[key] = .string(text) }
                else { fields[key] = object[key].flatMap(receiptScalar) }
            }
            let exchanges = object["exchanges"]?.arrayValue
            let single = exchanges?.count == 1 ? exchanges?.first?.objectValue?["message_facts"] : nil
            if case .object(let facts)? = object["message_facts"] ?? single {
                var kept: [String: JSONValue] = [:]
                for key in ["accepted", "departure", "reached", "read"] {
                    guard case .object(let fact)? = facts[key] else { continue }
                    kept[key] = .object(fact.filter { ["state", "id", "boundary"].contains($0.key) }.compactMapValues(receiptScalar))
                }
                kept["standing"] = facts["standing"].flatMap(receiptScalar)
                kept["id"] = facts["id"].flatMap(receiptScalar)
                if case .object(let locator)? = facts["read_with"], let action = locator["action"].flatMap(receiptScalar),
                   case .object(let args)? = locator["args"] {
                    let identity = args.filter { ["agent", "conversation", "exchange", "message_id", "session_id"].contains($0.key) }
                    kept["read_with"] = TurnTraceRedactor.redactValue(.object(["action": action,
                        "args": .object(identity.compactMapValues(receiptScalar))]))
                }
                fields["message_facts"] = .object(kept)
            }
            if forAccount {
                fields["execution"] = nil
                for key in ["changed", "world_evidence", "left_behind", "checks_not_run",
                            "error", "failure_code", "readback_failure", "returned"] {
                    fields[key] = object[key]
                }
                if let side = object["side_effects"]?.objectValue {
                    let observed = side.filter { $0.key != "not_observed" && $0.value != .array([]) }
                    if !observed.isEmpty { fields["side_effects"] = .object(observed) }
                } else {
                    fields["side_effects"] = object["side_effects"]
                }
            } else if case .array(let checks)? = object["checks_not_run"] {
                fields["checks_not_run"] = .array(checks.prefix(8).compactMap { check in
                    guard case .string(let text) = check else { return nil }
                    return .string(ChatSecretRedactor.redactText(String(text.prefix(160))))
                })
                if checks.count > 8 { fields["checks_not_run_omitted"] = .int(Int64(checks.count - 8)) }
            }
            if !forAccount, let ran = object["ran"]?.arrayValue?.compactMap(\.stringValue) ?? MacChatTurnActivityBoundary.called(object["calls"]) {
                fields["ran"] = .array(ran.prefix(24).map { .string(ChatSecretRedactor.redactText(String($0.prefix(120)))) })
            }
            if let remedy = object["remedy"] { fields["remedy"] = TurnTraceRedactor.redactValue(remedy) }
            for key in ["execution", "receipt", "result", "error", "stopped", "detail", "workers", "results", "outputs", "agents", "routing",
                        "synthesis", "next", "ability_run"] {
                if forAccount && key == "error" { continue }
                guard let field = object[key], field.objectValue != nil || field.arrayValue != nil else { continue }
                let kept = receiptFields(field, forAccount: forAccount)
                if !forAccount || kept != .object([:]) { fields[key] = kept }
            }
            return .object(fields)
        case .array(let values): return .array(values.map { receiptFields($0, forAccount: forAccount) })
        default: return .null
        }
    }

    private static func receiptScalar(_ value: JSONValue) -> JSONValue? {
        switch value {
        case .string(let text) where text.utf8.count <= 512: return .string(ChatSecretRedactor.redactText(text))
        case .bool, .int, .double, .null: return value
        default: return nil
        }
    }

    private static let changedLimit = 64

    private static func about(result: JSONValue, tool: String, input: [String: JSONValue], turn: Turn) -> [Experience.Claim] {
        var changed: [Experience.Ref] = []
        func named(_ value: JSONValue) {
            switch value {
            case .object(let fields):
                for key in fields.keys.sorted() where changed.count < changedLimit {
                    guard let field = fields[key] else { continue }
                    let names = key == "handle" || key == "id" || key.hasSuffix("_id") || key.hasSuffix("Id")
                    if names, key != "dispatch_receipt_id", let id = field.scalarText, !id.isEmpty, id.utf8.count <= 512 {
                        let ref = Experience.Ref(source: key, id: id)
                        if !changed.contains(ref) { changed.append(ref) }
                    } else { named(field) }
                }
            case .array(let values): for value in values where changed.count < changedLimit { named(value) }
            default: break
            }
        }
        let ran = ToolNameAliases.ranTool(tool, input: input)
        named(TurnTraceRedactor.redactValue(MacInjectionResultRedaction.redacted(tool: ran,
            result: MacScreenViewResultRedaction.redacted(tool: ran, result: result), turn: turn)))
        var claims = changed.isEmpty ? [] : [Experience.Claim(claim: "changed", evidence: changed)]
        let said = MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn)
        if let reason = (said["args"]?.objectValue ?? said)["reason"]?.trimmedString {
            claims.append(.init(claim: "reason: " + String(ChatSecretRedactor.redactText(reason).prefix(500)), evidence: changed))
        }
        return claims
    }

    private static func argumentPreview(_ value: JSONValue) -> String {
        let limit = 500
        let reply = ToolResult(value)
        var value = value
        if case .object(let fields) = value, reply.said("preview"), reply.status == fields["status"]?.stringValue {
            var compact = fields.filter { ["status", "effects", "execution", "would_card", "approver", "preview_scope"].contains($0.key) }
            if case .array(let checks)? = fields["checks_not_run"] {
                compact["checks_not_run"] = .array(checks.prefix(2).compactMap { check in
                    if case .string(let text) = check { .string(String(text.prefix(40))) } else { nil }
                })
                if checks.count > 2 { compact["checks_not_run_omitted"] = .int(Int64(checks.count - 2)) }
            }
            value = .object(compact)
        }
        let raw: String
        if let data = try? TurnTraceRedactor.redactValue(value).serializedData(pretty: false),
           let s = String(data: data, encoding: .utf8) {
            raw = ChatSecretRedactor.redactText(s)
        } else {
            raw = "[unserializable]"
        }
        guard raw.count > limit else { return raw }
        return String(raw.prefix(limit)) + "…[+\(raw.count - limit) chars]"
    }

    private static func recordCompletion(dataRoot: URL, turn: Turn,
        tool: String,
        input: [String: JSONValue],
        surface: String,
        status: String,
        startNs: UInt64,
        receiptID: String,
        evidence: [String: JSONValue],
        result: JSONValue,
        act: ActSaid,
        verdict: ChatToolOutcome.ExactResultClass,
        parent: String?,
        steps: ActSteps? = nil,
        ran: DoorAct.Ran? = nil,
        checkedRisk: (id: String, risk: String)? = nil,
        hand: Hand? = nil,
        errorClass: String? = nil,
        errorDetail: String? = nil
    ) async {
        let (resultView, retained) = await Self.retainedResult(turn: turn, tool: tool, input: input, result: result, receiptID: receiptID, dataRoot: dataRoot,
            keeping: evidence["reader"] == nil ? ProviderToolResultRecoveryStore.maxBodyUTF8Bytes : Reach.recorded)
        let durationMs = Int((DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000)
        let recordedAt = Date()
        let projected = evidence["resultClass"] == .string("preview") ? ChatToolOutcome.ExactResultClass.unknown : verdict
        let ok = projected == .succeeded
        let waiting = status == "waiting"
        let outcome = ok ? "completed" : waiting ? "waiting" : projected.rawValue
        var receiptEvidence = evidence
        receiptEvidence["surface"] = .string(surface)
        receiptEvidence["target"] = .string(tool)
        receiptEvidence["decision"] = .string("attempted")
        receiptEvidence["outcome"] = .string(outcome)
        receiptEvidence["risk"] = .string(checkedRisk?.risk ?? CanonicalToolRisk.unavailable.rawValue)
        if !ok, receiptEvidence["reason"] == nil {
            receiptEvidence["reason"] = .string(waiting ? "waiting on you" : "tool dispatch \(outcome)")
        }
        if let checkedRisk { receiptEvidence["consent_id"] = .string(checkedRisk.id) }
        if !ok && !waiting {
            if let errorClass, !errorClass.isEmpty { receiptEvidence["errorClass"] = .string(errorClass) }
            if let errorDetail, !errorDetail.isEmpty { receiptEvidence["errorDetail"] = .string(errorDetail) }
        }
        receiptEvidence["hand"] = hand.map { .string($0.mark) }
        if resultView.failed { receiptEvidence["result_retention_failed"] = .bool(true) }
        let account = ok && status == "ok" && evidence["preview"] == .bool(false)
            ? actAccount(tool: tool, input: input, turn: turn, evidence: evidence, retained: retained, act: act, steps: steps,
                        started: recordedAt.addingTimeInterval(-Double(durationMs) / 1_000), dataRoot: dataRoot) : nil
        await Self.fireBusEvent(dataRoot: dataRoot, turn: turn,
            tool: tool, input: input, surface: surface, phase: "end",
            status: status, durationMs: durationMs, result: result, resultView: resultView,
            evidence: receiptEvidence, parent: parent, ran: ran, account: account, recordedAt: recordedAt
        )
        if let account, let enclosing = turn[ActSteps.self], enclosing.id == parent, enclosing.turnID == turn.id {
            enclosing.include(account, result: result, act: act, receiptID: receiptID)
        }
        guard !Self.isPreview(tool: tool, input: input) else { return }
        guard case .string(let action)? = evidence["action"] else { return }
        if AppRelaunch.receiptTool(tool, action: action) != nil {
            do {
                if try await ExperienceStore.at(dataRoot).experience(receiptID)?.owes[AppRelaunch.receiptObligation] != nil { return }
            } catch {
                ModuleLog.app("[launch] Could not read the dispatch receipt: %@", error.localizedDescription)
                return
            }
        }
        let reply = ToolResult(result)
        let effects = reply.effects.flatMap { Experience.Effects(rawValue: $0.rawValue) }
        var lived = Experience(id: receiptID, kind: .act, cause: parent.map { [$0, turn.id] } ?? [turn.id],
                             evidence: [.init(source: "detail", id: receiptID)],
                             outcome: .init(domain: action, status: status, effects: effects), steeredBy: turn.steeringStamp())
        if let origin = TurnTraceContext.automaticOrigin { lived.evidence.append(.init(source: ExperienceStore.automaticSource, id: origin)) }
        if let hand { lived.evidence.append(.init(source: ExperienceStore.handSource, id: hand.mark)) }
        lived.evidence += turn.lessons.sorted().map { Experience.Ref(source: ExperienceStore.lessonSource, id: $0) }
        if status == "failed", let code = KnowHow.missed(result) {
            lived.evidence.append(.init(source: ExperienceStore.failureSource, id: code))
        }
        if effects == .occurred { lived.claims = Self.about(result: result, tool: tool, input: input, turn: turn) }
        ExperienceStore.record(dataRoot, receiptID, [.begin(lived)])
    }
}

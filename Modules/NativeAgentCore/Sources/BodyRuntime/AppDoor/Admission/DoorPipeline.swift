import SenseCore
import MacNerves
import MindCore
import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ProviderRouting
// Blueprint: | `DoorPipeline.swift` | Judge a bound call under the file ceiling, Trust, replay and approvals |

public struct DoorPolicy: Sendable {
    let fileAccess: String
    let approvalFiler: (any ApprovalFiler)?
    let verifiedSessionId: String?
    let approvedReplay: ApprovedChatToolReplay?
    let traceOnlyAbilities: Bool
    let work: ChatTurnWork
    enum SurfaceProfile: Sendable {
        case ordinary
        case contact(AgentConversationContext)
    }
    let surfaceProfile: SurfaceProfile
    let includeAppOwnedTools: Bool

    func scoping(_ invocation: ChatToolInvocation) -> ChatToolInvocation {
        switch surfaceProfile {
        case .ordinary: invocation
        case .contact(let conversation): invocation.serving(conversation: conversation)
        }
    }
}

public struct DoorPipeline: ToolDispatchClient {
    let policy: DoorPolicy
    let endpoint: any ToolDispatchClient
    let jobStore: AgentJobStore
    let securityCenter: SecurityCenter
    let injectionApprovalVerifier: ApprovalInboxInjectionApprovalVerifier
    let approvedReplayVerifier: ApprovalInboxApprovedReplayVerifier
    public var includeAppOwnedTools: Bool { policy.includeAppOwnedTools }
    var dataRoot: URL { securityCenter.dataRoot }

    public func preApprovalRefusal(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue], surface: String) async -> JSONValue? {
        let turn = turn.with(\.fileAccess, policy.fileAccess)
        do {
            if let refusal = try PermissionLaw.requestFileAccessRefusal(tool: tool, input: input, turn: turn) {
                return ChatToolOutcome.failure(error: refusal, tool: tool)
            }
        } catch { return ChatToolOutcome.failure(error: error, tool: tool) }
        let scoped = policy.scoping(invocation)
        if CanonicalToolNameDispatcher.canonical(tool) == "context_expand" {
            do {
                switch try ContextExpandRoute.translate(input: input) {
                case .native: break
                case .delegated(let target):
                    return await self.preApprovalRefusal(turn: turn, invocation: invocation, tool: target.tool, input: target.input, surface: surface)
                }
            } catch {
                return ChatToolOutcome.failure(error: error, tool: tool)
            }
        }
        return await endpoint.preApprovalRefusal(turn: turn, invocation: scoped, tool: tool, input: input, surface: surface)
    }

    static func sharedFileAccess(_ requested: String) -> String {
        let saved = UserDefaults.standard.string(forKey: "chatFileAccess") ?? "auto"
        guard let savedMode = ICloudChatFileAccessPolicy.Mode(saved) else { return "invalid saved chatFileAccess: \(saved)" }
        guard let requestedMode = ICloudChatFileAccessPolicy.Mode(requested) else { return "invalid request fileAccess: \(requested)" }
        if savedMode == .none || requestedMode == .none { return "none" }
        if requestedMode == .readOnly { return "read_only" }
        return savedMode == .full ? saved : "auto"
    }

    public func dispatch(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        if let run = invocation[Hand.Run.self], run.hand.id == tool, let call = invocation.authoredCall, call.tool == tool {
            return try await call.perform()
        }
        var invocation = invocation
        invocation[Hand.Run.self] = nil
        invocation[Hand.Body.self] = false
        invocation[AdmittingDoor.self] = nil
        invocation[BoundDoorAction.self] = nil
        invocation[ActionDescriptor.Bound.self] = nil
        invocation[ChatToolDispatchTracer.OwnCall.self] = ChatToolDispatchTracer.isOwnCall(tool, input, turn: turn)
        var turn = turn.with(\.fileAccess, policy.fileAccess)
        var input = input
        if policy.approvedReplay == nil { input[PagePress.key] = nil }
        if tool == "app" {
            input = ToolNameAliases.withoutEmptyScript(input)
            if turn.doorPreview != nil { input["preview"] = .bool(true) }
            else if input["preview"] == .bool(true) { turn.doorPreview = .request }
        }
        turn[PermissionLaw.BoundPersonCall.self] = nil
        do {
            if let refusal = try await fileCeilingRefusal(tool: tool, input: input, surface: surface, turn: turn) { return refusal }
            return try await canonicalize(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        } catch {
            guard ChatToolDispatchTracer.abilityName(tool: tool, input: input) != nil else { throw error }
            return await ChatToolDispatchTracer.traceUndispatched(turn: turn, tool: tool, input: input, surface: surface,
                result: ChatToolOutcome.failure(error: error, tool: tool), dataRoot: dataRoot)
        }
    }

    func fileCeilingRefusal(tool: String, input: [String: JSONValue], surface: String, turn: Turn) async throws -> JSONValue? {
        guard let error = try PermissionLaw.requestFileAccessRefusal(tool: tool, input: input, turn: turn) else { return nil }
        guard ChatToolDispatchTracer.abilityName(tool: tool, input: input) != nil else { throw error }
        var refusal = ChatToolOutcome.failure(error: error, tool: tool).objectValue ?? [:]
        refusal["checker"] = .string("request_file_access")
        return await ChatToolDispatchTracer.traceUndispatched(turn: turn, tool: tool, input: input, surface: surface,
            result: .object(refusal), dataRoot: dataRoot)
    }

    func audit(_ envelope: SecurityToolEnvelope, turn: Turn) async {
        guard turn.doorPreview == nil else { return }
        do { try await securityCenter.record(envelope) }
        catch { nativeLog("[consent] %@ (%@) was not written: %@", envelope.tool, envelope.decision.rawValue, error.localizedDescription) }
    }

    func admitEffect(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        try Task.checkCancellation()
        if StandingBotContinuity.isHelperTurn(turn: turn), let pending = turn.execution?.pendingApproval { return pending }
        if let run = invocation[Hand.Run.self] {
            return try await serve(run, input: input, surface: surface, turn: turn, invocation: invocation)
        }
        var result = try await dispatchHeld(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
        if turn.doorPreview == nil, ToolResult(result).outcome == .succeeded, let schema = AppActionBinding.declaredSchema(tool) {
            do {
                if let key = schema.makes, let id = ChatTranscriptEvidenceRendering.receiptField(key, in: result)?.stringValue {
                    try AgentMade.note(id, madeBy: tool, root: securityCenter.dataRoot)
                }
                if let key = schema.removes, let id = ThingArgument.id(input[key]) { try AgentMade.forget(id, root: securityCenter.dataRoot) }
            } catch {
                if case .object(var fields) = result {
                    fields["made_record_unavailable"] = .string("trust/made.json was not updated (\(error.localizedDescription)), so removing "
                        + "what this made asks the user as removing the user's things does.")
                    result = .object(fields)
                }
            }
        }
        return result
    }

    func judgeCall(tool: String, input: [String: JSONValue], surface: String, turn: Turn, work: ChatTurnWork) async throws -> JSONValue {
        let approvedBody = work.authoredCall?.tool == tool && turn.personAct?.admitsBody(tool: tool, input: input) == true
        let turn = PermissionLaw.admitting(tool: tool, input: input, turn: turn)
        if let refusal = await endpoint.unrecognizedAppActionRefusal(tool: tool, input: input, surface: surface,
            turn: turn, invocation: work.invocation) { return refusal }
        let namedConnect = AgentHostConnection.isNamedConnect(tool: tool, input: input)
        let input: [String: JSONValue] = {
            var bound = input
            if namedConnect, policy.approvedReplay?.matches(turn: turn, tool: tool, surface: surface, input: input,
                verifiedSessionID: policy.verifiedSessionId) != true {
                bound.removeValue(forKey: "executable_path")
                if case .string(let name)? = input["name"], let row = AgentHostDirectory.row(named: name),
                   let line = row.commandLine, let path = row.resolveExecutable(line.executable) {
                    bound["executable_path"] = .string(path)
                }
            }
            return bound
        }()
        var work = work
        if let descriptor = ActionCatalog.current.tools[tool] {
            let verifiedTurn = turn.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID)
            let arguments = ChatToolSessionInjection.apply(turn: verifiedTurn, toolName: tool, input: input)
            work.toolInvocation[ActionDescriptor.Bound.self] = descriptor.bound(arguments, invocation: work.invocation)
        }
        let securityInput = MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn)
        let envelope = await securityCenter.evaluateTool(
            tool: tool,
            input: securityInput,
            origin: .currentTurn(
                turn: turn.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID),
                surface: surface
            ),
            enforceAutonomy: false, turn: turn
        )
        work.invocation[ChatToolDispatchTracer.CheckedRisk.self]?(turn.act, tool, envelope)
        if envelope.decision == .block {
            await audit(envelope, turn: turn)
            if let refusal = await argumentRefusal(denied: true, tool: tool, input: input, surface: surface, turn: turn, work: work) { return refusal }
            return ChatToolOutcome.refusedBeforeRunning(code: "owners_call", detail: envelope.primaryReason,
                extra: (envelope.remedy.map { ["remedy": $0] } ?? [:]).merging(["decided_by": .string("trust")]) { $1 })
        }

        let approvedReplayAuthorizes: Bool, injectionReplayApprovalID: String?
        let replayInput = work.invocation[BoundDoorAction.self]?.submitted ?? input
        switch try await verifyReplay(tool: tool, input: replayInput, surface: surface, turn: turn, envelope: envelope) {
        case .refused(let refusal): return refusal
        case .checked(let authorizes, let approvalID):
            approvedReplayAuthorizes = authorizes || approvedBody
            injectionReplayApprovalID = approvalID
        }
        var judged = try decideCall(tool: tool, input: input, surface: surface, turn: turn, work: work, namedConnect: namedConnect,
            envelope: envelope, approvedReplayAuthorizes: approvedReplayAuthorizes, injectionReplayApprovalID: injectionReplayApprovalID)
        await recordWhatItStoodOn(&judged)
        if let refusal = try await settleWhoDecides(&judged) { return refusal }
        try Task.checkCancellation()
        while true {
        switch judged.decision {
        case .allow:
            if let result = try await runAllowed(&judged) { return result }
        case .deny(let reason):
            return ChatToolOutcome.refusedBeforeRunning(code: "owners_call", detail: reason,
                extra: (envelope.remedy.map { ["remedy": $0] } ?? [:]).merging(["decided_by": .string("trust")]) { $1 })
        case .requireApproval(let gateReason):
            if let result = try await requestApproval(&judged, gateReason: gateReason) { return result }
        }
        }
    }

    public func listAvailableTools(turn: Turn?, surface: String) async throws -> [String] {
        try await endpoint.listAvailableTools(turn: turn, surface: surface)
    }

    public func listAvailableToolSchemas(named names: Set<String>, turn: Turn?, surface: String) async throws -> [LLMToolSchema] {
        try await endpoint.listAvailableToolSchemas(named: names, turn: turn, surface: surface)
    }

    public func listAvailableToolSchemas(turn: Turn?, surface: String) async throws -> [LLMToolSchema] {
        try await endpoint.listAvailableToolSchemas(turn: turn, surface: surface)
    }

    static func securityEnvelope(
        _ envelope: SecurityToolEnvelope,
        decision: SecurityToolDecision,
        reason: String,
        why: SecurityWhy? = nil,
        over objection: SecurityWhy? = nil,
        card: String? = nil,
        cardUnavailable: Bool = false
    ) -> SecurityToolEnvelope {
        var copy = envelope
        if let why { copy.why = why }
        if let objection {
            copy.overruled = objection
            copy.overruledStanding = objection == .standing ? envelope.autonomyReason : nil
        }
        if let card { copy.card = card }
        if cardUnavailable { copy.cardUnavailable = true }
        copy.decision = decision
        copy.allowed = decision == .allow
        copy.requiresApproval = decision == .ask
        copy.reasons.append(.init(decision == .allow ? .note : .cause, reason))
        return copy
    }
}

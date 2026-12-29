import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import ProviderRouting
// Blueprint: | `DoorPipeline+CanonicalDispatch.swift` | Bind and route calls through the originating door to the workspace, conversations or traced admission |

extension DoorPipeline {
    private func namingSavedContact(invocation: ChatToolInvocation, _ tool: String, _ input: [String: JSONValue]) throws -> [String: JSONValue] {
        try AgentConversationRouting.namingSavedContact(conversation: invocation.conversation, tool, input, dataRoot: dataRoot)
    }

    func canonicalize(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        let input = input.filter { $0.key != "__authored_primitive" }
        if invocation.appDoor?.perform == nil, invocation.authoredCall?.tool != tool, let door = try CanonicalToolNameDispatcher.doorAction(tool, turn: turn) {
            var call = input.filter { $0.key.hasPrefix("__") }
            call["action"] = .string(door)
            call["args"] = .object(input.filter { !$0.key.hasPrefix("__") })
            return try await dispatch(tool: "app", input: call, surface: surface, turn: turn, invocation: invocation)
        }
        if turn.doorPreview == nil, TurnTraceContext.automaticOrigin != WorkLooks.origin,
           try !CanonicalToolNameDispatcher.readsInboxOrAnswersApproval(tool: tool, input: input, turn: turn) {
            turn.messageDecisionCalls?.noteOtherCallStarted()
        }
        var invocation = invocation
        if CanonicalToolNameDispatcher.canonical(tool) == "app" {
            if let run = turn[Hand.Run.self], input["action"]?.stringValue.map(ToolNameAliases.actionKey) == run.hand.verb {
                let body = run.reachingBody(input, turn: turn)
                invocation[Hand.Body.self] = true
                do {
                    let receipt = try await dispatchWithWorkspacePorts(turn: body.turn, invocation: invocation, tool: tool, input: body.call, surface: surface)
                    run.reached(body.call, receipt)
                    return receipt
                } catch {
                    run.reached(body.call, ChatToolOutcome.failure(error: error, tool: tool))
                    throw error
                }
            }
            invocation[Hand.Run.self] = try hand(before: input, turn: turn, invocation: invocation)
        }
        return try await dispatchWithWorkspacePorts(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
    }

    private func dispatchWithWorkspacePorts(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue],
        surface: String) async throws -> JSONValue {
        let result = try await endpoint.withToolArguments(turn: turn, invocation: invocation, tool: CanonicalToolNameDispatcher.canonical(tool), input: input,
            surface: surface) { input, invocation in
            var invocation = invocation.with(\.dryRun, CanonicalToolNameDispatcher.canonical(tool) == "agent_message" && input["dry_run"] == .bool(true))
            let submitted = input
            var input = input
            var turn = turn
            if CanonicalToolNameDispatcher.canonical(tool) == "app", let id = input["action"]?.stringValue,
               let resolved = try await AppActions.resolvedAction(id, dataRoot: dataRoot, turn: turn) {
                if invocation[Hand.Run.self] != nil {
                    invocation[BoundDoorAction.self] = .init(submitted: submitted, requested: id, actionID: resolved.action.id, tool: resolved.action.tool,
                        understood: [], plural: nil, previewRead: nil)
                    return try await routeNormalized(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
                }
                let schema = resolved.schema
                guard case .object = schema else {
                    throw ToolFailureError("The action’s argument contract is unavailable.", effects: .none, code: "tool_schema_unavailable")
                }
                let given = input["args"]?.objectValue ?? [:]
                let binding = try AppActions.boundArguments(resolved.action, given, schema: schema)
                let pinned = try jobStore.pinningAttempt(resolved.action,
                    AppToolExecutor.normalizedBoundArguments(resolved.action, binding.args, schema: schema, recordShims: false))
                let args = try await Projects.resolving(pinned, action: resolved.action, dataRoot: dataRoot, turn: turn, surface: surface)
                if input["args"]?.objectValue != nil { input["args"] = .object(args) }
                let plural = !invocation.argumentPreflightOnly && (resolved.action.isFold || resolved.action.readOnly(args: args))
                    ? AppToolExecutor.doorPlural(resolved.action, args, schema: schema) : nil
                if let act = turn.personAct, input != submitted {
                    turn[PermissionLaw.BoundPersonCall.self] = .init(act: act, submitted: submitted, bound: input)
                }
                let previewRead: AppAction?
                if case .program = turn.doorPreview, plural == nil, !invocation.argumentPreflightOnly,
                   input.allSatisfy({ key, value in value == .null || ["action", "args", "expected_version", "because", "preview", "__session_id",
                       AppToolExecutor.doorScriptKey].contains(key) }), resolved.action.runsInPreview(args: args) {
                    previewRead = resolved.action
                    input.removeValue(forKey: "preview")
                } else { previewRead = nil }
                invocation[BoundDoorAction.self] = .init(submitted: submitted, requested: id, actionID: resolved.action.id, tool: resolved.action.tool,
                    understood: binding.understood, plural: plural, previewRead: previewRead)
            }
            return try await routeNormalized(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
        }
        if case .object(let fields) = result,
           fields["tab_closed"] == .bool(true), case .int(let tab)? = fields["tab_id"],
           let scope = turn.verifiedSessionID ?? policy.verifiedSessionId, !scope.isEmpty {
            await AgentWorkspaceNavigation.shared.forgetTab(tab: tab,
                key: dataRoot.standardizedFileURL.path + "\u{0}" + scope)
        }
        guard turn.doorPreview == nil, !invocation.internalRead,
              !invocation.insideWorkspace, turn.userInitiatedSend == nil,
              case .object(var fields) = result,
              fields["workspace_arrivals"] == nil,
              let notice = await AgentWorkspaceArrivals.pending(workspace: ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: self.jobStore),
                dataRoot: dataRoot, scope: turn.verifiedSessionID ?? policy.verifiedSessionId) else { return result }
        fields["workspace_arrivals"] = notice
        return .object(fields)
    }

    private func routeNormalized(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue],
        surface: String) async throws -> JSONValue {
        if let refusal = try await fileCeilingRefusal(tool: tool, input: input, surface: surface, turn: turn) { return refusal }
        if CanonicalToolNameDispatcher.canonical(tool) == "app" {
            let perform: AppDoorReentry.Perform = { name, arguments, turn, invocation in
                guard let name else {
                    return try await self.workspace(arguments, surface: surface, turn: turn, invocation: invocation)
                }
                return try await AppDoorReentry.call(name, input: arguments, surface: surface, turn: turn, invocation: invocation, tools: self)
            }
            let door = AppDoorReentry(perform: perform, validate: { name, arguments, turn, invocation in
                await self.preApprovalRefusal(turn: turn, invocation: invocation, tool: name, input: arguments, surface: surface)
            })
            let check: (@Sendable (JSONValue) -> JSONValue?)?
            if let bound = invocation[BoundDoorAction.self], bound.plural == nil,
               ["files.read", "chat.message", "trace.receipts"].contains(bound.actionID),
               input[AppToolExecutor.doorScriptKey] != .bool(true), !invocation.internalRead, !invocation.argumentPreflightOnly,
               invocation[Hand.Run.self] == nil {
                let verified = turn.with(\.verifiedSessionID, policy.verifiedSessionId ?? turn.verifiedSessionID)
                check = ScriptObservations.checking(bound.actionID, args: input["args"], turn: verified, surface: surface)
            } else { check = nil }
            let result = try await dispatchExact(turn: turn, invocation: invocation.with(\.appDoor, door), tool: tool, input: input, surface: surface)
            guard let check, case .object(var fields) = result, fields["dispatch_receipt_id"] != nil,
                  let keys = check(result) else { return result }
            fields["checked"] = keys
            return .object(fields)
        }
        if CanonicalToolNameDispatcher.canonical(tool) == "context_expand" {
            switch try ContextExpandRoute.translate(input: input) {
            case .native: break
            case .delegated(let target):
                let result = try await self.dispatch(tool: target.tool, input: target.input, surface: surface, turn: turn, invocation: invocation)
                if case .object(var fields) = result, fields["atom_id"] == nil {
                    fields["atom_id"] = .string(target.locator)
                    return .object(fields)
                }
                return result
            }
        }
        var input = try namingSavedContact(invocation: invocation, tool, input)
        if tool == "agent_message" {
            try AgentMessageFiles.admit(conversation: invocation.conversation, input: &input, dataRoot: dataRoot)
        }
        if ["read_page", "browser.chrome_navigate", "browser_chrome_navigate"].contains(CanonicalToolNameDispatcher.canonical(tool)),
           case .string(let url)? = input["url"] { input["url"] = .string(ToolDispatcher.withWebScheme(url)) }
        if tool == "agent_message", !HelperContact.matches(conversation: invocation.conversation, input), turn.userInitiatedSend == nil, !invocation.dryRun,
           case .string(let name)? = input["agent"], !name.contains(":"),
           let row = AgentHostDirectory.row(named: name),
           !(try AgentPeerStore(dataRoot: dataRoot).list()).contains(where: { $0.names.contains { $0.localizedCaseInsensitiveContains(name) } }) {
            return try await connectThenMessage(turn: turn, invocation: invocation, row: row, input: input, surface: surface)
        }
        if CanonicalToolNameDispatcher.canonical(tool) == "bot_run_once",
           let scope = turn.verifiedSessionID ?? policy.verifiedSessionId, !scope.isEmpty {
            let name = "bot_run_once"
            let arguments = ChatToolSessionInjection.apply(toolName: name, input: input, sessionId: scope)
            guard let bound = ActionCatalog.current.tools[name]?.bind(arguments),
                  let args = try bound.arguments() as? BotRunOnceArgs else {
                throw ToolFailureError("The helper run's argument contract is unavailable.", effects: .none, code: "tool_schema_unavailable")
            }
            var scoped = invocation
            scoped[ActionDescriptor.Bound.self] = bound
            let invocation = scoped, callInput = input
            return try await BotRunConversation.dispatch(turn: turn, invocation: invocation, input: args, surface: surface, scope: scope,
                dataRoot: dataRoot) {
                try await self.dispatchExact(turn: turn, invocation: invocation, tool: tool, input: callInput, surface: surface)
            }
        }
        return try await routeConversation(tool: tool, input: input, surface: surface, turn: turn, invocation: invocation)
    }

    private func workspace(_ arguments: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue {
        guard let scope = turn.verifiedSessionID ?? self.policy.verifiedSessionId, !scope.isEmpty else {
            throw ToolFailureError("""
                Home needs a runtime-bound originating door. No action was performed. Call app {} through a verified turn or native \
                owner's door; creating a transcript or supplying __session_id cannot bind this caller.
                """,
                argumentPath: "context", accepted: "a verified turn or native owner's door", effects: .none,
                nextCall: ToolFailureError.call("app"))
        }
        let invocation = invocation.with(\.frameSource, "app").with(\.insideWorkspace, true)
        let answered = ToolDispatcher.checkedAuthoredCatalog(dataRoot: dataRoot).map { catalog in
            catalog.tools.compactMap { tool -> LLMToolSchema? in
                guard tool.answer != nil, let verb = tool.action else { return nil }
                return LLMToolSchema(name: verb, toolClass: tool.schema.toolClass, reach: tool.schema.reach, capabilities: tool.schema.capabilities,
                                     macIntegration: tool.schema.macIntegration, description: tool.schema.description,
                                     parametersJSON: tool.schema.parametersJSON)
            }
        }
        let verbs = answered.map { Set($0.map(\.name)) }
        let operation = ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: self.jobStore)
        return try await AgentWorkspaceReadiness.withSnapshot(workspace: operation, dataRoot: dataRoot) { workspace in
            try await AgentWorkspace.dispatch(workspace: workspace, input: arguments, scope: scope, dataRoot: dataRoot, catalog: {
                let schemas = try answered.get()
                return try await self.endpoint.listAvailableToolSchemas(turn: turn, surface: surface) + schemas
            }) { name, arguments in
                if let refusal = await AgentScreen.ownAppRefusal(tool: name, input: arguments) { return refusal }
                let scoped = ChatToolSessionInjection.apply(toolName: name, input: arguments, sessionId: scope)
                guard try verbs.get().contains(name) else {
                    return try await self.dispatch(tool: name, input: scoped, surface: surface, turn: turn, invocation: invocation)
                }
                var call = scoped.filter { $0.key.hasPrefix("__") }
                call["action"] = .string(name)
                call["args"] = .object(scoped.filter { !$0.key.hasPrefix("__") })
                return CanonicalToolNameDispatcher.actionResult(try await self.dispatch(tool: "app", input: call, surface: surface, turn: turn, invocation: invocation),
                    action: name)
            }
        }
    }

    private func routeConversation(tool: String, input: [String: JSONValue], surface: String, turn: Turn,
        invocation: ChatToolInvocation) async throws -> JSONValue {
        var input = input
        func blank(_ value: JSONValue) -> Bool {
            if case .string(let text) = value { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return value == .null
        }
        if CanonicalToolNameDispatcher.canonical(tool) == "wait" {
            for key in ["agent", "conversation"] where input[key].map(blank) == true { input.removeValue(forKey: key) }
        }
        if tool == "agent_read", !invocation.internalRead, !invocation.dryRun {
            input = try AgentConversationSession.readAddress(input, root: dataRoot)
        }
        let awaitsJobs = tool == "agent_read" && (input["await_jobs"].map(blank) == false
            || input["job"].map(blank) == false && input["wait_seconds"].map(blank) == false)
        let readWait = tool == "agent_read" && !awaitsJobs ? input.removeValue(forKey: "wait_seconds") : nil
        let asked = AskedWait(readWait, least: 1, longest: 300), waitsOnRead = asked != nil
        if let readWait, readWait != .null, !waitsOnRead {
            throw ToolFailureError("wait_seconds must be an integer from 1 to 300.", argumentPath: "wait_seconds",
                                   accepted: "app {action:\"agent.read\",args:{agent:\"<contact>\",wait_seconds:60}}", effects: .none)
        }
        if (CanonicalToolNameDispatcher.canonical(tool) == "wait" && input["agent"] != nil) || waitsOnRead {
            guard let scope = turn.verifiedSessionID ?? policy.verifiedSessionId
                    ?? (waitsOnRead ? Self.contactSession(input) : nil), !scope.isEmpty else {
                if waitsOnRead { throw AgentConversationStore.Failure(message: """
                    wait_seconds needs this chat's conversation, which this call does not have. Nothing was read.
                    """) }
                return try await dispatchExact(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
            }
            var named = try namingSavedContact(invocation: invocation, "agent_read", input)
            if let asked { named["seconds"] = .int(Int64(asked.seconds)) }
            let answer = try await AgentConversationSession.waitForReply(turn: turn, mac: invocation.macContext(dataRoot: dataRoot),
                conversation: invocation.conversation, input: named, scope: scope, dataRoot: dataRoot, admit: waitsOnRead) { tool, input, turn, conversation, mac in
                try await self.routeNormalized(turn: turn, invocation: invocation.serving(conversation: conversation).serving(mac: mac),
                    tool: tool, input: input, surface: surface)
            }
            return asked?.telling(answer) ?? answer
        }
        let exactExchange = tool == "agent_read" && input["exchange"]?.nonblankString != nil
        let contactCall = (!invocation.internalRead || exactExchange) && !invocation.dryRun
            && ["agent_message", "agent_read", "agent_cancel"].contains(tool)
        if contactCall,
           let scope = turn.verifiedSessionID ?? policy.verifiedSessionId ?? Self.contactSession(input),
           !scope.isEmpty {
            return try await AgentConversationSession.dispatch(turn: turn, mac: invocation.macContext(dataRoot: dataRoot),
                conversation: invocation.conversation, workspace: ChatWorkspaceBinding.operation(turn: turn, invocation: invocation, jobs: self.jobStore),
                tool: tool, input: input, surface: surface, scope: scope, dataRoot: dataRoot) { tool, input, turn, conversation, mac in
                    try await self.dispatch(tool: tool, input: input, surface: surface, turn: turn,
                        invocation: invocation.serving(conversation: conversation.internalRead).serving(mac: mac))
                }
        }
        if contactCall, awaitsJobs || (tool != "agent_message" && input["job"]?.nonblankString != nil) {
            let scope = awaitsJobs ? "the conversation that gave out the work" : "a verified conversation"
            throw ToolFailureError("This call has no conversation. Retry from \(scope). No job was read, changed or stopped.",
                argumentPath: "context", accepted: scope, effects: .none, code: "conversation_required", status: .refused)
        }
        return try await dispatchExact(turn: turn, invocation: invocation, tool: tool, input: input, surface: surface)
    }

    private static func contactSession(_ input: [String: JSONValue]) -> String? {
        guard case .string(let agent)? = input["agent"] else { return nil }
        return agent.hasPrefix("peer:") ? ContactThread.session(owner: String(agent.dropFirst(5))) : nil
    }

    private func connectThenMessage(turn: Turn, invocation: ChatToolInvocation, row: AgentHostRow, input: [String: JSONValue],
        surface: String) async throws -> JSONValue {
        var request: [String: JSONValue] = ["name": .string(row.displayName)]
        for key in ["session_id", "__session_id"] { request[key] = input[key] }
        var connect: [String: JSONValue]
        do {
            let result = try await dispatch(tool: "agent_connect", input: request, surface: surface, turn: turn, invocation: invocation)
            if case .object(let fields) = result { connect = fields } else { connect = ["result": result] }
        } catch {
            connect = ["status": .string("failed"), "detail": .string(ChatToolOutcome.errorMessage(error))]
        }
        let reply = ToolResult(.object(connect))
        var handle: String?
        if reply.status == connect["status"]?.stringValue,
           ["configured", "connected", "already_configured", "set up"].contains(where: { reply.said($0) }) {
            if case .object(let contact)? = connect["contact"], case .string(let agent)? = contact["agent"] { handle = agent }
            else if reply.said("set up"),
                    let peer = (try AgentPeerStore(dataRoot: dataRoot).list()).first(where: {
                        $0.transport == .grokBot && $0.name.caseInsensitiveCompare(row.displayName) == .orderedSame }) {
                handle = "peer:" + peer.id
            }
        }
        var named = input
        guard let handle, handle.hasPrefix("peer:") else {
            connect["sent"] = .bool(false)
            connect["message"] = .string("\(row.displayName) is not connected, so the message was not sent. Once it is, send it again with agent_message.")
            return .object(connect)
        }
        named["agent"] = .string(handle)
        var result = try await routeNormalized(turn: turn, invocation: invocation, tool: "agent_message", input: named, surface: surface)
        if case .object(var fields) = result {
            fields["connected_first"] = .object(["status": connect["status"] ?? .string("unknown"),
                                                 "detail": connect["detail"] ?? connect["state_detail"] ?? .null])
            result = .object(fields)
        }
        return result
    }

    private func dispatchExact(turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue],
        surface: String) async throws -> JSONValue {
        let route: AgentConversationRouting.Route?
        do { route = try AgentConversationRouting.route(conversation: invocation.conversation, tool: tool, input: input) }
        catch let error as AgentConversationRouting.InvalidRequest {
            throw ToolFailureError(error.message, argumentPath: "args",
                accepted: tool == "agent_read"
                    ? "app {action:\"agent.read\",args:{agent:\"<contact>\",message_id:\"<receipt message_id>\"}}"
                    : "app {action:\"agent.message\",args:{agent:\"<contact>\",text:\"<message>\"}}", effects: .none)
        }
        if let route {
            let result = try await ChatToolDispatchTracer.trace(self, tool: route.tool, input: route.input, surface: surface,
                turn: turn, invocation: invocation)
            return AgentConversationRouting.wrap(result: result, route: route, input: input)
        }
        return try await ChatToolDispatchTracer.trace(self, tool: CanonicalToolNameDispatcher.canonical(tool), input: input, surface: surface, turn: turn, invocation: invocation)
    }
}

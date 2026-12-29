import SenseCore
import MacNerves
import PersistenceCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import DeskCore
import MindCore
// Blueprint: | `AppToolExecutor+FoldedActions.swift` | Folded execution and preflight; a named ability action's answer is its run's `returned` with the run's receipt (`partRunReceipt`) laid over it |

extension AppToolExecutor {
    static let partRunReceipt = ["effects", "calls", "changed", "runs", "handed_back", "ability_run"]

    @MainActor
    func runFolded(_ action: AppAction, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution,
                   observeOwnerResult: ((JSONValue) -> Void)? = nil) async throws -> JSONValue {
        try Task.checkCancellation()
        if action.isFold || action.id == "agent.verify" {
            return try await runFoldedChain(action, input: input, turn: turn, execution: execution, observeOwnerResult: observeOwnerResult)
        }
        if action.id == "setting.set" { return await runAppSettingSet(input: input, surface: surface, turn: turn, execution: execution) }
        if action.id == "setting.get" { return await runAppSettingGet(input: input, turn: turn) }
        if action.isCard { return await runCardAction(input: input, surface: surface, turn: turn) }
        try Task.checkCancellation()
        let verb = action.input["verb"]?.scalarText ?? ""
        if let native = try await runFoldedNative(action, verb: verb, input: input, surface: surface, turn: turn, execution: execution) {
            return native
        }
        guard let host = quietHost() else { return Self.unattachedFailure() }
        return try await runFoldedHost(action, verb: verb, host: host, input: input, surface: surface, turn: turn, execution: execution)
    }

    @MainActor
    private func runFoldedChain(_ action: AppAction, input: [String: JSONValue], turn: Turn, execution: AppActionExecution,
                                observeOwnerResult: ((JSONValue) -> Void)?) async throws -> JSONValue {
        guard let perform = execution.perform else {
            return Self.doorRefusal("door_unavailable",
                "This call did not come from inside a chat turn, so it has no gate to pass. Nothing ran.",
                remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
        }
        if action.id == "agent.verify" {
            return try await AgentContactHealth.repair(turn: turn, mac: execution.macOperation(dataRoot: securityCenter.dataRoot),
                conversation: execution.invocation.conversation, input["agent"]?.scalarText ?? "",
                dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot(),
                workspace: input["workspace"]?.scalarText, perform: { name, arguments, callTurn, conversation, mac in
                    var execution = execution
                    execution.invocation = execution.invocation.serving(conversation: conversation).serving(mac: mac)
                    return try await perform(name, arguments, callTurn, execution)
                })
        }
        var call = ChatToolSessionInjection.apply(toolName: action.tool, input: input,
                                                  sessionId: input["__session_id"]?.scalarText)
        let verb = action.partAction ? action.input["verb"]?.stringValue : nil
        let workspace = ChatWorkspaceBinding.operation(turn: turn, invocation: execution.invocation, jobs: agentJobs.store)
        if let verb, AgentWorkspace.takesNames.contains(verb) {
            call = AgentWorkspace.bindMail(workspace: workspace, call, dataRoot: securityCenter.dataRoot)
        }
        do {
            let result = try await perform(action.tool, call, turn, execution)
            observeOwnerResult?(result)
            if turn.doorPreview == nil, action.id.hasPrefix("desk.") || action.id.hasPrefix("queue."), turn.personAct == nil, turn.admission != nil, case .object(let done) = result,
               done["status"] == .string("ok")
                || action.proves == "desk.read" && done["effects"] == .string("occurred") && done["execution"] == .string("executed"),
               let handle = done["handle"]?.stringValue {
                await AgentScreen.sawOwnDeskChange(handle, dataRoot: securityCenter.dataRoot)
            }
            if action.partAction, execution.valueCall?.id != action.tool,
               case .object(let fields) = result, let returned = fields["returned"] {
                var answer: [String: JSONValue] = if case .object(let answer) = returned { answer } else { ["result": returned] }
                if fields["status"] == .string("ok") || fields["status"] == .string("refused") && answer["status"] == .string("failed") {
                    for key in Self.partRunReceipt { answer[key] = fields[key] }
                    if fields["handed_back"] != nil, let remedy = fields["remedy"] { answer["remedy"] = remedy }
                    guard let verb, AgentWorkspace.namesRows.contains(verb) else { return .object(answer) }
                    try Task.checkCancellation()
                    AgentReadBadges.shared.note(.object(answer), dataRoot: securityCenter.dataRoot)
                    return AgentWorkspace.attachReadReferences(workspace: workspace, input: call, result: .object(answer),
                                                               dataRoot: securityCenter.dataRoot)
                }
            }
            return result
        }
        catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
    }

    @MainActor
    private func runFoldedNative(_ action: AppAction, verb: String, input: [String: JSONValue], surface: String, turn: Turn,
                                 execution: AppActionExecution) async throws -> JSONValue? {
        switch action.tool {
        case "app_find":
            let what = JSONValue.trimmedScalarTextOrEmpty(input["what"])
            let query = what.isEmpty ? JSONValue.trimmedScalarTextOrEmpty(input["query"]) : what
            guard !query.isEmpty else {
                return Self.doorRefusal("invalid_args", "Discovery needs words in args.what or args.query. Nothing was searched.",
                    remedy: "correct_arguments", "Use app {find:\"what you want to do\"} with your own words.")
            }
            return try await doorFind(query, turn: turn, execution: execution, scope: input["__session_id"]?.scalarText)
        case "chat_post":
            return try await runChatPost(input: input, turn: turn)
        case "turn_record":
            return try await runTurnRecord(input: input, turn: turn)
        case TurnAssembly.tool:
            return try await TurnAssembly.read(input, turn: turn, callingSurface: surface, invocation: execution.invocation)
        case "mac_apps":
            return try await runMacApps(input: input, execution: execution)
        case "app_anatomy":
            return try await runAppAnatomy(input, execution: execution)
        case "undo":
            return try await doorUndo(input: input, turn: turn, execution: execution)
        case "make_studio" where verb == "attach":
            return try await runReplyAttach(input: input, turn: turn, surface: surface)
        case "codex_sessions", "claude_sessions":
            return await runDrivenSession(action, input: input, surface: surface, turn: turn)
        case "github_read", "github_comment":
            return try await GitHub.perform(action.id, input: input, root: securityCenter.dataRoot, turn: turn, surface: surface)
        case "claude_worklog":
            return try await AgentConversationView.claudeWorklog(dataRoot: agentJobs.dataRoot, input: input, reach: turn.reach)
        case "chat_working_memory":
            return try await runWorkingMemory(input, turn: turn)
        case "agent_contacts" where action.id == "agent.recipe":
            return try AgentRecipeStore.read(host: input["host"]?.scalarText)
        case "agent_connect" where action.id == "agent.recipe_write":
            return AgentRecipeStore.write(host: input["host"]?.scalarText ?? "", document: input["recipe"] ?? .null,
                                          undoing: execution.undoReceipt)
        case "agent_message" where action.id == "agent.reply":
            return try await AgentConversationSession.answer(part: turn.abilityID, agent: input["agent"]?.scalarText,
                exchange: input["exchange"]?.scalarText, text: input["text"]?.scalarText ?? "", done: input["done"] != .bool(false),
                dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        case "agent_connect" where action.id == "agent.rename": return try AgentPeerStore(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore
            .defaultDataRoot()).rename(input["agent"]?.scalarText ?? "", name: input["name"]?.scalarText?.trimmedNonEmpty,
                    alsoCalled: input["also_called"]?.arrayValue?.compactMap(\.stringValue) ?? input["also_called"]?.stringValue.map { [$0] })
        case "app_page_read" where action.id == "layout.read":
            return SurfaceLayoutStore.read(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        case "app_setting_set" where action.id == "layout.write":
            return SurfaceLayoutStore.write(input["layout"] ?? .null, expectedVersion: input["layout_version"]?.scalarText ?? "",
                                            dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot(), undoing: execution.undoReceipt)
        case "agent_job":
            return try await runJobAction(action.id, input: input, surface: surface, turn: turn, execution: execution)
        case "agent_discovery_dismiss":
            return await AgentDiscoverySession.shared.dismiss(name: input["name"]?.scalarText ?? "",
                dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        case "photos_read":
            return try await runPhotosRead(verb: verb, input: input, reach: turn.reach)
        case "sense_act":
            return try await runSenseAct(input: input, turn: turn, execution: execution)
        case "sense_make":
            return await runSenseMake(input: input, turn: turn, execution: execution)
        case "sense_lifecycle":
            return try await runSenseLifecycle(input: input, turn: turn)
        case "pane_look":
            return try await runPaneLook(input: input, turn: turn, execution: execution)
        case "pane_room":
            return try await runPaneRoom(input: input, turn: turn)
        case "pane_read":
            return try await runPaneRead(input: input, turn: turn)
        case "hud_set":
            return try await runHUDSet(input: input)
        case "app_page_screenshot":
            return await runPageScreenshot(input, execution: execution)
        case "make_studio":
            return await runMake(verb: verb, input: input, surface: surface, turn: turn, execution: execution)
        case "piece_change":
            return try await runPiece(verb: verb, input: input, turn: turn, execution: execution)
        case "doctor_status":
            return try await doctorStatusProvider(input["repair"] == .bool(true), input["check_id"]?.scalarText, turn)
        case "my_queue":
            return await runMyQueue(verb: verb, input: input, surface: surface, turn: turn)
        case "reply_let_go":
            return await runReplyLetGo(input: input)
        case "repair_report":
            return try await runRepairReport(input: input, turn: turn)
        case "record_read":
            return await runRecordRead(input: input, turn: turn, reach: turn.reach)
        case "workspace_repair_names":
            return try AgentScreen.repairNames(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        case "agent_repair_jobs":
            return try AgentJobStore(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()).repairJobs()
        case "persona_recheck_profile":
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            return try await PersonaCompiler.recheckProfile(dataRoot: root) { url in
                _ = try KnowledgeGraphIndexer.profileNames(profileURL: url)
            }
        case "abilities_restore_state":
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            let store = AbilityStore(dataRoot: root)
            if input["state"] == nil, input["expected_digest"] == nil { return try store.inspectStateForRepair() }
            guard let state = input["state"], let digest = input["expected_digest"]?.stringValue, !digest.isEmpty else {
                throw ToolFailureError("Supply both state and expected_digest to restore ability state, or omit both to inspect it.",
                                       effects: .none, status: .refused)
            }
            let result = try store.restoreStateWithReceipt(state, expectedDigest: digest, turn: turn)
            return try AbilityStateRepair(detail: "Recovered ability run state was read back. Damaged bytes were preserved; ability files and authority "
                + "were unchanged.", preserved: result.archive.path, setAside: result.rejected).answer(status: "ok", ["effects": .string("occurred")])
        case "turn_reconcile":
            let userAuthorized = PermissionLaw.personDecided(tool: "app", input: [
                "action": .string(action.id), "args": .object(input.filter { !$0.key.hasPrefix("__") })
            ], turn: turn)
            return await runTurnReconcile(input: input, userAuthorized: userAuthorized)
        case "home_arrive":
            return await runHomeArrive(input: input, turn: turn)
        case "list_memories", "rewrite_memory":
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            return try await Self.curateMemory(tool: action.tool, root: root, input: input, surface: surface,
                                              turn: turn, invocation: execution.toolInvocation)
        default:
            break
        }
        return nil
    }

    @MainActor
    private func runAppAnatomy(_ input: [String: JSONValue], execution: AppActionExecution) async throws -> JSONValue {
        let sections: Set<MacAppAnatomy.Section>
        if let selection = input["sections"] {
            let names = selection.arrayValue ?? []
            let parsed = names.compactMap { $0.stringValue.flatMap(MacAppAnatomy.Section.init(rawValue:)) }
            guard selection.arrayValue != nil, parsed.count == names.count else {
                return Self.doorRefusal("invalid_argument", "sections must contain only the documented app.anatomy section names.",
                    remedy: "correct_arguments", "Use bundle, url_schemes, scripting, app_intents, controls or permissions.")
            }
            sections = Set(parsed)
        } else {
            sections = Set(MacAppAnatomy.Section.allCases)
        }
        let scrub = await execution.anatomyScrub?()
        let result = try await MacAppAnatomy.read(JSONValue.trimmedScalarTextOrEmpty(input["app"]),
            sections: sections, includeSdefXML: input["include_sdef_xml"] == .bool(true), scrub: scrub?.text)
        if let scrub, !(await scrub.isCurrent()) {
            return Self.failure("redaction_scope_changed", "The calling part's secret scope changed during the read.")
        }
        return result
    }

    @MainActor
    private func runDrivenSession(_ action: AppAction, input: [String: JSONValue], surface: String, turn: Turn) async -> JSONValue {
        let origin = SecurityOriginContext.currentTurn(turn: turn, surface: surface)
        let permission = await securityCenter.drivenAgentLaunchPermission(origin: origin, turn: turn)
        let commission = AgentJob.Commission(session: turn.verifiedSessionID ?? input["__session_id"]?.scalarText,
                                             surface: surface, origin: origin, turn: turn.id, ownWork: turn.ownWork)
        if action.tool == "claude_sessions" {
            return await ClaudeSessions.perform(action.id, input: input, permission: permission, turn: turn,
                                                commission: commission, root: agentJobs.dataRoot)
        }
        return await CodexSessions.perform(action.id, input: input, permission: permission, turn: turn,
                                           commission: commission, root: agentJobs.dataRoot)
    }

    @MainActor
    private func runWorkingMemory(_ input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        guard let session = turn.verifiedSessionID ?? turn.session,
              NativeAgentChatSessionID.isSafePathComponent(session), case .string(let text)? = input["text"] else {
            throw ToolFailureError("A private choice needs this turn's conversation and a text string.", effects: .none)
        }
        guard text.count <= ChatSessionScratch.workingMemoryLimit else {
            throw ToolFailureError("Keep the private choice within 1200 characters; nothing was changed.", effects: .none)
        }
        try await ChatSessionScratch.holdWorkingMemory(dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot(),
            sessionID: session, text: text)
        return try ChoiceHeld(held: !text.isEmpty,
                              detail: text.isEmpty ? "Private working memory cleared." : "Private choice held for this conversation.").answer(status: "ok")
    }

    @MainActor
    private func runAgentJob(input: [String: JSONValue], surface: String, turn: Turn) async throws -> JSONValue {
        if input["codex_thread"] != nil, turn.untrustedSteering {
            return AgentJobs.refused("untrusted_steering", "Only a trusted turn can resume a saved Codex chat.", path: "codex_thread")
        }
        let root = agentJobs.dataRoot
        let origin = SecurityOriginContext.currentTurn(turn: turn, surface: surface)
        let ceiling = await SecurityCenter(dataRoot: root).drivenAgentLaunchPermission(origin: origin, turn: turn)
        let steering = PeerDataTaint.carried(turn: turn, surface: surface)
        let limits = (peers: steering.sources, elevated: steering.elevated, fileAccess: turn.fileAccessCeiling)
        return try await AgentJobs.commission(input.filter { !$0.key.hasPrefix("__") }, session: turn.verifiedSessionID ?? input["__session_id"]?.scalarText,
            surface: surface, ceiling: ceiling, limits: limits, origin: origin, verified: turn.verifiedSessionID, turn: turn, service: agentJobs,
            register: Self.jobRegistrar(dataRoot: root))
    }

    @MainActor
    private func runJobAction(_ id: String, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        switch id {
        case "agent.accept":
            return try agentJobs.store.decide(.accepted, ending: input["ending"]?.stringValue ?? "", attempt: input["attempt"]?.nonblankString,
                                              turn: turn, basis: input["basis"]?.nonblankString)
        case "agent.release":
            guard let attempt = input["attempt"]?.nonblankString else {
                return AgentJobs.refused("invalid_args", "Pass the attempt that ended, from agent.read {job}. Nothing was released.", path: "attempt")
            }
            return try agentJobs.store.decide(.released, ending: input["ending"]?.stringValue ?? "", attempt: attempt,
                                              turn: turn, basis: input["basis"]?.nonblankString)
        case "agent.check":
            guard let attempt = input["attempt"]?.nonblankString else {
                return AgentJobs.refused("invalid_args", "Pass the attempt whose check should run again, from agent.read {job}. Nothing was run.", path: "attempt")
            }
            return try await AgentJobs.checkAgain(input["job"]?.scalarText ?? "", attempt: attempt, turn: turn,
                                                  dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        case "agent.discard":
            return try await AgentJobs.discard(input["job"]?.scalarText ?? "", dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        case "agent.apply":
            guard let perform = execution.perform else {
                return Self.doorRefusal("door_unavailable", "This call did not come from inside a chat turn, so it has no git to merge with. Nothing ran.",
                    remedy: "correct_arguments", "Call app from inside a chat turn; this caller cannot bind a chat by supplying a session id.")
            }
            let session = input["__session_id"]?.scalarText
            return try await AgentJobs.apply(input["job"]?.scalarText ?? "", dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()) {
                args, cwd in
                let call = ChatToolSessionInjection.apply(toolName: "git", input: ["args": .array(args.map(JSONValue.string)), "cwd": .string(cwd)],
                                                          sessionId: session)
                return try await perform("git", call, turn, execution)
            }
        default:
            return try await runAgentJob(input: input, surface: surface, turn: turn)
        }
    }

    @MainActor
    private func runPageScreenshot(_ input: [String: JSONValue], execution: AppActionExecution) async -> JSONValue {
        let reply = ToolResult(await presentation.pageScreenshot(input: input, imageSink: execution.localImageSink))
        guard case .object(var fields) = reply.payload, reply.remedy == nil else { return reply.payload }
        let page = JSONValue.trimmedScalarTextOrEmpty(input["page"])
        switch JSONValue.trimmedScalarTextOrEmpty(fields["reason"]) {
        case "unknown_tab":
            fields["remedy"] = .object(["kind": .string("correct_arguments"),
                "next_call": .object(["tool": .string("app"), "input": .object(["page": .string(page)])]),
                "instruction": .string("Leave tab out to draw the whole page; name a tab only when the refusal lists this page's tabs.")])
        case "desk_item_changed":
            fields["remedy"] = .object(["kind": .string("inspect"),
                "next_call": .object(["tool": .string("app"), "input": .object(["page": .string("desk")])]),
                "instruction": .string("Read the current Desk selection before requesting another screenshot.")])
        case "render_failed":
            fields["remedy"] = Repair.remedy(owner: "page \(page) renderer",
                nextCall: .object(["tool": .string("app"), "input": .object(["page": .string(page)])]), tap: nil,
                instruction: "Read this page as text; offscreen rendering failed before a PNG could be saved.")
        default: break
        }
        return .object(fields)
    }

    @MainActor
    private func runMacApps(input: [String: JSONValue], execution: AppActionExecution) async throws -> JSONValue {
        let name = input["name"]?.scalarText ?? ""
        let inventory = try await MacAppIndex.shared.inventory(context: execution.macOperation(dataRoot: securityCenter.dataRoot))
        let found = InstalledApps(inventory, named: name, all: input["all"] == .bool(true))
        return try found.answer(status: found.isComplete ? "completed" : "partial")
    }

    @MainActor
    private func runFoldedHost(_ action: AppAction, verb: String, host: any QuietToolHost, input: [String: JSONValue], surface: String,
                               turn: Turn, execution: AppActionExecution) async throws -> JSONValue {
        switch action.tool {
        case "inbox":
            return try await host.inbox(verb: verb, input: input, turn: turn)
        case "provider", "connections":
            let answer = action.tool == "provider"
                ? try await host.provider(verb: verb, input: input, turn: turn) : try await host.connections(verb: verb, input: input, turn: turn)
            guard case .object(var body) = answer else {
                return Self.failure("handler_result_missing", "\(action.id) returned no structured result; its effects are unknown.",
                    extra: ["effects": .string("unknown"), "action": .string(action.id), "verb": .string(verb), "remedy": .object(["kind": .string("inspect"),
                        "instruction": .string("Read the owning page and reconcile the affected state before another change."),
                        "next_call": .object(["tool": .string("app"), "input": .object(["page": .string(action.page)])])])])
            }
            if action.tool == "connections" { body["decided_by"] = .string(turn.personAct == nil ? "agent" : "person") }
            return .object(body)
        case "upkeep", "mind_run", "ability_manage":
            let outcome = switch action.tool {
            case "upkeep": try await host.runUpkeep(verb: verb, input: input, turn: turn)
            case "mind_run": try await host.runMind(verb: verb, input: input, turn: turn)
            default:
                await host.managePart(verb: verb, input: input, steer: Self.skillSteer(surface: surface, turn: turn),
                    turn: turn, invocation: execution.partInvocation(turn: turn, surface: surface, preview: input["preview"] == .bool(true)))
            }
            var body = outcome.fields.merging(try HostWords(outcome.detail).fields()) { _, said in said }
            let asks = action.id == "ability.save" && body["status"] == .string("needs_person")
            let named = body["status"].flatMap { $0 == .string("needs_person") ? nil : $0 }
            body["status"] = body["preview"] == .bool(true) ? .string("preview")
                : asks ? .string("needs_person") : outcome.ok ? .string("ok") : named ?? .string("failed")
            if outcome.ok, action.tool == "ability_manage" { body = try AppActions.told(body, as: action.answers) }
            return .object(body)
        case "chat_session":
            return try await runChatSessionAction(verb: verb, input: input, surface: surface, host: host, turn: turn)
        case "chat_conversations":
            return try await host.runChatSession(verb: "list", input: input, reachesUser: false, turn: turn)
        case "interaction_act" where ["composer", "pane"].contains(action.input["target"]?.stringValue ?? ""):
            return try await runComposerAction(verb: verb, input: input, surface: surface, host: host, turn: turn, execution: execution)
        default:
            return Self.failure("not_folded", "\(action.id) is not run in process.", extra: ["tool": .string(action.tool)])
        }
    }

    @MainActor
    func foldedRefusal(_ action: AppAction, input: [String: JSONValue], surface: String, turn: Turn, execution: AppActionExecution) async -> JSONValue? {
        var input = input
        if action.folded {
            let tool = CanonicalToolNameDispatcher.canonical(action.tool)
            do {
                input = try ToolArguments.admitted(input, tool: tool, schema: AppActionBinding.declaredSchema(tool) ?? action.schema,
                                                   wake: execution.wake, recordShims: false)
            } catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
        }
        if action.tool == "chat_post" {
            do { _ = try namedChatPostDestination(input) }
            catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
        }
        if let refused = ToolDispatcher.nameLedWait(tool: CanonicalToolNameDispatcher.canonical(action.tool), input: input,
            dataRoot: quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()) {
            return ChatToolOutcome.failure(error: refused, tool: action.tool)
        }
        if action.tool == "my_queue", let verb = action.input["verb"]?.scalarText, ["add", "update"].contains(verb) {
            let checked = await runMyQueue(verb: verb, input: input, surface: surface, turn: turn, checking: true)
            return checked == .null ? nil : checked
        }
        if action.tool == "desk_wait", let on = input["on"] {
            do {
                let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                let words = try await ToolDispatcher.checkDeskWait(on, item: input["handle"]?.nonblankString, dataRoot: root, turn: turn)
                return words.map(Self.wouldWait)
            }
            catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
        }
        if action.tool == "request_interaction" {
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            if case .object(var result) = await ToolDispatcher.requestedInteraction(invocation: execution.invocation, input: input, dataRoot: root) {
                if result["already_done"] == .bool(true) {
                    result["status"] = .string("would")
                    result["would_card"] = .bool(false)
                    result["detail"] = result["summary"]
                    return .object(result)
                }
                if result["status"] == .string("failed") { return .object(result) }
            }
        }
        if let gate = action.schema?.macIntegration {
            do {
                if let refusal = try await ToolDispatcher.switchRefusal(integration: gate.integration,
                    mode: gate.mode, store: macIntegrationPermissionStore) { return refusal }
            } catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
        }
        if action.isFold { return await execution.validate?(action.tool, input, turn) }
        if action.isCard { return await cardRefusal(input: input, surface: surface, turn: turn) }
        if action.id == "setting.set" { return await settingRefusal(input: input, turn: turn, execution: execution) }
        if action.tool == "rewrite_memory" {
            let root = quietHost()?.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            do {
                try await Self.checkMemoryRewrite(root: root, input: input, surface: surface, turn: turn)
            } catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
        }
        if action.tool == "mind_run", let verb = action.input["verb"]?.scalarText,
           ["reject", "undo", "revise"].contains(verb),
           case .failure(let refusal) = StudioCanonSeatGate.liveTurnProvenance(turn: turn) {
            return Self.failure(refusal.rawValue,
                "mind.\(verb): \(refusal.spoken). It is done from inside your own conversation, in your own turn.")
        }
        if ["upkeep", "connections", "provider"].contains(action.tool) {
            guard let host = quietHost() else { return Self.unattachedFailure() }
            return await host.verbFence(tool: action.tool, verb: action.input["verb"]?.scalarText ?? "", input: input, turn: turn)
        }
        if let lifecycle = action.lifecycle, lifecycle != .drop, lifecycle != .change || action.input["verb"]?.scalarText == "save" {
            if action.tool == "sense_lifecycle" {
                do { return try await runSenseLifecycle(input: input.merging(["preview": .bool(true)]) { $1 }, turn: turn) }
                catch { return ChatToolOutcome.failure(error: error, tool: action.tool) }
            }
            guard let host = quietHost() else { return Self.unattachedFailure() }
            let asked = await host.managePart(verb: action.input["verb"]?.scalarText ?? "",
                                               input: input.merging(["preview": .bool(true)]) { $1 },
                                               steer: Self.skillSteer(surface: surface, turn: turn),
                                               turn: turn, invocation: execution.partInvocation(turn: turn, surface: surface, preview: true))
            let would = asked.fields.filter { $0.key.hasPrefix("would_") || ["versions", "tools"].contains($0.key) }
            guard !asked.ok else {
                return .object(would.merging(["status": .string("would"), "detail": .string(asked.detail)]) { $1 })
            }
            return Self.failure(asked.fields["reason"]?.scalarText ?? "refused", asked.detail,
                                extra: would.merging(["would_card": .bool(asked.fields["needs_owner"] == .bool(true))]) { $1 })
        }
        guard ["inbox", "chat_session", "interaction_act"].contains(action.tool) else { return nil }
        guard let host = quietHost() else { return Self.unattachedFailure() }
        let verb = action.input["verb"]?.scalarText ?? ""
        switch action.tool {
        case "inbox": return await host.inboxFence(verb: verb, input: input, turn: turn)
        case "chat_session":
            let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
            let fullMac = await Self.freshQuietPosture(dataRoot: root)?.name == Self.fullMacModeName
            let reachesUser: Bool
            do { reachesUser = try await Self.reachesUser(surface: surface, fullMac: fullMac, dataRoot: root, turn: turn) }
            catch { return ChatToolOutcome.failure(error: error, tool: "chat_session", effects: ToolFailureError.Effects.none) }
            return await host.chatSessionFence(verb: verb, input: input, reachesUser: reachesUser, turn: turn)
        default: return await composerRefusal(verb: verb, input: input, surface: surface, host: host, turn: turn)
        }
    }
}

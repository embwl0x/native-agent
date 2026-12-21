import Foundation
import MacNerves
import DeskCore
import NativeAgentCore
import PersistenceCore
import MindCore
import ProviderRouting
import SenseCore
// Blueprint: | `ToolDispatcher+Persona.swift` | `ToolDispatcher`; persona reads and writes through mind; build and route owners |


extension ToolDispatcher {
    private static let personaDocMaxBytes = 64 * 1024

    func impl_get_persona_doc(input: GetPersonaDocArgs) async throws -> JSONValue {
        guard let doc = input.doc ?? input.kind else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher: missing or non-string 'doc'")
        }
        guard let document = Self.selfDocument(named: doc) else {
            throw AutonomyGateError.toolDenied(reason: """
                ToolDispatcher: '\(doc)' is not a document of the self; name one of \(SelfInMind.documents.joined(separator: ", ")) \
                or surface:<surface>
                """)
        }
        let result = try await readPersona(kind: document.lowercased(), document: document)
        guard case .object(let fields) = result else {
            throw ToolFailureError("Persona reader returned an invalid response.", effects: .none)
        }
        guard case .string(let text)? = fields["content"] else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher: " + (ToolResult(result).failure ?? "Persona document read failed."))
        }
        let bytes = Data(text.utf8)
        if bytes.count > Self.personaDocMaxBytes {
            var head = bytes.prefix(Self.personaDocMaxBytes)
            while !head.isEmpty, String(data: head, encoding: .utf8) == nil { head.removeLast() }
            let headText = String(decoding: head, as: UTF8.self)
            return .string(headText + "\n... [truncated, \(bytes.count) bytes total]")
        }
        return .string(text)
    }

    func impl_persona_read(input: PersonaReadArgs) async throws -> JSONValue {
        let kind = PersonaEngine.canonicalizeKind(input.kind)
        guard PersonaEngine.personaReadKinds.contains(kind) else {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher persona_read kind must be one of: \(PersonaEngine.personaReadKinds.sorted().joined(separator: ", "))")
        }
        let result = try await readPersona(kind: kind, document: kind.uppercased())
        if case .object(let fields) = result, fields["ok"] == .bool(false) {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher persona_read: " + (ToolResult(result).failure ?? ""))
        }
        return result
    }

    private func readPersona(kind: String, document: String) async throws -> JSONValue {
        let text: String?
        do {
            text = try await MemoryStore.selfStorage(dataRoot: dataRoot).selfText(document: document)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return PersonaSystemActions.personaUnreadable(error)
        }
        return PersonaSystemActions.personaReadResult(kind: kind, document: document, content: text)
    }

    private static func selfDocument(named raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = name.lowercased().hasSuffix(".md") ? String(name.dropLast(3)) : name
        if bare.lowercased().hasPrefix(SelfInMind.surfacePrefix) {
            let surface = String(bare.dropFirst(SelfInMind.surfacePrefix.count))
            return surface.isEmpty ? nil : SelfInMind.surfaceDocument(surface)
        }
        return SelfInMind.documents.first { $0.caseInsensitiveCompare(bare) == .orderedSame }
    }

    private func personaWriteKind(_ kind: String) throws -> String {
        let canon = canonicalPersonaKind(kind)
        if canon == "user" {
            throw PersonaWriteError.invalidInput(PersonaEngine.memoryOwnedUserDocMessage)
        }
        guard PersonaEngine.personaWriteKinds.contains(canon) else {
            throw PersonaWriteError.invalidInput(
                "kind must be one of: \(PersonaEngine.personaWriteKinds.sorted().joined(separator: ", "))")
        }
        return canon
    }

    private func changePersona(kind: String, title: String?, content: String, reason: String,
                               keeping: (@Sendable (_ current: String) throws -> Void)? = nil,
                               holding: (from: [String], context: MemoryWriteContext)? = nil) async throws -> JSONValue {
        let canon = try personaWriteKind(kind)
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if title == "" {
            throw PersonaWriteError.invalidInput("title is required")
        }
        let document = canon.uppercased()
        let edit = title.map { "\n\n## \($0)\n\(content)" } ?? content
        let appending = title != nil
        let changing: @Sendable (String?) throws -> String? = { current in
            guard let current else { throw PersonaEngineError.underlying("\(document) is not held in mind; nothing was written.") }
            try keeping?(current)
            return appending ? PersonaEngine.rstrip(current) + edit : edit
        }
        let change: SelfInMind.Change
        let held: SelfInMind.Held?
        if let holding {
            let holdingNow = try await memoryV2.hold(
                document: document, from: holding.from, reason: reason, context: holding.context, changing)
            held = holdingNow
            change = holdingNow.change
        } else {
            held = nil
            change = try await MemoryStore.selfStorage(dataRoot: dataRoot).changeSelf(
                document: document, by: .agent, reason: reason, changing)
        }
        var fields: [String: JSONValue] = [
            "status": .string("saved"),
            "ok": .bool(true),
            "kind": .string(canon),
        ]
        if appending {
            fields["bytes_appended"] = .int(Int64(edit.utf8.count))
        } else {
            fields["bytes_written"] = .int(Int64(edit.utf8.count))
            fields["content_digest"] = change.digest.map(JSONValue.string)
        }
        if let held, holding?.from.isEmpty == false {
            fields["held_from"] = .array(held.graduated.map(JSONValue.string))
            if !held.stillRecalled.isEmpty {
                fields["still_recalled"] = .array(held.stillRecalled.map {
                    .object(["id": .string($0.id), "why": .string($0.why)])
                })
            }
        }
        return .object(fields)
    }

    func impl_persona_write(input: PersonaWriteArgs) async throws -> JSONValue {
        let kind = input.kind
        let content = input.content
        var retire: [String: String] = [:]
        for (line, why) in input.retire ?? [:] where !why.trimmingCharacters(in: .whitespaces).isEmpty {
            retire[line.trimmingCharacters(in: .whitespacesAndNewlines)] = why
        }
        let store = REMProposalStore(dataRoot: dataRoot)
        let keeping: @Sendable (String) throws -> Void = { [retire] current in
            let rows: [REMProposalRow]
            do { rows = try store.loadAllStrictly() } catch {
                throw PersonaWriteError.ioFailure("the REM approval history could not be read "
                    + "(\(error.localizedDescription)), so GROWTH's approved lines can't be checked. Nothing was written.")
            }
            let dropped = Self.remLines(rows, in: current).filter {
                !REMGrowthWriter.containsEntryParagraph(content, $0) && retire[$0] == nil
            }
            guard dropped.isEmpty else {
                throw PersonaWriteError.invalidInput(
                    "this GROWTH rewrite drops \(dropped.count) line(s) REM approved:\n"
                    + dropped.map { "- \"\($0)\"" }.joined(separator: "\n")
                    + "\nKeep each one, or retire it with a reason: retire: {\"<the line, exactly>\": \"<why it goes>\"}. "
                    + "Nothing was written.")
            }
        }
        do {
            let result = try await changePersona(kind: kind, title: nil, content: content, reason: "persona_tool_write",
                keeping: canonicalPersonaKind(kind) == "growth" ? keeping : nil)
            var fields: [String: JSONValue] = [:]
            if case .object(let saved) = result { fields = saved }
            if !retire.isEmpty, canonicalPersonaKind(kind) == "growth" {
                do {
                    let retired = try store.loadAllStrictly().filter { row in
                        let line = row.proposalText.trimmingCharacters(in: .whitespacesAndNewlines)
                        return row.status != "denied" && retire[line] != nil && !REMGrowthWriter.containsEntryParagraph(content, line)
                    }
                    for row in retired {
                        try await REMTombstoneStore(dataRoot: dataRoot).record(
                            row, reason: retire[row.proposalText.trimmingCharacters(in: .whitespacesAndNewlines)] ?? "")
                    }
                    try await REMConsolidator.emitREMPinsIndex(dataRoot: dataRoot)
                    fields["retired"] = .array(retired.map { .string($0.proposalText) })
                } catch {
                    fields["retire_failed"] = .string("GROWTH was written, but retiring its lines failed "
                        + "(\(error.localizedDescription)); REM may offer them again.")
                }
            }
            return .object(fields)
        } catch {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher persona_write failed: \(error.localizedDescription)"
            )
        }
    }

    static func remLines(_ rows: [REMProposalRow], in body: String) -> [String] {
        rows.filter { $0.status != "denied" && REMProposalStore.supportsProposalTarget($0.targetDoc) }
            .map { $0.proposalText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { REMGrowthWriter.containsEntryParagraph(body, $0) }
    }

    func impl_persona_append_section(turn: Turn, invocation: ChatToolInvocation, input: PersonaAppendSectionArgs) async throws -> JSONValue {
        do {
            return try await changePersona(kind: input.kind, title: input.title, content: input.content,
                reason: "persona_section_appended", holding: (from: input.from ?? [], context: personaMemoryContext(turn: turn, invocation: invocation)))
        } catch let failure as ToolFailureError {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher persona_append_section failed: \(error.localizedDescription)"
            )
        }
    }

    private func personaMemoryContext(turn: Turn, invocation: ChatToolInvocation) -> MemoryWriteContext {
        MemoryWriteContext(turn: turn, senseReads: invocation.senseRead?.senseReads ?? invocation.senseReads,
                           telling: MemoryRoot.Telling(how: .kept))
    }

    func impl_persona_rest(turn: Turn, invocation: ChatToolInvocation, input: PersonaRestArgs) async throws -> JSONValue {
        do {
            let canon = try personaWriteKind(input.kind)
            let because = input.because.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !because.isEmpty else { throw PersonaWriteError.invalidInput("because is required: one line saying why it rests") }
            let rested = try await memoryV2.rest(
                document: canon.uppercased(), passage: input.passage, because: because, by: .agent,
                context: personaMemoryContext(turn: turn, invocation: invocation))
            var fields: [String: JSONValue] = [
                "status": .string("rested"),
                "ok": .bool(true),
                "kind": .string(canon),
                "memory_id": .string(rested.memory.id),
                "held_since": .string(rested.heldSince),
                "content_digest": rested.change.digest.map(JSONValue.string) ?? .null,
                "bytes_rested": .int(Int64(rested.memory.text.utf8.count)),
            ]
            if canon == "growth" {
                do {
                    let retired = try await REMConsolidator.retireRestedLessons(rested.change, because: because, dataRoot: dataRoot)
                    if !retired.isEmpty {
                        try await REMConsolidator.emitREMPinsIndex(dataRoot: dataRoot)
                        fields["retired"] = .array(retired.map { .string($0.proposalText) })
                    }
                } catch {
                    fields["retire_failed"] = .string("The passage rested, but retiring its REM lines failed "
                        + "(\(error.localizedDescription)); REM may offer them again.")
                }
            }
            return .object(fields)
        } catch let failure as ToolFailureError {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher persona_rest failed: \(error.localizedDescription)")
        }
    }

    func impl_agent_introspect(turn: Turn, input: AgentIntrospectArgs, session: String?, surface: String) async throws -> JSONValue {
        let sessionId = session ?? input.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fullDetail = (input.detail ?? "compact")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == "full"
        let pid = ProcessInfo.processInfo.processIdentifier
        let provider = await Self.providerStamp(turn: turn, dataRoot: dataRoot)
        let runtimeInstanceID = "swift-native-\(pid)"
        var response: [String: JSONValue] = [
            "status": .string("ok"),
            "detail": .string(fullDetail ? "full" : "compact"),
            "invoked_as": .string("agent_introspect"),
            "runtime": .string("swift-native"),
            "provider": provider,
            "dispatch": .object([
                "provider_tools_field": .bool(true),
                "tool_loop": .string("TurnEngine.executeTurnWithStreamingToolLoop"),
                "dispatcher": .string("ToolDispatcher"),
            ]),
            "identity": .object([
                "bundle_id": Bundle.main.bundleIdentifier.map(JSONValue.string) ?? .null,
                "data_root": .string(dataRoot.path),
                "build": Self.buildStamp(identity: .current),
            ]),
            "launch": .object([
                "runtime_instance_id": .string(runtimeInstanceID), "process_id": .int(Int64(pid)),
                "note": .string("These ids identify this running process only and change on relaunch; they are not your durable identity."),
            ]),
            "tool_state": .string("""
                app is your one door; app {find} finds an action by what you want done. Request detail=full for diagnostic roots and outcome \
                population health
                """),
        ]
        if case .object(let stamp) = provider, case .string(let model)? = stamp["model"] {
            var window = try await ContextWindowPolicy.readout(
                forModel: model, providerID: stamp["name"]?.stringValue, dataRoot: dataRoot,
                call: LLMCall(turn: turn, surface: turn.runtime?.surface ?? "chat", purpose: "agent.introspect"))
            window["route"] = .object(stamp.filter { ["name", "model", "surface", "reasoning_effort", "source"].contains($0.key) })
            window["owner"] = .string("""
                The surface's provider/model/effort route selects the model. ProviderRouting's verified model catalog supplies its native \
                default window. Effort is routing context, not a separate window multiplier.
                """)
            response["context_window"] = .object(window)
        }
        if !sessionId.isEmpty {
            response["conversation_session_id"] = .string(sessionId)
        }
        guard fullDetail else { return .object(response) }

        let catalog = try await catalogSnapshot(turn: turn, includeSchemas: false, surface: surface)
        let availableTools = Set(catalog.names.filter { !Self.isModelHidden($0) })
        let modelVisibleAvailableTools = Self.modelVisibleCatalogToolNames(availableTools)
        let activeTools = Self.alwaysOnCoreNames
            .union(turn.offeredTools ?? [])
            .intersection(modelVisibleAvailableTools)
            .sorted()
        let personaRoot = PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        let trustedRoots = try await trustedWorkspaceRoots()
        let outcomeDimensionHealth: JSONValue
        do {
            let audit = try await OutcomeDimensionStatePopulationReader(
                dataRoot: dataRoot,
                since: Calendar.current.date(byAdding: .day, value: -7, to: Date())
            ).read()
            outcomeDimensionHealth = audit.jsonValue
        } catch {
            outcomeDimensionHealth = .object([
                "status": .string("unavailable"),
                "absent_is_zero": .bool(false),
                "error_class": .string(String(describing: type(of: error))),
            ])
        }
        response["outcome_dimension_health"] = outcomeDimensionHealth
        response["data_root"] = .string(dataRoot.path)
        response["persona_root"] = .string(personaRoot.path)
        response["read_root"] = .string(rootForRead.path)
        response["trusted_workspace_roots"] = .array(trustedRoots.map { .string($0.path) })
        response["active_tools"] = .array(activeTools.map { .string($0) })
        response["active_tool_count"] = .int(Int64(activeTools.count))
        response["available_tool_count"] = .int(Int64(modelVisibleAvailableTools.count))
        response["tool_count_semantics"] = .object([
            "active_tool_count": .string("""
                How many names the model is offered to call directly this turn. The app door counts when the surface catalog offers it.
                """),
            "available_tool_count": .string("""
                How many names in this surface's catalog the model can call directly. Only app is, so this is 1, or 0 when app is missing; \
                actions are reached through app and are not counted here.
                """),
        ])
        response["discovery"] = .string("every capability is an app action: app {} is home and the pages, app {find} finds an action")
        response["build"] = Self.buildStamp(identity: .current)
        return .object(response)
    }

    static func buildStamp(identity: NativeAgentBuildIdentity) -> JSONValue {
        .object([
            "version": identity.unavailableReason == nil ? .string(identity.version) : .null,
            "build": identity.unavailableReason == nil ? .string(identity.build) : .null,
            "exactSourceRevision": identity.exactSourceRevision.map(JSONValue.string) ?? .null,
            "sourceDirty": identity.sourceDirty.map(JSONValue.bool) ?? .null,
            "sourceContentID": identity.sourceContentID.map(JSONValue.string) ?? .null,
            "unavailableReason": identity.unavailableReason.map(JSONValue.string) ?? .null,
        ])
    }

    static func providerStamp(turn: Turn?, dataRoot: URL) async -> JSONValue {
        let router = ProviderRouter(dataRoot: dataRoot)
        if let runtime = turn?.runtime,
           !runtime.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .object([
                "name": runtime.providerID.map(JSONValue.string) ?? .null,
                "model": .string(runtime.model),
                "surface": .string(runtime.surface),
                "reasoning_effort": (turn?.admission?.reasoningEffort).map(JSONValue.string) ?? .null,
                "source": .string(runtime.providerID == nil ? "unavailable" : "live_turn"),
                "error": runtime.providerID == nil ? .string("The admitted turn provider identity is unavailable; repair the turn context producer.") : .null,
            ])
        }
        do {
            let snapshot = try await router.checkedRoutingSnapshot()
            guard let pref = ProviderRoutingSurfaceLookup.value(snapshot.preferences, "chat"), !pref.model.isEmpty else {
                return .object(["name": .null, "model": .null, "source": .string("unconfigured")])
            }
            let surfaceActiveProvider = ProviderRoutingSurfaceLookup.value(
                snapshot.activeProviders,
                "chat"
            )
            return .object([
                "name": surfaceActiveProvider.map(JSONValue.string) ?? .null,
                "model": .string(pref.model),
                "surface": .string("chat"),
                "reasoning_effort": .string(pref.reasoningEffort),
                "surface_active_provider": surfaceActiveProvider.map { JSONValue.string($0) } ?? .null,
                "source": .string("configured"),
            ])
        } catch { return .object([
            "name": .null,
            "model": .null,
            "source": .string("unavailable"),
            "error": .string(error.localizedDescription),
        ]) }
    }
}

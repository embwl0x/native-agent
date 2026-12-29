import Foundation
import MacNerves
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import ProviderRouting
import SenseCore
// Blueprint: | `ToolDispatcher+Persona.swift` | `ToolDispatcher`; persona reads and writes through mind; build and route owners |


extension ToolDispatcher {
    private static let personaDocMaxBytes = 64 * 1024

    func impl_get_persona_doc(turn: Turn, surface: String, input: GetPersonaDocArgs) async throws -> JSONValue {
        guard let doc = (input.doc ?? input.kind)?.id else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher: missing or non-string 'doc'")
        }
        guard let document = Self.selfDocument(named: doc) else {
            throw AutonomyGateError.toolDenied(reason: """
                ToolDispatcher: '\(doc)' is not a document of the self; name one of \(SelfInMind.documents.joined(separator: ", ")) \
                or surface:<surface>
                """)
        }
        guard var held = try await heldDocument(document, turn: turn, surface: surface, kind: document.lowercased()), let text = held.content else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher: \(document) is not held in mind.")
        }
        let bytes = Data(text.utf8)
        if bytes.count > Self.personaDocMaxBytes {
            var head = bytes.prefix(Self.personaDocMaxBytes)
            while !head.isEmpty, String(data: head, encoding: .utf8) == nil { head.removeLast() }
            held.content = String(decoding: head, as: UTF8.self)
            held.truncated = true
            held.undertakings = nil
        }
        return try held.answer(status: "ok")
    }

    func impl_persona_read(turn: Turn, surface: String, input: PersonaReadArgs) async throws -> JSONValue {
        let kind = PersonaEngine.canonicalizeKind(input.kind.id)
        guard PersonaEngine.personaReadKinds.contains(kind) else {
            throw AutonomyGateError.toolDenied(
                reason: "ToolDispatcher persona_read kind must be one of: \(PersonaEngine.personaReadKinds.sorted().joined(separator: ", "))")
        }
        guard let held = try await heldDocument(kind.uppercased(), turn: turn, surface: surface, kind: kind) else {
            throw AutonomyGateError.toolDenied(reason: "ToolDispatcher persona_read: \(kind.uppercased()) is not held in mind.")
        }
        return try held.answer(status: "ok")
    }

    private func heldDocument(_ document: String, turn: Turn, surface: String, kind: String) async throws -> SelfDocument? {
        let text: String?
        var undertakings: [SelfDocument.Undertaking] = []
        do {
            let storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
            if document == "USER" {
                let recall = try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) && !turn.untrustedSteering
                text = try await storage.userPromptCore(surface: surface, includePins: recall).document
            } else if document == "GROWTH", !turn.untrustedSteering, turn.originPrincipal == "person",
                      (turn.afterTurnOrigin?.attribution ?? turn.messageAttribution)?.speaker == .owner,
                      try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot) {
                let parts = try await storage.selfInMind(persona: SelfInMind.canonical, document: document)
                text = SelfInMind.text(parts)
                for (index, part) in parts.enumerated() {
                    guard let origin = SelfInMind.Undertaking.read(part.origin) else { continue }
                    undertakings.append(.init(paragraph: index + 1, occasion: origin.occasion, clause: origin.clause))
                }
            } else {
                text = try await storage.selfText(document: document)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AutonomyGateError.toolDenied(reason: "Could not read the self from mind: \(error.localizedDescription)")
        }
        return text.map {
            SelfDocument(kind: kind, undertakings: undertakings.isEmpty ? nil : undertakings,
                         content: $0, sizeBytes: $0.utf8.count, contentDigest: SHA256Hex.of(Data($0.utf8)))
        }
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

    private func exchangeOrigin(for document: String, turn: Turn) async -> String? {
        guard document == "SOUL" || document == "VOICE", !turn.untrustedSteering,
              let origin = turn.afterTurnOrigin, origin.runId == turn.run,
              (origin.attribution ?? turn.messageAttribution)?.speaker == .owner,
              !origin.sessionId.isEmpty, !origin.messageId.isEmpty,
              await ChatTurnSteering.shared.canAttributeToOpeningMessage(sessionId: origin.sessionId, turn: turn, dataRoot: dataRoot)
        else { return nil }
        return CognitiveLivedMoment.turnID(sessionId: origin.sessionId, messageId: origin.messageId)
    }

    private func changePersona(turn: Turn, kind: String, title: String?, content: String, reason: String,
                               keeping: (@Sendable (_ current: String) throws -> Void)? = nil,
                               holding: (from: [String], context: MemoryWriteContext)? = nil) async throws -> SelfDocument {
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
        let origin = await exchangeOrigin(for: document, turn: turn)
        if let holding {
            let holdingNow = try await memoryV2.hold(
                document: document, from: holding.from, exchangeOrigin: origin, reason: reason, context: holding.context, changing)
            held = holdingNow
            change = holdingNow.change
        } else {
            held = nil
            change = try await MemoryStore.selfStorage(dataRoot: dataRoot).changeSelf(
                document: document, by: .agent, origin: origin, reason: reason, changing)
        }
        var saved = SelfDocument(kind: canon, contentDigest: change.digest)
        if appending { saved.bytesAppended = edit.utf8.count } else { saved.bytesWritten = edit.utf8.count }
        if let held, holding?.from.isEmpty == false {
            saved.heldFrom = held.graduated
            if !held.stillRecalled.isEmpty { saved.stillRecalled = held.stillRecalled.map { .init(id: $0.id, why: $0.why) } }
        }
        return saved
    }

    func impl_persona_write(turn: Turn, input: PersonaWriteArgs) async throws -> JSONValue {
        let kind = input.kind.id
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
            var saved = try await changePersona(turn: turn, kind: kind, title: nil, content: content, reason: "persona_tool_write",
                keeping: canonicalPersonaKind(kind) == "growth" ? keeping : nil)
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
                    saved.retired = retired.map(\.proposalText)
                } catch {
                    saved.retireFailed = "GROWTH was written, but retiring its lines failed (\(error.localizedDescription)); REM may offer them again."
                }
            }
            return try saved.answer(status: "saved")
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
            return try await changePersona(turn: turn, kind: input.kind.id, title: input.title, content: input.content, reason: "persona_section_appended",
                holding: (from: (input.from ?? []).map(\.id), context: personaMemoryContext(turn: turn, invocation: invocation))).answer(status: "saved")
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
            let canon = try personaWriteKind(input.kind.id)
            let because = input.because.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !because.isEmpty else { throw PersonaWriteError.invalidInput("because is required: one line saying why it rests") }
            let rested = try await memoryV2.rest(
                document: canon.uppercased(), passage: input.passage, because: because, by: .agent,
                context: personaMemoryContext(turn: turn, invocation: invocation))
            var saved = SelfDocument(kind: canon, contentDigest: rested.change.digest, bytesRested: rested.memory.text.utf8.count,
                                     memoryId: rested.memory.id, heldSince: rested.heldSince)
            if canon == "growth" {
                do {
                    let retired = try await REMConsolidator.retireRestedLessons(rested.change, because: because, dataRoot: dataRoot)
                    if !retired.isEmpty {
                        try await REMConsolidator.emitREMPinsIndex(dataRoot: dataRoot)
                        saved.retired = retired.map(\.proposalText)
                    }
                } catch {
                    saved.retireFailed = "The passage rested, but retiring its REM lines failed (\(error.localizedDescription)); REM may offer them again."
                }
            }
            return try saved.answer(status: "rested")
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
        var reading = Introspection(provider: provider, build: Self.runningBuild(.current),
            conversationSessionId: sessionId.isEmpty ? nil : sessionId, bundleId: Bundle.main.bundleIdentifier, dataRoot: dataRoot.path,
            launch: .init(runtimeInstanceId: "swift-native-\(pid)", processId: Int(pid),
                note: "These ids identify this running process only and change on relaunch; they are not your durable identity."),
            toolState: """
                app is your one door; app {find} finds an action by what you want done. Request detail=full for diagnostic roots and outcome \
                population health
                """)
        if let model = provider.model {
            reading.contextWindow = try await ContextWindowPolicy.readout(
                forModel: model, providerID: provider.name, dataRoot: dataRoot,
                call: LLMCall(turn: turn, surface: turn.runtime?.surface ?? "chat", purpose: "agent.introspect"))
        }
        guard fullDetail else { return try reading.answer(status: "ok") }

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
            let audit = try OutcomeDimensionStatePopulationReader(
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
        reading.diagnostics = .init(activeTools: activeTools, availableToolCount: modelVisibleAvailableTools.count, toolCountNote: """
            active_tools are the names the model is offered to call directly this turn; available_tool_count counts those in this surface's catalog. \
            Only app is one, so each is 1, or 0 when app is missing; actions are reached through app and are not counted here.
            """, personaRoot: personaRoot.path, readRoot: rootForRead.path, trustedWorkspaceRoots: trustedRoots.map(\.path),
            outcomeDimensionHealth: outcomeDimensionHealth)
        return try reading.answer(status: "ok")
    }

    private static func runningBuild(_ identity: NativeAgentBuildIdentity) -> Introspection.Build {
        let known = identity.unavailableReason == nil
        return .init(version: known ? identity.version : nil, build: known ? identity.build : nil,
            exactSourceRevision: identity.exactSourceRevision, sourceDirty: identity.sourceDirty, sourceContentId: identity.sourceContentID,
            unavailableReason: identity.unavailableReason)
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

    private static func providerStamp(turn: Turn?, dataRoot: URL) async -> Introspection.Provider {
        if let runtime = turn?.runtime,
           !runtime.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .init(name: runtime.providerID, model: runtime.model, surface: runtime.surface,
                reasoningEffort: turn?.admission?.reasoningEffort, source: runtime.providerID == nil ? "unavailable" : "live_turn",
                error: runtime.providerID == nil ? "The admitted turn provider identity is unavailable; repair the turn context producer." : nil)
        }
        do {
            let snapshot = try await ProviderRouter(dataRoot: dataRoot).checkedRoutingSnapshot()
            guard let pref = ProviderRoutingSurfaceLookup.value(snapshot.preferences, "chat"), !pref.model.isEmpty else {
                return .init(source: "unconfigured")
            }
            return .init(name: ProviderRoutingSurfaceLookup.value(snapshot.activeProviders, "chat"), model: pref.model, surface: "chat",
                         reasoningEffort: pref.reasoningEffort, source: "configured")
        } catch { return .init(source: "unavailable", error: error.localizedDescription) }
    }
}

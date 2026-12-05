import Dispatch
import Foundation
import NativeAgentCore
import MindCore
import PersistenceCore
import SenseCore
import DeskCore
// Blueprint: | `SwiftNativeTurnEngine+ContextPacket.swift` | Assemble context flow, persona, tool catalog and reach |

extension SwiftNativeTurnEngine {
    func prepareContextFlow(_ gathering: ContextGathering, surface: String, personaOverride: String?, sessionID: String?,
        recentTurns: [String], recentExchanges: [[String]], attention: AttentionInputs, suppressActiveIntent: Bool,
        contextFlowMode: ContextFlowMode, crossSessionRecall: Bool, readyQueryEmbedding: ContextQueryEmbeddingValue?,
        semanticRecallEnabled: Bool, userMemoryCore: [String], turn: Turn) async throws -> ContextPreparedTurn? {
        let queryMessage = gathering.queryMessage, turnBudget = gathering.turnBudget, currentTurnClock = gathering.currentTurnClock
        let contextFlowRequest = ContextTurnRequest(
            surface: ContextSurface(rawValue: surface),
            origin: Self.contextOrigin(for: surface),
            userMessage: queryMessage,
            personaIDHint: personaOverride,
            sessionID: sessionID,
            recentTurns: recentTurns,
            recentExchanges: recentExchanges,
            activeTask: suppressActiveIntent ? nil : attention.activeTask,
            unresolvedQuestion: attention.unresolvedQuestion,
            goal: suppressActiveIntent ? nil : attention.goal,
            cognitiveActivation: attention.cognitiveActivation,
            suppressedAtomIDs: attention.suppressedAtomIDs,
            queryEmbedding: readyQueryEmbedding,
            // One bounded expansion preserves mandatory context and room for ranked context.
            characterBudget: turnBudget.packetChars,
            maximumCharacterBudget: turnBudget.packetExpandedChars,
            postMandatoryCharacterReserve: turnBudget.packetPostMandatoryReserve,
            // Required persona documents already ride the stable segment; do not duplicate them in the volatile packet.
            userMemoryCore: userMemoryCore,
            memoryRecallEnabled: crossSessionRecall && semanticRecallEnabled,
            // The same number the renderer cuts at, so the selector publishes a
            // pointer for exactly the atoms that get cut.
            packetAtomExpandThresholdChars:
                ContextBudgetPolicy.packetAtomExpandThresholdChars,
            memoryAtomRowLimit: crossSessionRecall ? turnBudget.recallRowLimit : 0,
            // Memory ages read the same pinned instant as the turn's clock facts; selection keeps its own bucket.
            turnTime: currentTurnClock
        )
        var preparedContextTurn: ContextPreparedTurn?
        switch contextFlowMode {
        case .off:
            gathering.trace.setFlag("contextFlow.enabled", false)
        case .active:
            if gathering.rehearsing {
                guard gathering.recallUnavailableReasons.isEmpty else { return nil }
                _ = try? await contextFlow?.rehearseContextTurn(contextFlowRequest)
                return nil
            }
            gathering.trace.setFlag("contextFlow.enabled", true)
            let start = DispatchTime.now().uptimeNanoseconds
            do {
                preparedContextTurn = try await contextFlow?.prepareContextTurn(contextFlowRequest, turn: turn)
                try Task.checkCancellation()
                if let expansion = preparedContextTurn?.budgetExpansion {
                    gathering.trace.setFlag("contextFlow.budgetExpanded", true)
                    gathering.trace.setCount(
                        "contextFlow.requestedCharacterBudget",
                        expansion.requestedCharacterBudget
                    )
                    gathering.trace.setCount(
                        "contextFlow.effectiveCharacterBudget",
                        expansion.effectiveCharacterBudget
                    )
                    gathering.trace.setCount(
                        "contextFlow.maximumCharacterBudget",
                        expansion.maximumCharacterBudget
                    )
                    gathering.trace.setCount(
                        "contextFlow.grantedPostMandatoryReserve",
                        expansion.grantedPostMandatoryReserve
                    )
                }
                gathering.trace.record(.contextFlowPrepare, since: start, of: .contextBase)
            } catch {
                try Task.checkCancellation()
                gathering.trace.record(.contextFlowPrepare, since: start, of: .contextBase)
                // Recall gaps were named above. Required context still must prepare;
                // a stand-in prompt cannot replace a failed generation or persona.
                throw TurnEngineError.contextLoadFailed(underlying: error)
            }
        }
        return preparedContextTurn
    }
    func compilePersona(_ gathering: ContextGathering, surface: String, personaOverride: String?, sessionID: String?,
        preparedContextTurn: ContextPreparedTurn?, userMemoryCore: [String], turn: Turn) async throws
        -> (personaMap: [String: String], personaFingerprint: String, resolvedPersonaID: String?, compiledPersonaPrompt: String,
            stableUserCore: [String], stableDocuments: StablePrefixPersonaDocuments, userDocument: String?) {
        let queryMessage = gathering.queryMessage
        var personaMap: [String: String]
        let personaFingerprint: String
        let resolvedPersonaID: String?
        let compiledPersonaPrompt: String
        let personaStartNs = DispatchTime.now().uptimeNanoseconds
        // Only the USER preamble belongs in the stable prefix; the same bounded facts ride the dynamic packet on every turn.
        let stableUserCore: [String] = []
        let stableDocuments = Self.stablePrefixPersonaDocuments(preparedContextTurn)
        do {
            if let preparedContextTurn {
                resolvedPersonaID = preparedContextTurn.mirror.personaID.rawValue
                var documents = Dictionary(preparedContextTurn.mirror.documents.map {
                    (String($0.id.rawValue.dropLast(3)), $0.text)
                }, uniquingKeysWith: { first, _ in first })
                documents["IDENTITY"] = try PersonaCompiler.identityPrompt(dataRoot: await persona.dataRootURL)
                if !preparedContextTurn.kernel.surfaceGuidance.isEmpty {
                    documents["surfaceGuidance"] = preparedContextTurn.kernel.surfaceGuidance
                }
                personaFingerprint = PersonaCompiler.fingerprint(documents: documents, surface: surface)
                personaMap = documents
                compiledPersonaPrompt = PersonaCompiler.renderPrompt(documents: documents.filter { $0.key == "IDENTITY" })
                    + "\n\n" + preparedContextTurn.kernel.renderedPrompt
                gathering.trace.setCount(
                    "contextFlow.selectedAtoms",
                    preparedContextTurn.packet.selectedItems.count
                )
                gathering.trace.setCount(
                    "contextFlow.packetChars",
                    preparedContextTurn.packet.characterCount
                )
                gathering.trace.setCount(
                    "contextFlow.memoryRecords",
                    preparedContextTurn.selectedMemoryRecordIDs.count
                )
                if let why = Self.memoryWhyPayload(preparedContextTurn, message: queryMessage) {
                    TurnTraceBus.fireFromContext(kind: "mind.why", sessionId: sessionID, surface: surface, payload: why, turn: turn)
                }
                // Count semantic-floor refusals so a quiet packet distinguishes irrelevant memory from unavailable embedding evidence.
                let memoryFloorDropped = preparedContextTurn.packet.receipt
                    .memoryFloorDroppedCount
                if memoryFloorDropped > 0 {
                    gathering.trace.setCount("contextFlow.memoryFloorDropped", memoryFloorDropped)
                }
                // Expandable count must equal truncated count; any gap means a cut body has no usable recovery pointer.
                let truncation = Self.packetTruncationCounts(preparedContextTurn)
                gathering.trace.setCount("contextFlow.truncatedAtoms", truncation.truncatedAtoms)
                gathering.trace.setCount("contextFlow.leadChars", truncation.leadChars)
                gathering.trace.setCount(
                    "contextFlow.expandableAfterTruncation",
                    truncation.expandableAfterTruncation
                )
                gathering.trace.setFlag("persona.inStablePrefix", true)
                gathering.trace.setCount("persona.stableDocs", stableDocuments.included.count)
                // Missing surface-permission evidence withholds the document from both prefix and packet; trace the wiring fault explicitly.
                if !stableDocuments.unprovenDocumentIDs.isEmpty {
                    gathering.trace.setCount(
                        "persona.stableDocsUnproven",
                        stableDocuments.unprovenDocumentIDs.count
                    )
                    gathering.trace.setLabel(
                        "persona.stable_doc_unproven",
                        stableDocuments.unprovenDocumentIDs
                            .map(\.rawValue)
                            .sorted()
                            .joined(separator: ",")
                    )
                }
            } else {
                let compiler = PersonaCompiler(engine: persona)
                // The saved name is required, as above: an unreadable profile
                // fails the turn with the compiler's repair text.
                let packet = try await compiler.compile(
                    surface: surface, personaOverride: personaOverride, userMemoryCore: stableUserCore
                )
                resolvedPersonaID = packet.personaId
                personaFingerprint = packet.fingerprint
                personaMap = packet.activeDocs
                compiledPersonaPrompt = packet.compiledSystemPrompt
            }
            gathering.trace.recordMicroseconds(.personaCompile, since: personaStartNs, of: .contextBase)
        } catch {
            gathering.trace.recordMicroseconds(.personaCompile, since: personaStartNs, of: .contextBase)
            try Task.checkCancellation()
            throw TurnEngineError.personaLoadFailed(underlying: error)
        }
        let userDocument = personaMap["USER"]
        if let userDocument {
            personaMap["USER"] = UserMDAutogenMarkers.promptText(userDocument, userMemoryCore: userMemoryCore)
        }
        return (personaMap, personaFingerprint, resolvedPersonaID, compiledPersonaPrompt, stableUserCore, stableDocuments, userDocument)
    }

    func loadToolCatalog(_ gathering: ContextGathering, surface: String, offeredToolNames: Set<String>?,
        preparedContextTurn: ContextPreparedTurn?, turn: Turn, work: ChatTurnWork) async throws
        -> (toolNames: [String], toolSchemas: [LLMToolSchema], intentionsStartNs: UInt64) {
        let toolNames: [String]
        let toolSchemas: [LLMToolSchema]
        gathering.trace.setFlag("tools.fullCatalogRequested", offeredToolNames == nil)
        // One step for the catalog: names and schemas can read at once, so their own times are nested, never summed.
        let catalogStartNs = DispatchTime.now().uptimeNanoseconds
        do {
            (toolNames, toolSchemas) = try await holding(work.with(\.preparedContext, preparedContextTurn)) { work in
                let tools = self.tools
                if let offeredToolNames {
                    let started = DispatchTime.now().uptimeNanoseconds
                    let schemas = try await tools.listAvailableToolSchemas(named: offeredToolNames, turn: turn, surface: surface)
                    gathering.trace.recordMicroseconds(.toolsSchemas, since: started)
                    return (schemas.map(\.name), schemas)
                }
                async let names: ([String], UInt64) = {
                    let started = DispatchTime.now().uptimeNanoseconds
                    return (try await tools.listAvailableTools(turn: turn, surface: surface), DispatchTime.now().uptimeNanoseconds &- started)
                }()
                async let schemas: ([LLMToolSchema], UInt64) = {
                    let started = DispatchTime.now().uptimeNanoseconds
                    return (try await tools.listAvailableToolSchemas(turn: turn, surface: surface), DispatchTime.now().uptimeNanoseconds &- started)
                }()
                let catalog = try await (names, schemas)
                gathering.trace.setTiming(.toolsNames, milliseconds: Int64(catalog.0.1 / 1_000_000))
                gathering.trace.setTiming(.toolsSchemas, milliseconds: Int64(catalog.1.1 / 1_000_000))
                return (catalog.0.0.filter { !SwiftToolDispatcher.isModelHidden($0) }, catalog.1.0)
            }
        } catch {
            try Task.checkCancellation()
            throw TurnEngineError.toolCatalogLoadFailed(underlying: error)
        }
        let intentionsStartNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.toolsCatalog, since: catalogStartNs, until: intentionsStartNs, of: .contextBase)
        return (toolNames, toolSchemas, intentionsStartNs)
    }
    func composeTurnReach(_ gathering: ContextGathering, intentionsStartNs: UInt64, surface: String, sessionID: String?,
        crossSessionRecall: Bool, preparedContextTurn: ContextPreparedTurn?, userMemoryCore: [String], userEstablished: JSONValue,
        compiledPersonaPrompt: String, stableDocuments: StablePrefixPersonaDocuments, stableUserCore: [String], userDocument: String?,
        remPins: [REMPin], recalled: [MemoryRecallHit], turn: Turn, work: ChatTurnWork) async throws
        -> (reach: TurnReach, deliveredRows: [(hit: MemoryRecallHit, line: String)],
            episodic: (life: String, working: String, acts: Set<String>)) {
        let turnBudget = gathering.turnBudget, currentTurnClock = gathering.currentTurnClock
        let intentions: String
        do {
            intentions = try await intentionsContext(now: currentTurnClock, sessionID: sessionID, surface: surface, turn: turn, rehearsing: false)
        } catch let unavailable as IntentionsContextUnavailable {
            try Task.checkCancellation()
            intentions = "MY QUEUE is unavailable; no queued step was admitted this turn."
            gathering.noteRecallUnavailable(unavailable, input: "intentions", operation: unavailable.operation, owner: unavailable.owner)
        }
        let renderStartNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.intentions, since: intentionsStartNs, until: renderStartNs, of: .contextBase)
        let deliveredRows = Self.deliveredRecalledMemoryRows(dataRoot: turn.dataRoot, recalled, budget: turnBudget)
        let personaPrompt = Self.renderPersonaPrompt(
            compiledPersonaPrompt: compiledPersonaPrompt,
            requiredDocuments: stableDocuments.included,
            userMemoryCore: stableUserCore,
            surfaceGuidance: preparedContextTurn?.kernel.surfaceGuidance ?? ""
        )
        let userPicture = userDocument.map {
            UserMDAutogenMarkers.userSection($0, userMemoryCore: userMemoryCore)
        } ?? ""
        let contextPacket = preparedContextTurn.map(Self.renderContextPacket) ?? ""
        let macContext = work.invocation.macContext(dataRoot: remPinsDataRoot ?? defaultDataRoot())
        let continuationContext = turn.envelope?.macContinuation?.modelContext(context: macContext) ?? ""
        // One availability notice: what could not be read, then what was chosen but held back by its owner's check.
        let unreadNotice = gathering.recallUnavailableReasons.isEmpty ? "" : "Recall was unavailable this turn (\(gathering.recallUnavailableReasons.joined(separator: "; ")))."
            + " This is not evidence that a memory exists or does not exist."
        let recallNotice = [unreadNotice, preparedContextTurn.flatMap(Self.withheldContextNotice) ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let episodicStartNs = DispatchTime.now().uptimeNanoseconds
        let episodic = try await episodicContext(sessionID: sessionID,
            crossSessionRecall: crossSessionRecall, now: currentTurnClock, turn: turn, rehearsing: false)
        gathering.trace.record(.episodic, since: episodicStartNs)
        let parts = await AppActions.comesToMind(gathering.queryMessage, pages: pages, dataRoot: turn.dataRoot, turn: turn)
        let packetSections: [String] = [userPicture, episodic.life, intentions, parts, contextPacket, continuationContext, recallNotice]
        let packet = packetSections.filter { !$0.isEmpty }.joined(separator: "\n\n")
        var reach = TurnReach(
            persona: turn.lineInstructions ?? personaPrompt,
            expression: .object(["established": userEstablished]),
            pins: remPins.map(\.text),
            recall: Self.renderRecalledMemoryBlock(deliveredRows) ?? "",
            packet: packet
        )
        gathering.trace.record(.promptRender, since: renderStartNs, of: .contextBase)
        if let root = remPinsDataRoot { reach.body = await TurnBodyAccess.read(bodyField, root: root, turn: turn, session: sessionID) }
        return (reach, deliveredRows, episodic)
    }
    func baseTurnContext(_ gathering: ContextGathering, route: (admission: ModelAdmission, effort: String),
        surface: String, userMessage: String, imageBlocks: [LLMContentBlock],
        quietHoursSnapshot: TurnQuietHoursWindow?, preparedContextTurn: ContextPreparedTurn?, resolvedPersonaID: String?,
        personaMap: [String: String], personaFingerprint: String, recalled: [MemoryRecallHit], toolNames: [String],
        toolSchemas: [LLMToolSchema], reach: TurnReach, episodic: (life: String, working: String, acts: Set<String>)) -> TurnContext {
        let currentTurnClock = gathering.currentTurnClock
        var baseContext = TurnContext(
            surface: surface,
            personaID: resolvedPersonaID,
            personaDocs: personaMap,
            personaFingerprint: personaFingerprint,
            recalled: recalled,
            modelId: route.admission.model,
            reasoningEffort: route.effort,
            providerId: route.admission.provider,
            serviceTier: route.admission.serviceTier,
            toolsAvailable: toolNames,
            userMessage: userMessage,
            toolSchemas: toolSchemas,
            imageBlocks: imageBlocks,
            fluidContextTurn: preparedContextTurn,
            turnReach: reach
        )
        baseContext.privateWorkingMemory = episodic.working
        baseContext.recentLifeActs = episodic.acts
        let quietHoursActive: Bool = {
            guard let quietHours = quietHoursSnapshot else { return false }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            return quietHours.contains(hour: calendar.component(.hour, from: currentTurnClock))
        }()
        // Stamp the same frozen quiet-hour semantic even when history defers clock rendering, so the base receipt remains unambiguous.
        gathering.trace.setFlag(
            "clock.quietHoursActive",
            quietHoursActive
        )
        return baseContext
    }

    nonisolated private static func contextOrigin(for surface: String) -> ContextOriginClass {
        switch ContextSurface(rawValue: surface) {
        case .telegram, .ios, .slack:
            .remoteAuthenticated
        default:
            .localAuthenticated
        }
    }
}

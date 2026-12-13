import Dispatch
import Foundation
import NativeAgentCore
import MindCore
import PersistenceCore
import SenseCore
import DeskCore
import MacNerves
// Blueprint: | `TurnEngine+ContextPacket.swift` | Assemble context flow (the waking step's own resident atom suppressed), persona, tool catalog and reach |

extension TurnEngine {
    func prepareContextFlow(_ gathering: ContextGathering, surface: String, personaOverride: String?, sessionID: String?,
        recentTurns: [String], recentExchanges: [[String]], attention: AttentionInputs, suppressActiveIntent: Bool,
        contextFlowMode: ContextFlowMode, crossSessionRecall: Bool, readyQueryEmbedding: ContextQueryEmbeddingValue?,
        semanticRecallEnabled: Bool, userMemoryCore: [String], turn: Turn) async throws -> ContextPreparedTurn? {
        let queryMessage = gathering.queryMessage, turnBudget = gathering.turnBudget, currentTurnClock = gathering.currentTurnClock
        let waking = turn.envelope?.workIdentity.flatMap { work in
            work.hasPrefix("carry.") ? ResidentWorkContext.atomID(handle: String(work.dropFirst("carry.".count))) : nil
        }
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
            suppressedAtomIDs: attention.suppressedAtomIDs.union([waking].compactMap { $0 }),
            queryEmbedding: readyQueryEmbedding,
            characterBudget: turnBudget.packetChars,
            maximumCharacterBudget: turnBudget.packetExpandedChars,
            postMandatoryCharacterReserve: turnBudget.packetPostMandatoryReserve,
            userMemoryCore: userMemoryCore,
            memoryRecallEnabled: crossSessionRecall && semanticRecallEnabled,
            packetAtomExpandThresholdChars:
                ContextBudgetPolicy.packetAtomExpandThresholdChars,
            memoryAtomRowLimit: crossSessionRecall ? turnBudget.recallRowLimit : 0,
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
                throw TurnEngineError.contextLoadFailed(underlying: error)
            }
        }
        return preparedContextTurn
    }
    func compilePersona(_ gathering: ContextGathering, surface: String, personaOverride: String?, sessionID: String?,
        preparedContextTurn: ContextPreparedTurn?, userMemoryCore: [String], turn: Turn) async throws
        -> (personaMap: [String: String], personaFingerprint: String, resolvedPersonaID: String?, compiledPersonaPrompt: String,
            stableDocuments: StablePrefixPersonaDocuments, userDocument: String?) {
        let queryMessage = gathering.queryMessage
        var personaMap: [String: String]
        let personaFingerprint: String
        let resolvedPersonaID: String?
        let compiledPersonaPrompt: String
        let personaStartNs = DispatchTime.now().uptimeNanoseconds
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
                let memoryFloorDropped = preparedContextTurn.packet.receipt
                    .memoryFloorDroppedCount
                if memoryFloorDropped > 0 {
                    gathering.trace.setCount("contextFlow.memoryFloorDropped", memoryFloorDropped)
                }
                let truncation = Self.packetTruncationCounts(preparedContextTurn)
                gathering.trace.setCount("contextFlow.truncatedAtoms", truncation.truncatedAtoms)
                gathering.trace.setCount("contextFlow.leadChars", truncation.leadChars)
                gathering.trace.setCount(
                    "contextFlow.expandableAfterTruncation",
                    truncation.expandableAfterTruncation
                )
                gathering.trace.setFlag("persona.inStablePrefix", true)
                gathering.trace.setCount("persona.stableDocs", stableDocuments.included.count)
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
                let packet = try await compiler.compile(
                    surface: surface, personaOverride: personaOverride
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
        return (personaMap, personaFingerprint, resolvedPersonaID, compiledPersonaPrompt, stableDocuments, userDocument)
    }

    func loadToolCatalog(_ gathering: ContextGathering, surface: String, offeredToolNames: Set<String>?, turn: Turn) async throws
        -> (toolNames: [String], toolSchemas: [LLMToolSchema], intentionsStartNs: UInt64) {
        let toolNames: [String]
        let toolSchemas: [LLMToolSchema]
        gathering.trace.setFlag("tools.fullCatalogRequested", offeredToolNames == nil)
        let catalogStartNs = DispatchTime.now().uptimeNanoseconds
        do {
            let tools = self.tools
            if let offeredToolNames {
                let started = DispatchTime.now().uptimeNanoseconds
                let schemas = try await tools.listAvailableToolSchemas(named: offeredToolNames, turn: turn, surface: surface)
                gathering.trace.recordMicroseconds(.toolsSchemas, since: started)
                (toolNames, toolSchemas) = (schemas.map(\.name), schemas)
            } else {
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
                (toolNames, toolSchemas) = (catalog.0.0.filter { !ToolDispatcher.isModelHidden($0) }, catalog.1.0)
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
        compiledPersonaPrompt: String, stableDocuments: StablePrefixPersonaDocuments, userDocument: String?,
        remPins: [REMPin], recalled: [MemoryRecallHit], turn: Turn, work: ChatTurnWork) async throws
        -> (reach: TurnReach, deliveredRows: [(hit: MemoryRecallHit, line: String)],
            episodic: (life: String, working: String, acts: Set<String>, shown: [JSONValue]), partsInMind: Set<String>) {
        let turnBudget = gathering.turnBudget, currentTurnClock = gathering.currentTurnClock
        let intentions: (subject: String?, queue: String)
        do {
            intentions = try await intentionsContext(now: currentTurnClock, sessionID: sessionID, surface: surface, turn: turn, rehearsing: false)
        } catch let unavailable as IntentionsContextUnavailable {
            try Task.checkCancellation()
            intentions = (nil, "MY QUEUE is unavailable; no queued step was admitted this turn.")
            if (unavailable.underlying as? DeskError)?.needsJournalRepair == true {
                gathering.noteRecallUnavailable(unavailable, input: "intentions", operation: unavailable.operation, owner: unavailable.owner,
                    repairCall: DeskRepairAction.nextCall, repairLever: DeskError.repairAction)
            } else {
                gathering.noteRecallUnavailable(unavailable, input: "intentions", operation: unavailable.operation, owner: unavailable.owner)
            }
        }
        let renderStartNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.intentions, since: intentionsStartNs, until: renderStartNs, of: .contextBase)
        let deliveredRows = Self.deliveredRecalledMemoryRows(dataRoot: turn.dataRoot, recalled, budget: turnBudget)
        let personaPrompt = Self.renderPersonaPrompt(
            compiledPersonaPrompt: compiledPersonaPrompt,
            requiredDocuments: stableDocuments.included,
            surfaceGuidance: preparedContextTurn?.kernel.surfaceGuidance ?? ""
        )
        let userPicture = userDocument.map {
            UserMDAutogenMarkers.userSection($0, userMemoryCore: userMemoryCore)
        } ?? ""
        let contextPacket = preparedContextTurn.map(Self.renderContextPacket) ?? ""
        let macContext = work.invocation.macContext(dataRoot: remPinsDataRoot ?? defaultDataRoot())
        let continuationContext = turn.macContinuation?.modelContext(context: macContext) ?? ""
        let unreadNotice = gathering.recallUnavailableReasons.isEmpty ? "" : "Recall was unavailable this turn (\(gathering.recallUnavailableReasons.joined(separator: "; ")))."
            + " This is not evidence that a memory exists or does not exist."
        let recallNotice = [unreadNotice, preparedContextTurn.flatMap(Self.withheldContextNotice) ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let episodicStartNs = DispatchTime.now().uptimeNanoseconds
        let episodic = try await episodicContext(sessionID: sessionID,
            crossSessionRecall: crossSessionRecall, now: currentTurnClock, turn: turn, rehearsing: false)
        gathering.trace.record(.episodic, since: episodicStartNs)
        let parts = await AppActions.comesToMind(gathering.queryMessage, pages: pages, dataRoot: turn.dataRoot, turn: turn)
        let learned = try turn.workingHelper.flatMap { try BotChatContract.notebook(for: $0) } ?? ""
        let packetSections: [String] = [intentions.subject ?? "", userPicture, episodic.life, intentions.queue, parts.text, contextPacket,
            continuationContext, recallNotice, learned]
        let packet = packetSections.filter { !$0.isEmpty }.joined(separator: "\n\n")
        var reach = TurnReach(
            persona: [turn.lineInstructions ?? personaPrompt, turn.lineAnswer].compactMap { $0 }.joined(separator: "\n\n"),
            expression: .object(["established": userEstablished]),
            pins: remPins.map(\.text),
            recall: Self.renderRecalledMemoryBlock(deliveredRows) ?? "",
            packet: packet
        )
        gathering.trace.record(.promptRender, since: renderStartNs, of: .contextBase)
        if let root = remPinsDataRoot { reach.body = await TurnBodyAccess.read(bodyField, root: root, turn: turn, session: sessionID) }
        return (reach, deliveredRows, episodic, parts.named)
    }
    func baseTurnContext(route: (admission: ModelAdmission, effort: String),
        surface: String, userMessage: String, imageBlocks: [LLMContentBlock],
        preparedContextTurn: ContextPreparedTurn?, resolvedPersonaID: String?,
        personaMap: [String: String], personaFingerprint: String, recalled: [MemoryRecallHit], toolNames: [String],
        toolSchemas: [LLMToolSchema], reach: TurnReach, episodic: (life: String, working: String, acts: Set<String>, shown: [JSONValue]),
        partsInMind: Set<String>) -> TurnContext {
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
        baseContext.lifeShown = episodic.shown
        baseContext.partsInMind = partsInMind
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

import Dispatch
import Foundation
import NativeAgentCore
import MindCore
import PersistenceCore
import SenseCore
import DeskCore
import MacNerves
// Blueprint: | `TurnEngine+ContextPacket.swift` | Assemble context flow, persona and tool catalog, then render the packet around the app parts the ask brought to mind |

extension TurnEngine {
    func prepareContextFlow(_ gathering: ContextGathering, surface: String, personaOverride: String?, sessionID: String?,
        telling: ChatHistoryIndex.Telling, inFront: Set<String>, attention: AttentionInputs, suppressActiveIntent: Bool,
        contextFlowMode: ContextFlowMode, crossSessionRecall: Bool, readyQueryEmbedding: ContextQueryEmbeddingValue?,
        semanticRecallEnabled: Bool, userMemoryCore: UserPicture?, focusedAtomIDs: Set<ContextAtomID>, turn: Turn) async throws -> ContextPreparedTurn? {
        let queryMessage = gathering.queryMessage, turnBudget = gathering.turnBudget, currentTurnClock = gathering.currentTurnClock
        let waking = turn.envelope?.workIdentity.flatMap { work in
            work.hasPrefix("carry.") ? ResidentWorkContext.atomID(handle: String(work.dropFirst("carry.".count))) : nil
        }
        let livedRecall = try crossSessionRecall && semanticRecallEnabled && gathering.associations && !turn.looksFresh
            && Self.livedRecallAllowed(root: turn.dataRoot, sessionID: sessionID, turn: turn)
        let contextFlowRequest = ContextTurnRequest(
            surface: ContextSurface(rawValue: surface),
            origin: Self.contextOrigin(for: surface),
            userMessage: queryMessage,
            recallSubject: semanticRecallEnabled ? gathering.recallSubject : nil,
            personaIDHint: personaOverride,
            sessionID: sessionID,
            saysLittle: telling.saysLittle,
            wordRarity: telling.rarity,
            activeTask: suppressActiveIntent ? nil : attention.activeTask,
            unresolvedQuestion: attention.unresolvedQuestion,
            goal: suppressActiveIntent ? nil : attention.goal,
            sourceActivation: attention.sourceActivation,
            suppressedSourceIDs: attention.suppressedSourceIDs,
            suppressedAtomIDs: focusedAtomIDs.union([waking].compactMap { $0 }),
            exchangesInFront: inFront,
            queryEmbedding: readyQueryEmbedding,
            characterBudget: turnBudget.packetChars,
            maximumCharacterBudget: turnBudget.packetExpandedChars,
            postMandatoryCharacterReserve: turnBudget.packetPostMandatoryReserve,
            carriedMemoryIDs: userMemoryCore?.ids ?? [],
            memoryRecallEnabled: crossSessionRecall && semanticRecallEnabled,
            associationsEnabled: gathering.associations,
            livedRecallEnabled: livedRecall,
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
        preparedContextTurn: ContextPreparedTurn?, userMemoryCore: UserPicture?, turn: Turn) async throws
        -> (personaMap: [String: String], personaFingerprint: String, resolvedPersonaID: String?, personaPrompt: String) {
        let queryMessage = gathering.queryMessage
        var personaMap: [String: String]
        let personaFingerprint: String
        let resolvedPersonaID: String?
        let personaPrompt: String
        let personaStartNs = DispatchTime.now().uptimeNanoseconds
        let stableDocuments = Self.stablePrefixPersonaDocuments(preparedContextTurn)
        do {
            if let preparedContextTurn {
                resolvedPersonaID = preparedContextTurn.mirror.personaID.rawValue
                let identity = try PersonaCompiler.identityPrompt(dataRoot: await persona.dataRootURL)
                var documents = Dictionary(preparedContextTurn.mirror.documents.map {
                    (String($0.id.rawValue.dropLast(3)), $0.text)
                }, uniquingKeysWith: { first, _ in first })
                documents["IDENTITY"] = identity
                let heldSurface = preparedContextTurn.kernel.key.surfaceVariant.rawValue
                let surfaceID = "surface:\(heldSurface)"
                if let guidance = preparedContextTurn.kernel.surfaceGuidance {
                    documents["surfaceGuidance"] = PersonaCompiler.render([surfaceID: guidance], .init(documents: [surfaceID]))
                }
                personaFingerprint = PersonaCompiler.fingerprint(documents: documents, surface: surface)
                personaMap = documents
                let kernelIDs = Set(preparedContextTurn.kernel.includedDocumentIDs)
                let spoken = preparedContextTurn.mirror.documents.filter { kernelIDs.contains($0.id) } + stableDocuments.included
                var stable = Dictionary(spoken.map { (String($0.id.rawValue.dropLast(3)), $0.text) },
                    uniquingKeysWith: { first, _ in first })
                stable["IDENTITY"] = identity
                stable[surfaceID] = preparedContextTurn.kernel.surfaceGuidance
                personaPrompt = PersonaCompiler.render(stable, .prompt(surface: heldSurface))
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
                let held = SelfInMind.texts(try await MemoryStore.selfStorage(dataRoot: await persona.dataRootURL).selfInMind())
                let packet = try await PersonaCompiler(engine: persona).compile(
                    surface: surface, personaOverride: personaOverride, held: held, includeVoice: ReplyInfluence.voice.enabled()
                )
                resolvedPersonaID = packet.personaId
                personaFingerprint = packet.fingerprint
                personaMap = packet.activeDocs
                personaPrompt = packet.compiledSystemPrompt
            }
            gathering.trace.recordMicroseconds(.personaCompile, since: personaStartNs, of: .contextBase)
        } catch {
            gathering.trace.recordMicroseconds(.personaCompile, since: personaStartNs, of: .contextBase)
            try Task.checkCancellation()
            throw TurnEngineError.personaLoadFailed(underlying: error)
        }
        let userDocument = personaMap["USER"]
        if let userDocument {
            personaMap["USER"] = userMemoryCore?.prompt ?? UserPicture(document: userDocument).preamble
        }
        return (personaMap, personaFingerprint, resolvedPersonaID, personaPrompt)
    }

    func loadToolCatalog(surface: String, offeredToolNames: Set<String>?, turn: Turn) async throws
        -> (toolNames: [String], toolSchemas: [LLMToolSchema], notes: ContextStageNotes) {
        var notes = ContextStageNotes(turn: turn)
        let toolNames: [String]
        let toolSchemas: [LLMToolSchema]
        notes.trace.setFlag("tools.fullCatalogRequested", offeredToolNames == nil)
        let catalogStartNs = DispatchTime.now().uptimeNanoseconds
        do {
            let tools = self.tools
            if let offeredToolNames {
                let started = DispatchTime.now().uptimeNanoseconds
                let schemas = try await tools.listAvailableToolSchemas(named: offeredToolNames, turn: turn, surface: surface)
                notes.trace.recordMicroseconds(.toolsSchemas, since: started)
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
                notes.trace.setTiming(.toolsNames, milliseconds: Int64(catalog.0.1 / 1_000_000))
                notes.trace.setTiming(.toolsSchemas, milliseconds: Int64(catalog.1.1 / 1_000_000))
                (toolNames, toolSchemas) = (catalog.0.0.filter { !ToolDispatcher.isModelHidden($0) }, catalog.1.0)
            }
        } catch {
            try Task.checkCancellation()
            throw TurnEngineError.toolCatalogLoadFailed(underlying: error)
        }
        notes.trace.record(.toolsCatalog, since: catalogStartNs)
        return (toolNames, toolSchemas, notes)
    }
    func readOpeningBody(sessionID: String?, turn: Turn) async -> (value: JSONValue, nanoseconds: UInt64)? {
        guard let root = remPinsDataRoot else { return nil }
        let started = DispatchTime.now().uptimeNanoseconds
        let value = await TurnBodyAccess.read(bodyField, root: root, turn: turn, session: sessionID)
        return (value, DispatchTime.now().uptimeNanoseconds &- started)
    }
    func composeTurnReach(_ gathering: ContextGathering, intentions: IntentionsContext,
        preparedContextTurn: ContextPreparedTurn?, userMemoryCore: UserPicture?,
        personaPrompt: String,
        remPins: [REMPin], recalled: [MemoryRecallHit], body: JSONValue?,
        parts: (text: String, parts: AppActions.PartsInMind), turn: Turn, work: ChatTurnWork) async throws
        -> (reach: TurnReach, deliveredRows: [(hit: MemoryRecallHit, line: String)],
            partsInMind: AppActions.PartsInMind, activeDeskWork: [String]) {
        let turnBudget = gathering.turnBudget
        let renderStartNs = DispatchTime.now().uptimeNanoseconds
        try Task.checkCancellation()
        let deliveredRows = Self.deliveredRecalledMemoryRows(dataRoot: turn.dataRoot, recalled, budget: turnBudget)
        let userPicture = userMemoryCore?.section ?? ""
        let contextPacket = preparedContextTurn.map(Self.renderContextPacket)
        for item in preparedContextTurn?.packet.selectedItems ?? [] where item.pointer.kind == .news {
            for source in item.untrustedSources ?? [] { turn.peerSteering?.mark(dataRoot: turn.dataRoot, peer: source) }
            let named = preparedContextTurn?.generation.atoms(id: item.pointer.atomID).flatMap(\.draft.entities).filter { $0.kind == WhoseWords.key }
            turn.wordsRead?.bring(named?.map(\.label) ?? [], text: item.text)
        }
        let selectedDeskWork = preparedContextTurn.map { prepared in
            prepared.packet.selectedItems.filter { item in
                prepared.generation.sources(id: item.pointer.sourceID).contains {
                    $0.sourceHash == item.pointer.sourceHash && $0.descriptor.owner == ResidentWorkContext.owner
                }
            }.map { Self.renderPacketAtom($0, thresholdChars: prepared.need.packetAtomExpandThresholdChars, clock: prepared.renderClock) }
        } ?? []
        let macContext = work.invocation.macContext(dataRoot: remPinsDataRoot ?? defaultDataRoot())
        let continuationContext = turn.macContinuation?.modelContext(context: macContext) ?? ""
        let unreadNotice = gathering.recallUnavailableReasons.isEmpty ? "" : "Recall was unavailable this turn (\(gathering.recallUnavailableReasons.joined(separator: "; ")))."
            + " This is not evidence that a memory exists or does not exist."
        let recallNotice = [unreadNotice, preparedContextTurn.flatMap(Self.withheldContextNotice) ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let learned = try turn.workingHelper.flatMap { try BotChatContract.notebook(for: $0) } ?? ""
        let packetSections: [String] = [intentions.subject ?? "", intentions.queue, parts.text, contextPacket?.text ?? "",
            continuationContext, recallNotice, learned, turn.untrustedSteering ? "" : intentions.heard]
        let packet = packetSections.filter { !$0.isEmpty }.joined(separator: "\n\n")
        var reach = TurnReach(
            persona: [turn.lineInstructions ?? personaPrompt, userPicture, turn.lineInstructions == nil && turn.workingHelper == nil ? Self.notesLaw : "",
                turn.lineAnswer ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n"),
            expression: .object([:]),
            pins: remPins.map(\.text),
            recall: Self.renderRecalledMemoryBlock(deliveredRows) ?? "",
            packet: packet
        )
        gathering.trace.record(.promptRender, since: renderStartNs, of: .contextBase)
        reach.recalled = contextPacket?.recalled ?? []
        if let body { reach.body = turn.untrustedSteering ? TurnBodyAccess.withheld : body }
        return (reach, deliveredRows, parts.parts, intentions.activeWork + selectedDeskWork)
    }
    func baseTurnContext(route: (admission: ModelAdmission, effort: String),
        surface: String, userMessage: String, imageBlocks: [LLMContentBlock],
        preparedContextTurn: ContextPreparedTurn?, resolvedPersonaID: String?,
        personaMap: [String: String], personaFingerprint: String, recalled: [MemoryRecallHit], toolNames: [String],
        toolSchemas: [LLMToolSchema], reach: TurnReach, privateChoice: String,
        partsInMind: AppActions.PartsInMind, activeDeskWork: [String]) -> TurnContext {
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
        baseContext.privateWorkingMemory = privateChoice
        baseContext.partsInMind = partsInMind
        baseContext.activeDeskWork = activeDeskWork
        return baseContext
    }

    nonisolated static func contextOrigin(for surface: String) -> ContextOriginClass {
        switch ContextSurface(rawValue: surface) {
        case .telegram, .ios, .slack:
            .remoteAuthenticated
        default:
            .localAuthenticated
        }
    }
}

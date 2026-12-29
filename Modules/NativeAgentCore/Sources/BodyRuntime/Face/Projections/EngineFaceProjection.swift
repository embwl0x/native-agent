import SenseCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
// Blueprint: | `EngineFaceProjection.swift` | Body owner observations assemble finished Shared presentations off main, without consulting face slots |

enum EngineFaceProjection {
    @concurrent static func prepareCapture(_ key: FaceKey, engine: NativeAgentEngine) async throws {
        switch key {
        case .knowledgeGraph:
            let read = await MainActor.run { (engine.memory.graphSnapshot, engine.memory.graphLoadError ?? engine.memory.graphObservationError) }
            if let issue = read.1 { throw FaceActRouter.failure("graph_unavailable", issue) }
            guard read.0 != nil else { throw FaceActRouter.failure("graph_unavailable", "The graph owner supplied no checked snapshot.") }
            await postGraph(engine: engine)
        case .contacts:
            try await engine.contactThreads.prepareContactsForCapture()
            let input = await MainActor.run {
                (engine.contactThreads.contacts, engine.contactThreads.loaded, engine.contactThreads.contactRefreshError)
            }
            await engine.face.post(contactsFace(input.0, loaded: input.1, issue: input.2), at: key)
        case .helpers:
            guard await engine.contactThreads.refreshHelpers() else {
                throw WireFailure(code: "helpers_unavailable", message: "The Helpers owner did not confirm a catalog reading.",
                    cause: await engine.contactThreads.helpersRefreshError, effects: .none)
            }
            let input = await MainActor.run {
                (engine.contactThreads.helpers, engine.contactThreads.helpersLoaded, engine.contactThreads.helpersRefreshError)
            }
            await engine.face.post(helpersFace(input.0, loaded: input.1, issue: input.2), at: key)
        default:
            throw FaceActRouter.failure("capture_key_unavailable", "This owner does not prepare that native capture value.")
        }
    }

    static func owns(_ demand: FaceDemand) -> Bool {
        switch demand {
        case .agentScreen, .sessionSearch: return true
        case .key(let key):
            switch key {
            case .layout, .knowledgeGraph, .mood, .run, .contacts, .helpers, .contactThread, .helperRuns,
                 .cognition, .contextFlowHealth, .deskDiagnostics, .workDetail, .makeShelf, .makePreview, .senseView,
                 .inspector, .inspectorReplay, .contextReceipt, .macControl:
                return true
            default: return false
            }
        default: return false
        }
    }

    @concurrent static func observe(_ demand: FaceDemand, engine: NativeAgentEngine) async {
        if case .sessionSearch(let view, let query) = demand {
            await engine.transcripts.observeSessionSearch(query, viewID: view)
            return
        }
        if case .agentScreen(let room, let scope) = demand {
            await agentScreen(room, scope: scope, engine: engine)
            return
        }
        guard case .key(let key) = demand else { return }
        await waiting(key, engine: engine)
        switch key {
        case .macControl:
            await EngineFaceMacControlProjection.observe(engine: engine)
        case .contextReceipt(let session):
            await EngineFaceContextProjection.observe(session, engine: engine)
        case .inspector, .inspectorReplay:
            await inspector(key, engine: engine)
        case .contactThread, .helperRuns:
            await EngineFaceThreadProjection.observe(key, engine: engine)
        case .deskDiagnostics, .workDetail, .makeShelf, .makePreview, .senseView:
            await EngineFaceWorkProjection.observe(key, engine: engine)
        case .cognition, .contextFlowHealth:
            await EngineFaceMindProjection.observe(key, engine: engine)
        case .layout:
            _ = await engine.layout.publish()
        case .knowledgeGraph:
            await watch(read: { (engine.memory.graphSnapshot, engine.memory.graphLoadError, engine.memory.graphObservationError) }) { _ in
                await postGraph(engine: engine)
            }
        case .mood:
            let changes = await engine.cognitionView.changes()
            func post() async {
                let face: MoodFace = switch await engine.cognitionView.moodWarmth() {
                case .success(let warmth): MoodFace(warmth: warmth, state: .ready)
                case .failure(let failure): MoodFace(warmth: nil, state: .unavailable(failure))
                }
                await engine.face.post(face, at: key)
            }
            await post()
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await post()
            }
        case .run:
            await watchFiles([RunLedger.filePath(in: engine.dataRoot)], refresh: { await runs(key, engine: engine) },
                unavailable: { await unavailable(key, cause: $0, engine: engine) })
        case .contacts:
            await engine.contactThreads.start()
            await watch(read: { (engine.contactThreads.contacts, engine.contactThreads.loaded, engine.contactThreads.contactRefreshError) }) { input in
                await engine.face.post(contactsFace(input.0, loaded: input.1, issue: input.2), at: key)
            }
        case .helpers:
            _ = await engine.contactThreads.refreshHelpers()
            await watch(read: { (engine.contactThreads.helpers, engine.contactThreads.helpersLoaded, engine.contactThreads.helpersRefreshError) }) { input in
                await engine.face.post(helpersFace(input.0, loaded: input.1, issue: input.2), at: key)
            }
        default: return
        }
    }

    @concurrent private static func agentScreen(_ room: String, scope: String?, engine: NativeAgentEngine) async {
        let key = FaceKey.agentScreen(room: room, scope: scope)
        await engine.face.post(AgentScreenFace(room: room, scope: scope, text: nil, state: .waiting(on: "my room")), at: key)
        let paths = AgentScreenPreview.watchedPaths.map { engine.dataRoot.appendingPathComponent($0) }
        let events = FileChangeEvents(paths: paths, emitInitial: false)
        let (signals, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var names = [AgentWorkspaceScreenPreview.DidChange.name, AbilityStore.DidChange.name]
        if room == "home" || room == "browser" { names.append(ChromeControlRuntime.ConnectionDidChange.name) }
        let notifications = ObservationNotifications(names: names) { wake.yield(()) }
        defer { notifications.cancel(); wake.finish() }
        await withTaskCancellationHandler {
            guard await events.waitUntilArmed(), !Task.isCancelled else {
                if !Task.isCancelled { await agentScreenUnavailable(room, scope: scope, engine: engine) }
                return
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await _ in events.stream { wake.yield(()) }
                    if !Task.isCancelled { wake.yield(()) }
                }
                wake.yield(())
                for await _ in signals {
                    guard !Task.isCancelled else { break }
                    guard events.isArmed else { await agentScreenUnavailable(room, scope: scope, engine: engine); break }
                    let text = await engine.turns.readAgentScreen(room: room, scope: scope ?? "")
                    guard !Task.isCancelled else { break }
                    await engine.face.post(AgentScreenFace(room: room, scope: scope,
                        text: NativeAppSecretRedactor.redactText(text), state: .ready), at: key)
                }
                group.cancelAll()
            }
        } onCancel: { events.cancel(); wake.finish() }
        events.cancel()
    }

    @concurrent private static func agentScreenUnavailable(_ room: String, scope: String?, engine: NativeAgentEngine) async {
        await engine.face.post(AgentScreenFace(room: room, scope: scope, text: nil,
            state: .unavailable(FaceActRouter.failure("agent_screen_observation_unavailable",
                "My room changes could not be observed. Reopen this room."))), at: .agentScreen(room: room, scope: scope))
    }

    @concurrent private static func inspector(_ key: FaceKey, engine: NativeAgentEngine) async {
        let reader = UUID()
        let (lifetime, held) = AsyncStream<Void>.makeStream()
        defer { held.finish() }
        switch key {
        case .inspector(let after): await engine.trace.showLive(reader: reader, after: after)
        case .inspectorReplay(let day): await engine.trace.showReplay(for: day, reader: reader)
        default: return
        }
        for await _ in lifetime { }
        await engine.trace.removeReader(reader)
    }

    @concurrent private static func runs(_ key: FaceKey, engine: NativeAgentEngine) async {
        if case .run(let id) = key {
            let record: RunRecord?
            let state: FaceReadState
            do {
                record = try await FaceActRouter.readRunRecord(id, root: engine.dataRoot)
                state = .ready
            } catch let failure as WireFailure { record = nil; state = .unavailable(failure) }
            catch { record = nil; state = .unavailable(WireFailure(code: "run_unavailable", message: "The run could not be read.",
                cause: error.localizedDescription, effects: .none)) }
            guard !Task.isCancelled else { return }
            await engine.face.post(RunFace(id: id, record: record, state: state), at: key)
        }
    }

    @concurrent private static func waiting(_ key: FaceKey, engine: NativeAgentEngine) async {
        let state = FaceReadState.waiting(on: "body owner")
        switch key {
        case .knowledgeGraph:
            await postGraph(engine: engine)
        case .mood: await engine.face.post(MoodFace(warmth: nil, state: state), at: key)
        case .run(let id): await engine.face.post(RunFace(id: id, record: nil, state: state), at: key)
        case .contacts: await engine.face.post(ContactsFace(contacts: [], state: state), at: key)
        case .helpers: await engine.face.post(HelpersFace(rows: [], runningIDs: [], waitingIDs: [], needsYouIDs: [], state: state), at: key)
        default: break
        }
    }

    @concurrent static func watchFiles(_ paths: [URL], refresh: @escaping @Sendable () async -> Void,
        unavailable: @escaping @Sendable (String) async -> Void) async {
        let events = FileChangeEvents(paths: paths, emitInitial: true)
        await withTaskCancellationHandler {
            let armed = await events.waitUntilArmed()
            guard !Task.isCancelled else { return }
            guard armed else {
                await unavailable("The file source could not observe " + paths.map(\.path).joined(separator: ", ") + ". Reopen this presentation.")
                return
            }
            for await _ in events.stream {
                guard !Task.isCancelled else { break }
                await refresh()
            }
            if !Task.isCancelled {
                await unavailable("File observation closed for " + paths.map(\.path).joined(separator: ", ") + ". Reopen this presentation.")
            }
        } onCancel: { events.cancel() }
        events.cancel()
    }

    @concurrent private static func unavailable(_ key: FaceKey, cause: String, engine: NativeAgentEngine) async {
        let state = FaceReadState.unavailable(FaceActRouter.failure("file_observation_unavailable", cause))
        switch key {
        case .run(let id): await engine.face.post(RunFace(id: id, record: nil, state: state), at: key)
        default: break
        }
    }

    @concurrent static func watch<Input: Sendable>(read: @escaping @MainActor @Sendable () -> Input,
        publish: @escaping @Sendable (Input) async -> Void) async {
        for await input in Observations(read) {
            guard !Task.isCancelled else { return }
            await publish(input)
        }
    }

    @concurrent static func document(_ request: DocumentRequest, engine: NativeAgentEngine,
                                     surface: String? = nil, readUsing: PartFaces.DemandRead? = nil) async throws -> FaceActReply {
        if surface == nil, request.pageRead == nil, request.presentation == nil, request.textOnly == nil,
           request.expectedCall == nil, request.release == nil,
           case .pageItem(page: "knowledge", item: let item) = request.subject {
            return .result(.string(try await resolveKnowledgeItem(item, engine: engine)))
        }
        do {
            if let read = request.pageRead {
                guard case .pageItem(let page, let item) = request.subject, read.id == request.id, read.key == item else {
                    throw FaceActRouter.failure("invalid_page_read", "The page read must name its own item and request identity.")
                }
                let pages = try engine.pageOwner(page, surface: surface)
                if request.release == true {
                    await pages.releaseItem(page: page, item: read.scope, request: read.id)
                    return .result(.null)
                }
                let face = try await pages.presentation(page: page, item: item, request: read, readUsing: readUsing)
                try Task.checkCancellation()
                return .pageRead(face)
            }
            let (text, title, reply) = try await documentContents(request, engine: engine, surface: surface, readUsing: readUsing)
            try Task.checkCancellation()
            if request.presentation == true {
                let safe = NativeAppSecretRedactor.redactText(text)
                let face = try await engine.documentFace(title: NativeAppSecretRedactor.redactText(title), text: safe,
                                                        format: request.subject.documentFormat)
                return .documentPresentation(.init(text: safe, face: face))
            }
            if request.textOnly == true { return .result(.string(NativeAppSecretRedactor.redactText(text))) }
            return .result(reply ?? .string(NativeAppSecretRedactor.redactText(text)))
        } catch is CancellationError { throw CancellationError() }
        catch {
            let said = NativeAppSecretRedactor.redactText(error.localizedDescription)
            if let coded = PartCallError(coded: error) { throw FaceActRouter.failure(coded.code, said) }
            throw WireFailure(code: "document_unavailable", message: "The document could not be read.", cause: said, effects: .none)
        }
    }

    @concurrent private static func documentContents(_ request: DocumentRequest, engine: NativeAgentEngine, surface: String?,
                                                    readUsing: PartFaces.DemandRead?) async throws -> (String, String, PartFace.Value?) {
        let text: String
        let title: String
        var reply: PartFace.Value?
        switch request.subject {
        case .pageItem(let page, let item):
            if page == "memories", let target = MemoriesFaceTarget(row: item) {
                let subject: DocumentSubject
                switch target {
                case .memory(let id): subject = .memory(id: id, rejected: false)
                case .rejected(let id): subject = .memory(id: id, rejected: true)
                case .proposal(let id): subject = .proposal(id)
                case .graph, .upkeep:
                    throw FaceActRouter.failure("not_a_document", "This memory destination is an interactive page, not a document.")
                }
                text = try await engine.readDocument(subject: subject, surface: surface, readUsing: readUsing)
            } else {
                let pages = try engine.pageOwner(page, surface: surface)
                text = try await pages.body(page: page, item: item, expecting: request.expectedCall, revision: request.revision, readUsing: readUsing)
            }
            title = item
        case .run(let id):
            text = RunDocument.text(try await FaceActRouter.readRunRecord(id, root: engine.dataRoot)); title = "Run detail"
        case .context(let session):
            guard surface != "ios" else {
                throw FaceActRouter.failure("other_door", "The context receipt's disclosure opens on the Mac.")
            }
            switch ContextFedRecord.load(sessionId: session, dataRoot: engine.dataRoot) {
            case .loaded(let record, let publicationIssue):
                let issue = publicationIssue.map { $0 + "\n\n" } ?? ""
                text = issue + "— Last saved context —\n" + record.fed + (record.brief.isEmpty ? "" : "\n\n— Turn brief —\n" + record.brief)
            case .missing:
                throw FaceActRouter.failure("context_record_missing", "No saved context record exists for this conversation.")
            case .unavailable(let cause):
                throw FaceActRouter.failure("context_record_unavailable", cause)
            }
            title = "What I was given"
        case .dream(let date):
            let entry = try await engine.cognitionView.dreamEntry(date: date)
            guard let content = entry.content else { throw FaceActRouter.failure("dream_content_unavailable", "The dream entry contains no text.") }
            text = content; title = date
        case .archivedMessage(let passage):
            guard surface != "ios" else { throw FaceActRouter.failure("other_door", "I can open the archive on the Mac.") }
            text = try ChatHistoryIndex.shared(dataRoot: engine.dataRoot).archivedPassage(passage)
            title = "Archived message"
        case .message(let session, let id):
            let message: ChatMessage
            if session.hasPrefix("contact:") {
                message = try await engine.contactThreadMessage(String(session.dropFirst(8)), id: id)
            } else {
                guard let found = try await engine.transcripts.savedMessage(id, in: session) else {
                    throw FaceActRouter.failure("message_not_found", "That message is absent from the checked transcript.")
                }
                message = found
            }
            let safe = NativeAppSecretRedactor.redactArguments(try JSONValue.fromEncodable(message))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let json = String(data: try encoder.encode(safe), encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            text = json; title = "Message data"
        case .memory(let id, let rejected):
            if rejected {
                let storage = try await MemoryStore.resolvedStorage(dataRoot: engine.dataRoot)
                guard let proposal = try await storage.visibleProposal(id: id), proposal.status == "rejected" else {
                    throw FaceActRouter.failure("rejected_memory_not_found", "That rejected proposal is unavailable.")
                }
                try requireDisclosure(proposal, surface: surface)
                text = proposal.wording; title = "Rejected memory"
            } else if PresentationChoice.isMemory(id) {
                guard PresentationMemory.permits(surface) else {
                    throw FaceActRouter.failure("memory_not_disclosed", "This memory is not disclosed to this door.")
                }
                let storage = try await MemoryStore.resolvedStorage(dataRoot: engine.dataRoot)
                guard let choice = try await storage.presentationMemories().first(where: { $0.id == id }) else {
                    throw FaceActRouter.failure("memory_not_found", "I no longer have that presentation memory.")
                }
                text = choice.document
                title = "What my hands learned"
            } else {
                let memories = try await engine.memory.activeMemories(ids: [id])
                guard let memory = memories.first(where: { $0.id == id }) else {
                    throw FaceActRouter.failure("memory_not_found", "That memory is absent from the checked memory store.")
                }
                if let surface, MemoryRecordDisclosurePolicy.classify(memory)?.permits(surface: surface, personaID: nil) != true {
                    throw FaceActRouter.failure("memory_not_disclosed", "This memory is not disclosed to this door.")
                }
                text = memory.wording; title = "Memory"
            }
        case .proposal(let id):
            let storage = try await MemoryStore.resolvedStorage(dataRoot: engine.dataRoot)
            guard let proposal = try await storage.visibleProposal(id: id) else {
                throw FaceActRouter.failure("proposal_not_found", "That proposal is unavailable.")
            }
            try requireDisclosure(proposal, surface: surface)
            text = proposal.wording; title = "Memory proposal"
        case .helperEntry(let raw):
            guard let id = UUID(uuidString: raw) else {
                throw FaceActRouter.failure("helper_entry_invalid", "Choose a saved helper result.")
            }
            let entry = try ShelfStore(dataRoot: engine.dataRoot).entry(id)
            text = entry.told
            title = entry.headline
            reply = .object(["entry_id": .string(entry.id.uuidString), "bot_id": .string(entry.botId.uuidString),
                "session_id": entry.sessionID.map(PartFace.Value.string) ?? .null])
        }
        return (text, title, reply)
    }

    @concurrent private static func resolveKnowledgeItem(_ item: String, engine: NativeAgentEngine) async throws -> String {
        if item == "upkeep" { return item }
        await engine.memory.loadGraph()
        let reading = await MainActor.run {
            (engine.memory.graphSnapshot, engine.memory.graphLoadError, engine.memory.graphObservationError)
        }
        if let issue = reading.1 ?? reading.2 { throw FaceActRouter.failure("graph_unavailable", issue) }
        guard let snapshot = reading.0 else {
            throw FaceActRouter.failure("graph_unavailable", "The graph owner supplied no checked reading.")
        }
        await postGraph(engine: engine)
        let resolved: String
        if item.hasPrefix("contact:") {
            let contact = String(item.dropFirst("contact:".count))
            guard !contact.isEmpty, let named = snapshot.canvasEntities.first(where: { $0.contactID == contact }) else {
                throw FaceActRouter.failure("page_item_unavailable", "No entity in the checked graph names that contact.")
            }
            resolved = named.id
        } else {
            let entityID = item.hasPrefix("entity:") ? String(item.dropFirst("entity:".count)) : item
            guard !entityID.isEmpty, let entity = snapshot.canvasEntities.first(where: { $0.id == entityID }) else {
                throw FaceActRouter.failure("page_item_unavailable", "This page has no current item named " + item + ".")
            }
            resolved = entity.id
        }
        try Task.checkCancellation()
        return resolved
    }

    private static func requireDisclosure(_ proposal: StoredProposal, surface: String?) throws {
        guard let surface else { return }
        guard MemoryRecordDisclosurePolicy.classify(personaID: proposal.personaId, status: "active", lifecycle: nil,
            tags: nil, metadata: proposal.metadata)?.permits(surface: surface, personaID: nil) == true else {
            throw FaceActRouter.failure("memory_not_disclosed", "This proposal is not disclosed to this door.")
        }
    }

    private static func readState(issue: String?, ready: Bool, owner: String) -> FaceReadState {
        if let issue { return .unavailable(FaceActRouter.failure("owner_read_unavailable", NativeAppSecretRedactor.redactText(issue))) }
        return ready ? .ready : .waiting(on: owner)
    }
    @MainActor static func postGraph(engine: NativeAgentEngine) async {
        let snapshot = engine.memory.graphSnapshot
        let state = readState(issue: engine.memory.graphLoadError ?? engine.memory.graphObservationError,
                              ready: snapshot != nil, owner: "knowledge graph")
        let drawing = await Task.detached { graphFace(snapshot, state: state) }.value
        guard snapshot?.canvasEntities == engine.memory.graphSnapshot?.canvasEntities,
              snapshot?.canvasEdges == engine.memory.graphSnapshot?.canvasEdges,
              readState(issue: engine.memory.graphLoadError ?? engine.memory.graphObservationError,
                        ready: engine.memory.graphSnapshot != nil, owner: "knowledge graph") == state else { return }
        await engine.face.post(drawing, at: .knowledgeGraph)
    }

    private static func graphFace(_ snapshot: CanonicalAgentGraphReadout?, state: FaceReadState) -> KnowledgeGraphFace {
        KnowledgeGraphFace(entities: snapshot?.canvasEntities.map(entity) ?? [], edges: snapshot?.canvasEdges.map(edge) ?? [],
            state: state)
    }
    private static func contactsFace(_ contacts: [AgentContactPresentation], loaded: Bool, issue: String?) -> ContactsFace {
        ContactsFace(contacts: contacts.map { FaceContact(id: $0.id, label: $0.name, portrait: nil, appBundleID: $0.appBundleID,
            state: $0.sendRestriction.map { .unavailable(FaceActRouter.failure("contact_restricted", $0)) } ?? .ready, needsYou: $0.needsYou) },
            state: readState(issue: issue, ready: loaded, owner: "contacts"))
    }
    private static func helpersFace(_ helpers: [BotsShelfRecord], loaded: Bool, issue: String?) -> HelpersFace {
        let rows = helpers.map { row($0.id.uuidString, title: $0.definition.name, detail: $0.modelChoiceIssue ?? $0.runReadIssue,
            state: $0.status.rawValue) }
        return HelpersFace(rows: rows, runningIDs: helpers.filter(\.running).map { $0.id.uuidString },
            waitingIDs: helpers.filter(\.queued).map { $0.id.uuidString }, needsYouIDs: helpers.filter(\.needsYou).map { $0.id.uuidString },
            state: readState(issue: issue, ready: loaded, owner: "helpers"))
    }
    private static func entity(_ value: KnowledgeGraphEntity) -> FaceGraphEntity {
        FaceGraphEntity(id: value.id, name: NativeAppSecretRedactor.redactText(value.name), kind: value.type,
            detail: value.summary.map(NativeAppSecretRedactor.redactText), weight: nil, lastSeen: value.lastSeenDate)
    }
    private static func edge(_ value: KnowledgeGraphEdge) -> FaceGraphEdge {
        FaceGraphEdge(from: value.from, to: value.to, kind: NativeAppSecretRedactor.redactText(value.kind), weight: value.weight)
    }
    private static func row(_ id: String, title: String, detail: String?, state: String?) -> PartFace.Row {
        PartFace.Row(id: id, title: title, detail: detail, value: state, actions: [])
    }
}

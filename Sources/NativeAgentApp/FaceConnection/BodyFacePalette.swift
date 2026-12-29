import MacNerves
import BodyRuntime
import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
// Blueprint: | `BodyFacePalette.swift` | What an open palette holds, read once when it opens and again when an owner changes, and the passages its query finds inside memories and, from three characters or an unspaced word, conversations, found again with it |

@MainActor
final class BodyFacePalette {
    private weak var model: AppModel?
    private let engine: NativeAgentEngine
    private var readers: [UUID: (key: FaceKey, task: Task<Void, Never>)] = [:]
    private var queries: [UUID: (words: String, reads: LatestRead)] = [:]
    private var closing = false
    init(model: AppModel) { self.model = model; engine = model.engine }

    func holds(_ id: UUID) -> Bool { readers[id] != nil }

    func handle(_ act: FaceAct) async throws -> FaceActReply {
        switch act {
        case .observe(let id, .palette(let view)): return try open(id, .palette(view)) { await $0.observe(view) }
        case .observe(let id, .palettePassages(let view, let query)):
            return try open(id, .palettePassages(view)) {
                $0.queries[view] = (query, LatestRead())
                await $0.passages(view, query: query)
            }
        case .unobserve(let id) where readers[id] != nil:
            guard let reader = readers[id] else { throw FaceWireError.invalidFeedOrder }
            reader.task.cancel()
            if case .palettePassages(let view) = reader.key { queries[view] = nil }
            await reader.task.value
            await engine.face.remove(reader.key)
            if readers[id]?.task == reader.task { readers.removeValue(forKey: id) }
            return .acknowledged
        default: throw FaceWireError.invalidFeedOrder
        }
    }

    private func open(_ id: UUID, _ key: FaceKey, _ read: @escaping @MainActor (BodyFacePalette) async -> Void) throws -> FaceActReply {
        guard !closing, readers[id] == nil, !readers.values.contains(where: { $0.key == key }) else {
            throw BodyFaceServices.failure("palette_observation_exists", "Release this search before opening another query for it.")
        }
        try Task.checkCancellation()
        readers[id] = (key, Task { await read(self) })
        return .observation(id: id)
    }

    func close() async {
        closing = true
        let held = readers
        queries.removeAll()
        for reader in held.values { reader.task.cancel() }
        for reader in held.values { await reader.task.value }
        for reader in held.values { await engine.face.remove(reader.key) }
        readers.removeAll()
        closing = false
    }

    private func observe(_ view: UUID) async {
        let paths = ["chat/sessions.json",
            "memory/memory.sqlite", "memory/memory.sqlite-wal", "bots/definitions", "bots/shelf-index.json",
            "clock/times.json", "bots/missed-runs.json", "bots/last-events.json", "trust/policy.json", "agents/peers.json"]
            .map { engine.dataRoot.appendingPathComponent($0) }
        let changes = FileChangeEvents(paths: paths, emitInitial: false)
        let (events, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let root = engine.dataRoot
        let token = NotificationCenter.default.addObserver(for: TranscriptsFacade.SessionIndexDidChange.self) { message in
            if message.root == root { wake.yield(()) }
        }
        defer { NotificationCenter.default.removeObserver(token); wake.finish() }
        await withTaskCancellationHandler {
            guard await changes.waitUntilArmed(), !Task.isCancelled else {
                if !Task.isCancelled { await unavailable(view) }
                return
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await _ in changes.stream { wake.yield(()) }
                    if !Task.isCancelled { wake.yield(()) }
                }
                group.addTask { await self.observeSources(wake) }
                group.addTask { await self.observeDesk(wake) }
                var opening = true
                for await _ in events {
                    guard !Task.isCancelled else { break }
                    guard await Self.isArmed(changes) else { await unavailable(view); break }
                    await refresh(view, opening: opening)
                    opening = false
                }
                group.cancelAll()
            }
        } onCancel: { changes.cancel(); wake.finish() }
        changes.cancel()
    }

    private func observeSources(_ wake: AsyncStream<Void>.Continuation) async {
        let catalog = model?.face.slot(PageFaceKey.catalog)
        let changes = Observations { [engine] in
            _ = engine.layout.availability
            _ = engine.activityWatch.removableExclusions
            _ = engine.persona.displayName
            _ = catalog?.value(as: PartFaceCatalog.self)
        }
        for await _ in changes {
            guard !Task.isCancelled else { return }
            wake.yield(())
        }
    }

    private func observeDesk(_ wake: AsyncStream<Void>.Continuation) async {
        let changes = Observations { [engine] in engine.desk.paletteSearch }
        var previous = engine.desk.paletteSearch
        for await input in changes {
            guard !Task.isCancelled else { return }
            guard input != previous else { continue }
            previous = input
            wake.yield(())
        }
    }

    private func refresh(_ view: UUID, opening: Bool) async {
        guard let model else {
            await post(view, state: .unavailable(Self.failure("The settings presentation owner closed.", cause: "Reopen the window.")))
            return
        }
        var failures: [String: WireFailure] = [:]
        _ = await engine.desk.loadBoard()
        let desk = engine.desk.paletteSearch
        if let issue = desk.error { failures["desk"] = Self.failure("I couldn't search the whole Desk.", cause: issue) }
        let items = await Self.offMain { CommandPaletteInventory.deskItems(desk.items, active: desk.active) }
        guard !Task.isCancelled else { return }
        if opening {
            await engine.face.post(PaletteFace(view: view, candidates: items, sourceFailures: failures,
                                               state: .waiting(on: "other results")), at: .palette(view))
        }
        let navigation = await SettingsActions.navigation(host: AppQuietSettingsHost(model))
        let settings = navigation.rows.map { row in
            CommandPaletteInventory.candidate("setting." + row.id, row.label, .setting(row.id, page: row.page, tab: row.tab), "Setting",
                detail: QuietPages.page(named: row.page)?.title ?? row.page)
        }
        if !navigation.issues.isEmpty {
            failures["settings"] = Self.failure("Some settings could not be searched.", cause: navigation.issues.joined(separator: " "))
        }
        await engine.cognitionView.refreshDiary()
        await engine.transcripts.refreshSavedSearch(bots: engine.bots, memory: engine.memory)
        if let issue = engine.cognitionView.diaryError { failures["dreams"] = Self.failure("Dreams could not be searched.", cause: issue) }
        if let issue = engine.transcripts.savedSearchError { failures["saved"] = Self.failure("Saved results may be out of date.", cause: issue) }
        let layout = engine.layout.availability
        if let issue = layout.failure { failures["layout"] = Self.failure("The page layout could not be read.", cause: issue.localizedDescription) }
        let sessions: [NativeAgentShared.ChatSession]
        do { sessions = try await engine.transcripts.paletteSessions() }
        catch {
            sessions = []
            failures["conversations"] = Self.failure("Saved conversations could not be searched.", cause: error.localizedDescription)
        }
        let ownPages: [QuietToolPage]
        do { ownPages = try await QuietPages.ownerPages(model).map(\.value) }
        catch {
            ownPages = []
            failures["pages"] = Self.failure("The agent's pages could not be searched.", cause: error.localizedDescription)
        }
        let places = CommandPaletteInventory.places(layout: layout, agentName: engine.persona.displayName, ownPages: ownPages)
        let diary = engine.cognitionView.diary?.entries ?? []
        let replies = engine.transcripts.savedBotReplies, memories = engine.transcripts.savedMemories
        let candidates = await Self.offMain {
            [places, settings, items, CommandPaletteInventory.dreams(diary),
             CommandPaletteInventory.botReplies(replies), CommandPaletteInventory.memories(memories),
             CommandPaletteInventory.actions, CommandPaletteInventory.conversations(sessions)].flatMap { $0 }
        }
        guard !Task.isCancelled else { return }
        await engine.face.post(PaletteFace(view: view, candidates: candidates, sourceFailures: failures, state: .ready), at: .palette(view))
        if let query = queries[view] { await passages(view, query: query.words) }
    }

    private func passages(_ view: UUID, query: String) async {
        guard let reads = queries[view]?.reads else { return }
        let ticket = reads.begin()
        defer { reads.retire(ticket) }
        var failures: [String: WireFailure] = [:]
        let memories = engine.transcripts.savedMemories
        let matches = await Self.offMain {
            guard let words = FindWords(query) else { return [] }
            return CommandPaletteInventory.memories(memories.filter { words.first(in: $0.text) != nil })
        }
        var messages: [PaletteCandidate] = []
        var additional = 0
        if query.count >= 3 || query.contains(where: { $0.isLetter && TextBoundary.unspaced($0) }) {
            do {
                let sessions = try await engine.transcripts.paletteSessions()
                let liveTitles = Dictionary(sessions.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
                let result = try await ChatHistoryIndex.shared(dataRoot: engine.dataRoot).palette(query, sessions: sessions) { [self] hits in
                    let rows = hits.map { CommandPaletteInventory.passage($0, title: liveTitles[$0.sessionID]) }
                    Task { @MainActor in
                        guard self.queries[view]?.reads.canPublish(ticket) == true else { return }
                        let first = PalettePassagesFace(view: view, query: query, candidates: matches + rows,
                                                        sourceFailures: [:], additionalMessages: nil)
                        await self.engine.face.post(first, at: .palettePassages(view))
                    }
                }
                additional = result.additional
                if !result.failures.isEmpty {
                    failures["conversations"] = Self.failure("I couldn't search every conversation.", cause: "\(result.failures.count) incomplete.")
                }
                var titles = liveTitles
                if result.hits.contains(where: { $0.archive != nil }) {
                    do {
                        for session in try await engine.transcripts.listArchived() { titles[session.id] = session.displayTitle }
                    } catch { failures["archive"] = Self.failure("I couldn't read archived titles.", cause: error.localizedDescription) }
                }
                messages = result.hits.map { CommandPaletteInventory.passage($0, title: titles[$0.sessionID]) }
            } catch { failures["conversations"] = Self.failure("I couldn't search saved conversations.", cause: error.localizedDescription) }
        }
        guard queries[view]?.reads === reads else { return }
        var publication: PalettePassagesFace?
        reads.publish(ticket) {
            publication = PalettePassagesFace(view: view, query: query, candidates: matches + messages, sourceFailures: failures,
                                              additionalMessages: additional)
        }
        if let publication { await engine.face.post(publication, at: .palettePassages(view)) }
    }

    @concurrent private static func offMain(_ read: @Sendable () -> [PaletteCandidate]) async -> [PaletteCandidate] { read() }

    private func unavailable(_ view: UUID) async {
        await post(view, state: .unavailable(Self.failure("Search changes could not be observed.", cause: "Reopen search.")))
    }

    private func post(_ view: UUID, state: FaceReadState) async {
        guard !Task.isCancelled else { return }
        await engine.face.post(PaletteFace(view: view, candidates: [], sourceFailures: [:], state: state), at: .palette(view))
    }

    private static func failure(_ message: String, cause: String) -> WireFailure {
        .init(code: "palette_source_unavailable", message: message, cause: NativeAppSecretRedactor.redactText(cause), effects: .none)
    }

    @concurrent private static func isArmed(_ events: FileChangeEvents) async -> Bool { events.isArmed }
}

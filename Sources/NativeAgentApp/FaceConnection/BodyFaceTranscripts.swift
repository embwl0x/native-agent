import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `BodyFaceTranscripts.swift` | What the window asks of a conversation: the acts on one, who shows it, the replies on their screens and the exact reply entered directly, with one watch and one memory of its rows for each conversation shown, let go when nobody shows it; and the Markdown export |

@MainActor
final class BodyFaceTranscripts {
    let engine: NativeAgentEngine
    let maker = HeldRowMaker()
    let life = UUID()
    var returned: [String: ReturnedWords?] = [:]
    var answers: [String: Answered] = [:]
    var count: UInt64 = 0
    var reads: [String: Reading] = [:]
    var faces: [String: ConversationFace] = [:]
    var pending: Set<String> = []
    var delivery: Task<Void, Never>?
    var opened: Set<String> = []
    var asked: [String: ConversationAsk] = [:]
    var findings: [String: TranscriptFinding] = [:]
    private var subscribers: [UUID: String] = [:]
    private var observations: [String: Task<Void, Never>] = [:]
    private var sights: [UUID: String] = [:]

    init(engine: NativeAgentEngine) { self.engine = engine }

    func shows(_ session: String) -> Bool { observations[session] != nil }

    func close() async {
        let watched = observations, viewers = Array(subscribers.keys)
        subscribers.removeAll()
        observations.removeAll()
        InFront.shared.hide(sights.keys)
        sights.removeAll()
        for task in watched.values { task.cancel() }
        for viewer in viewers { await engine.face.leave(viewer) }
        for task in watched.values { await task.value }
        for session in watched.keys { await letGo(session) }
        await delivery?.value
    }

    func letGo(_ session: String) async {
        guard !shows(session) else { return }
        (reads[session], faces[session]) = (nil, nil)
        pending.remove(session)
        opened.remove(session)
        asked[session] = nil
        answers[session] = nil
        findings.removeValue(forKey: session)?.end()
        let left = sights.filter { $0.value == session }.keys
        InFront.shared.hide(left)
        for reader in left { sights[reader] = nil }
        engine.transcripts.forgetReach(of: session)
        await engine.face.remove(.conversation(session: session))
        await maker.forget(session)
    }

    func holds(_ id: UUID) -> Bool { subscribers[id] != nil }

    func handle(_ act: FaceAct) async throws -> FaceActReply {
        switch act {
        case .readConversation(let ask): return .conversation(try await answer(ask))
        case .visibleReplies(let receipt):
            if let entered = receipt.entered {
                return try await noteEntry(entered, in: receipt.session) ? .acknowledged : .result(.bool(false))
            }
            await noteSight(receipt)
            return .acknowledged
        case .readStepThings(let session, let id):
            var message = engine.transcripts.displayedTranscript(for: session).messages.last { $0.id == id }
            if message == nil { message = try await engine.transcripts.savedMessage(id, in: session) }
            guard let message else {
                throw BodyFaceServices.failure("transcript_step_changed", "This step is absent from the current conversation. Read it again.")
            }
            return .attachments(await HeldRowMaker.stepThings(message))
        case .readOpenWords(let named):
            let row = try await engine.openWords(named)
            return .attachments([.init(id: named, message: "", kind: "open", title: row.allRows.first?.title ?? "", text: nil, resource: nil,
                                       card: row, failure: nil)])
        case .takeBack(let session, let change):
            let outcome = try await engine.takeBack(change, in: session)
            if shows(session) { await publish(session) }
            if let failure = outcome.failure { throw failure }
            return outcome.accepted ? .acknowledged : .result(.string(outcome.words ?? "This waits for your answer before it is taken back."))
        case .findInTranscript(let ask): return .transcriptFind(try await find(ask))
        case .readSittings(let session): return .sittings(try await sittings(session))
        case .sightView(let session, let view, let ask): return .view(await engine.panes.sight(session: session, view: view, ask: ask))
        case .takeOut(let session, let address, let title):
            return .result(.string(try await engine.panes.takeOut(address, title: title, session: session)))
        case .exportConversation(let request): return try await export(request)
        case .observe(let id, .key(.conversation(let session))):
            try Self.check(session)
            guard subscribers[id] == nil else { throw BodyFaceServices.failure("observation_exists", "This observation is already open.") }
            try Task.checkCancellation()
            subscribers[id] = session
            await engine.face.show(turnOf: session, to: id)
            guard subscribers[id] != nil else { throw FaceWireError.disconnected }
            if observations[session] == nil {
                observations[session] = Task { [weak self] in await self?.watch(session) }
            }
            return .observation(id: id)
        case .unobserve(let id):
            guard let session = subscribers.removeValue(forKey: id) else { throw FaceWireError.invalidFeedOrder }
            await engine.face.leave(id)
            if !subscribers.values.contains(session), let task = observations.removeValue(forKey: session) {
                task.cancel()
                await task.value
                await letGo(session)
            }
            return .acknowledged
        default: throw FaceWireError.invalidFeedOrder
        }
    }

    static func check(_ session: String) throws {
        guard NativeAgentChatSessionID.normalizedPathComponent(session) == session else {
            throw BodyFaceServices.failure("invalid_conversation", "Choose a conversation before reading its transcript.")
        }
    }

    private func noteEntry(_ entered: String, in session: String) async throws -> Bool {
        let messages = engine.transcripts.displayedTranscript(for: session).messages
        let person = ForPerson.at(engine.dataRoot), now = Date()
        let matters = try await person.matters()
        var saved = messages.last { $0.id == entered && $0.role == "assistant" }
        var lookedUp = saved != nil
        let names = Self.replies([entered], in: messages).names
        var matched = false
        for matter in matters {
            let evidence = matter.evidence.filter { $0.source.hasPrefix(Matter.conversations) }
            if evidence.isEmpty {
                guard ForPerson.conversation(matter) == session else { continue }
                if let run = TranscriptsFacade.postRun(matter) {
                    if !lookedUp {
                        saved = try await engine.transcripts.savedMessage(entered, in: session)
                        lookedUp = true
                    }
                    guard saved?.role == "assistant", saved?.runId == run else { continue }
                } else if !names.contains(where: { ForPerson.tells(matter, $0) }) { continue }
            } else if !evidence.contains(where: { $0.source == Matter.messages(session) && $0.id == entered }) { continue }
            try await person.saw(matter, at: now, reach: .entered)
            matched = true
        }
        return matched
    }

    private func noteSight(_ receipt: VisibleReplyReceipt) async {
        guard receipt.visible, shows(receipt.session) else {
            sights[receipt.reader] = nil
            InFront.shared.hide([receipt.reader])
            return
        }
        sights[receipt.reader] = receipt.session
        let messages = engine.transcripts.displayedTranscript(for: receipt.session).messages
        let live = engine.turns.streamingBubbleID(for: receipt.session)
        let replies = Self.replies(receipt.messages, in: messages, ended: receipt.ended ?? [], live: live)
        InFront.shared.show(receipt.session, messages: replies.names, ended: replies.ended, reader: receipt.reader)
        let painted = receipt.painted ?? receipt.messages
        guard let message = replies.newest, painted.contains(message.id) else { return }
        let writing = live == message.id
            ? engine.transcripts.streamingTailBox(forMessage: message.id).content : nil
        await TurnFirstRenderRegistry.shared.observeFirstRender(role: message.role, content: writing ?? message.content,
            messageSessionID: message.sessionId, messageTurnID: message.metadata?.turnTraceId, activeSessionID: receipt.session,
            observedBy: "NativeAgentFace.TranscriptDocumentView")
    }

    private static func replies(_ visible: Set<String>, in messages: [ChatMessage], ended: Set<String> = [], live: String? = nil)
        -> (names: Set<String>, ended: Set<String>, newest: ChatMessage?) {
        var names = visible, ended = ended, runs: Set<String> = []
        var newest: ChatMessage?
        for message in messages.reversed() {
            let assistant = message.role == "assistant"
            if !ended.isEmpty, !assistant || message.id == live || message.macChatPartial { ended.remove(message.id) }
            guard assistant else { continue }
            if newest == nil { newest = message }
            if visible.isEmpty {
                if ended.isEmpty { break }
                continue
            }
            let isLast = message.runId.map { runs.insert($0).inserted } ?? true
            if isLast, visible.contains(message.id) { names.formUnion([message.runId, message.metadata?.turnTraceId].compactMap { $0 }) }
        }
        return (names, ended, newest)
    }

    private func export(_ request: ConversationExportRequest) async throws -> FaceActReply {
        guard request.format == "markdown", request.destination.writable else {
            throw BodyFaceServices.failure("export_format_unavailable", "Choose a writable folder for a Markdown conversation export.")
        }
        let sessions = try await engine.transcripts.readSessionIndex()
        let transcript = try await engine.transcripts.loadTranscript(sessionId: request.session)
        return try await Self.export(request, session: sessions.first { $0.id == request.session }, transcript: transcript,
            views: await engine.panes.drawings(session: request.session, views: transcript.messages.flatMap { $0.metadata?.views ?? [] }))
    }

    @concurrent private static func export(_ request: ConversationExportRequest, session: ChatSession?,
        transcript: TranscriptReadout, views: [String: ViewDrawing]) async throws -> FaceActReply {
        let folder = try BodyFaceResources.resolve(request.destination)
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let result = try await ChatExport.export(session: session, sessionId: request.session, messages: transcript.messages,
                                                 gap: transcript.gap, views: views, destinationDirectory: folder)
        let grant = ResourceGrant(id: UUID(), name: result.url.lastPathComponent,
            bookmark: try result.url.bookmarkData(), writable: false)
        return .artifact(.init(resource: grant, bytes: nil, mimeType: "text/markdown", name: result.url.lastPathComponent,
            warnings: result.unavailableImages))
    }
}

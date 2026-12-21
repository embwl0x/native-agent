import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
import SenseCore
// Blueprint: | `BodyFaceTranscripts.swift` | Connection-owned press readers, live conversation projections and checked transcript resource grants |

@MainActor
final class BodyFaceTranscripts {
    private let engine: NativeAgentEngine
    private struct PrintState: Equatable, Sendable {
        let version: UInt64
        let rowLimit: Int?
        let liveID: String?
        let busy: Bool
        let title: String?
        let exchanges: [OtherRoomExchange]
        let otherRoomFailures: [String]
    }

    private struct Reader {
        let lifetime = UUID()
        let request: TranscriptReaderRequest
        var rowLimit: Int?
        var firstMessageID: String?
        var appliedScript: UUID?
        var printed: PrintState?
        var task: Task<Void, Never>?
    }
    private var readers: [UUID: Reader] = [:]
    private var stores: [String: Task<Void, Never>] = [:]
    private var subscribers: [UUID: String] = [:]
    private var observations: [String: Task<Void, Never>] = [:]
    private var conversationReads: [String: LatestRead] = [:]
    private var pendingConversations: [String: ConversationFace] = [:]
    private var conversationDelivery: Task<Void, Never>?
    private var retention: Task<Void, Never>?

    init(engine: NativeAgentEngine) {
        self.engine = engine
        retention = Task { [weak self, engine] in
            let changes = Observations {
                _ = engine.turns.busySessions
                _ = engine.transcripts.conversationAnchor?.sessionId
            }
            for await _ in changes {
                guard !Task.isCancelled, let self else { return }
                await self.keepActive()
            }
        }
    }

    func close() async {
        let held = readers
        let watched = observations
        let saved = stores
        readers.removeAll()
        subscribers.removeAll()
        observations.removeAll()
        stores.removeAll()
        retention?.cancel()
        for reader in held.values { reader.task?.cancel() }
        for task in watched.values { task.cancel() }
        for task in saved.values { task.cancel() }
        for (id, reader) in held {
            engine.transcripts.releaseRows(reader: id, for: reader.request.session)
            await reader.task?.value
            await engine.transcripts.press.remove(reader: id)
        }
        await keepActive()
        for task in watched.values { await task.value }
        for task in saved.values { await task.value }
        conversationDelivery?.cancel()
        pendingConversations.removeAll()
        await conversationDelivery?.value
        conversationReads.removeAll()
    }

    func handle(_ act: FaceAct) async throws -> FaceActReply? {
        let press = engine.transcripts.press
        switch act {
        case .openTranscriptReader(let request):
            let id = request.geometry.reader
            guard readers[id] == nil, Self.valid(request.geometry), request.openingParagraphCount > 0,
                  NativeAgentChatSessionID.normalizedPathComponent(request.session) == request.session else {
                throw BodyFaceServices.failure("invalid_transcript_reader", "Open the transcript with a unique reader and valid layout geometry.")
            }
            try Task.checkCancellation()
            let limit = Self.contact(request) == nil ? engine.transcripts.openingRowLimit(for: request) : nil
            let reader = Reader(request: request, rowLimit: limit, firstMessageID: request.openingMessageID)
            readers[id] = reader
            let reply: FaceActReply
            do {
                await press.openReader(request.geometry, render: TranscriptRenderer.prepare)
                try Task.checkCancellation()
                guard readers[id]?.lifetime == reader.lifetime else { throw FaceWireError.disconnected }
                engine.contactThreads.start()
                reply = try await readOpeningTranscript(reader)
                try Task.checkCancellation()
                guard readers[id]?.lifetime == reader.lifetime else { throw FaceWireError.disconnected }
                await update(id)
                guard readers[id]?.lifetime == reader.lifetime else { throw FaceWireError.disconnected }
                if Self.contact(request) == nil {
                    let displayed = engine.transcripts.displayedTranscript(for: request.session)
                    if displayed.messages.contains(where: {
                        !$0.inlineCards.isEmpty || $0.metadata?.isPendingApproval == true || $0.metadata?.interactionMirror != nil
                    }) { _ = await engine.pages.refresh(page: "inbox") }
                    await publishConversation(request.session, transcript: engine.transcripts.displayedTranscript(for: request.session))
                }
                try Task.checkCancellation()
                guard readers[id]?.lifetime == reader.lifetime else { throw FaceWireError.disconnected }
            } catch {
                if readers[id]?.lifetime == reader.lifetime {
                    if Task.isCancelled {
                        readers.removeValue(forKey: id)
                        engine.transcripts.releaseRows(reader: id, for: request.session)
                        await press.remove(reader: id)
                        await keepActive()
                    } else {
                        readers[id]?.task = Task { [weak self] in await self?.watch(id) }
                    }
                }
                throw error
            }
            readers[id]?.task = Task { [weak self] in await self?.watch(id) }
            return reply
        case .resizeTranscriptReader(let geometry):
            guard readers[geometry.reader] != nil, Self.valid(geometry) else {
                throw BodyFaceServices.failure("transcript_reader_missing", "The transcript reader is closed or its layout is invalid.")
            }
            await press.resize(geometry)
            return .acknowledged
        case .releaseTranscriptReader(let id):
            let reader = readers.removeValue(forKey: id)
            if let session = reader?.request.session { engine.transcripts.releaseRows(reader: id, for: session) }
            reader?.task?.cancel()
            await reader?.task?.value
            await press.remove(reader: id)
            await keepActive()
            return .acknowledged
        case .transcriptReceipt(let id, let receipt):
            guard readers[id] != nil else { throw BodyFaceServices.failure("transcript_reader_missing", "The transcript reader is closed.") }
            switch receipt {
            case .earlier(let forCommand):
                guard let reader = readers[id], let limit = reader.rowLimit else { throw FaceWireError.disconnected }
                let session = reader.request.session
                let transcripts = engine.transcripts
                let rows = transcripts.displayedTranscript(for: session).messages
                let start = reader.firstMessageID.flatMap { first in rows.lastIndex { $0.id == first } } ?? rows.endIndex
                let held = max(limit, rows.count - start)
                let step = forCommand ? held : transcripts.openingRowLimit(for: reader.request)
                let next = held + min(Int.max - held, step)
                transcripts.holdRows(reader: id, for: session, count: next, through: reader.firstMessageID)
                _ = try await transcripts.refreshDisplayedMessages(sessionId: session)
                try Task.checkCancellation()
                guard readers[id]?.lifetime == reader.lifetime else { throw FaceWireError.disconnected }
                readers[id]?.rowLimit = next
                await update(id)
            case .applied(let script):
                guard await press.applied(reader: id, script: script) else {
                    throw BodyFaceServices.failure("transcript_script_unknown", "The transcript receipt names a script that was not sent to this reader.")
                }
                readers[id]?.appliedScript = script
            case .painted(let script): await press.painted(reader: id, script: script)
            case .rejected(let script, let cause):
                ModuleLog.app("[face-transcript] reader %@ rejected script %@: %@", id.uuidString, script.uuidString,
                    NativeAppSecretRedactor.redactText(cause))
                await press.rejected(reader: id, script: script)
            case .rebase: await press.rebase(reader: id)
            case .revealed(let row): await press.revealed(reader: id, rowID: row)
            }
            return .acknowledged
        case .firstVisibleReply(let receipt):
            guard receipt.visible, let reader = readers[receipt.reader], reader.request.session == receipt.session,
                  reader.appliedScript == receipt.script else { return .acknowledged }
            guard let message = engine.transcripts.displayedTranscript(for: receipt.session).messages.last(where: { $0.role == "assistant" }),
                  message.id == receipt.message, message.metadata?.turnTraceId == receipt.turn,
                  !receipt.turn.isEmpty else { return .acknowledged }
            let text: String
            if engine.turns.streamingBubbleID(for: receipt.session) == message.id {
                guard let live = engine.transcripts.streamingTailBox(forMessage: message.id).content else {
                    throw BodyFaceServices.failure("visible_reply_text_unavailable", "The visible reply has no matching live text at its owner.")
                }
                text = live
            } else { text = message.content }
            await TurnFirstRenderRegistry.shared.observeFirstRender(role: message.role, content: text,
                messageSessionID: message.sessionId, messageTurnID: receipt.turn, activeSessionID: receipt.session,
                observedBy: "NativeAgentFace.TranscriptDocumentView")
            return .acknowledged
        case .setTranscriptFold(let id, let rowIDs, let expanded):
            guard let reader = readers[id] else { throw BodyFaceServices.failure("transcript_reader_missing", "The transcript reader is closed.") }
            guard Self.contact(reader.request) == nil else {
                throw BodyFaceServices.failure("contact_fold_unavailable", "Contact messages do not contain tool folds.")
            }
            let selected = Set(rowIDs)
            let all = engine.transcripts.displayedTranscript(for: reader.request.session).messages
            let messages = all.filter { selected.contains($0.id) }
            guard messages.count == selected.count else {
                throw BodyFaceServices.failure("transcript_fold_changed", "A folded row is absent from the current conversation. Read it again.")
            }
            await engine.transcripts.prepareToolFold(messages, expanded: expanded)
            await words(reader: id, messages: all)
            return .acknowledged
        case .exportConversation(let request): return try await export(request)
        case .observe(let id, .key(.conversation(let session))):
            guard NativeAgentChatSessionID.normalizedPathComponent(session) == session else {
                throw BodyFaceServices.failure("invalid_conversation", "Choose a conversation before observing its transcript.")
            }
            guard subscribers[id] == nil else { throw BodyFaceServices.failure("observation_exists", "This observation is already open.") }
            try Task.checkCancellation()
            subscribers[id] = session
            if observations[session] == nil {
                observations[session] = Task { [weak self] in await self?.observeConversation(session) }
            }
            return .observation(id: id)
        case .unobserve(let id):
            guard let session = subscribers.removeValue(forKey: id) else { return nil }
            if !subscribers.values.contains(session), let task = observations.removeValue(forKey: session) {
                task.cancel()
                await task.value
            }
            return .acknowledged
        default: return nil
        }
    }

    private static func valid(_ geometry: TranscriptReaderGeometry) -> Bool {
        geometry.width.isFinite && geometry.width > 0 && geometry.scale.isFinite && geometry.scale > 0
            && geometry.viewportHeight.isFinite && geometry.viewportHeight > 0
    }

    private static func contact(_ request: TranscriptReaderRequest) -> String? {
        guard request.presentation == "contact", request.session.hasPrefix("contact:") else { return nil }
        let id = String(request.session.dropFirst(8))
        return id.isEmpty ? nil : id
    }

    private func readOpeningTranscript(_ reader: Reader) async throws -> FaceActReply {
        let request = reader.request
        guard Self.contact(request) == nil else { return .acknowledged }
        let session = request.session
        let minimumRows = request.openingParagraphCount
        defer { if !Task.isCancelled { watchStore(session) } }
        let unwatched = stores[session] == nil
        var changed = false
        if unwatched { changed = await engine.agents.refreshDotSession(session) }
        let id = request.geometry.reader
        guard readers[id]?.lifetime == reader.lifetime else { throw FaceWireError.disconnected }
        if let limit = reader.rowLimit {
            engine.transcripts.holdRows(reader: id, for: session, count: limit, through: reader.firstMessageID, preceding: limit)
        }
        let status = engine.transcripts.transcriptReadStatus(for: session)
        _ = try await engine.transcripts.refreshDisplayedMessages(sessionId: session, cached: !changed,
            minimumRows: minimumRows, deferMirrors: unwatched && request.presentation == "conversation"
                && status == .loading && session == engine.selectedConversationID)
        try Task.checkCancellation()
        guard let anchor = reader.firstMessageID, let limit = reader.rowLimit,
              readers[id]?.lifetime == reader.lifetime else { return .acknowledged }
        let opening = engine.transcripts.displayedTranscript(for: session)
        guard opening.readStatus == .current else { return .acknowledged }
        guard let position = opening.messages.lastIndex(where: { $0.id == anchor }) else {
            readers[id]?.firstMessageID = nil
            engine.transcripts.holdRows(reader: id, for: session, count: limit, through: nil)
            return .result(.object(["missingOpeningMessageID": .string(anchor)]))
        }
        readers[id]?.rowLimit = max(limit, opening.messages.count - max(0, position - limit))
        return .acknowledged
    }

    private func watchStore(_ session: String) {
        guard stores[session] == nil else { return }
        stores[session] = Task { [weak self, engine] in
            await engine.transcripts.watchChanges(sessionID: session) {
                guard let self, self.stores[session] != nil else { return }
                do { _ = try await engine.transcripts.refreshDisplayedMessages(sessionId: session) }
                catch { await self.publishCurrentConversation(session) }
            }
        }
    }

    private func keepActive() async {
        var active = Set(readers.values.map(\.request.session)).union(engine.turns.busySessions)
        if let anchor = engine.transcripts.conversationAnchor?.sessionId { active.insert(anchor) }
        for watched in Array(stores.keys) where !active.contains(watched) { stores.removeValue(forKey: watched)?.cancel() }
        await engine.transcripts.press.forgetSessions(except: active)
    }

    private func watch(_ id: UUID) async {
        guard let request = readers[id]?.request else { return }
        let session = request.session
        let contact = Self.contact(request)
        let changes = Observations { [engine] in
            if let contact {
                let owner = engine.contactThreads
                _ = owner.lines[contact]
                _ = owner.partial(for: contact)
                _ = owner.flight(for: contact)
                _ = owner.contacts
                _ = owner.helpers
                _ = owner.loaded
                _ = owner.helpersLoaded
                _ = owner.contactRefreshError
                _ = owner.helpersRefreshError
                _ = engine.persona.displayName
                _ = engine.transcripts.sessions
                _ = engine.transcripts.sessionIndexError
                _ = engine.transcripts.hasLoadedSessionIndex
            } else {
                _ = engine.transcripts.firstConversationReceiptTitle
                _ = engine.transcripts.structureVersion(for: session)
                let live = engine.turns.streamingBubbleID(for: session)
                if let live { _ = engine.transcripts.streamingTailBox(forMessage: live).content }
                _ = engine.contactThreads.otherRooms
                _ = engine.contactThreads.otherRoomFailures
                _ = engine.transcripts.transcriptReadStatus(for: session)
                _ = engine.turns.busySessions
            }
        }
        for await _ in changes {
            guard !Task.isCancelled else { return }
            await update(id)
        }
    }

    private func observeConversation(_ session: String) async {
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let token = NotificationCenter.default.observeSynchronously(for: PageFacePublished.self) { message in
            if message.page == "inbox" { signal.yield() }
        }
        defer { NotificationCenter.default.removeObserver(token); signal.finish() }
        let owners = Observations {
            _ = self.conversationContact(session)
            _ = self.engine.transcripts.structureVersion(for: session)
            _ = self.engine.transcripts.transcriptReadStatus(for: session)
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in owners { signal.yield() }
            }
            for await _ in changes {
                guard !Task.isCancelled else { break }
                await publishCurrentConversation(session)
            }
            group.cancelAll()
        }
    }

    private func update(_ id: UUID) async {
        guard let reader = readers[id] else { return }
        let request = reader.request
        if let contact = Self.contact(request) {
            await updateContact(id, reader: reader, contact: contact)
            return
        }
        let transcripts = engine.transcripts
        let session = request.session
        var checkedTitle = false
        while !Task.isCancelled, let current = readers[id], current.lifetime == reader.lifetime {
            guard transcripts.transcriptReadStatus(for: session) == .current else {
                readers[id]?.printed = nil
                await publishCurrentConversation(session)
                return
            }
            let state = printState(current)
            if state == current.printed {
                guard let liveID = state.liveID else { return }
                if let text = transcripts.streamingTailBox(forMessage: liveID).content,
                   await transcripts.press.live(reader: id, rowID: liveID, text: text) { return }
            }
            if !checkedTitle, state.title == nil {
                checkedTitle = true
                _ = await transcripts.readFirstConversationReceiptTitle()
                continue
            }
            var groups: MessageGrouper.GroupedTranscript?
            let source = transcripts.displayedTranscript(for: session)
            if source.isComplete, source.messages.count <= (state.rowLimit ?? 0), request.presentation != "shotgun" {
                await transcripts.prepareGroups(for: session)
                let prepared = transcripts.groups(for: session)
                guard prepared.structureVersion == state.version else { continue }
                groups = prepared
            }
            guard let held = readers[id], held.lifetime == reader.lifetime, !Task.isCancelled else { return }
            guard state == printState(held), transcripts.transcriptReadStatus(for: session) == .current else { continue }
            if state == held.printed, state.liveID == nil { return }
            let displayed = transcripts.displayedTranscript(for: session)
            let live = state.liveID.flatMap { transcripts.streamingTailBox(forMessage: $0).content }
            let (input, first) = await Self.prepare(request, state: state, displayed: displayed, live: live,
                firstMessageID: held.firstMessageID, groups: groups, wanted: { [weak self] folds in
                    Task { @MainActor [weak self] in
                        await transcripts.prepareToolHeadlines(folds)
                        await self?.words(reader: id, messages: transcripts.displayedTranscript(for: session).messages)
                    }
                })
            guard let latest = readers[id], latest.lifetime == reader.lifetime, !Task.isCancelled else { return }
            guard state == printState(latest), transcripts.transcriptReadStatus(for: session) == .current else { continue }
            if state == latest.printed, state.liveID == nil { return }
            if let liveID = state.liveID, live != transcripts.streamingTailBox(forMessage: liveID).content { continue }
            if let limit = state.rowLimit {
                readers[id]?.firstMessageID = first
                transcripts.holdRows(reader: id, for: session, count: limit, through: first)
            }
            readers[id]?.printed = state
            await transcripts.press.update(reader: id, input: input)
            return
        }
    }

    private func printState(_ reader: Reader) -> PrintState {
        let session = reader.request.session
        return PrintState(version: engine.transcripts.structureVersion(for: session), rowLimit: reader.rowLimit,
            liveID: engine.turns.streamingBubbleID(for: session), busy: engine.turns.busySessions.contains(session),
            title: engine.transcripts.firstConversationReceiptTitle,
            exchanges: engine.contactThreads.otherRooms.filter { $0.sessionID != session },
            otherRoomFailures: engine.contactThreads.otherRoomFailures)
    }

    @concurrent private static func prepare(_ request: TranscriptReaderRequest, state: PrintState, displayed: TranscriptReadout,
        live: String?, firstMessageID: String?, groups: MessageGrouper.GroupedTranscript?,
        wanted: @escaping @Sendable ([[ChatMessage]]) -> Void)
        async -> (TranscriptPressInput<ChatMessage>, String?) {
        let title = state.title
        let otherRoomFailures = state.otherRoomFailures
        let all = displayed.messages
        var messages = all
        var hasEarlierMessages = !displayed.isComplete
        let queued = state.busy && all.contains { $0.metadata?.awaitingConsumption == true }
        let stopped = all.reduce(into: Set<String>()) { runs, message in
            guard message.role == "assistant", let run = message.runId else { return }
            if message.macChatCancelled { runs.insert(run) } else { runs.remove(run) }
        }
        if request.presentation == "shotgun" {
            let said = messages.filter { $0.role == "user" || $0.role == "assistant" }.suffix(10).map(\.id)
            let decisions = messages.filter {
                $0.metadata?.isPendingApproval == true || $0.inlineCards.contains { $0.model.needsAttention }
                    || $0.metadata?.interactionMirror != nil
            }.map(\.id)
            let selected = Set(said).union(decisions)
            messages = messages.filter { selected.contains($0.id) }
        } else if let limit = state.rowLimit {
            let start = TranscriptGrouping.windowStart(all, limit: limit, anchors: [firstMessageID, state.liveID])
            if start > 0 {
                messages = Array(all[start...])
                hasEarlierMessages = true
            }
        }
        let selectedGroups = groups ?? MessageGrouper.projection(for: messages)
        let cards = TranscriptReadout(messages: messages).cardsByRow.mapValues { $0.map(\.model.id) }
        var trailing = ChatTurnFailure.read(all) == nil ? [] : [TranscriptBlock(id: TranscriptBlockID.trouble, messageID: TranscriptBlockID.trouble,
            role: "system", kind: .attachment(.trouble), source: "", lead: .message, foldGroup: nil)]
        if !otherRoomFailures.isEmpty {
            let id = "transcript:other-room-failures"
            let detail = "Other Rooms history is incomplete.\n" + otherRoomFailures.joined(separator: "\n")
            trailing.append(TranscriptBlock(id: id, messageID: id, role: "system",
                kind: .reply(runs: [.init(text: detail)], ink: .quiet), source: detail, lead: .message, foldGroup: nil))
        }
        let input = TranscriptPressInput(session: request.session, presentation: request.presentation, groups: Array(selectedGroups),
            exchanges: state.exchanges, cards: cards,
            faceEpoch: (title ?? "") + (queued ? "|queued|" : "|") + stopped.sorted().joined(separator: ","), face: { message in
                var face = TranscriptRowFace.read(message, receiptTitle: title)
                guard face.seat == .right else { return face }
                if queued, message.metadata?.awaitingConsumption == true { face.line = "Waiting" }
                else if let run = message.runId, stopped.contains(run) { face.line = "Stopped partway" }
                return face
            },
            wanted: wanted, door: TranscriptDoor(trailing: trailing), liveID: state.liveID, liveText: live,
            openingParagraphs: request.openingParagraphCount, hasEarlierMessages: hasEarlierMessages, pageRows: state.rowLimit)
        return (input, request.presentation == "shotgun" ? nil : messages.first?.id)
    }

    private func updateContact(_ id: UUID, reader: Reader, contact: String) async {
        let request = reader.request
        let document = await conversationRead(request.session).read({
            await engine.contactThreadDocument(contact)
        }, publish: { value in
            guard readers[id]?.lifetime == reader.lifetime else { return }
            enqueueConversation(ConversationFace(session: request.session, state: value.face.state, actions: [], attachments: []))
        })
        let input = TranscriptPressInput(session: request.session, presentation: request.presentation,
            groups: Array(MessageGrouper.projection(for: document.messages)), exchanges: [], cards: [:], faceEpoch: "contact",
            face: { TranscriptRowFace.plain($0) }, wanted: { _ in },
            door: TranscriptDoor(), liveID: nil, liveText: nil, openingParagraphs: request.openingParagraphCount)
        guard !Task.isCancelled, readers[id]?.lifetime == reader.lifetime else { return }
        await engine.transcripts.press.update(reader: id, input: input)
    }

    private func words(reader: UUID, messages: [ChatMessage]) async {
        let keys = messages.lazy.filter { $0.role == "tool" }.flatMap { ["headline:" + $0.id, "detail:" + $0.id] }
        let values = await engine.transcripts.presentation.words(Array(keys))
        guard readers[reader] != nil else { return }
        await engine.transcripts.press.words(reader: reader, values: values)
    }

    private func publishConversation(_ session: String, transcript: TranscriptReadout) async {
        do {
            _ = try await conversationRead(session).read({ try await readConversation(session, transcript: transcript) }, publish: enqueueConversation)
        } catch is CancellationError {
        } catch { await failed(session, error: error) }
    }

    private func publishCurrentConversation(_ session: String) async {
        switch engine.transcripts.transcriptReadStatus(for: session) {
        case .current: await publishConversation(session, transcript: engine.transcripts.displayedTranscript(for: session))
        case .loading: break
        case .unavailable(let cause): await failed(session, error: BodyFaceServices.failure("transcript_read_failed", cause))
        }
    }

    private func conversationRead(_ session: String) -> LatestRead {
        if let read = conversationReads[session] { return read }
        let read = LatestRead()
        conversationReads[session] = read
        return read
    }

    private func enqueueConversation(_ value: ConversationFace) {
        pendingConversations[value.session] = value
        guard conversationDelivery == nil else { return }
        conversationDelivery = Task { [weak self] in await self?.deliverConversations() }
    }

    private func deliverConversations() async {
        defer { conversationDelivery = nil }
        while !Task.isCancelled, let next = pendingConversations.first {
            pendingConversations.removeValue(forKey: next.key)
            await engine.face.post(next.value, at: .conversation(session: next.key))
        }
    }

    private func readConversation(_ session: String, transcript: TranscriptReadout) async throws -> ConversationFace {
        let contact = conversationContact(session)
        let snapshot = await engine.pages.snapshots["inbox"]
        return try await Self.conversation(session, transcript: transcript, contactName: contact?.name, snapshot: snapshot)
    }

    @concurrent private static func conversation(_ session: String, transcript: TranscriptReadout,
        contactName: String?, snapshot: PartFaceSnapshot?) async throws -> ConversationFace {
        let messages = transcript.messages
        let inbox = Dictionary((snapshot?.drawnFace?.sections.flatMap(\.rows) ?? []).map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        var attachments: [FaceResolvedAttachment] = []
        for message in messages {
            try Task.checkCancellation()
            for (index, attachment) in (message.metadata?.attachments ?? []).enumerated() {
                let drawn = TranscriptAttachmentKind(type: attachment.type)
                let kind = drawn.rawValue
                let id = drawn.blockID(messageID: message.id, index: index)
                do {
                    let resource = try await Self.resource(attachment)
                    let preview = kind == "image" ? await TranscriptAttachmentPreviews.shared.read(attachment.path) : nil
                    attachments.append(.init(id: id, message: message.id, kind: kind, title: attachment.name ?? attachment.id,
                        text: kind == "voice" ? message.content : nil, resource: resource, card: nil, failure: nil, preview: preview))
                } catch {
                    attachments.append(.init(id: id, message: message.id, kind: kind, title: attachment.name ?? attachment.id,
                        text: nil, resource: nil, card: nil, failure: .init(code: "attachment_read_failed",
                            message: "The saved attachment could not be opened.", cause: error.localizedDescription, effects: .none)))
                }
            }
            for card in message.inlineCards {
                let answers = inbox["interaction:" + card.interaction.id]
                let face = card.face(answers: answers)
                let unanswerable = card.model.needsAttention && answers == nil && snapshot?.error != nil
                attachments.append(.init(id: TranscriptBlockID.card(card.interaction.id), message: message.id, kind: "card", title: card.model.title,
                    text: nil, resource: nil, card: PartFace(sections: [.init(id: face.id, style: .list, rows: [face])]),
                    failure: unanswerable ? .init(code: "card_answers_unavailable", message: "This request's answers could not be read from Inbox.",
                        cause: snapshot?.error?.message, effects: .none) : nil, secureCard: card.secureFace))
            }
            if let approval = message.metadata?.approvalId, message.metadata?.isPendingApproval == true {
                let row = inbox[approval]
                attachments.append(.init(id: TranscriptBlockID.approval(message.id), message: message.id, kind: "approval", title: "Approval request",
                    text: nil, resource: nil, card: row.map { PartFace(sections: [.init(id: $0.id, style: .list, rows: [$0])]) },
                    failure: row == nil ? .init(code: "approval_presentation_unavailable", message: "This approval could not be read from Inbox.",
                        cause: snapshot?.error?.message, effects: .none) : nil))
            }
            if ChatShellConversationRow.isBridgeRouted(message.metadata?.origin),
               TranscriptRowFace.read(message, receiptTitle: nil).seat == .envelope {
                attachments.append(.init(id: TranscriptBlockID.words(message.id, 0), message: message.id, kind: "envelope", title: "Message",
                    text: message.content, resource: nil, card: nil, failure: nil))
            }
        }
        let trouble = ChatTurnFailure.read(messages)
        if let trouble {
            attachments.append(.init(id: TranscriptBlockID.trouble, message: trouble.message.id, kind: "trouble", title: "Reply failed",
                text: trouble.failure.line(), resource: nil, card: nil, failure: nil))
        }
        let actions = messages.map { message in
            MessageActionFace(message: message.id,
                canRetry: message.id == trouble?.message.id && !message.id.hasPrefix(MacChatTurnRuntime.syntheticErrorIDPrefix),
                canRemember: message.role == "assistant")
        }
        let waiting = messages.contains {
            $0.metadata?.isPendingApproval == true || $0.inlineCards.contains { $0.model.needsAttention }
        }
        let target = messages.last(where: { $0.role == "assistant" }).flatMap { message in
            message.metadata?.turnTraceId.map { VisibleReplyTarget(message: message.id, turn: $0) }
        }
        var face = ConversationFace(session: session, state: .ready, actions: actions, attachments: attachments,
            waitingForPerson: waiting ? true : (transcript.isComplete ? false : nil), visibleReply: target)
        face.contactName = contactName
        return face
    }

    private func conversationContact(_ session: String) -> AgentContactRow? {
        guard let row = engine.transcripts.sessions.first(where: { $0.id == session }) else { return nil }
        return ChatShellConversationRow.contact(for: row, doors: engine.contacts.doors)
    }

    private func failed(_ session: String, error: any Error) async {
        var value = ConversationFace(session: session, state: .unavailable(.init(code: "conversation_read_failed",
            message: "The conversation could not be read.", cause: NativeAppSecretRedactor.redactText(error.localizedDescription),
            effects: .none)), actions: [], attachments: [])
        let contact = conversationContact(session)
        value.contactName = contact?.name
        conversationRead(session).write { enqueueConversation(value) }
    }

    private func export(_ request: ConversationExportRequest) async throws -> FaceActReply {
        guard request.format == "markdown", request.destination.writable else {
            throw BodyFaceServices.failure("export_format_unavailable", "Choose a writable folder for a Markdown conversation export.")
        }
        let sessions = try await engine.transcripts.readSessionIndex()
        let messages = try await engine.transcripts.loadMessages(sessionId: request.session, cached: false)
        return try await Self.export(request, session: sessions.first { $0.id == request.session }, messages: messages)
    }

    @concurrent private static func export(_ request: ConversationExportRequest, session: ChatSession?,
        messages: [ChatMessage]) async throws -> FaceActReply {
        let folder = try BodyFaceResources.resolve(request.destination)
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        let result = try await ChatExport.export(session: session, sessionId: request.session, messages: messages, destinationDirectory: folder)
        let grant = ResourceGrant(id: UUID(), name: result.url.lastPathComponent,
            bookmark: try result.url.bookmarkData(), writable: false)
        return .artifact(.init(resource: grant, bytes: nil, mimeType: "text/markdown", name: result.url.lastPathComponent,
            warnings: result.unavailableImages))
    }

    @concurrent private static func resource(_ attachment: PersistedAttachment) async throws -> ResourceGrant {
        guard let path = attachment.path, !path.isEmpty else {
            throw BodyFaceServices.failure("attachment_path_missing", "The saved attachment has no file path.")
        }
        let file = URL(fileURLWithPath: path)
        let bookmark = try file.bookmarkData()
        let id: UUID
        if case let .present(device, inode, size, seconds, nanos, changed, changeNanos)? = SnapshotTailOpLog.fileStamp(file) {
            let identity = "\(device):\(inode):\(size):\(seconds):\(nanos):\(changed):\(changeNanos)"
            id = StableHash.sha256UUID(utf8: "nativeagent.attachment:\(identity):" + bookmark.base64EncodedString())
        } else {
            id = UUID()
        }
        return .init(id: id, name: attachment.name ?? file.lastPathComponent, bookmark: bookmark, writable: false)
    }
}

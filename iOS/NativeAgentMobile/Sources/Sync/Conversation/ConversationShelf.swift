import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `ConversationShelf.swift` | Every conversation as this phone holds it: the live end at once, a separate page at the reading place, a search over all the words and where the user stopped reading; a change is told to that conversation's readers alone, and words that only grow go straight to the page they are written on (`grew`) |

@MainActor
@Observable
final class ConversationShelf {
    static let shared = ConversationShelf()
    static let page = 80

    private(set) var conversations: [ChatSession] = []
    private(set) var sessions: [ChatSession] = []
    private(set) var navigation: ChatSessionNavigation?
    private(set) var isToldNoneExists = false
    @ObservationIgnored private var pieces: [String: [String: ConversationReader.Verified]] = [:]
    @ObservationIgnored private var kept: [String: ConversationRoom] = [:]
    @ObservationIgnored private var place: (session: String, page: ConversationReader.Place)?
    @ObservationIgnored private var looking: (session: String, page: ConversationReader.Place)?
    @ObservationIgnored private var history: ConversationRoom?
    @ObservationIgnored private var appeared: [String: Set<String>] = [:]
    @ObservationIgnored private var endings: [String: Set<String>] = [:]
    @ObservationIgnored private var reads: [String: String] = [:]
    @ObservationIgnored private var dirty: Set<String> = []
    @ObservationIgnored private var warming: [UUID: Set<String>] = [:]
    @ObservationIgnored private var owesIndex = false
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var held: PhoneHand.Hold?
    @ObservationIgnored private var near: ZoneStore?
    @ObservationIgnored private var reader: ConversationReader?
    @ObservationIgnored var grew: ((_ conversation: String, _ answer: UUID, _ words: String) -> Void)?

    var isBeforeFirstWords: Bool {
        PhoneHand.shared.standing == .here && isToldNoneExists
    }

    func hold(_ opening: ConversationDatabase.Opening?) {
        refreshing?.cancel()
        refreshing = nil
        dirty = []
        warming = [:]
        owesIndex = false
        place = nil
        looking = nil
        withMutation(keyPath: \.history) { history = nil }
        reads = [:]
        endings = [:]
        appeared = [:]
        held = opening?.hold
        near = opening?.near
        reader = opening?.reader
        for drawn in opening?.drawn ?? [] {
            guard let session = drawn.session else { continue }
            appeared[session, default: []].insert(drawn.message)
            if drawn.ended == true { endings[session, default: []].insert(drawn.message) }
        }
        for conversation in Array(kept.keys) { put(nil, as: conversation) }
        pieces = [:]
        if let (session, pages) = opening?.first {
            pieces[session] = pages.pieces
            put(pages.live, as: session)
        }
        adopt(opening?.index ?? .init())
    }

    private func adopt(_ index: ConversationReader.Index) {
        let open = index.sessions.filter { $0.archived != true }
        if conversations != open { conversations = open }
        if sessions != index.sessions { sessions = index.sessions }
        if navigation != index.navigation { navigation = index.navigation }
        if isToldNoneExists != index.saysNoneExists { isToldNoneExists = index.saysNoneExists }
    }

    private subscript(room conversation: String) -> ConversationRoom? { kept[conversation] }
    private subscript(running conversation: String) -> Set<String> { kept[conversation]?.openRuns ?? [] }

    private func put(_ next: ConversationRoom?, as conversation: String) {
        let isRunning = (next?.openRuns ?? []) != self[running: conversation]
        withMutation(keyPath: \.[room: conversation]) { kept[conversation] = next }
        if isRunning { withMutation(keyPath: \.[running: conversation]) {} }
    }

    func openRuns(_ conversation: String) -> Set<String> {
        access(keyPath: \.[running: conversation])
        return load(conversation).openRuns
    }

    func room(_ conversation: String) -> ConversationRoom {
        access(keyPath: \.[room: conversation])
        return load(conversation)
    }

    private func load(_ conversation: String) -> ConversationRoom {
        if let room = kept[conversation] { return room }
        let room: ConversationRoom
        if let held, let near {
            let pages = ConversationReader.pages(conversation, last: Self.page, around: nil, in: near, secret: held.secret)
            pieces[conversation] = pages.pieces
            room = pages.live
        } else { room = ConversationRoom() }
        kept[conversation] = room
        return room
    }

    func terminalAnswer(to id: UUID, in session: String) async throws -> ConversationReader.Exchange? {
        guard let reader else { throw BridgeError.containerUnavailable }
        let result = try await reader.terminalAnswer(to: id.uuidString, in: session, pageSize: Self.page)
        guard reader === self.reader else { throw CancellationError() }
        return result
    }

    func window(_ conversation: String) -> [ChatMessage] {
        let room = room(conversation)
        return room.messages + room.untaken
    }

    func loadedRoom(_ session: String) -> ConversationRoom? {
        access(keyPath: \.[room: session])
        return kept[session]
    }

    func warm(_ sessions: Set<String>, isCurrent: () -> Bool) async {
        guard let reader else { return }
        for session in sessions where kept[session] == nil {
            let request = UUID()
            defer { warming[request] = nil }
            var known: [String: ConversationReader.Verified] = [:]
            while kept[session] == nil {
                warming[request] = []
                let pages = await reader.pages(session, last: Self.page, around: nil, keeping: nil, known: known, question: nil)
                guard !Task.isCancelled, self.reader === reader, isCurrent() else { return }
                guard kept[session] == nil else { break }
                known = pages.pieces
                guard let changes = warming[request], !changes.contains(session), changes.isDisjoint(with: pages.live.askSessions) else { continue }
                pieces[session] = known
                put(pages.live, as: session)
            }
        }
    }

    func page(in session: String) -> ConversationRoom {
        access(keyPath: \.history)
        if let history, place?.session == session { return history }
        return room(session)
    }

    func latest() {
        guard let session = (looking ?? place)?.session else { return }
        looking = nil
        self.place = nil
        withMutation(keyPath: \.history) { history = nil }
        changed(in: session)
    }

    func stopLooking(for message: String, in session: String) {
        if looking?.session == session, looking?.page.name == ZoneName.message(message, in: session) {
            looking = nil
            changed(in: session)
        }
    }

    func extend(in session: String, earlier: Bool) async {
        guard session == ChatStore.shared.shownConversation else { return }
        let current = page(in: session)
        guard earlier ? current.hasOlder : current.hasNewer,
              let edge = earlier ? current.firstName : current.lastName else { return }
        looking = nil
        place = (session, .init(name: edge, before: Self.page, from: Self.page + (earlier ? 0 : 1)))
        changed(in: session)
        await refreshing?.value
    }

    func show(backTo message: String, in session: String) async throws -> Bool {
        guard let reader, session == ChatStore.shared.shownConversation else { throw CancellationError() }
        if page(in: session).messages.contains(where: { $0.id.uuidString == message }) { return true }
        if window(session).contains(where: { $0.id.uuidString == message }) {
            latest()
            return true
        }
        let target = ConversationReader.Place(name: ZoneName.message(message, in: session), before: Self.page / 2, from: Self.page / 2)
        looking = (session, target)
        changed(in: session)
        await refreshing?.value
        let current = looking ?? place
        guard self.reader === reader, current?.session == session, current?.page == target else { throw CancellationError() }
        if let error = room(session).readError ?? history?.readError { throw SyncError.persistence(error) }
        return page(in: session).messages.contains { $0.id.uuidString == message }
    }

    func search(_ words: String, before place: ZoneStore.SearchPlace?) async throws -> ShelfPage {
        guard let query = FindWords(words) else { return ShelfPage() }
        guard let reader else { throw SyncError.persistence("I couldn’t open the messages on this \(PhoneDevice.name).") }
        let page = try await reader.search(query, before: place, inbox: iCloudSyncEngine.shared.faces["inbox"]?.drawnFace)
        guard reader === self.reader else { throw CancellationError() }
        return page
    }

    func lastRead(in conversation: String) -> String? {
        if let read = reads[conversation] { return read }
        let read = try? near?.note("read." + conversation)
        reads[conversation] = read
        return read
    }

    func forgetRead(in session: String) async throws {
        guard let reader else { return }
        try await reader.forgetRead(in: session)
        reads[session] = nil
    }

    func readingPlace(in session: String, after read: TranscriptLastRead?, shared: ReplyReading?, whole: Bool) -> (through: TranscriptLastRead?, first: String?) {
        let room = page(in: session)
        guard room.readError == nil, whole else { return (read, nil) }
        let rows = room.records.prefix(room.readingLimit ?? room.records.count)
        let anchor = read.flatMap { mark in rows.first { $0.mobileMessageID.uuidString == mark.message } }
        guard read == nil || anchor != nil else { return (read, nil) }
        var reading = shared ?? ReplyReading()
        for id in endings[session] ?? [] { reading.replies[id] = .finished }
        let place = reading.place(in: rows, after: anchor?.id)
        let first = place.first.map(MobileTranscriptRow.key)
        if read == nil, room.hasOlder {
            let waiting = reading.replies.filter { $0.value != .finished }.keys
            if room.hasNewer || shared == nil || !Set(waiting).subtracting(rows.map(\.id)).isEmpty { return (nil, first) }
        }
        guard let id = place.through else { return (nil, first) }
        guard id != anchor?.id, let row = rows.first(where: { $0.id == id }) else { return (read, first) }
        return (TranscriptLastRead(message: row.mobileMessageID.uuidString, at: NativeTimestampFormat.parseISO8601FractionalFirst(row.createdAt)), first)
    }

    func hasAppeared(_ id: String, in session: String) -> Bool { appeared[session]?.contains(id) == true }

    func drew(_ replies: Set<String>, ended: Set<String>, in session: String, unsaved: @escaping @MainActor () -> Void) {
        guard !replies.isEmpty else { return }
        guard let reader else { return unsaved() }
        let fresh = replies.subtracting(appeared[session] ?? [])
        let finished = ended.subtracting(endings[session] ?? [])
        guard !fresh.isEmpty || !finished.isEmpty else { return }
        appeared[session, default: []].formUnion(fresh)
        endings[session, default: []].formUnion(finished)
        let read = lastRead(in: session).map(TranscriptLastRead.init(note:))
        let place = readingPlace(in: session, after: read, shared: PhoneHand.shared.now?.readings?[session], whole: PhoneHand.shared.isWhole)
        let note = place.through != read ? place.through?.note : nil
        if let note { reads[session] = note }
        let now = Date()
        Task {
            do { try await reader.drew(fresh.union(finished), ended: finished, in: session, bookmark: note, at: now) }
            catch {
                guard self.reader === reader else { return }
                appeared[session]?.subtract(fresh)
                endings[session]?.subtract(finished)
                unsaved()
                if reads[session] == note { reads[session] = nil }
                NSLog("[ConversationShelf] I couldn't save which replies appeared: %@", error.localizedDescription)
            }
        }
    }

    func marked(_ id: String, of message: String, in session: String) async -> ChatAttachmentSummary? {
        guard let reader, let file = await reader.marked(id, of: message, in: session), self.reader === reader else { return nil }
        return file
    }

    @discardableResult func bring(_ attachment: String, of message: String, in conversation: String, to place: URL, source: ConversationFile.Source = .current,
               progress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
        guard let held else { throw SyncError.persistence("I couldn’t open the conversation on this \(PhoneDevice.name).") }
        let file: ConversationFile?
        switch source {
        case .current: file = await reader?.file(attachment, of: message, in: conversation)
        case .captured(let captured): file = captured
        }
        guard let file else { throw ZoneFailure.gone }
        return try await ConversationFiles.bring(file, from: held, to: place, progress: progress)
    }

    func trips(last count: Int) async -> [ConversationTrip] { await reader?.trips(last: count) ?? [] }

    func take(_ news: ConversationHold.News) {
        if news.isEverywhere { return changedEverywhere() }
        guard news.hasIndex || !news.sessions.isEmpty else { return }
        if news.hasIndex { owesIndex = true }
        if !news.sessions.isEmpty {
            for request in warming.keys { warming[request]?.formUnion(news.sessions) }
            dirty.formUnion(news.sessions)
            if let place, let history, !history.askSessions.isDisjoint(with: news.sessions) { dirty.insert(place.session) }
            for (session, room) in kept where !room.askSessions.isDisjoint(with: news.sessions) { dirty.insert(session) }
        }
        refresh()
    }

    func changedEverywhere() {
        warming.removeAll()
        dirty.formUnion(kept.keys)
        owesIndex = true
        refresh()
    }

    func changed(in conversation: String) {
        for request in warming.keys { warming[request]?.insert(conversation) }
        dirty.insert(conversation)
        refresh()
    }

    private func refresh() {
        guard refreshing == nil, let reader else { return }
        refreshing = Task {
            defer { if self.reader === reader { refreshing = nil } }
            while self.reader === reader, !Task.isCancelled {
                if owesIndex {
                    owesIndex = false
                    let index = await reader.index()
                    guard self.reader === reader else { return }
                    adopt(index)
                    ChatStore.shared.scheduleQueuedSendDrain()
                }
                dirty.formIntersection(kept.keys)
                let chat = ChatStore.shared
                let shown = chat.transcriptSessionKey
                guard let session = dirty.contains(shown) ? shown : dirty.first else {
                    if owesIndex { continue }
                    return
                }
                dirty.remove(session)
                let location = looking ?? place
                let requested = location?.session == session ? location?.page : nil
                let question = session == shown ? chat.voiceLine?.question : nil
                let following: (id: String, reader: String)? = question.flatMap { $0.ended ? nil : ($0.id, $0.reader) }
                let pages = await reader.pages(session, last: Self.page, around: requested,
                                               keeping: looking == nil ? history : nil, known: pieces[session] ?? [:], question: following)
                guard self.reader === reader, let old = kept[session] else { return }
                pieces[session] = pages.pieces
                let current = looking ?? place
                var next = pages.live
                if let error = next.readError, next.firstName == nil {
                    next = old
                    next.readError = error
                }
                if let requested, current?.session == session, current?.page == requested {
                    if let error = pages.reading?.readError {
                        next.readError = error
                    } else if let anchor = pages.anchor, let page = pages.reading,
                              looking == nil || page.messages.contains(where: { ZoneName.message($0.id.uuidString, in: session) == requested.name }) {
                        place = (session, anchor)
                        looking = nil
                        if let history, page.growth(since: history) != nil {
                            self.history = page
                        } else if history != page {
                            withMutation(keyPath: \.history) { history = page }
                        }
                    } else if looking == nil, next.readError == nil, PhoneHand.shared.isWhole {
                        latest()
                    }
                }
                let spoken = following?.id == chat.voiceLine?.question?.id ? pages.spoken : nil
                if old != next {
                    if let growth = next.growth(since: old) {
                        kept[session] = next
                        grew?(session, growth.id, growth.text)
                    } else {
                        put(next, as: session)
                    }
                } else if spoken == nil {
                    continue
                }
                chat.roomChanged(session, from: old, to: next, spoken: spoken)
            }
        }
    }
}

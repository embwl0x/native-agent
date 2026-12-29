import SenseCore
import Foundation
import Observation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import MindCore
import MacNerves
import Darwin
// Blueprint: | `TranscriptsFacade.swift` | Share live row merging between the display and independent Chat reads, with how far back each shown conversation has been asked for, so a later read of it reaches as far; the newest things the agent said to the user in any of them, each once it is whole, told with the list; a session list read asks the body to let go of conversations past their time, one asking at a time |

@MainActor
@Observable
private final class ChatTranscriptSlot {
    @ObservationIgnored var messages: [ChatMessage] = []
    @ObservationIgnored var saved: [ChatMessage] = []
    @ObservationIgnored var places: [UInt64: Int] = [:]
    @ObservationIgnored var savedIsComplete = false
    @ObservationIgnored var gap: TranscriptGap?
    @ObservationIgnored var reach = TranscriptExtent(rows: TranscriptsFacade.pageRows)
    @ObservationIgnored var live: [LiveRow] = []
    @ObservationIgnored lazy var cardReads = LatestRead()
    var structureVersion: UInt64 = 0
    var readStatus: TranscriptReadout.ReadStatus = .loading
}
struct LiveRow {
    var message: ChatMessage
    var leads = true
    var replaces: Set<String> = []
    var seen: Set<String> = []
}
@MainActor
@Observable
public final class TranscriptsFacade {
    public nonisolated static let pageRows = 64
    private nonisolated let turns: TurnsFacade
    public nonisolated var dataRoot: URL { turns.dataRoot }
    public var openingLines: ChatShellOpeningLine { ChatShellOpeningLine.forRoot(dataRoot) }
    public nonisolated let presentation: PresentationFaces
    public internal(set) var savedBotReplies: [(BotsShelfRecord, ShelfEntry)] = []
    public internal(set) var savedMemories: [MindCore.MemoryRecord] = []
    public internal(set) var savedSearchError: String?
    @ObservationIgnored let savedSearchRead = LatestRead()
    @ObservationIgnored public lazy var sessionTransactions = MacChatSessionTransactions()

    @ObservationIgnored private var sessionSnapshot: [NativeAgentShared.ChatSession] = []
    @ObservationIgnored public private(set) var sessionIndexError: String?
    @ObservationIgnored public private(set) var hasLoadedSessionIndex = false
    @ObservationIgnored var sessionIndexDidPublish: (() -> Void)?
    @ObservationIgnored var lettingGo: (() async -> Void)?
    @ObservationIgnored private var lettingGoNow = false
    func letGoOfPast() {
        guard !lettingGoNow, let lettingGo else { return }
        lettingGoNow = true
        Task {
            await lettingGo()
            lettingGoNow = false
        }
    }
    @ObservationIgnored private var sessionFacePublication: Task<Void, Never>?
    @ObservationIgnored private var pendingSessionFaceInput: SessionFaceProjection.Input?
    @ObservationIgnored private var sessionUnreadObservation: Task<Void, Never>?
    @ObservationIgnored private var unknownConversations: Set<String> = []
    @ObservationIgnored private var replyReadings: [String: ReplyReading] = [:]
    @ObservationIgnored private var arrivals: [SessionNavigationFace.Arrival] = []
    private nonisolated let sessionFaces: SessionFaceProjection
    public struct SessionIndexDidChange: NotificationCenter.MainActorMessage {
        public typealias Subject = NSURL
        public let root: URL
    }
    public var sessions: [NativeAgentShared.ChatSession] {
        get { sessionSnapshot }
        set { sessionTransactions.indexRead.write { publishSessionIndex(newValue, isRead: false) } }
    }
    public func publishSessionIndexRead(_ sessions: [NativeAgentShared.ChatSession]) {
        publishSessionIndex(sessions, isRead: true)
    }
    private func publishSessionIndex(_ sessions: [NativeAgentShared.ChatSession], isRead: Bool) {
        let changed = sessionSnapshot != sessions || (isRead && (!hasLoadedSessionIndex || sessionIndexError != nil))
        if sessionSnapshot != sessions { sessionSnapshot = sessions }
        if isRead {
            if sessionIndexError != nil { sessionIndexError = nil }
            if !hasLoadedSessionIndex { hasLoadedSessionIndex = true }
        }
        publishSessionFaces()
        if changed {
            sessionIndexDidPublish?()
            NotificationCenter.default.post(SessionIndexDidChange(root: dataRoot), subject: dataRoot as NSURL)
        }
    }
    public func publishSessionIndexFailure(_ error: Error) {
        let problem = UserFacingError.cause(error, action: "refresh the conversation list")
        guard sessionIndexError != problem else { return }
        sessionIndexError = problem
        publishSessionFaces()
        NotificationCenter.default.post(SessionIndexDidChange(root: dataRoot), subject: dataRoot as NSURL)
    }
    @discardableResult
    public func refreshSessionIndex() async -> Bool {
        do { _ = try await readSessionIndex(); return true }
        catch { return false }
    }

    public func readSessionIndex(identitiesOnly: Bool = false) async throws -> [NativeAgentShared.ChatSession] {
        let result = await sessionTransactions.indexRead.read({
            do {
                let rows = if identitiesOnly { try await sessionIdentities() }
                    else { try await list() }
                return Result<[NativeAgentShared.ChatSession], Error>.success(rows)
            } catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let rows): publishSessionIndexRead(rows)
            case .failure(let error):
                publishSessionIndexFailure(error)
            }
        })
        return try result.get()
    }
    @ObservationIgnored public private(set) var pinnedSessionIDs: [String] = []
    @ObservationIgnored private var hasReadPins = false
    public private(set) var conversationAnchor: ConversationAnchorPin?
    @ObservationIgnored public private(set) var navigationError: String?
    @ObservationIgnored private let navigationRead = LatestRead()
    public func navigation(for sessions: [NativeAgentShared.ChatSession]) -> ChatSessionNavigation {
        let byID = Dictionary(sessions.filter { $0.archived != true }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = ConversationAnchor.merged(into: pinnedSessionIDs, anchorSessionId: conversationAnchor?.sessionId)
            .compactMap { id -> ChatSessionNavigation.Row? in
                byID[id].map { .init(session: $0, isPinned: pinnedSessionIDs.contains(id), isAnchor: id == conversationAnchor?.sessionId) }
            }
        return .init(rows: rows, pinnedSessionIDs: pinnedSessionIDs, anchor: conversationAnchor)
    }
    public func refreshNavigationIdentity() async {
        let root = dataRoot
        _ = await navigationRead.read({
            await Task.detached(priority: .userInitiated) {
                let pins = Result { try ChatSessionRetention.load(dataRoot: root) }
                let anchor = Result { try ConversationAnchor.checkedCurrent(dataRoot: root) }
                return (pins, anchor)
            }.value
        }, publish: { pins, anchor in
            var issues: [String] = []
            switch pins {
            case .success(let ids):
                if pinnedSessionIDs != ids { pinnedSessionIDs = ids }
                hasReadPins = true
            case .failure(let error): issues.append(UserFacingError.cause(error, action: "read pinned conversations"))
            }
            switch anchor {
            case .success(let pin): if conversationAnchor != pin { conversationAnchor = pin }
            case .failure(let error): issues.append(UserFacingError.cause(error, action: "read the current conversation"))
            }
            navigationError = issues.isEmpty ? nil : issues.joined(separator: "\n")
            publishSessionFaces()
        })
    }
    public func pinSession(_ sessionID: String) async throws -> Bool {
        let root = dataRoot
        let changed = try await VolumeIO.run { try ChatSessionRetention.pin(sessionID, dataRoot: root) }
        try publishLocalPins()
        return changed
    }
    private func publishLocalPins() throws {
        let pins = try ChatSessionRetention.load(dataRoot: dataRoot)
        navigationRead.write { pinnedSessionIDs = pins; hasReadPins = true; navigationError = nil }
        publishSessionFaces()
    }
    public func closePinnedTab(_ sessionID: String) async throws -> ChatSessionRetention.CloseResult {
        let root = dataRoot
        let result = try await VolumeIO.run { try ChatSessionRetention.closePinnedTab(sessionID: sessionID, dataRoot: root) }
        if case .closed = result {
            StandingTranscripts.letGo(sessionID, dataRoot: root)
            try publishLocalPins()
        } else { publishSessionFaces() }
        return result
    }
    @ObservationIgnored private var storage: [String: ChatTranscriptSlot] = [:]
    @ObservationIgnored private var loadedSessions: Set<String> = []
    public private(set) var structureVersion: UInt64 = 0
    public var loadedSessionIDs: Set<String> {
        _ = structureVersion
        return loadedSessions
    }
    @ObservationIgnored private var streamingTailBoxes: [String: ChatStreamingTailBox] = [:]
    @ObservationIgnored private var streamingTailBoxOrder: [String] = []

    nonisolated let interactionCoordinator: InlineInteractionCoordinator

    public nonisolated init(turns: TurnsFacade, feed: FaceFeedSource, interactions: InlineInteractionCoordinator, tools: ToolsFacade) {
        self.interactionCoordinator = interactions
        self.turns = turns
        self.presentation = PresentationFaces(tools: tools, feed: feed)
        self.sessionFaces = SessionFaceProjection(source: feed, dataRoot: turns.dataRoot)
    }

    public nonisolated func observeSessionSearch(_ query: String, viewID: UUID) async {
        await sessionFaces.observeSearch(query, viewID: viewID)
    }

    func bindSessionFaces() {
        guard sessionUnreadObservation == nil else { return }
        let forPerson = ForPerson.at(dataRoot)
        let opened = Date()
        sessionUnreadObservation = Task { [weak self] in
            let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let matters = await forPerson.changes()
            let changes = Task { for await _ in matters { signal.yield(()) } }
            let center = NotificationCenter.default
            let sights = center.addObserver(for: InFront.DidChange.self) { _ in signal.yield(()) }
            defer {
                changes.cancel()
                center.removeObserver(sights)
            }
            for await _ in signals {
                do {
                    let news = try await forPerson.news().filter { !InFront.shared.shows($0) }
                    let matters = try await forPerson.matters()
                    var said: [SessionNavigationFace.Arrival] = []
                    let readings = Self.readings(matters, arriving: { if $0.at >= opened { said.append($0) } })
                    guard let self else { return }
                    replyReadings = readings
                    arrivals = said
                    unknownConversations = Set(news.compactMap(ForPerson.conversation))
                    for (session, reading) in readings where reading.replies.values.contains(.waiting) {
                        unknownConversations.insert(session)
                    }
                    publishSessionFaces()
                } catch { nativeLog("[known] the conversations with something new could not be read: %@", error.localizedDescription) }
            }
        }
    }

    public nonisolated static func postRun(_ matter: Experience) -> String? {
        guard matter.face?.from == "chat.post", matter.id.hasPrefix(AttentionRouter.chatPost) else { return nil }
        return String(matter.id.dropFirst(AttentionRouter.chatPost.count))
    }

    nonisolated static func readings(_ matters: [Experience], naming: (String) -> String = { $0 },
                                     arriving: (SessionNavigationFace.Arrival) -> Void = { _ in }) -> [String: ReplyReading] {
        var result: [String: ReplyReading] = [:]
        for matter in matters {
            guard let arrival = arrival(matter) else { continue }
            arriving(arrival)
            let state: ReplyReading.State
            switch matter.known?.reach {
            case .end: state = .finished
            case .entered: state = .entered
            case .line: state = .waiting
            case nil:
                if ForPerson.isUnknown(matter) { state = .waiting }
                else if matter.known?.by == .opened { state = .entered }
                else { continue }
            }
            let message = naming(arrival.message)
            if let prior = result[arrival.session]?.replies[message], prior.rawValue >= state.rawValue { continue }
            result[arrival.session, default: ReplyReading()].replies[message] = state
        }
        return result
    }

    private nonisolated static func arrival(_ matter: Experience) -> SessionNavigationFace.Arrival? {
        guard let from = matter.face?.from, AttentionRouter.written.contains(from),
              let at = NativeTimestampFormat.parseISO8601FractionalFirst(matter.at),
              let ref = matter.evidence.first(where: { $0.source.hasPrefix(Matter.conversations) }), !ref.id.isEmpty else { return nil }
        let session = String(ref.source.dropFirst(Matter.conversations.count))
        guard NativeAgentChatSessionID.normalizedPathComponent(session) == session else { return nil }
        return .init(message: ref.id, session: session, answers: from == AttentionRouter.answer, at: at)
    }

    deinit { sessionUnreadObservation?.cancel() }

    func publishSessionFaces() {
        pendingSessionFaceInput = SessionFaceProjection.Input(
            sessions: sessions, openings: openingLines.reading, pins: pinnedSessionIDs, pinsKnown: hasReadPins,
            anchor: conversationAnchor?.sessionId,
            unread: unknownConversations, arrivals: arrivals, readings: replyReadings,
            streaming: turns.runtime.streamingSessions.filter { turns.runtime.lifecycleBySession[$0]?.replyTextSettled != true },
            active: turns.runtime.activeTurnIDsBySession,
            loaded: hasLoadedSessionIndex, indexIssue: sessionIndexError, navigationIssue: navigationError
        )
        guard sessionFacePublication == nil else { return }
        let projection = sessionFaces
        sessionFacePublication = Task.detached { [weak self] in
            while let input = await self?.takeSessionFaceInput() { await projection.post(input) }
        }
    }

    private func takeSessionFaceInput() -> SessionFaceProjection.Input? {
        defer { pendingSessionFaceInput = nil }
        if pendingSessionFaceInput == nil { sessionFacePublication = nil }
        return pendingSessionFaceInput
    }

    public func deliverSessionFaces() async {
        publishSessionFaces()
        await sessionFacePublication?.value
    }

    public nonisolated func paletteSessions() async throws -> [NativeAgentShared.ChatSession] {
        try await sessionIdentities()
    }

    public func displayedTranscript(for sessionId: String) -> TranscriptReadout {
        let slot = slot(for: sessionId)
        _ = slot.structureVersion
        var result = TranscriptReadout(messages: slot.messages)
        result.isComplete = slot.savedIsComplete
        result.gap = slot.gap
        result.readStatus = slot.readStatus
        return result
    }
    public func hasCachedTranscript(for sessionID: String) -> Bool {
        _ = slot(for: sessionID).structureVersion
        return loadedSessions.contains(sessionID)
    }
    public func structureVersion(for sessionId: String) -> UInt64 {
        slot(for: sessionId).structureVersion
    }
    public func forgetReach(of sessionID: String) {
        guard let slot = storage[sessionID] else { return }
        slot.reach = TranscriptExtent(rows: Self.pageRows)
        guard slot.live.isEmpty, slot.saved.count > Self.pageRows else { return }
        slot.saved = Array(slot.saved.suffix(Self.pageRows))
        slot.places = [:]
        slot.savedIsComplete = false
        if let gap = slot.gap, !slot.saved.contains(where: { $0.id == gap.after }) { slot.gap = nil }
        reproject(sessionID, extentChanged: true)
    }
    public func transcriptReadStatus(for sessionID: String) -> TranscriptReadout.ReadStatus {
        slot(for: sessionID).readStatus
    }
    public func refreshCards(in sessionID: String) async {
        do { _ = try await refreshDisplayedMessages(sessionId: sessionID) }
        catch { ModuleLog.app("[transcript-read] cards unavailable session=%@: %@", sessionID, error.localizedDescription) }
    }
    @concurrent public nonisolated func watchChanges(sessionID: String, refresh: @escaping @MainActor @Sendable () async -> Void) async {
        guard let session = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else { return }
        let changes = FileChangeEvents(paths: [DataRootPaths.liveTranscript(session, in: dataRoot)], emitInitial: false)
        let reload = StoreReloadDebouncer(delay: .milliseconds(100)) { await refresh() }
        await changes.waitUntilArmed()
        if !Task.isCancelled { await refresh() }
        await reload.setVisible(!Task.isCancelled)
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in changes.stream {
                    guard !Task.isCancelled else { return }
                    await reload.signal()
                }
            }
            group.addTask {
                let notifications = NotificationCenter.default.messages(for: ChatTranscriptDidChange.self, bufferSize: .max)
                for await change in notifications {
                    guard !Task.isCancelled else { return }
                    if change.sessionID == session { await reload.signal() }
                }
            }
        }
        await reload.cancel()
        changes.cancel()
    }
    private func slot(for sessionId: String) -> ChatTranscriptSlot {
        if let slot = storage[sessionId] { return slot }
        let slot = ChatTranscriptSlot()
        storage[sessionId] = slot
        return slot
    }
    public func setMessages(_ messages: [ChatMessage], for sessionId: String) {
        let current = slot(for: sessionId)
        current.cardReads.write {
            current.saved = messages
            current.places = [:]
            current.savedIsComplete = true
            current.gap = nil
            current.readStatus = .current
        }
        reproject(sessionId)
    }
    private func reproject(_ sessionId: String, extentChanged: Bool = false) {
        let slot = slot(for: sessionId)
        let rows = Self.projectedRows(slot.saved, live: &slot.live)
        if extentChanged || rows != slot.messages || !loadedSessions.contains(sessionId) {
            publishMessages(rows, for: sessionId)
        } else {
            slot.messages = rows
        }
    }

    func liveRows(for sessionId: String) -> [LiveRow] { storage[sessionId]?.live ?? [] }

    nonisolated static func projectedRows(_ saved: [ChatMessage], live: inout [LiveRow]) -> [ChatMessage] {
        guard !live.isEmpty else { return saved }
        let savedIDs = Set(saved.map(\.id))
        live.removeAll { row in
            guard !row.leads else { return false }
            if savedIDs.contains(row.message.id) { return true }
            return saved.contains { $0.role == "assistant" && !$0.macChatPartial && !$0.macChatCancelled && !row.seen.contains($0.id) }
        }
        guard !live.isEmpty else { return saved }
        let leading = Dictionary(live.filter(\.leads).map { ($0.message.id, $0.message) }, uniquingKeysWith: { first, _ in first })
        let replaced = live.filter(\.leads).reduce(into: Set<String>()) { $0.formUnion($1.replaces) }
        var rows: [ChatMessage] = saved.compactMap { row in
            guard !replaced.contains(row.id) else { return nil }
            guard var over = leading[row.id] else { return row }
            over.inlineCards = row.inlineCards
            over.runId = row.runId ?? over.runId
            if over.metadata?.awaitingConsumption != row.metadata?.awaitingConsumption || over.metadata?.receivingRun != row.metadata?.receivingRun {
                var metadata = over.metadata ?? ChatMessageMetadata()
                metadata.awaitingConsumption = row.metadata?.awaitingConsumption
                metadata.receivingRun = row.metadata?.receivingRun
                over.metadata = metadata
            }
            return over
        }
        rows += live.map(\.message).filter { !savedIDs.contains($0.id) }
        return rows
    }
    public func settleLive(_ sessionId: String, only messageId: String? = nil) {
        let slot = slot(for: sessionId)
        for index in slot.live.indices where messageId == nil || slot.live[index].message.id == messageId { slot.live[index].leads = false }
        reproject(sessionId)
    }
    public func appendLive(_ message: ChatMessage, to sessionId: String, replacing: Set<String>) {
        let slot = slot(for: sessionId)
        slot.live.append(LiveRow(message: message, replaces: replacing, seen: Set(slot.saved.map(\.id))))
        reproject(sessionId)
    }
    private func publishMessages(_ messages: [ChatMessage], for sessionId: String) {
        let slot = slot(for: sessionId)
        slot.messages = messages
        loadedSessions.insert(sessionId)
        slot.structureVersion &+= 1
        structureVersion &+= 1
    }
    @discardableResult
    public func removeMessages(for sessionId: String) -> [ChatMessage]? {
        guard loadedSessions.remove(sessionId) != nil else { return nil }
        let slot = slot(for: sessionId)
        let messages = slot.messages
        slot.saved = []; slot.places = [:]; slot.live = []
        slot.savedIsComplete = false
        slot.gap = nil
        publishMessages([], for: sessionId)
        loadedSessions.remove(sessionId)
        return messages
    }
    internal func publishClearedTranscript(_ sessionId: String) {
        let current = slot(for: sessionId)
        current.cardReads.write {
            current.readStatus = .current
            current.savedIsComplete = true
            current.gap = nil
            current.saved = []; current.places = [:]; current.live = []
            publishMessages([], for: sessionId)
        }
    }
    public func streamingTailBox(forMessage messageId: String) -> ChatStreamingTailBox {
        if let existing = streamingTailBoxes[messageId] {
            pruneStreamingTailBoxes()
            return existing
        }
        let box = ChatStreamingTailBox()
        streamingTailBoxes[messageId] = box
        streamingTailBoxOrder.append(messageId)
        pruneStreamingTailBoxes()
        return box
    }
    private func pruneStreamingTailBoxes() {
        guard streamingTailBoxes.count > 8 else { return }
        let active = turns.activeStreamingBubbleIDs
        streamingTailBoxOrder.removeAll { id in
            guard streamingTailBoxes.count > 8, !active.contains(id),
                  isKnownUniquelyReferenced(&streamingTailBoxes[id]) else { return false }
            streamingTailBoxes.removeValue(forKey: id)
            return true
        }
    }
    public func setTailMessageContent(_ content: String, id messageId: String, in sessionId: String) -> Bool {
        let streaming = turns.streamingBubbleID(for: sessionId) == messageId
        guard let slot = storage[sessionId], let row = slot.messages.lastIndex(where: { $0.id == messageId }),
              streaming || row == slot.messages.indices.last
        else { return false }
        if !streaming && slot.messages[row].content == content { return true }
        slot.messages[row].content = content
        if let live = slot.live.firstIndex(where: { $0.message.id == messageId }) { slot.live[live].message.content = content }
        streamingTailBox(forMessage: messageId).content = content
        if !streaming { publishMessages(slot.messages, for: sessionId) }
        return true
    }
    public func appendMessage(_ message: ChatMessage, to sessionId: String, leads: Bool = true) {
        let slot = slot(for: sessionId)
        slot.live.append(LiveRow(message: message, leads: leads, seen: Set(slot.saved.map(\.id))))
        reproject(sessionId)
    }
    @discardableResult
    public func refreshMessages(sessionId: String, cached: Bool = true) async throws -> Bool {
        try await refreshDisplayedMessages(sessionId: sessionId, cached: cached)
    }
    @discardableResult
    public func refreshDisplayedMessages(sessionId: String, cached: Bool = true, reaching: TranscriptReach? = nil) async throws -> Bool {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return false }
        let slot = slot(for: safeSessionId)
        switch reaching {
        case .latest(let rows): slot.reach.rows = max(slot.reach.rows, rows)
        case .through(let message, let before):
            if !slot.live.contains(where: { $0.message.id == message }) || slot.saved.contains(where: { $0.id == message }) {
                slot.reach.anchors[message] = before
            }
        case nil: break
        }
        defer {
            if case .through(let message, let before) = reaching {
                slot.reach.anchors[message] = nil
                if let place = slot.messages.lastIndex(where: { $0.id == message }) {
                    slot.reach.rows = max(slot.reach.rows, slot.messages.count - max(0, place - before))
                }
            }
        }
        return try await readPublishedTranscript(safeSessionId: safeSessionId, cached: cached, opening: true).applied
    }
    public func removeMessage(id messageId: String, from sessionId: String) {
        let slot = slot(for: sessionId)
        guard slot.live.contains(where: { $0.message.id == messageId }) else { return }
        slot.live.removeAll { $0.message.id == messageId }
        reproject(sessionId)
    }
    public func updateMessageContent(id messageId: String, in sessionId: String, content: String) {
        if setTailMessageContent(content, id: messageId, in: sessionId) { return }
        let slot = slot(for: sessionId)
        guard let index = slot.live.firstIndex(where: { $0.message.id == messageId }) else { return }
        slot.live[index].message.content = content
        reproject(sessionId)
    }
    func messagesForTurn(sessionId: String, cached: Bool = false) async throws -> [ChatMessage] {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return [] }
        return try await readPublishedTranscript(safeSessionId: safeSessionId, cached: cached).projection.messages
    }
    private func readPublishedTranscript(safeSessionId: String, cached: Bool, opening: Bool = false)
        async throws -> (projection: TranscriptReadout, applied: Bool) {
        let current = slot(for: safeSessionId)
        let extent = opening ? current.reach : nil
        var applied = false
        let outcome: Result<TranscriptReadout, Error> = await current.cardReads.read {
            do {
                let previous = ShownRows(messages: current.saved, places: current.places)
                return .success(try await readTranscriptProjection(safeSessionId: safeSessionId, cached: cached, extent: extent, previous: previous))
            }
            catch { return .failure(error) }
        } publish: { read in
            switch read {
            case .success(let projection):
                applied = true
                let extentChanged = current.savedIsComplete != projection.isComplete || current.gap != projection.gap
                current.readStatus = .current
                current.saved = projection.messages
                current.places = projection.places
                current.savedIsComplete = projection.isComplete
                current.gap = projection.gap
                reproject(safeSessionId, extentChanged: extentChanged)
            case .failure(let error):
                current.readStatus = .unavailable(error.localizedDescription)
            }
        }
        return (try outcome.get(), applied)
    }
}
extension TranscriptsFacade: MacChatSessionStore {}

extension TranscriptsFacade: QuietChatTranscriptPort {}

@MainActor
extension TranscriptsFacade {
    public func setWorkingCommentary(_ characters: Int, id messageId: String, in sessionId: String) {
        let slot = slot(for: sessionId)
        guard let index = slot.live.lastIndex(where: { $0.message.id == messageId }),
              slot.live[index].message.metadata?.workingCommentaryChars != characters
        else { return }
        var metadata = slot.live[index].message.metadata ?? ChatMessageMetadata()
        metadata.workingCommentaryChars = characters
        slot.live[index].message.metadata = metadata
        reproject(sessionId)
    }

    func show(_ things: [MultimodalAttachment], id messageId: String, in sessionId: String) {
        let slot = slot(for: sessionId)
        guard let index = slot.live.lastIndex(where: { $0.message.id == messageId }) else { return }
        var metadata = slot.live[index].message.metadata ?? ChatMessageMetadata()
        metadata.attachments = things.map { PersistedAttachment($0) }
        slot.live[index].message.metadata = metadata
        reproject(sessionId)
    }

    func removeEmptyLive(id messageId: String, from sessionId: String) {
        guard let row = slot(for: sessionId).live.last(where: { $0.message.id == messageId })?.message,
              row.metadata?.attachments?.isEmpty != false, !row.content.contains(where: { !$0.isWhitespace }) else { return }
        removeMessage(id: messageId, from: sessionId)
    }
}

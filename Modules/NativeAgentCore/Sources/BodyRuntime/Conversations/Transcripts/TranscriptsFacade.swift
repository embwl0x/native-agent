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
// Blueprint: | `TranscriptsFacade.swift` | Share live row merging between the display and independent Chat reads while keeping reader extents and publication in the window |

@MainActor
@Observable
private final class ChatTranscriptSlot {
    static let minimumOpeningRows = 64
    @ObservationIgnored var messages: [ChatMessage] = []
    @ObservationIgnored var saved: [ChatMessage] = []
    @ObservationIgnored var savedIsComplete = false
    @ObservationIgnored var readers: [UUID: TranscriptExtent] = [:]
    @ObservationIgnored var live: [LiveRow] = []
    @ObservationIgnored lazy var cardReads = LatestRead()
    var groups = MessageGrouper.GroupedTranscript(base: [])
    @ObservationIgnored var preparation: Task<Void, Never>?
    @ObservationIgnored let groupReads = LatestRead()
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
    private nonisolated let turns: TurnsFacade
    public nonisolated var dataRoot: URL { turns.dataRoot }
    public var openingLines: ChatShellOpeningLine { ChatShellOpeningLine.forRoot(dataRoot) }
    public nonisolated let presentation: PresentationFaces
    public nonisolated let press: TranscriptPress<ChatMessage>
    public nonisolated let messageIndex = CommandPaletteMessageIndex()
    public internal(set) var savedBotReplies: [(BotsShelfRecord, ShelfEntry)] = []
    public internal(set) var savedMemories: [MindCore.MemoryRecord] = []
    public internal(set) var savedSearchError: String?
    @ObservationIgnored let savedSearchRead = LatestRead()
    public private(set) var firstConversationReceiptTitle: String?

    public func readFirstConversationReceiptTitle() async -> String? {
        if let cached = firstConversationReceiptTitle { return cached }
        let root = dataRoot
        let title = await Task.detached(priority: .userInitiated) {
            FirstConversationPersonaProgression.recordedWriteTitle(dataRoot: root)
        }.value
        if let title { firstConversationReceiptTitle = title }
        return title
    }
    public var firstConversationPersonName: String {
        get throws { try NativeCognitionRuntime.resolveUserName(dataRoot: dataRoot) }
    }
    @ObservationIgnored public lazy var sessionTransactions = MacChatSessionTransactions()

    @ObservationIgnored private var sessionSnapshot: [NativeAgentShared.ChatSession] = []
    @ObservationIgnored public private(set) var sessionIndexError: String?
    @ObservationIgnored public private(set) var hasLoadedSessionIndex = false
    @ObservationIgnored var sessionIndexDidPublish: (() -> Void)?
    @ObservationIgnored private var sessionFacePublication: Task<Void, Never>?
    @ObservationIgnored private var pendingSessionFaceInput: SessionFaceProjection.Input?
    @ObservationIgnored private var sessionUnreadObservation: Task<Void, Never>?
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
                let rows = if identitiesOnly { try await sessionIdentities(enforcingRetention: false) }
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
    public func pinSession(_ sessionID: String) async throws -> (changed: Bool, shared: Bool) {
        let root = dataRoot
        return try await DurableFiles.withFileLock(ChatSessionRetention.macPinnedSessionIdsPath(dataRoot: root)) {
            let pin = try await VolumeIO.run { try ChatSessionRetention.pin(sessionID, dataRoot: root) }
            await self.publishLocalPins(pin.ids)
            guard pin.publicationOwed else { return (pin.changed, true) }
            do {
                let encoded = String(decoding: try JSONEncoder().encode(pin.ids), as: UTF8.self)
                guard await self.publishPins(encoded, includeTranscripts: true) else { return (pin.changed, false) }
                let settled = try await settle {
                    try await VolumeIO.run { try ChatSessionRetention.settlePinPublication(pin.ids, dataRoot: root) }
                }
                return (pin.changed, settled)
            } catch {
                await self.publishPinFailure(error)
                return (pin.changed, false)
            }
        }
    }
    private func publishLocalPins(_ pins: [String]) {
        navigationRead.write { pinnedSessionIDs = pins; hasReadPins = true; navigationError = nil }
        publishSessionFaces()
    }
    public func closePinnedTab(_ sessionID: String) async throws -> ChatSessionRetention.CloseResult {
        let root = dataRoot
        return try await DurableFiles.withFileLock(ChatSessionRetention.macPinnedSessionIdsPath(dataRoot: root)) {
            let result = try await VolumeIO.run { try ChatSessionRetention.closePinnedTab(sessionID: sessionID, dataRoot: root) }
            if case .closed(let encoded) = result { await self.publishLocalPins(try ChatSessionRetention.decode(encoded)) }
            else { await self.publishSessionFaces() }
            return result
        }
    }
    public func publishPins(_ encoded: String, includeTranscripts: Bool) async -> Bool {
        let root = dataRoot
        do {
            guard try await VolumeIO.run({ try ChatSessionRetention.request(encodedPinnedIDs: encoded, dataRoot: root) }) else { return false }
            return NativeAgentEngine.forRoot(root).deviceSync?.engine.requestChatSnapshotPublication(includeTranscripts: includeTranscripts) == true
        } catch {
            publishPinFailure(error)
            return false
        }
    }
    private func publishPinFailure(_ error: Error) {
        navigationError = UserFacingError.cause(error, action: "share pinned conversations")
        publishSessionFaces()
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

    public nonisolated let cache = ChatTranscriptCache.shared

    nonisolated let interactionCoordinator: InlineInteractionCoordinator

    public nonisolated init(turns: TurnsFacade, feed: FaceFeedSource, interactions: InlineInteractionCoordinator, tools: ToolsFacade) {
        self.interactionCoordinator = interactions
        self.turns = turns
        self.presentation = PresentationFaces(tools: tools, feed: feed)
        self.press = TranscriptPress(feed: feed)
        self.sessionFaces = SessionFaceProjection(source: feed, dataRoot: turns.dataRoot)
    }

    public nonisolated func observeSessionSearch(_ query: String, viewID: UUID) async {
        await sessionFaces.observeSearch(query, viewID: viewID)
    }

    func bindSessionFaces() {
        guard sessionUnreadObservation == nil else { return }
        sessionUnreadObservation = Task { @MainActor [weak self] in
            let changes = NotificationCenter.default.invalidations(for: MacChatUnreadSessions.DidChange.self)
            self?.publishSessionFaces()
            for await _ in changes {
                guard let self else { return }
                self.publishSessionFaces()
            }
        }
    }

    deinit { sessionUnreadObservation?.cancel() }

    func publishSessionFaces() {
        pendingSessionFaceInput = SessionFaceProjection.Input(
            sessions: sessions, openings: openingLines.reading, pins: pinnedSessionIDs, pinsKnown: hasReadPins,
            anchor: conversationAnchor?.sessionId,
            unread: MacChatUnreadSessions.shared.ids,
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

    public func refreshPaletteMessageIndexFailures() async throws -> [String: String] {
        let sessions = try await readSessionIndex().filter { $0.archived != true }
            .map { (id: $0.id, stamp: CommandPaletteMessageIndex.stamp($0) + "|\(structureVersion(for: $0.id))") }
        return await messageIndex.refreshWithFailures(sessions, transcripts: self)
    }

    public func displayedTranscript(for sessionId: String) -> TranscriptReadout {
        let slot = slot(for: sessionId)
        _ = slot.structureVersion
        var result = TranscriptReadout(messages: slot.messages)
        result.isComplete = slot.savedIsComplete
        result.readStatus = slot.readStatus
        return result
    }
    public func completeDisplayedMessages(for sessionId: String) throws -> [ChatMessage] {
        let reading = displayedTranscript(for: sessionId)
        guard reading.isComplete, reading.readStatus == .current else {
            let cause: String
            if case .unavailable(let detail) = reading.readStatus { cause = detail }
            else { cause = "The complete conversation has not been published. Read it before using its history." }
            throw NSError(domain: "NativeAgent.ChatHistory", code: 409, userInfo: [
                NSLocalizedDescriptionKey: cause
            ])
        }
        return reading.messages
    }
    public func hasCachedTranscript(for sessionID: String) -> Bool {
        _ = slot(for: sessionID).structureVersion
        return loadedSessions.contains(sessionID)
    }
    public func structureVersion(for sessionId: String) -> UInt64 {
        slot(for: sessionId).structureVersion
    }
    public func prepareGroups(for sessionId: String) async {
        let slot = slot(for: sessionId)
        if slot.preparation == nil {
            let messages = slot.messages
            let version = slot.structureVersion
            slot.preparation = Task {
                await slot.groupReads.read {
                    await Task.detached(priority: .userInitiated) { MessageGrouper.projection(for: messages) }.value
                } publish: { (built: MessageGrouper.GroupedTranscript) in
                    var groups = built
                    groups.structureVersion = version
                    slot.groups = groups
                }
            }
        }
        await slot.preparation?.value
    }
    public func groups(for sessionId: String) -> MessageGrouper.GroupedTranscript {
        let slot = slot(for: sessionId)
        _ = slot.structureVersion
        return slot.groups.readingTail(from: slot.messages)
    }
    public func openingRowLimit(for request: TranscriptReaderRequest) -> Int {
        max(ChatTranscriptSlot.minimumOpeningRows, request.openingParagraphCount)
    }
    public func holdRows(reader: UUID, for sessionId: String, count: Int, through anchor: String?, preceding: Int = 0) {
        let slot = slot(for: sessionId)
        var extent = TranscriptExtent(rows: max(count, slot.readers[reader]?.rows ?? 0))
        if let anchor, !slot.live.contains(where: { $0.message.id == anchor }) || slot.saved.contains(where: { $0.id == anchor }) {
            extent.anchors[anchor] = preceding
        }
        slot.readers[reader] = extent
    }
    public func releaseRows(reader: UUID, for sessionId: String) {
        storage[sessionId]?.readers.removeValue(forKey: reader)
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
        let changes = FileChangeEvents(paths: [dataRoot.appendingPathComponent("chat/messages/\(session).jsonl")], emitInitial: false)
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
            current.savedIsComplete = true
            current.readStatus = .current
        }
        reproject(sessionId)
    }
    private func reproject(_ sessionId: String, extentChanged: Bool = false) {
        let slot = slot(for: sessionId)
        let rows = Self.projectedRows(slot.saved, live: &slot.live)
        if extentChanged || rows != slot.messages || !loadedSessions.contains(sessionId) { publishMessages(rows, for: sessionId) }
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
        let leading = Dictionary(live.filter(\.leads).map { ($0.message.id, $0.message) }, uniquingKeysWith: { first, _ in first })
        let replaced = live.filter(\.leads).reduce(into: Set<String>()) { $0.formUnion($1.replaces) }
        var rows: [ChatMessage] = saved.compactMap { row in
            guard !replaced.contains(row.id) else { return nil }
            guard var over = leading[row.id] else { return row }
            over.inlineCards = row.inlineCards
            over.runId = row.runId ?? over.runId
            if over.metadata?.awaitingConsumption != row.metadata?.awaitingConsumption {
                var metadata = over.metadata ?? ChatMessageMetadata()
                metadata.awaitingConsumption = row.metadata?.awaitingConsumption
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
        slot.preparation?.cancel()
        slot.preparation = nil
        slot.groupReads.write { slot.messages = messages }
        loadedSessions.insert(sessionId)
        slot.structureVersion &+= 1
        structureVersion &+= 1
    }
    @discardableResult
    public func removeMessages(for sessionId: String) -> [ChatMessage]? {
        guard loadedSessions.remove(sessionId) != nil else { return nil }
        let slot = slot(for: sessionId)
        let messages = slot.messages
        slot.saved = []; slot.live = []
        slot.savedIsComplete = false
        publishMessages([], for: sessionId)
        loadedSessions.remove(sessionId)
        return messages
    }
    internal func publishClearedTranscript(_ sessionId: String) {
        let current = slot(for: sessionId)
        current.cardReads.write {
            current.readStatus = .current
            current.savedIsComplete = true
            current.saved = []; current.live = []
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
        guard let slot = storage[sessionId], let last = slot.messages.indices.last,
              slot.messages[last].id == messageId
        else { return false }
        let streaming = turns.streamingBubbleID(for: sessionId) == messageId
        if !streaming && slot.messages[last].content == content { return true }
        slot.messages[last].content = content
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
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return false }
        return try await readPublishedTranscript(safeSessionId: safeSessionId, cached: cached).applied
    }
    @discardableResult
    public func refreshDisplayedMessages(sessionId: String, cached: Bool = true, minimumRows: Int = 64,
                                         deferMirrors: Bool = false) async throws -> Bool {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return false }
        return try await readPublishedTranscript(safeSessionId: safeSessionId, cached: cached, opening: true,
                                                 minimumRows: minimumRows, deferMirrors: deferMirrors).applied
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
    internal func readPublishedTranscript(safeSessionId: String, cached: Bool, opening: Bool = false,
                                          minimumRows: Int = 64, deferMirrors: Bool = false)
        async throws -> (projection: TranscriptReadout, applied: Bool) {
        let current = slot(for: safeSessionId)
        var extent = TranscriptExtent(rows: max(ChatTranscriptSlot.minimumOpeningRows, minimumRows))
        if opening {
            for held in current.readers.values {
                extent.rows = max(extent.rows, held.rows)
                extent.anchors.merge(held.anchors, uniquingKeysWith: max)
            }
        }
        var applied = false
        let outcome: Result<TranscriptReadout, Error> = await current.cardReads.read {
            do {
                return .success(try await readTranscriptProjection(safeSessionId: safeSessionId, cached: cached,
                    extent: opening ? extent : nil, deferMirrors: deferMirrors))
            }
            catch { return .failure(error) }
        } publish: { read in
            switch read {
            case .success(let projection):
                applied = true
                let extentChanged = current.savedIsComplete != projection.isComplete
                current.readStatus = .current
                current.saved = projection.messages
                current.savedIsComplete = projection.isComplete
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
}

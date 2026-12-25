import Foundation
import AppKit
import Darwin
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SenseNewsBoard.swift` | Bounded deduplicated news; checked persistence precedes publication, and each new item is a world happening that carries the content it is heard by and whose words those are |
public actor SenseNewsBoard {
    public static let shared = SenseNewsBoard()
    public struct PresentationDidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = SenseNewsBoard
        public init() {}
    }
    public static let capacity = 200
    public static let maximumAge: TimeInterval = 60 * 60
    private var items: [SenseNews] = []
    private var recent: [SenseNews] = []
    private struct History: Codable, Equatable {
        var count: Int
        var deltas: [String]
    }
    private struct Saved: Codable {
        var schema = 1
        var items: [SenseNews]
        var recent: [SenseNews]
        var histories: [UUID: History]
        var pendingAttention: [Happening]?
    }
    private static let maximumStorageBytes = 8 * 1_024 * 1_024
    public static let maximumSummaryBytes = Happening.contentLimit
    private static let maximumUpdateBytes = 240
    private var histories: [UUID: History] = [:]
    private var pendingAttention: [Happening] = []
    private var attentionDrain: Task<Void, Never>?
    private var attentionRetryRequested = false
    private var attentionClosed = false
    struct ViewRoute: Equatable, Sendable {
        let selection: String
        let slot: String
        let address: String?
        var siteSource: DoorSource? = nil

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.selection == rhs.selection && lhs.slot == rhs.slot && lhs.address == rhs.address && lhs.siteSource === rhs.siteSource
        }
    }
    private var presentation: (view: SenseInteractiveView, revision: String, route: ViewRoute)?
    private var lastPresented: [String: ViewRoute] = [:]
    private var storageURL: URL?
    private var dataRoot: URL?
    private var storageBlocked = false
    private var storageNotice: SenseNews?
    public private(set) var storageFailure: String?
    @discardableResult
    public func configure(dataRoot: URL) -> Bool {
        guard storageURL == nil || storageBlocked else { return true }
        defer { NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange()) }
        let directory = dataRoot.appendingPathComponent("senses/news", isDirectory: true)
        storageURL = directory.appendingPathComponent("unread.json")
        self.dataRoot = dataRoot
        do {
            let fm = FileManager.default
            for folder in [directory.deletingLastPathComponent(), directory] {
                var info = stat()
                if unsafe lstat(folder.path, &info) == 0 {
                    guard info.st_mode & S_IFMT == S_IFDIR else {
                        throw storageError("Private news folder is not a directory.")
                    }
                } else {
                    guard errno == ENOENT else { throw storageError("Private news folder is unreadable.") }
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700])
                }
            }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            var excluded = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try excluded.setResourceValues(values)
            guard let url = storageURL else { throw storageError("Private news store is not bound.") }
            var info = stat()
            if unsafe lstat(url.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG,
                      info.st_size >= 0, info.st_size <= Self.maximumStorageBytes else {
                    throw storageError("Private news store must be a bounded regular file.")
                }
                let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: url))
                guard saved.schema == 1, saved.items.count <= Self.capacity,
                      saved.recent.count <= Self.capacity, saved.histories.count <= Self.capacity,
                      (saved.pendingAttention?.count ?? 0) <= Self.capacity,
                      Set(saved.items.map(\.id)).count == saved.items.count,
                      saved.histories.values.allSatisfy({ $0.count >= $0.deltas.count && $0.count < Int.max && $0.deltas.count <= 3 }) else {
                    throw storageError("Private news store has invalid bounds or schema.")
                }
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                let buffered = items
                items = saved.items
                recent = saved.recent
                histories = saved.histories
                pendingAttention = saved.pendingAttention ?? []
                for item in buffered where !items.contains(where: { $0.id == item.id }) {
                    items.append(item)
                    recent.append(item)
                }
                items = Array(items.suffix(Self.capacity))
                recent = Array(recent.suffix(Self.capacity))
            } else if errno != ENOENT {
                throw storageError("Private news store is unreadable.")
            }
            prune(save: false)
            storageBlocked = false
            try persist()
            deliverPendingAttention()
            return true
        } catch {
            storageBlocked = true
            fail(error)
            return false
        }
    }
    func present(_ view: SenseInteractiveView?, route: ViewRoute) {
        guard presentation?.view != view || (view != nil && presentation?.route != route) else { return }
        if view != nil {
            lastPresented[route.selection] = ViewRoute(selection: route.selection, slot: route.slot, address: route.address)
        }
        presentation = view.map { ($0, UUID().uuidString, route) }
        NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
    }
    package func interactivePresentation() -> (view: SenseInteractiveView, revision: String)? {
        presentation.map { ($0.view, $0.revision) }
    }

    func viewRoute(selection: String, revision: String?) -> ViewRoute? {
        guard let revision else { return lastPresented[selection] }
        return presentation.flatMap { current in
            current.route.selection == selection && current.revision == revision ? current.route : nil
        }
    }
    func retirePresentation(selection: String) {
        lastPresented.removeValue(forKey: selection)
        if let route = presentation?.route, route.selection == selection { present(nil, route: route) }
    }
    @discardableResult
    public func post(_ news: SenseNews, content: String? = nil) async -> Bool {
        await store(news, content: content, notifyAttention: true)
    }
    @discardableResult
    public func keep(_ news: SenseNews) async -> Bool { await store(news, content: nil, notifyAttention: false) }
    private func store(_ news: SenseNews, content: String?, notifyAttention: Bool) async -> Bool {
        guard !Task.isCancelled else { return false }
        let before = (items, recent, histories, pendingAttention)
        do {
            _ = try checkedStorage()
            if let fresh = try postCurrent(news), notifyAttention {
                guard pendingAttention.count < Self.capacity else { throw storageError("Sense news is waiting for Attention to catch up.") }
                pendingAttention.append(Happening(.world, subject: Self.subject(senseID: fresh.senseID,
                    observationID: fresh.observationID ?? SHA256Hex.of(utf8: fresh.address)), door: "sense:" + fresh.senseID,
                    words: fresh.senseID + " at " + Self.updateLine(fresh.address) + ": " + Self.updateLine(fresh.summary),
                    content: content.flatMap { $0.isEmpty ? nil : Self.summary($0) } ?? fresh.summary,
                    once: "sense:" + fresh.senseID + ":" + fresh.id.uuidString.lowercased(),
                    peers: fresh.peers, elevated: fresh.elevated, whose: fresh.words, watch: fresh.watch))
            }
            guard items != before.0 || recent != before.1 || histories != before.2 || pendingAttention != before.3 else {
                deliverPendingAttention()
                return true
            }
            try persist()
        }
        catch {
            (items, recent, histories, pendingAttention) = before
            fail(error)
            NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
            deliverPendingAttention()
            return false
        }
        NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
        await published(news)
        deliverPendingAttention()
        return true
    }
    private func deliverPendingAttention() {
        guard !attentionClosed, !pendingAttention.isEmpty, !storageBlocked, let dataRoot else { return }
        if attentionDrain != nil {
            attentionRetryRequested = true
            return
        }
        attentionDrain = Task { await drainAttention(dataRoot: dataRoot) }
    }

    package func joinAttentionDrain() async {
        await attentionDrain?.value
    }

    package func closeAttentionDrain() async {
        attentionClosed = true
        await joinAttentionDrain()
    }

    private func drainAttention(dataRoot: URL) async {
        defer { attentionDrain = nil }
        repeat {
            attentionRetryRequested = false
            for next in pendingAttention {
                do { try await Attention.postChecked(next, dataRoot: dataRoot) }
                catch { continue }

                let before = pendingAttention
                pendingAttention.removeAll { $0.id == next.id }
                do { try persist() } catch {
                    pendingAttention = before
                    fail(error)
                    NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
                    break
                }
            }
        } while attentionRetryRequested && !pendingAttention.isEmpty && !storageBlocked
    }
    private func published(_ news: SenseNews) async {
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "sense-news", stableID: news.senseID, operation: .changed,
            reason: "sense_news_posted", occurredAt: news.at))
    }
    @discardableResult
    private func postCurrent(_ news: SenseNews) throws -> SenseNews? {
        var news = news
        news.observationID = SHA256Hex.of(utf8: news.observationID ?? news.address)
        news.changeID = SHA256Hex.of(utf8: news.changeID ?? news.summary)
        news.senseID = ContextSecretContentPolicy.redactedFragment(news.senseID)
        news.address = ContextSecretContentPolicy.redactedFragment(news.address)
        news.summary = Self.summary(news.summary)
        prune(save: false)
        guard news.at >= Date().addingTimeInterval(-Self.maximumAge) else { return nil }
        let sameCorner: (SenseNews) -> Bool = {
            $0.senseID == news.senseID && $0.version == news.version
                && ($0.observationID ?? $0.address) == (news.observationID ?? news.address)
        }
        guard !recent.contains(where: { sameCorner($0) && ($0.changeID ?? $0.summary) == (news.changeID ?? news.summary) }) else { return nil }
        recent.removeAll(where: sameCorner)
        recent.append(news)
        if recent.count > Self.capacity { recent.removeFirst(recent.count - Self.capacity) }
        var combined = news
        if let previous = items.first(where: sameCorner) {
            let history = histories.removeValue(forKey: previous.id) ?? History(count: 1, deltas: [Self.updateLine(previous.summary)])
            let deltas = Array(([Self.updateLine(news.summary)] + history.deltas).prefix(3))
            let increment = history.count.addingReportingOverflow(1)
            guard !increment.overflow, increment.partialValue < Int.max else {
                throw storageError("News history count exhausted; prior news preserved.")
            }
            let count = increment.partialValue
            histories[news.id] = History(count: count, deltas: deltas)
            let omitted = count - deltas.count
            combined.summary = "\(count) updates (newest first):\n" + deltas.map { "• " + $0 }.joined(separator: "\n")
                + (omitted > 0 ? "\n\(omitted) older updates omitted." : "")
            combined.addSources(of: previous)
        }
        combined.summary = ContextSecretContentPolicy.redactedFragment(combined.summary)
        items.removeAll(where: sameCorner)
        items.append(combined)
        if items.count > Self.capacity { items.removeFirst(items.count - Self.capacity) }
        retainHistories()
        return news
    }
    public static func subject(senseID: String, observing observation: String) -> String {
        subject(senseID: senseID, observationID: SHA256Hex.of(utf8: observation))
    }
    private static func subject(senseID: String, observationID: String) -> String {
        "sense:" + senseID + ":" + String(observationID.prefix(16))
    }
    public func latest(limit: Int = 20) -> [SenseNews] {
        prune()
        let ordered = items.sorted { $0.at > $1.at }
        return Array(((storageNotice.map { [$0] } ?? []) + ordered).prefix(max(0, limit)))
    }
    public func acknowledge(_ ids: Set<UUID>) async {
        let previousItems = items
        let previousHistories = histories
        items.removeAll { ids.contains($0.id) }
        retainHistories()
        guard items != previousItems || histories != previousHistories else { return }
        defer { NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange()) }
        do { try persist() } catch {
            items = previousItems
            histories = previousHistories
            fail(error)
            return
        }
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "sense-news", stableID: "served", operation: .changed,
            reason: "sense_news_seen", occurredAt: Date()))
    }
    private func prune(save: Bool = true) {
        let previousCount = items.count + recent.count
        let cutoff = Date().addingTimeInterval(-Self.maximumAge)
        let unread = Set(items.map(\.id))
        recent.removeAll { $0.at < cutoff && !unread.contains($0.id) }
        retainHistories()
        if save, previousCount != items.count + recent.count { saveVisible() }
    }
    private func retainHistories() {
        let ids = Set(items.map(\.id))
        histories = histories.filter { ids.contains($0.key) }
    }
    package static func bounded(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            guard used + size <= bytes - "…".utf8.count else { break }
            result.append(character)
            used += size
        }
        return result + "…"
    }
    private static func summary(_ text: String) -> String {
        bounded(ContextSecretContentPolicy.redactedFragment(text), bytes: maximumSummaryBytes)
    }
    private static func updateLine(_ text: String) -> String {
        bounded(text.split(whereSeparator: \.isNewline).joined(separator: " · "), bytes: maximumUpdateBytes)
    }
    private func checkedStorage() throws -> URL {
        guard let storageURL else { throw storageError("Private news storage is not bound.") }
        guard !storageBlocked else { throw storageError(storageFailure ?? "Private news storage is unavailable.") }
        return storageURL
    }
    private func persist() throws {
        let storageURL = try checkedStorage()
        let bytes = try JSONEncoder().encode(Saved(items: items, recent: recent, histories: histories,
            pendingAttention: pendingAttention.isEmpty ? nil : pendingAttention))
        guard bytes.count <= Self.maximumStorageBytes else { throw storageError("Private news storage exceeded its byte bound.") }
        guard NativePrivateFile.write(bytes, to: storageURL) else { throw storageError("Cannot durably write private unread news.") }
        storageFailure = nil
        storageNotice = nil
    }
    private func saveVisible() {
        do { try persist() } catch { fail(error) }
        NotificationCenter.default.post(SenseNewsBoard.PresentationDidChange())
    }
    private func storageError(_ message: String) -> NSError {
        NSError(domain: "SenseNewsBoard", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    private func fail(_ error: Error) {
        let message = ContextSecretContentPolicy.redactedFragment(error.localizedDescription)
        if storageFailure != message {
            FileHandle.standardError.write(Data("SenseNewsBoard: \(message)\n".utf8))
        }
        storageFailure = message
        storageNotice = SenseNews(senseID: "sense-news", version: 1, address: "senses:news",
            summary: """
                Unread news persistence unavailable: \(message) Pending news may be lost after restart. raw view · private news storage is unavailable.
                """, at: Date(), whose: [])
    }
}

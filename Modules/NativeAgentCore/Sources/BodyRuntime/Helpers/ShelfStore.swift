import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
import NativeAgentCore
// Blueprint: | `ShelfStore.swift` | Indexed history, approvals, last complete unsteered scheduled observation for the current assignment, exact pending briefs and acknowledgement |

public struct ShelfStore: Sendable {
    public struct DidChange: NotificationCenter.AsyncMessage {
        public typealias Subject = NSURL
        public let root: URL
    }
    public static let maximumPageSize = 100
    public static let conditionNotificationReaderID = "condition-notification"
    private let disk: StandingBotsDisk
    let dataRoot: URL
    public init(dataRoot: URL) {
        disk = StandingBotsDisk(dataRoot: dataRoot)
        self.dataRoot = dataRoot
    }

    public func append(_ entry: ShelfEntry) throws {
        try disk.locked { try appendLocked(entry) }
    }

    func appendLocked(_ entry: ShelfEntry) throws {
        let definition = try disk.definition(entry.botId)
        guard definition.audit.contains(where: { $0.definition.briefVersion == entry.briefVersion }) else {
            throw StandingBotsError.invalidValue("unknown brief version")
        }
        try validate(entry)
        var index = try loadIndex()
        guard try disk.bytes(at: indexedPath(entry.id)) == nil else {
            throw StandingBotsError.alreadyExists(entry.id)
        }
        let last = index.sequence
        guard last < UInt64.max else { throw StandingBotsError.invalidValue("sequence overflow") }
        let book = Book(sequence: last + 1, entry: entry)
        try disk.write(book, at: pendingPath)
        try apply(book, index: &index)
        recordExperience(entry)
    }

    public func settleApproval(_ id: UUID, detail: String) throws {
        try disk.locked {
            var index = try loadIndex()
            guard let book = try disk.read(Book.self, at: indexedPath(id)),
                  book.entry.runtimeStatus == .waitingForApproval else { return }
            var entry = book.entry
            entry.status = .interrupted
            entry.statusDetail = detail
            let settled = Book(sequence: book.sequence, entry: entry)
            try disk.write(settled, at: pendingPath)
            try apply(settled, index: &index)
        }
    }

    public func entry(_ id: UUID) throws -> ShelfEntry {
        let stored = try disk.locked {
            guard let entry = try rawEntryLocked(id) else { throw StandingBotsError.notFound(id) }
            recordExperience(entry)
            return entry
        }
        return try reconciling([stored])[0]
    }

    func recorded(_ id: UUID) throws -> ShelfEntry? { try disk.locked { try rawEntryLocked(id) } }

    func rawEntryLocked(_ id: UUID) throws -> ShelfEntry? {
        try checkedEntry(id, index: loadIndex())
    }

    private func checkedEntry(_ id: UUID, index: Index) throws -> ShelfEntry? {
        guard let book = try disk.read(Book.self, at: indexedPath(id)) else { return nil }
        guard book.entry.id == id, book.sequence > 0, book.sequence <= index.sequence else {
            throw StandingBotsError.corruptStore("exact shelf entry identity or sequence")
        }
        try validate(book.entry)
        return book.entry
    }

    public func latestEntries(botIDs: Set<UUID>) throws -> [ShelfEntry] {
        guard botIDs.count <= 24 else { throw StandingBotsError.invalidValue("too many open helpers") }
        let entries = try disk.locked { try latestEntries(botIDs: botIDs, index: loadIndex(), pending: nil) }
        return try reconciling(entries)
    }

    func latestReply(bot: UUID) throws -> ShelfEntry? {
        guard let entry = try latestEntries(botIDs: [bot]).first else { return nil }
        recordExperience(entry)
        return entry
    }

    func entriesSnapshot(botIDs: Set<UUID>) throws -> (latest: [UUID: ShelfEntry], runs: [UUID: [ShelfEntry]]) {
        guard !botIDs.isEmpty else { return ([:], [:]) }
        let (count, entries) = try disk.locked {
            let (index, pending) = try checkedIndex()
            var rows = try latestEntries(botIDs: botIDs, index: index, pending: pending)
            let count = rows.count
            let read = Dictionary(uniqueKeysWithValues: rows.filter { $0.id != pending?.entry.id }.map { (indexedPath($0.id).path, $0) })
            var stored: [UUID: ShelfEntry] = [:]
            for path in try disk.files(at: indexedDirectory, extension: "json") {
                if let entry = try read[path.path] ?? disk.read(Book.self, at: path)?.entry { stored[entry.id] = entry }
            }
            if let pending { stored[pending.entry.id] = pending.entry }
            for entry in stored.values where botIDs.contains(entry.botId) {
                try validate(entry)
                rows.append(entry)
            }
            return (count, rows)
        }
        let rows = try reconciling(entries, persist: false)
        return (Dictionary(uniqueKeysWithValues: rows.prefix(count).map { ($0.botId, $0) }),
                Dictionary(grouping: rows.dropFirst(count), by: \.botId))
    }

    var latestEntriesPaths: [URL] { [indexPath, pendingPath] }

    private func latestEntries(botIDs: Set<UUID>, index: Index, pending: Book?) throws -> [ShelfEntry] {
        try botIDs.compactMap { bot in
            guard let id = index.latestByBot[bot] else { return nil }
            guard let book = try readBook(id, pending: pending), book.entry.id == id, book.entry.botId == bot else {
                throw StandingBotsError.corruptStore("latest helper result index")
            }
            try validate(book.entry)
            return book.entry
        }
    }

    public func shelfRead(bot: UUID? = nil, since: Date? = nil, topic: String? = nil,
                          limit: Int = 20, cursor: String? = nil, readerId: String? = nil,
                          newestFirst: Bool = false, offset: Int = 0) throws -> ShelfReadPage {
        guard limit >= 1 else { throw StandingBotsError.invalidValue("limit must be 1 or more") }
        guard offset >= 0, cursor == nil || offset == 0 else {
            throw StandingBotsError.invalidValue("offset must be nonnegative; use offset or cursor, not both")
        }
        if let since, !since.timeIntervalSince1970.isFinite { throw StandingBotsError.invalidValue("since") }
        if let readerId { try validateReader(readerId) }
        let query = Query(bot: bot, since: since, topic: topic?.trimmingCharacters(in: .whitespacesAndNewlines), readerId: readerId,
                          newestFirst: newestFirst)
        let after: UInt64
        if let cursor {
            guard let bytes = Data(base64Encoded: cursor),
                  let decoded = try? JSONDecoder().decode(PageCursor.self, from: bytes),
                  decoded.version == 1, decoded.query == query else { throw StandingBotsError.invalidCursor }
            after = decoded.after
        } else { after = newestFirst ? UInt64.max : 0 }
        let selected = try disk.locked {
            let seen = try readerId.map { try readerState($0).readEntryIds } ?? []
            let all = try books()
            var start = 0, hasMore = false
            var page: [Book] = []
            for index in all.indices {
                let book = all[newestFirst ? all.count - 1 - index : index]
                let entry = book.entry
                guard !seen.contains(entry.id), bot == nil || entry.botId == bot,
                      since.map({ entry.runAt > $0 }) ?? true, matches(entry, topic: query.topic) else { continue }
                if cursor == nil ? start < offset : (newestFirst ? book.sequence >= after : book.sequence <= after) {
                    start += 1
                    continue
                }
                if page.count == limit { hasMore = true; break }
                page.append(book)
            }
            let entries = page.map(\.entry)
            let hasWaits = entries.contains { $0.runtimeStatus == .waitingForApproval }
            let approvals = hasWaits ? try Self.approvalStates(dataRoot: dataRoot) : [:]
            let next = try page.last.map { try disk.encode(PageCursor(version: 1, query: query, after: $0.sequence)).base64EncodedString() }
            let continuation = newestFirst && !hasMore ? nil : (next ?? cursor)
            return (entries: entries, approvals: approvals, cursor: continuation, hasMore: hasMore,
                    nextOffset: hasMore ? start + page.count : nil)
        }
        var approvalDecisions: [ShelfEntry] = []
        let entries = try selected.entries.map { stored in
            let entry = try Self.reconciled(stored, approvals: selected.approvals)
            if entry.runtimeStatus != stored.runtimeStatus { approvalDecisions.append(entry) }
            return entry
        }
        let rows = entries.map { entry in
            return ShelfIndexRow(id: entry.id, botId: entry.botId, briefVersion: entry.briefVersion,
                                 runAt: entry.runAt, coverageStart: entry.coverageStart, coverageEnd: entry.coverageEnd,
                                 headline: BotHeadline.clipped(entry.headline), headlineTruncated: entry.headline.count > 240,
                                 runHealth: entry.runHealth)
        }
        return ShelfReadPage(entries: entries, approvalDecisions: approvalDecisions, rows: rows, nextCursor: selected.cursor,
                             truncated: selected.hasMore || rows.contains(where: \.headlineTruncated), nextOffset: selected.nextOffset)
    }

    func finishRead(_ page: ShelfReadPage) throws {
        for entry in page.approvalDecisions {
            try settleApproval(entry.id, detail: entry.statusDetail ?? "")
        }
        page.entries.forEach(recordExperience)
    }

    func lastGood(bot: UUID, assignment: Int) throws -> ShelfEntry? {
        try disk.locked {
            let index = try loadIndex()
            func good(_ book: Book?) -> Bool {
                guard let entry = book?.entry else { return false }
                return entry.botId == bot && entry.scheduled == true && entry.briefVersion == assignment && entry.asked != true
                    && entry.coverageComplete == true && entry.runHealth == .ok && entry.runtimeStatus == .completed
                    && (entry.sources ?? []).isEmpty
            }
            if let latest = index.latestByBot[bot].flatMap({ try? disk.read(Book.self, at: indexedPath($0)) }), good(latest) {
                return latest.entry
            }
            var found: Book?
            for path in try disk.files(at: indexedDirectory, extension: "json") {
                guard let book = try? disk.read(Book.self, at: path), good(book),
                      indexedPath(book.entry.id).standardizedFileURL.path == path.standardizedFileURL.path,
                      book.sequence <= index.sequence, book.sequence > found?.sequence ?? 0 else { continue }
                found = book
            }
            return found?.entry
        }
    }

    func coverageGap(bot: UUID, assignment: Int) throws -> (gap: ShelfCoverageGap?, unread: Bool) {
        try disk.locked {
            let index = try loadIndex()
            func counts(_ book: Book) -> Bool {
                book.entry.botId == bot && book.entry.briefVersion == assignment && book.entry.asked != true && book.sequence <= index.sequence
                    && (book.entry.completedWithIncompleteCoverage || book.entry.coverageComplete == true)
            }
            if let latest = index.latestByBot[bot].flatMap({ try? disk.read(Book.self, at: indexedPath($0)) }), counts(latest),
               latest.entry.coverageComplete == true || latest.entry.coverageGap != nil { return (latest.entry.coverageGap, false) }
            var checks: [Book] = []
            for path in try disk.files(at: indexedDirectory, extension: "json") {
                guard let book = try? disk.read(Book.self, at: path) else { return (nil, true) }
                if counts(book) { checks.append(book) }
            }
            var found: ShelfCoverageGap?
            for entry in checks.sorted(by: { $0.sequence > $1.sequence }).map(\.entry) {
                guard entry.completedWithIncompleteCoverage else { break }
                let gap = entry.coverageGap
                found = ShelfCoverageGap(since: gap?.since ?? entry.runAt, checks: (gap?.checks ?? 1) + (found?.checks ?? 0),
                                         reason: nil, earlierUnread: gap?.earlierUnread)
                if gap != nil { break }
            }
            return (found, false)
        }
    }

    public func entriesByBot() throws -> [UUID: [ShelfEntry]] {
        let stored = try disk.locked { try books().map(\.entry) }
        let grouped = Dictionary(grouping: try reconciling(stored), by: \.botId)
        for entries in grouped.values {
            if let latest = entries.lazy.filter({ $0.runtimeStatus == .completed }).max(by: { $0.runAt < $1.runAt }) {
                recordExperience(latest)
            }
        }
        return grouped
    }

    private func recordExperience(_ entry: ShelfEntry) {
        guard entry.runtimeStatus == .completed else { return }
        let result = Experience(id: entry.id.uuidString, kind: .run,
            evidence: [.init(source: "bots/shelf-entries", id: entry.id.uuidString)],
            outcome: .init(domain: "bot", status: entry.runtimeStatus.rawValue),
            face: .init(words: TurnSecretRedactor.redactText(entry.actualReply),
                artifacts: (entry.artifacts ?? []).map { .init(source: $0.path, id: $0.name) }),
            addressedTo: ["bot:" + entry.botId.uuidString],
            steeredBy: entry.sources)
        ExperienceStore.record(dataRoot, result.id, [.begin(result)])
    }

    func pendingBrief(_ id: UUID) throws -> ShelfEntry? {
        let stored: ShelfEntry? = try disk.locked {
            guard try !readerState(Self.conditionNotificationReaderID).readEntryIds.contains(id) else { return nil }
            guard let entry = try rawEntryLocked(id) else { throw StandingBotsError.notFound(id) }
            guard entry.agentBrief != nil, entry.conditionMet != false else { return nil }
            return entry
        }
        guard let stored else { return nil }
        return try reconciling([stored]).first
    }

    public func pendingConditionNotifications() throws -> [ShelfEntry] {
        let stored = try disk.locked {
            let seen = try readerState(Self.conditionNotificationReaderID).readEntryIds
            return try books().map(\.entry).filter {
                ($0.conditionNotificationTitle != nil || $0.agentBrief != nil) && $0.conditionMet != false && !seen.contains($0.id)
            }
        }
        return try reconciling(stored)
    }

    public func acknowledge(readerId: String, entryIds: [UUID]) throws {
        try validateReader(readerId)
        try disk.locked {
            let index = try loadIndex()
            for id in Set(entryIds) {
                guard try checkedEntry(id, index: index) != nil else { throw StandingBotsError.notFound(id) }
            }
            var readers = try disk.read([String: ShelfReaderCursor].self, at: cursorsPath) ?? [:]
            try validateReaders(readers)
            var state = readers[readerId] ?? ShelfReaderCursor(readerId: readerId, readEntryIds: [])
            guard !entryIds.allSatisfy(state.readEntryIds.contains) else { return }
            state.readEntryIds.formUnion(entryIds)
            readers[readerId] = state
            try disk.write(readers, at: cursorsPath)
        }
    }

    private var cursorsPath: URL { disk.root.appendingPathComponent("cursors.json") }

    private func readerState(_ readerId: String) throws -> ShelfReaderCursor {
        let readers = try disk.read([String: ShelfReaderCursor].self, at: cursorsPath) ?? [:]
        try validateReaders(readers)
        return readers[readerId] ?? ShelfReaderCursor(readerId: readerId, readEntryIds: [])
    }

    private func validateReaders(_ readers: [String: ShelfReaderCursor]) throws {
        for (key, value) in readers {
            try validateReader(key)
            guard key == value.readerId else { throw StandingBotsError.corruptStore("reader ID mismatch") }
        }
    }

    private func validateReader(_ readerId: String) throws {
        guard !readerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, readerId.utf8.count <= 256 else {
            throw StandingBotsError.invalidValue("readerId")
        }
    }

    private func matches(_ entry: ShelfEntry, topic: String?) -> Bool {
        guard let topic, !topic.isEmpty else { return true }
        return ([entry.headline, entry.findings, entry.changedSinceLastGood] + entry.uncertainties)
            .contains { $0.range(of: topic, options: [.caseInsensitive]) != nil }
    }

    private struct Index: Codable {
        var sequence: UInt64 = 0
        var lastEntry: UUID? = nil
        var latestByBot: [UUID: UUID] = [:]
    }
    private var indexPath: URL { disk.root.appendingPathComponent("shelf-index.json") }
    private var pendingPath: URL { disk.root.appendingPathComponent("shelf-pending.json") }
    private var indexedDirectory: URL { disk.root.appendingPathComponent("shelf-entries") }
    func indexedPath(_ id: UUID) -> URL { indexedDirectory.appendingPathComponent(id.uuidString + ".json") }

    private func readIndex(allowingFirstAppend pending: Book?) throws -> Index {
        if let saved = try disk.read(Index.self, at: indexPath) { return saved }
        let entries = try disk.files(at: indexedDirectory, extension: "json")
        if !entries.isEmpty {
            guard let pending, pending.sequence == 1, entries.count == 1,
                  entries[0].standardizedFileURL.path == indexedPath(pending.entry.id).standardizedFileURL.path,
                  let saved = try disk.read(Book.self, at: entries[0]),
                  saved.sequence == pending.sequence, saved.entry == pending.entry else {
                throw StandingBotsError.corruptStore("Shelf index is missing while saved entries remain. Repair shelf-index.json without dropping the entries.")
            }
            try validate(pending.entry)
        }
        return Index()
    }

    private func checkedIndex() throws -> (Index, Book?) {
        let pending = try disk.read(Book.self, at: pendingPath)
        var index = try readIndex(allowingFirstAppend: pending)
        if let pending {
            guard pending.sequence <= index.sequence || (index.sequence < UInt64.max && pending.sequence == index.sequence + 1) else {
                throw StandingBotsError.corruptStore("pending shelf sequence")
            }
            try project(pending, index: &index)
        }
        if let id = index.lastEntry {
            guard let last = try readBook(id, pending: pending),
                  last.entry.id == id, last.sequence == index.sequence else {
                throw StandingBotsError.corruptStore("latest shelf entry")
            }
            try validate(last.entry)
        }
        return (index, pending)
    }

    private func readBook(_ id: UUID, pending: Book?) throws -> Book? {
        if let pending, pending.entry.id == id { return pending }
        return try disk.read(Book.self, at: indexedPath(id))
    }

    private func loadIndex() throws -> Index {
        let (index, pending) = try checkedIndex()
        if let pending { try publish(pending, index: index) }
        return index
    }

    private func project(_ book: Book, index: inout Index) throws {
        try validate(book.entry)
        if book.sequence >= index.sequence { index.sequence = book.sequence; index.lastEntry = book.entry.id }
        let previous = try index.latestByBot[book.entry.botId].flatMap { try readBook($0, pending: book) }
        if previous == nil || previous!.sequence <= book.sequence { index.latestByBot[book.entry.botId] = book.entry.id }
    }

    private func apply(_ book: Book, index: inout Index) throws {
        try project(book, index: &index)
        try publish(book, index: index)
    }

    private func publish(_ book: Book, index: Index) throws {
        try disk.write(book, at: indexedPath(book.entry.id))
        try disk.write(index, at: indexPath)
        try disk.validatePath(pendingPath)
        try FileManager.default.removeItem(at: pendingPath)
        NotificationCenter.default.post(Self.DidChange(root: dataRoot), subject: dataRoot as NSURL)
    }

    private func books() throws -> [Book] {
        let index = try loadIndex()
        var sequences = Set<UInt64>()
        return try disk.files(at: indexedDirectory, extension: "json").map { path in
            guard let book = try disk.read(Book.self, at: path),
                  indexedPath(book.entry.id).standardizedFileURL.path == path.standardizedFileURL.path,
                  book.sequence > 0, book.sequence <= index.sequence, sequences.insert(book.sequence).inserted else {
                throw StandingBotsError.corruptStore("indexed book identity/sequence mismatch")
            }
            try validate(book.entry)
            return book
        }.sorted { $0.sequence < $1.sequence }
    }

    private func validate(_ entry: ShelfEntry) throws {
        let dates = [entry.runAt, entry.coverageStart, entry.coverageEnd] + entry.sourceLinks.map(\.datedAt)
        guard dates.allSatisfy({ $0.timeIntervalSince1970.isFinite }), entry.coverageStart <= entry.coverageEnd,
              entry.briefVersion > 0,
              entry.spend.tokens.map({ $0 >= 0 }) ?? true,
              entry.spend.seconds.isFinite, entry.spend.seconds >= 0,
              entry.agentBrief == nil || entry.conditionNotificationTitle == nil,
              entry.conditionMet != true || entry.conditionNotificationTitle?.isEmpty == false || entry.agentBrief?.name.isEmpty == false else {
            throw StandingBotsError.invalidValue("shelf entry storage")
        }
    }
}

private struct Book: Codable {
    let sequence: UInt64
    let entry: ShelfEntry
}

private struct Query: Codable, Equatable {
    let bot: UUID?
    let since: Date?
    let topic: String?
    let readerId: String?
    var newestFirst: Bool
}

private struct PageCursor: Codable {
    let version: Int
    let query: Query
    let after: UInt64
}

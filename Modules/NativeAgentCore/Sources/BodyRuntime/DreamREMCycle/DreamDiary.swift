import Foundation
import MindCore
import PersistenceCore
// Blueprint: | `DreamDiary.swift` | The agent's dreams as its memory store holds them: the night's boundary, publication, and the entries its readers take |

public struct DreamDiary: Sendable {
    static let publicationSource = "memory/memory.sqlite#dreams.changed_at"
    private let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    private func storage() async throws -> MemoryStorage {
        try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
    }

    func latestPublication() async throws -> Date? {
        try await storage().latestDreamPublication()
    }

    func readCutoff() async throws -> MemoryStorage.DreamBoundary? {
        try await storage().dreamBoundary()
    }

    func heldText(_ name: String) async throws -> Data? {
        try await storage().dream(named: name).map { Data($0.text.utf8) }
    }

    struct Section: Equatable, Sendable {
        let id: UUID
        let date: String
        let written: Bool
        let dreamt: DreamReport.Dreamt?
        let snippet: DreamNight.Dream?
    }

    func publish(_ publication: DreamPendingWork.Publication, work: DreamPendingWork) async throws -> Section {
        let date = work.date
        guard !publication.entry.contains(0), let text = String(validating: publication.entry, as: UTF8.self),
              publication.previousDiary.map({ String(validating: $0, as: UTF8.self) != nil }) ?? true else {
            throw PersistenceCoreError.ioFailure("the captured dream for \(date) is not UTF-8 text; preserved for repair")
        }
        let written = try await storage().publishDream(
            name: date, day: date, text: text, previous: publication.previousDiary.map { String(decoding: $0, as: UTF8.self) },
            identity: work.identityMarker, consumedThrough: publication.consumedThrough, materialThrough: publication.materialThrough,
            memoriesThrough: publication.memoriesThrough, exchangesSince: publication.exchangesSince, exchanges: publication.exchanges)
        let added = publication.entry.dropFirst(publication.previousDiary?.count ?? 0)
        return Section(id: work.id, date: date, written: written, dreamt: publication.dreamt,
            snippet: DreamNight(String(decoding: added, as: UTF8.self)).latest)
    }

    public func unrested() async throws -> [DreamEntry] {
        try await storage().dreams(rested: false)
            .sorted { $0.day == $1.day ? $0.name < $1.name : $0.day < $1.day }
            .map { Self.entry($0, date: $0.day) }
    }

    public func newestNightly() async throws -> MemoryStorage.Dream? {
        try await storage().newestNightlyDream()
    }

    public struct Listing: Sendable {
        public let entries: [DreamEntry]
        public let totalEntries: Int
        public let rested: Set<String>
    }

    func entries(limit: Int) async throws -> [DreamEntry] {
        try await storage().dreams(limit: max(1, limit)).map { Self.entry($0, date: $0.name) }
    }

    public func listEntriesChecked(limit: Int) async throws -> Listing {
        let (dreams, total) = try await storage().dreamListing(limit: max(1, limit))
        return Listing(
            entries: dreams.map { Self.entry($0, date: $0.name) }, totalEntries: total,
            rested: Set(dreams.filter(\.rested).map(\.name)))
    }

    public func getEntryResult(_ key: String) async throws -> (entry: DreamEntry, rested: Bool)? {
        var name = key.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("dream_diary/") { name.removeFirst("dream_diary/".count) }
        if name.hasSuffix(".md") { name.removeLast(".md".count) }
        guard !name.isEmpty, let dream = try await storage().dream(named: name) else { return nil }
        return (Self.entry(dream, date: name), dream.rested)
    }

    public func getEntry(_ key: String) async throws -> DreamEntry? {
        try await getEntryResult(key)?.entry
    }

    private static func entry(_ dream: MemoryStorage.Dream, date: String) -> DreamEntry {
        DreamEntry(date: date, filename: dream.name + ".md", content: dream.text, size: dream.text.utf8.count,
                   modifiedAt: dream.changedAt)
    }
}

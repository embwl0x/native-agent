import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+MemorySearch.swift` | The Mac's search as the user types (`memories.reading`, item `found`): every kept memory, waiting proposal, let-go proposal and learned choice whose words hold what was typed (looked up in `MemorySearchable`, only the rows shown read whole), best first, drawn as rows by the Memories page's own part; each continuation starts where the last ended until the words are exhausted, and past two letters what means the same comes last, beneath them; the collection's revision is the memory's own and the ordered rows the words found, and a part that could not be read says so in one line |

struct MemoryWordMatch {
    let query: String
    let words: [String]

    init(_ typed: String) {
        query = MemorySearchable.folded(typed).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        words = TextBoundary.searchTerms(query)
    }

    func rank(_ text: String) -> Int? {
        guard !words.isEmpty else { return nil }
        if let phrase = text.range(of: query) { return Self.begins(text, phrase.lowerBound) ? 0 : 1 }
        var starts = true
        for word in words {
            guard let first = text.range(of: word) else { return nil }
            guard starts, !Self.begins(text, first.lowerBound) else { continue }
            var at = first.upperBound, found = false
            while !found, let next = text.range(of: word, range: at..<text.endIndex) {
                found = Self.begins(text, next.lowerBound)
                at = next.upperBound
            }
            starts = found
        }
        return starts ? 2 : 3
    }

    private static func begins(_ text: String, _ index: String.Index) -> Bool {
        guard index > text.startIndex else { return true }
        let before = text[text.index(before: index)]
        return !before.isLetter && !before.isNumber
    }

    func excerpt(_ text: String, unlessIn shown: String, limit: Int = 96) -> String? {
        let options = MemorySearchable.comparison
        let asked = text.range(of: query, options: options, locale: .current) == nil ? words : [query]
        guard !asked.contains(where: { shown.range(of: $0, options: options, locale: .current) != nil }),
              let match = asked.lazy.compactMap({ text.range(of: $0, options: options, locale: .current) }).first else { return nil }
        let lead = text[..<match.lowerBound].suffix(32)
        let start = lead.count < 32 ? text.startIndex : lead.firstIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? match.lowerBound
        return (start == text.startIndex ? "" : "…") + TodayWords.bounded(String(text[start...]), limit: limit)
    }
}

extension NativeAgentEngine {
    nonisolated static let memoryReadingPage = "memories.reading"
    private static let foundItem = "found"
    private static let foundSection = "found:"
    private static let foundFirst = 60
    private static let foundMost = 256
    private static let foundWords = "words:"
    private static let foundMeaning = "meaning"

    private struct Hit: Hashable {
        let kind: MemorySearchable.Kind
        let id: String

        var row: String {
            switch kind {
            case .kept, .choice: MemoriesFaceTarget.memory(id).row
            case .waiting: MemoriesFaceTarget.proposal(id).row
            case .letGo: MemoriesFaceTarget.rejected(id).row
            }
        }
    }

    private enum Finding {
        case memory(MindCore.MemoryRecord), waiting(ProposalRecord), letGo(ProposalRecord), choice(PresentationMemory)

        var hit: Hit {
            switch self {
            case .memory(let record): .init(kind: .kept, id: record.id)
            case .waiting(let proposal): .init(kind: .waiting, id: proposal.id)
            case .letGo(let proposal): .init(kind: .letGo, id: proposal.id)
            case .choice(let choice): .init(kind: .choice, id: choice.id)
            }
        }

        var row: String { hit.row }

        var text: String {
            switch self {
            case .memory(let record): record.wording
            case .waiting(let proposal), .letGo(let proposal): proposal.wording
            case .choice(let choice): choice.title + " " + choice.detail
            }
        }
    }

    nonisolated static func searchesMemories(_ item: String) -> Bool { item == foundItem || item.hasPrefix(foundSection) }

    @concurrent func memoryFindings(_ item: String, request: FaceReadRequest) async throws -> PartFace {
        let typed = item == Self.foundItem ? request.query ?? "" : String(item.dropFirst(Self.foundSection.count))
        let match = MemoryWordMatch(typed)
        let section = Self.foundSection + typed
        guard !match.words.isEmpty else { return PartFace(sections: [.init(id: section, style: .list, rows: [])]) }
        let storage = try await MemoryStore.resolvedStorage(dataRoot: dataRoot)
        let searchable = try await storage.searchable()
        let worded = Self.worded(match, in: searchable)
        let revision = SHA256Hex.of(Data(([searchable.revision] + worded.map(\.row)).joined(separator: "\n").utf8))
        guard request.cursor == nil || request.revision == revision else {
            throw PartCallError(code: "collection_changed", message: "What I remember changed; search again.")
        }
        try Task.checkCancellation()
        let seeksMeaning = match.query.count >= 3
        var rows: [PartFace.Row] = []
        var next: String?
        if request.cursor == Self.foundMeaning {
            let held = Set(worded)
            let found: [MindCore.MemoryRecord]
            do { found = try await memory.memories(meaning: typed) }
            catch is CancellationError { throw CancellationError() }
            catch { throw PartCallError(code: "meaning_unread", message: "I couldn't look for what means the same: " + error.localizedDescription) }
            rows = try await memoryRows(found.map(Finding.memory).filter { !held.contains($0.hit) }, match: match)
        } else {
            let cursor = request.cursor ?? Self.foundWords + "0"
            guard cursor.hasPrefix(Self.foundWords), let start = Int(cursor.dropFirst(Self.foundWords.count)),
                  (0...worded.count).contains(start) else {
                throw PartCallError(code: "invalid_cursor", message: "I can't find that place in these results. Search again.")
            }
            let page = worded[start...].prefix(start == 0 ? Self.foundFirst : Self.foundMost)
            let end = page.endIndex
            rows = try await memoryRows(findings(Array(page), storage: storage), match: match)
            next = end < worded.count ? Self.foundWords + String(end) : seeksMeaning ? Self.foundMeaning : nil
            if start == 0 { rows = Self.unread(searchable) + rows }
        }
        if rows.isEmpty, worded.isEmpty, next == nil, searchable.unread.isEmpty { rows = [.init(id: "found-nothing", title: "Nothing I've kept matches that.", tone: .quiet)] }
        return PartFace(sections: [.init(id: section, title: "What I found", style: .list, rows: rows,
            more: next.map { .init(next: $0, revision: revision) }, revision: revision)])
    }

    private static func worded(_ match: MemoryWordMatch, in searchable: MemorySearchable) -> [Hit] {
        let now = Date()
        return searchable.entries.compactMap { entry in match.rank(entry.words).map { (entry: entry, rank: $0) } }
            .filter { $0.entry.isHeld(at: now) }
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                if lhs.entry.pinned != rhs.entry.pinned { return lhs.entry.pinned }
                return lhs.entry.at == rhs.entry.at ? lhs.entry.id < rhs.entry.id : lhs.entry.at > rhs.entry.at
            }.map { Hit(kind: $0.entry.kind, id: $0.entry.id) }
    }

    private static func unread(_ searchable: MemorySearchable) -> [PartFace.Row] {
        searchable.unread.sorted { $0.key.rawValue < $1.key.rawValue }.map { part, reason in
            let title = switch part {
            case .kept: "I couldn't read what I've kept"
            case .proposals: "I couldn't read what is waiting or let go"
            case .choices: "I couldn't read what my hands learned"
            }
            return .init(id: "unread:" + part.rawValue, title: title, detail: reason, tone: .failed,
                         actions: [.init(id: "again", label: "Try again", call: .init("memories.refresh"))])
        }
    }

    private func findings(_ hits: [Hit], storage: MemoryStorage) async throws -> [Finding] {
        func ids(_ kinds: MemorySearchable.Kind...) -> [String] { hits.filter { kinds.contains($0.kind) }.map(\.id) }
        let kept = try await storage.memories(ids: ids(.kept)).map { Finding.memory(.init(stored: $0)) }
        let proposed = try await storage.proposals(ids: ids(.waiting, .letGo)).map(ProposalRecord.init(stored:))
        let choices = try await hits.contains(where: { $0.kind == .choice }) ? storage.presentationMemories().map(Finding.choice) : []
        let proposals = proposed.map { $0.status == "pending" ? Finding.waiting($0) : Finding.letGo($0) }
        let byHit = Dictionary((kept + proposals + choices).map { ($0.hit, $0) }, uniquingKeysWith: { first, _ in first })
        return hits.compactMap { byHit[$0] }
    }

    private func memoryRows(_ findings: [Finding], match: MemoryWordMatch) async throws -> [PartFace.Row] {
        guard !findings.isEmpty else { return [] }
        let drawn = try await memoriesDrawn(findings)
        return findings.map { finding in
            let plain = TodayWords.plain(ContextSecretContentPolicy.redactedFragment(finding.text))
            var row = drawn[finding.row] ?? .init(id: finding.row, title: TodayWords.bounded(plain, limit: 96))
            if let excerpt = match.excerpt(plain, unlessIn: [row.title, row.detail].compactMap { $0 }.joined(separator: "\n")) { row.title = excerpt }
            switch finding {
            case .memory(let record):
                if record.pinned == true, !record.hasEnded() { row.value = "Pinned" }
                row.actions = (row.actions ?? []) + [Self.forgetLever(record.id)]
            case .waiting(let proposal):
                row.value = "Waiting for you"
                row.tone = .attention
                row.open = MemoriesFaceTarget.proposal(proposal.id).link
                row.actions = Self.reviewLevers(proposal.id)
            case .letGo(let proposal):
                row.value = "Let go"
                row.open = MemoriesFaceTarget.rejected(proposal.id).link
            case .choice(let choice): row.actions = [Self.forgetLever(choice.id)]
            }
            return row
        }
    }

    func keptRows(_ records: [MindCore.MemoryRecord]) async throws -> [PartFace.Row] {
        let drawn = try await memoriesDrawn(records.map(Finding.memory))
        return records.compactMap { record in
            guard var row = drawn[MemoriesFaceTarget.memory(record.id).row] else { return nil }
            row.actions = (row.actions ?? []) + [Self.forgetLever(record.id)]
            return row
        }
    }

    private func memoriesDrawn(_ findings: [Finding]) async throws -> [String: PartFace.Row] {
        var kept: [MindCore.MemoryRecord] = [], waiting: [JSONValue] = [], letGo: [JSONValue] = [], choices: [JSONValue] = []
        var keys = Self.memoryPageKeys
        for finding in findings {
            switch finding {
            case .memory(let record): kept.append(record); keys[finding.row] = Self.memoryKey(record)
            case .waiting(let proposal): waiting.append(Self.memoryFact(waiting: proposal))
            case .letGo(let proposal):
                letGo.append(Self.memoryFact(rejected: proposal))
                keys[finding.row] = .object(["open": .string(MemoriesFaceTarget.rejected(proposal.id).link)])
            case .choice(let choice):
                choices.append(Self.memoryFact(choice))
                keys[finding.row] = .object(["open": .string(MemoriesFaceTarget.memory(choice.id).link)])
            }
        }
        let now = Date()
        let trust = MemoryDataProvenance.reading(dataRoot: dataRoot, kept.map(\.extras))
        let person = MemoryDataProvenance.toldByPerson(dataRoot: dataRoot).by
        func available(_ key: String, _ values: [JSONValue]) -> JSONValue { .object(["state": .string("available"), key: .array(values)]) }
        let facts: [String: JSONValue] = [
            "kept": available("memories", kept.map { memoriesFact($0, trust: trust, person: person, now: now) }),
            "waiting": available("proposals", waiting), "rejected": available("proposals", letGo),
            "misses": available("lessons", []), "statusFailures": .array([]), "query": .null, "search": .null, "total": .null,
            "hands": .object(["state": .string("available"), "total": .int(Int64(choices.count)), "memories": .array(choices)]),
            "keys": .object(keys),
        ]
        let face = try await projected(PartFaces.Packet(facts: memoryPageFacts(facts), epoch: 0), part: "native-memories")
        return Dictionary(face.allRows.map { row in
            var row = row
            row.rows = nil
            return (row.id, row)
        }, uniquingKeysWith: { first, _ in first })
    }
}

import Foundation
import MindCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `NativeAgentEngine+MemoriesKept.swift` | `KeptMemories`: every memory the Memories page counts, by when its time falls, from one reading of the store that also gives the records drawn and what the surface may see; a span's revision is the ordered list of what this surface may see in it; a short span comes with the page, a long one is read a page at a time as it is opened (`kept-today`, `kept-week`, `kept-earlier`) |

struct KeptMemories: Sendable {
    enum Span: String, CaseIterable, Sendable {
        case today, week, earlier

        var row: String { "kept-" + rawValue }
        var section: String { row + ":rows" }

        init?(item: String) {
            guard let span = Self.allCases.first(where: { $0.row == item || $0.section == item }) else { return nil }
            self = span
        }

        init(of date: Date?, now: Date) {
            let calendar = Calendar(identifier: .iso8601)
            self = date.map { date -> Span in
                calendar.isDate(date, inSameDayAs: now) ? .today : calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) ? .week : .earlier
            } ?? .earlier
        }
    }

    static let withPage = 100
    static let page = 60

    let pinned: [MindCore.MemoryRecord]
    let spans: [Span: [MindCore.MemoryRecord]]

    init(_ records: [MindCore.MemoryRecord], now: Date) {
        let newest = records.map { (record: $0, at: Self.time(of: $0)) }.sorted { lhs, rhs in
            lhs.at == rhs.at ? lhs.record.id < rhs.record.id : (lhs.at ?? .distantPast) > (rhs.at ?? .distantPast)
        }
        pinned = newest.map { $0.record }.filter { $0.pinned == true }
        spans = Dictionary(grouping: newest.filter { $0.record.pinned != true }) { Span(of: $0.at, now: now) }.mapValues { $0.map { $0.record } }
    }

    static func time(of record: MindCore.MemoryRecord) -> Date? {
        record.updatedAt.flatMap { UserDisplayFormatters.parseISOTimestamp($0) } ?? UserDisplayFormatters.parseISOTimestamp(record.createdAt)
    }

    func revision(of span: Span) -> String {
        Self.digest((spans[span] ?? []).map { [$0.id, $0.updatedAt ?? "", MemoryLifecycle.normalized($0.lifecycle)].joined(separator: " ") })
    }

    private static func digest(_ lines: [String]) -> String { SHA256Hex.of(Data(lines.joined(separator: "\n").utf8)) }

    var total: Int { pinned.count + spans.values.reduce(0) { $0 + $1.count } }

    var shown: [MindCore.MemoryRecord] {
        let short = Span.allCases.flatMap { span in
            let held = spans[span] ?? []
            return held.count <= Self.withPage ? held : spans.count == 1 ? Array(held.prefix(Self.page)) : []
        }
        return pinned + short
    }

    var facts: [String: JSONValue] {
        let revisions = Span.allCases.map { ($0.rawValue, revision(of: $0)) }
        return ["counts": .object(Dictionary(uniqueKeysWithValues: Span.allCases.map { ($0.rawValue, .int(Int64(spans[$0]?.count ?? 0))) })),
                "revisions": .object(Dictionary(uniqueKeysWithValues: revisions.map { ($0.0, .string($0.1)) })),
                "revision": .string(Self.digest(revisions.map { $0.1 }))]
    }

    static var keys: [String: JSONValue] {
        let read = JSONValue.object(["read": .object(PartFace.Call("memory.list").input)])
        return Dictionary(uniqueKeysWithValues: Span.allCases.flatMap { [($0.row, read), ($0.section, read)] })
    }
}

extension NativeAgentEngine {
    func registerKeptMemories() async {
        for (owner, surface) in [(pages, nil), (phoneMemoryPages, "ios")] as [(PartFaces, String?)] {
            await owner.register(page: "memories", contains: { KeptMemories.Span(item: $0) != nil }, item: { [self] item, request in
                try await keptSpan(item, request: request, surface: surface)
            })
        }
    }

    @concurrent func keptMemories(surface: String?, now: Date) async throws -> KeptMemories {
        KeptMemories(try await memory.activeMemories().filter { permitsMemory($0, surface: surface) }, now: now)
    }

    @concurrent private func keptSpan(_ item: String, request: FaceReadRequest, surface: String?) async throws -> PartFace {
        guard let span = KeptMemories.Span(item: item) else {
            throw PartCallError(code: "item_unavailable", message: "Memories has no such part.")
        }
        let kept = try await keptMemories(surface: surface, now: Date()), records = kept.spans[span] ?? [], revision = kept.revision(of: span)
        guard request.cursor == nil || request.revision == revision else {
            throw PartCallError(code: "collection_changed", message: "What I remember changed; read it again.")
        }
        guard let start = Int(request.cursor ?? "0"), (0...records.count).contains(start) else {
            throw PartCallError(code: "invalid_cursor", message: "The cursor is outside what I remember.")
        }
        let end = min(records.count, start + KeptMemories.page)
        let rows = try await keptRows(Array(records[start..<end]))
        let more = end < records.count
            ? PartFace.More(next: String(end), total: records.count, revision: revision, read: .init("memory.list"), follows: true) : nil
        return PartFace(sections: [.init(id: span.section, style: .list, rows: rows, more: more, revision: revision)])
    }
}

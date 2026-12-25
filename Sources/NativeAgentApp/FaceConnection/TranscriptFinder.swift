import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `TranscriptFinder.swift` | `TranscriptFinder`: one whole conversation as the words its transcript shows, built from the same rows and blocks the window prints, published whole by the newest read only (`LatestRead`) and read again only where it changed; the places the asked words stand in its finished part, kept while the words are, typing more searching only what the wider words found, and in the reply being written, built from its row each time |

actor TranscriptFinder {
    struct Source: Sendable {
        let input: TranscriptPressInput<HeldRow>
        let attachments: [FaceResolvedAttachment]
        let things: [String: [FaceResolvedAttachment]]
        let away: Set<String>
    }

    private struct Entry {
        let block: TranscriptBlock
        let row: String
        let text: TranscriptFindText
    }

    private struct Document {
        var entries: [Entry] = []
        var writing = 0
    }

    private struct Search {
        let id = UUID()
        let words: FindWords
        var found: [(entry: Int, count: Int)] = []
        var newer = 0
    }

    private let reads = LatestRead()
    private let cache = TranscriptBuildCache<HeldRow>()
    private var document = Document()
    private var search: Search?

    func read(_ load: @Sendable () async throws -> Source) async throws -> Bool {
        var published = false
        _ = try await reads.read({ prepare(try await load()) }, publish: { next in
            document = next
            search = nil
            published = true
        })
        return published
    }

    func close() {
        reads.write {
            document = Document()
            search = nil
        }
    }

    func answer(_ ask: TranscriptFindAsk, _ words: FindWords, writing: HeldRow?) -> TranscriptFindAnswer {
        let search = searched(words)
        let written = Self.blocks(of: writing).compactMap { block -> TranscriptFindAnswer.Hit? in
            guard let text = TranscriptFindText(block) else { return nil }
            let count = text.count(of: words)
            return count == 0 ? nil : .init(message: block.messageID, block: block.id, part: text.part, count: count)
        }
        let finished = ask.known == search.id ? nil : TranscriptFindAnswer.Finds(search.found.reversed().map { found in
            let entry = document.entries[found.entry]
            return .init(message: entry.row, block: entry.block.id, part: entry.text.part, count: found.count)
        })
        return TranscriptFindAnswer(id: search.id, finished: finished, writing: .init(written.reversed()), newer: search.newer)
    }

    private func searched(_ words: FindWords) -> Search {
        if let search, search.words == words { return search }
        var next = Search(words: words)
        func check(_ entry: Int) {
            let count = document.entries[entry].text.count(of: words)
            guard count > 0 else { return }
            next.found.append((entry, count))
            if entry >= document.writing { next.newer += 1 }
        }
        if let search, words.narrows(search.words) {
            for hit in search.found { check(hit.entry) }
        } else {
            for entry in document.entries.indices { check(entry) }
        }
        search = next
        return next
    }

    private static func blocks(_ input: TranscriptPressInput<HeldRow>, cache: TranscriptBuildCache<HeldRow>) -> [TranscriptBlock] {
        TranscriptBuilder.build(TranscriptThread(groups: input.groups, face: input.face, cards: { input.cards[$0] ?? [] }, faceEpoch: input.faceEpoch,
                                                 door: input.door), cache: cache).blocks
    }

    private static func blocks(of row: HeldRow?) -> [TranscriptBlock] {
        guard let row else { return [] }
        return blocks(TranscriptPressInput(session: row.record.sessionId ?? "", presentation: "conversation",
            stretches: [HeldStretch(apart: 0, rows: [row])], openingParagraphs: 1), cache: TranscriptBuildCache()).filter { $0.messageID == row.id }
    }

    private func prepare(_ source: Source) -> Document {
        let input = source.input
        let blocks = Self.blocks(input, cache: cache)
        let kept = Dictionary(document.entries.map { ($0.block.id, $0) }, uniquingKeysWith: { first, _ in first })
        let resolved = Dictionary(source.attachments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = Set(input.groups.lazy.flatMap(\.messages).map(\.id))
        var next = Document()
        var writing: Int?
        var row = blocks.first { rows.contains($0.messageID) }?.messageID ?? ""
        for block in blocks {
            if rows.contains(block.messageID) { row = block.messageID }
            if let live = input.liveID, block.messageID == live {
                writing = writing ?? next.entries.count
                continue
            }
            if let text = words(of: block, kept: kept[block.id], resolved: resolved[block.id], source) {
                next.entries.append(Entry(block: block, row: row, text: text))
            }
        }
        next.writing = writing ?? next.entries.count
        return next
    }

    private func words(of block: TranscriptBlock, kept: Entry?, resolved: FaceResolvedAttachment?, _ source: Source) -> TranscriptFindText? {
        if case .attachment(let ref) = block.kind {
            if case .shown = ref { return TranscriptFindText(things: ref.chosen(among: source.things[block.id] ?? [])) }
            if let resolved {
                return TranscriptFindText(ref, resolved: resolved, away: resolved.view.map { source.away.contains($0.view.showing) } ?? false)
            }
        }
        if let kept, kept.block.kind == block.kind { return kept.text }
        return TranscriptFindText(block)
    }
}

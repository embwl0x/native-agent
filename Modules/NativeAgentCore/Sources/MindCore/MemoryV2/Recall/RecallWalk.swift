import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `RecallWalk.swift` | `RecallCursor`, `RecallWalk`: one ranking read into places from the last memory shown, memories close to a place's first following it in their own words |

package struct RecallCursor: Sendable {
    let score: Double
    let id: String

    var text: String { "\(score)|\(id)" }

    init(_ hit: ScoredMemoryRecord) {
        score = hit.score
        id = hit.record.id
    }

    package init?(_ text: String) {
        let parts = text.split(separator: "|", maxSplits: 1)
        guard parts.count == 2, let score = Double(parts[0]), score.isFinite else { return nil }
        self.score = score
        id = String(parts[1])
    }
}

struct RecallPage: Sendable {
    var hits: [(memory: ScoredMemoryRecord, passage: String?, closeTo: String?)] = []
    var next: RecallCursor?
    var withheld = 0
}

struct RecallWalk {
    let ranking: [MemoryStorage.RankedMemory]
    let surface: String?
    let persona: String?
    let past: Bool
    let closeMark: Double?
    var gone: Set<String> = []

    func page(after last: RecallCursor?, places limit: Int) -> RecallPage {
        let start = last.map { last in
            ranking.firstIndex { $0.memory.id == last.id }.map { $0 + 1 }
                ?? ranking.firstIndex { ($0.similarity, last.id) < (last.score, $0.memory.id) } ?? ranking.count
        } ?? 0
        let now = Date()
        var page = RecallPage(), seen: Set<String> = [], end: RecallCursor?
        var places: [(vector: VectorMath.CosineQuery, hits: [(memory: ScoredMemoryRecord, passage: String?, closeTo: String?)])] = []
        for ranked in ranking[start...] {
            let hit = ScoredMemoryRecord(record: MemoryRecord(stored: ranked.memory), score: ranked.similarity)
            guard !gone.contains(hit.record.id), MemoryRecallScoring.hasStarted(validFrom: hit.record.validFrom, at: now),
                  MemoryRecordDisclosurePolicy.classify(hit.record, at: now, past: past)?.permits(surface: surface, personaID: persona) == true else {
                page.withheld += 1
                continue
            }
            if let closeMark, let place = places.firstIndex(where: { $0.vector.score(ranked.memory.embedding) >= closeMark }) {
                places[place].hits.append((hit, ranked.passage, places[place].hits[0].memory.record.id))
            } else {
                guard closeMark != nil || seen.insert(MemoryStorage.sameWordsKey(hit.record.text)).inserted else { continue }
                guard places.count < limit else {
                    page.next = end
                    break
                }
                places.append((VectorMath.CosineQuery(closeMark == nil ? nil : ranked.memory.embedding), [(hit, ranked.passage, nil)]))
            }
            end = RecallCursor(hit)
        }
        page.hits = places.flatMap(\.hits)
        return page
    }
}

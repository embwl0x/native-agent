import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `REMConsolidator+GrowthEviction.swift` | `REMConsolidator`: `runGrowthEviction` rests the oldest approved lessons and undertaken ways of being once GROWTH holds too many; `retireRestedLessons` keeps a rested lesson from being offered again |

extension REMConsolidator {

    func runGrowthEviction(proposalRows: [REMProposalRow]? = nil) async throws -> Int {
        let proposalRows = try proposalRows ?? REMProposalStore(dataRoot: dataRoot).loadAllStrictly()
        let mind = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        guard let growth = try await mind.selfText(document: "GROWTH") else { return 0 }
        let undertaken = try await mind.selfInMind(persona: SelfInMind.canonical)
            .filter { $0.document == "GROWTH" && $0.origin?.hasPrefix(SelfInMind.undertakenPrefix) == true }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let memory = MemoryStore.resolvedOwner(dataRoot: dataRoot)
        let cap = REMConstants._REM_APPROVED_GROWTH_CHAR_CAP
        var left = 0
        for lesson in Self.restingLessons(in: growth, proposalRows: proposalRows, undertaken: undertaken) {
            try Task.checkCancellation()
            let rested: SelfInMind.Rested
            do {
                rested = try await memory.rest(
                    document: "GROWTH", passage: lesson,
                    because: "the night rested the oldest lessons once they passed \(cap) characters",
                    by: .agent,
                    context: MemoryWriteContext(turn: nil, senseReads: nil, telling: MemoryRoot.Telling(how: .inferred)))
            } catch let refusal as ToolFailureError where refusal.effects == .none {
                continue
            } catch {
                if left > 0, !(error is CancellationError) { break }
                throw error
            }
            left += (rested.change.before?.count ?? 0) - (rested.change.after?.count ?? 0)
            _ = try await Self.retireRestedLessons(rested.change, because: "the night rested it", dataRoot: dataRoot, rows: proposalRows)
        }
        return left
    }

    @discardableResult
    static func retireRestedLessons(
        _ change: SelfInMind.Change, because: String, dataRoot: URL, rows: [REMProposalRow]? = nil
    ) async throws -> [REMProposalRow] {
        let before = change.before ?? "", after = change.after ?? ""
        let retired = try (rows ?? REMProposalStore(dataRoot: dataRoot).loadAllStrictly()).filter { row in
            let lesson = row.proposalText.trimmingCharacters(in: .whitespacesAndNewlines)
            return row.status == "approved" && REMProposalStore.supportsProposalTarget(row.targetDoc) && !lesson.isEmpty
                && REMGrowthWriter.containsEntryParagraph(before, lesson) && !REMGrowthWriter.containsEntryParagraph(after, lesson)
        }
        for row in retired {
            try await REMTombstoneStore(dataRoot: dataRoot).record(row, reason: "rested: " + because)
        }
        return retired
    }

    private static func restingLessons(in body: String, proposalRows: [REMProposalRow], undertaken: [String]) -> [String] {
        let approvedRows = proposalRows
            .filter { $0.status == "approved" && REMProposalStore.supportsProposalTarget($0.targetDoc) }
        let approved: [String] = approvedRows.map { $0.proposalText.trimmingCharacters(in: .whitespacesAndNewlines) }
        let held: [String] = (approved + undertaken).filter { !$0.isEmpty }
        var found = Set<Range<String.Index>>()
        for words in held { found.formUnion(REMGrowthWriter.entryParagraphRanges(body, words)) }
        let lessons: [Range<String.Index>] = found.sorted { (first: Range<String.Index>, second: Range<String.Index>) -> Bool in
            if first.lowerBound == second.lowerBound { return first.upperBound > second.upperBound }
            return first.lowerBound < second.lowerBound
        }
        guard lessons.map({ String(body[$0]) }).joined().count > REMConstants._REM_APPROVED_GROWTH_CHAR_CAP else { return [] }
        guard var range = lessons.first else { return [] }
        var resting = [range]
        for next in lessons.dropFirst() {
            if body[range].count >= REMConstants._REM_GROWTH_EVICT_CHARS { break }
            guard next.lowerBound >= range.upperBound else { continue }
            guard body[range.upperBound..<next.lowerBound].allSatisfy(\.isWhitespace) else { break }
            range = range.lowerBound..<next.upperBound
            resting.append(next)
        }
        return resting.map { String(body[$0]) }
    }
}

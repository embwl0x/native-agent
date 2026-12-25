import DeskCore
import Foundation
import MindCore
import SenseCore
// Blueprint: | `KnowHow+Hands.swift` | A hand is measured as a lesson is: how often the act it stands before still failed the way it is about, or by the hand's own fault, against the same act made without one; and which lessons a standing hand carries, so they are not told beside the act |

extension KnowHow {
    static func carried(dataRoot: URL) throws -> Set<String> {
        try Set(ToolDispatcher.checkedAuthoredCatalog(dataRoot: dataRoot).get().hands.values.flatMap(\.lessons))
    }

    static func hands(dataRoot: URL, through: Date) async throws -> [(hand: Hand, proof: Proof)] {
        let hands = try ToolDispatcher.checkedAuthoredCatalog(dataRoot: dataRoot).get().hands
        guard !hands.isEmpty else { return [] }
        let written = try await MemoryStore.resolvedStorage(dataRoot: dataRoot).dreamLessonsWritten().compactMap { row in
            failure(in: row.from).map { (id: MemoryStorage.contextRecordID(row.id), failure: $0) }
        }
        let tried = try await ExperienceStore.at(dataRoot).tried(through: through) { hands[ToolNameAliases.actionKey($0)] != nil }
        let acts = Dictionary(grouping: tried) { ToolNameAliases.actionKey($0.action) }
        return hands.values.sorted { $0.verb < $1.verb }.map { hand in
            let learned = written.filter { hand.lessons.contains($0.id) && $0.failure.act == hand.verb }.map(\.failure.code)
            let codes = hand.codes.isEmpty ? Set(learned) : hand.codes
            func tally(_ taken: (ExperienceStore.Tried) -> Bool) -> ExperienceStore.Tries {
                (acts[hand.verb] ?? []).filter(taken).reduce(into: .init()) { tries, act in
                    tries.count += 1
                    if act.failed, codes.isEmpty || act.code == Hand.failed || act.code.map(codes.contains) == true { tries.failed += 1 }
                }
            }
            return (hand, Proof(lesson: hand.id, failure: .init(act: hand.verb, code: codes.isEmpty ? "any failure" : codes.sorted().joined(separator: ", ")),
                                without: tally { $0.hand == nil }, beside: tally { $0.hand == hand.mark }, earlier: 0, hand: hand.name))
        }
    }
}

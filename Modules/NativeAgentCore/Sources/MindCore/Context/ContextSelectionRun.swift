import Foundation
import NativeAgentCore
// Blueprint: | `ContextSelectionRun.swift` | One selection in progress over the mind table: what may be shown, what the question's words and vectors touched, and what was picked, held by row |

final class ContextSelectionRun {
    let need: NeedSignal
    let generation: ContextStoredGeneration
    let table: ContextMindTable
    let scope: ContextCorrectionScope.TurnScope
    var decisions: [ContextEligibilityDecision] = []
    var eligible: [Bool]
    var scorable: [Bool]
    var mandatoryIDs: Set<ContextAtomID> = []
    var mandatoryRows: [Int] = []
    var mandatoryCharacters = 0
    var withheldAgreements: [ContextAtomID: String] = [:]
    var scores: [ContextCandidateScoreFeatures?] = []
    var reranked: [Int: ContextCandidateScoreFeatures] = [:]
    var rankedRows: [Int] = []
    var touch: ContextSelector.MemoryTouch
    var flooredCount = 0
    var cleared: Set<Int> = []
    var memoryRecall: [ContextMemoryRecallScore] = []
    var memoryPicks: [Int] = []
    var effectiveMemoryRowLimit: Int?
    var selectedItems: [ContextPacketItem] = []
    var selectedIDs = Set<ContextAtomID>()
    var selectionOrdinals: [ContextAtomID: Int] = [:]
    var candidateRows = Set<Int>()
    var usedCharacters = 0

    init(need: NeedSignal, generation: ContextStoredGeneration, table: ContextMindTable) {
        self.need = need
        self.generation = generation
        self.table = table
        scope = ContextCorrectionScope.TurnScope(need)
        let none = [Bool](repeating: false, count: table.slots)
        eligible = none
        scorable = none
        touch = ContextSelector.MemoryTouch(slots: table.slots)
    }

    func atom(_ row: Int) -> ContextStoredAtom { table[row].atom }
    func id(_ row: Int) -> ContextAtomID { table[row].atom.draft.id }
}

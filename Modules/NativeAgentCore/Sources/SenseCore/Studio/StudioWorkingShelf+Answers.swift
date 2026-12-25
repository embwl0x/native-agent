import PersistenceCore
// Blueprint: | `StudioWorkingShelf+Answers.swift` | The private shelf as the agent reads it: each chosen sentence with its corrections, whether its entry still stands and the work it opens |

package struct ShelfReading: DoorAnswer {
    package let slots: [ShelfSlot]
}

package struct ShelfSlot: DoorAnswer {
    let entryID: String
    var title: String?
    var selectedSentence: String?
    var quoteField: String?
    var limitation: String?
    let entryAvailability: String
    var selectedSentenceStatus: String?
    var selectedSentenceAsCorrected: String?
    var selectedSentenceAmendment: StudioAmendment?
    var correction: String?
    var correctedOn: String?
    var correctionReason: String?
    var entryResponseAsCorrected: String?
    var correctionsUnreadable: Bool?
    var correctionsNote: String?
    var workRefs: [ShelfWork]?
    var consultAvailability: String?
}

struct ShelfWork: DoorAnswer {
    let ref: String
    let source: String
    let availability: String
}

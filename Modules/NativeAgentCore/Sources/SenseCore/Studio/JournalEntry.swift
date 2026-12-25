import PersistenceCore
// Blueprint: | `JournalEntry.swift` | A Studio journal entry and a filed consult as the agent writes, recalls and corrects them |

package struct JournalEntry: DoorThing {
    package static let kind = "journal_entry"

    package let id: String
    package let work: StudioWork
    package let response: String?
    package let responseAsCorrected: String?
    package let stance: JournalStance
    package let encounteredAt: String
    package let recordedAt: String
    package let reception: StudioReception?
    package let artifactRefs: [String]?
    package let origin: JournalOrigin
    package let relations: [JournalRelation]?
    package let tags: [String]?
    package let amendments: [StudioAmendment]?
    package let correctionsUnreadable: Bool?
    package let correctionsNote: String?
    package let canonChoice: String?

    package init(_ entry: StudioJournalEntry, canonChoice: String?) {
        self.canonChoice = canonChoice
        id = entry.id
        work = entry.work
        response = entry.response
        responseAsCorrected = entry.amendments.isEmpty ? nil : entry.responseAsCorrected
        stance = JournalStance(kind: entry.stance.kind.rawValue, reason: entry.stance.reason)
        encounteredAt = entry.encounteredAt
        recordedAt = entry.recordedAt
        reception = entry.reception.isEmpty ? nil : entry.reception
        artifactRefs = entry.artifactRefs.isEmpty ? nil : entry.artifactRefs
        origin = JournalOrigin(kind: entry.origin.kind.rawValue, ref: entry.origin.ref)
        relations = entry.relations.isEmpty ? nil : entry.relations.map { JournalRelation(kind: $0.kind.rawValue, entryID: $0.entryId) }
        tags = entry.tags.isEmpty ? nil : entry.tags
        amendments = entry.amendments.isEmpty ? nil : entry.amendments
        correctionsUnreadable = entry.correctionsUnreadable ? true : nil
        correctionsNote = entry.correctionsUnreadable
            ? "journal/amendments.jsonl is damaged, so this response may have been corrected in ways not shown here" : nil
    }
}

package struct JournalStance: DoorAnswer {
    package let kind: String
    package let reason: String?
}

package struct JournalOrigin: DoorAnswer {
    package let kind: String
    package let ref: String?
}

package struct JournalRelation: DoorAnswer {
    package let kind: String
    package let entryID: String
}

package struct ConsultEntry: DoorThing {
    package static let kind = "consult"

    package let id: String
    package let question: String
    package let descriptionOnly: Bool
    package let artifactRefs: [String]
    package let description: String?
    package let portionAvailable: String?
    package let projectContext: String?
    package let stage: String?
    package let constraints: String?
    package let priorDiscussion: String?
    package let filedAt: String
    package let detail: String?

    package init(_ consult: StudioConsult, detail: String? = nil) {
        id = consult.id
        question = consult.question
        descriptionOnly = consult.descriptionOnly
        artifactRefs = consult.artifactRefs
        description = consult.description
        portionAvailable = consult.portionAvailable
        projectContext = consult.projectContext
        stage = consult.stage
        constraints = consult.constraints
        priorDiscussion = consult.priorDiscussion
        filedAt = consult.filedAt
        self.detail = detail
    }
}

import PersistenceCore
// Blueprint: | `TurnRecordEntry.swift` | `TurnRecordEntry`: a turn's record as turn.record answers it (`TurnReading`), its steps numbered with the outcomes their receipts gave |

struct TurnReading: DoorAnswer {
    let result: TurnRecordEntry
    let detail: String
}

struct TurnRecordEntry: Codable, Sendable {
    let turn: String
    let sessionID: String
    let state: String
    let phase: String?
    let answering: String?
    let doing: String?
    let elapsed: Int?
    let steps: [Step]
    let earlierSteps: Int?
    let startedAt: String?
    let endedAt: String?
    let movedAt: String
    let readAt: String

    struct Step: Codable, Sendable {
        let id: String
        let n: Int
        let text: String
        let state: String
        let said: String
        let title: String?
        let startedAt: String?
        let elapsed: Int?
    }
}

import PersistenceCore
// Blueprint: | `FindAnswer.swift` | `FindAnswer`: the actions, pages and items one intent found |

struct FindAnswer: DoorAnswer {
    var find: String
    var actions: [JSONValue] = []
    var pages: [String] = []
    var readNext: [JSONValue] = []
    var disabled: [JSONValue]?
    var note: String?
    var matchedActions = 0
    var shownActions = 0
    var schemaGaps: [JSONValue] = []
    var reason: String?
    var message: String?
}

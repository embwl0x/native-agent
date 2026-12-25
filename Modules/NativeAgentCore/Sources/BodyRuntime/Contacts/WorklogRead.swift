import PersistenceCore
// Blueprint: | `WorklogRead.swift` | A contact's own worklog as it is read: dated leads, or one entry whole in the shape its writer gave it |

struct WorklogRead: DoorAnswer {
    struct Entry: DoorAnswer {
        let time: String
        let summary: String
        let kind: String
        let cut: Bool?
        let refs: [String]?
        let readWith: ActionCall
    }

    var entries: [Entry]? = nil
    var entry: JSONValue? = nil
    let hasMore: Bool
    var detail: String? = nil
    var coverage: String? = nil
    let agent: String
    var untrustedRemoteData = true
}

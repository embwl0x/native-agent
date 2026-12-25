import PersistenceCore
// Blueprint: | `SurfaceLayoutStore+Answers.swift` | What `layout.read` and `layout.write` answer |

struct LayoutAnswer: DoorAnswer {
    let layout: JSONValue
    let version: String
    let showing: String?
    let blocks: [String: String]
    let profiles: String
    let previous: JSONValue?
    let path: String
}

struct LayoutWritten: DoorAnswer {
    let changed: Bool
    let version: String
    let fieldsChanged: [String]
    let detail: String
}

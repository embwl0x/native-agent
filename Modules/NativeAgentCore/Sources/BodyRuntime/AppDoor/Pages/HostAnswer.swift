import PersistenceCore
// Blueprint: | `HostAnswer.swift` | `HostWords`, `HostChange`: what one of the app's own buttons answers; `outcome` hands a written answer to the door, which adds its status |

public struct HostWords: DoorAnswer {
    public let detail: String?

    public init(_ detail: String?) { self.detail = detail }
}

public struct HostChange: DoorAnswer {
    public let detail: String
    public let changed: Bool?

    public init(_ detail: String, changed: Bool? = nil) {
        self.detail = detail
        self.changed = changed
    }
}

extension DoorAnswer {
    public func outcome() throws -> QuietMindOutcome {
        var fields = try fields()
        let detail = fields.removeValue(forKey: "detail")?.stringValue ?? ""
        return (true, detail, fields)
    }
}

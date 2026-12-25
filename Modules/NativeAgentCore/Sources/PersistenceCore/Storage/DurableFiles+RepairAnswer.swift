// Blueprint: | `DurableFiles+RepairAnswer.swift` | `RepairAnswer`: what a repair of one of the agent's own files kept, set aside and preserved |

package struct RepairAnswer: DoorAnswer {
    package struct Piece: Codable, Sendable {
        package let name: String?
        package let row: Int?
        package let reason: String?
        package let preserved: String?

        package init(name: String?, row: Int? = nil, reason: String? = nil, preserved: String? = nil) {
            self.name = name
            self.row = row
            self.reason = reason
            self.preserved = preserved
        }
    }

    package let detail: String?
    package let kept: Int?
    package let setAside: [Piece]?
    package let preserved: String?

    package init(detail: String? = nil, kept: Int? = nil, setAside: [Piece]? = nil, preserved: String? = nil) {
        self.detail = detail
        self.kept = kept
        self.setAside = setAside
        self.preserved = preserved
    }

    package func told(wrote: Bool) throws -> JSONValue {
        try answer(status: "ok", ["effects": .string(wrote ? "occurred" : "none")])
    }
}

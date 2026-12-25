import PersistenceCore
import SenseCore
// Blueprint: | `StudioPiece+Change.swift` | What adding a piece to Make and changing one part of a piece answer with |

struct PieceAdded: DoorAnswer {
    let ref: String
    var version: Int?
    var path: String?
    var detail: String?
    var continues: String?
    var leftOut: [String]?
    var earlierLikeThis: [StudioPiece]?
}

struct PieceChange: DoorAnswer {
    let ref: String
    let id: String
    let version: Int?
    var detail: String
    var element: JSONValue?
    var over: PieceHand?
    var geometry: PieceFrame?
    var grownContainer: GrownContainer?
}

struct PieceHand: DoorAnswer {
    let by: String
    var was: JSONValue?
}

struct PieceFrame: DoorAnswer {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

struct GrownContainer: DoorAnswer {
    let id: String
    let geometry: PieceFrame
}

extension PieceChange {
    func answer(committed: [JSONValue]) throws -> JSONValue {
        try answer(status: version == nil ? "no_change" : "ok", ["effects": .string(version == nil ? "none" : "occurred"),
            "page_settlement": .object(["committed": .array(committed)])])
    }
}

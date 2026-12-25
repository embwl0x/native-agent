import PersistenceCore
// Blueprint: | `StudioPiece.swift` | A piece in Make as the agent finds, adds, reads, exports and removes it, and what a read of one gives beside it: its versions, what each came from and what became of it, its parts, or the pieces that match |

package struct StudioPiece: DoorThing {
    package static let kind = "piece"
    package static let identity = "ref"
    package static let beside = ["version": ["version", "of"]]

    package let ref: String
    package var version: Int?
    package var name: String?
    package var kind: String?
    package var path: String?
    package var filename: String?
    package var created: String?
    package var versionCount: Int?
    package var `for`: PiecePurpose?
    package var landed: String?
    package var madeBy: String?
    package var personEditOf: Int?
    package var askedFor: String?
    package var matchedVersion: Int?
    package var matchedPath: String?
    package var leftOut: [String]?
    package var detail: String?

    package init(ref: String, version: Int? = nil, path: String? = nil, detail: String? = nil) {
        self.ref = ref
        self.version = version
        self.path = path
        self.detail = detail
    }
}

package struct PiecePurpose: DoorAnswer {
    let words: String?
    let deskItem: String?
    let sessionID: String?
    let day: String?
}

package struct PieceReading: DoorAnswer {
    var ref: String?
    var version: Int?
    var name: String?
    package var evidence: [JSONValue]?
    var parts: [JSONValue]?
    var partsCount: Int?
    var nextFrom: Int?
    var view: JSONValue?
    var partsDetail: String?
    var versions: [PieceVersion]?
    var versionsCount: Int?
    var `for`: PiecePurpose?
    var landed: String?
    var chosenVersion: Int?
    var takes: [PieceVersion]?
    var takesCount: Int?
    var said: [String]?
    var columns: String?
    var seconds: Double?
    var items: [StudioPiece]?
    var total: Int?
    var detail: String?
    var unread: [StudioPiece]?
}

struct PieceVersion: DoorAnswer {
    let version: Int
    let path: String
    let created: String
    let changed: String?
    let prompt: String?
    let model: String?
    let madeBy: String?
    let madeFrom: PieceMaking?
    let madeAt: String?
    let evidence: String?
    let sources: [PieceSource]?
    let changedBy: String?
    let personEditOf: Int?
    let landed: [PieceLanding]?
}

struct PieceMaking: DoorAnswer {
    let pictures: [PiecePicture]?
    let size: String?
    let quality: String?
    let format: String?
    let background: String?
    let action: String?
    let cameOutSize: String?
    let cameOutFormat: String?
    let notAsAsked: [String]?
}

struct PiecePicture: DoorAnswer {
    let name: String
    let ref: String?
    let version: Int?
    var path: String?
    var gone: Bool?
    var unreadable: String?
}

struct PieceSource: DoorAnswer {
    let name: String
    let path: String
    let from: String
}

struct PieceLanding: DoorAnswer {
    let act: String
    let times: Int
    let last: String
}

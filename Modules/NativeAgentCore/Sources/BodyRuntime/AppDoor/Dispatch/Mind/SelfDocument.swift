import PersistenceCore
// Blueprint: | `SelfDocument.swift` | `SelfDocument`: a document of the self as every action that reads, rewrites, adds to or rests a passage of one answers it |

struct SelfDocument: DoorThing {
    static let kind = "self_document"
    static let identity = "kind"

    struct StillRecalled: Codable, Sendable {
        let id: String
        let why: String
    }

    struct Undertaking: Codable, Sendable {
        let paragraph: Int
        let occasion: String
        let clause: String
    }

    let kind: String
    var undertakings: [Undertaking]?
    var content: String?
    var truncated: Bool?
    var sizeBytes: Int?
    var contentDigest: String?
    var bytesWritten: Int?
    var bytesAppended: Int?
    var bytesRested: Int?
    var memoryId: String?
    var heldSince: String?
    var heldFrom: [String]?
    var stillRecalled: [StillRecalled]?
    var retired: [String]?
    var retireFailed: String?
}

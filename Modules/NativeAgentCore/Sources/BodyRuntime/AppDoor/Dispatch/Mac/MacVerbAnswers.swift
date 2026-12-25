import MacNerves
import PersistenceCore
// Blueprint: | `MacVerbAnswers.swift` | What a look, an act, a wait, a point and a saved screenshot answer |

struct MacLook: DoorAnswer {
    var text: String?
    var note: String?
    var name: String?
    var width: Int?
    var height: Int?
    var imagePixels: Bool?
    var capturedAt: String?
    var image: JSONValue?
    var partial: Bool?
    var detail: JSONValue?
    var senseProvenance: String?
}

struct MacActed: DoorAnswer {
    let came: String
    let text: String
    let detail: JSONValue?
}

struct MacSaid: DoorAnswer {
    let text: String
    let detail: JSONValue?
}

struct ScreenshotSaved: DoorAnswer {
    let path: String
    let pictures: [PictureFile]
    let detail: String
}

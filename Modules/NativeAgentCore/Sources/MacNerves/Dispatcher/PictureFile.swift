import Foundation
import PersistenceCore
// Blueprint: | `PictureFile.swift` | `PictureFile`: a picture on this Mac, as every action that takes, makes or receives one answers it |

public struct PictureFile: DoorThing {
    public static let kind = "picture"
    public static let identity = "path"

    public let path: String
    public let mime: String?
    public let width: Int?
    public let height: Int?
    public let byteSize: Int?
    public let shownToModel: Bool?
    public let visionNote: String?

    public init(path: String, mime: String? = nil, width: Int? = nil, height: Int? = nil, byteSize: Int? = nil,
                shown: (shown: Bool, note: String)? = nil) {
        self.path = path
        self.mime = mime
        self.width = width
        self.height = height
        self.byteSize = byteSize
        shownToModel = shown?.shown
        visionNote = shown?.note
    }
}

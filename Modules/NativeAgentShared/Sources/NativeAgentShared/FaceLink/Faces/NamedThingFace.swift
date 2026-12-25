import Foundation
// Blueprint: | `NamedThingFace.swift` | The one thing the user's words name, as it stands: the name as they wrote it, the card's line, where it opens, whether it waits on the user, and a made piece's newest version for its picture |

public struct NamedThingFace: Codable, Sendable, Equatable {
    public var name: String
    public var line: String
    public var link: String
    public var waits: Bool
    public var piece: FaceMakeVersion?
    public init(name: String, line: String, link: String, waits: Bool = false, piece: FaceMakeVersion? = nil) {
        self.name = name
        self.line = line
        self.link = link
        self.waits = waits
        self.piece = piece
    }
}

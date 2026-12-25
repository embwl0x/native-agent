import Foundation
// Blueprint: | `TalkSitting.swift` | `TalkSitting`: one sitting of a conversation seen from above: the message it opens at and where that stands in the whole of it, when it began, the words it is known by and whether the user said them, and the pictures made in it, a few of them and how many more |

public struct TalkSitting: Codable, Equatable, Identifiable, Sendable {
    public static let pictureLimit = 6
    public static let wordLimit = 180

    public var id: String
    public var row: Int
    public var began: Date
    public var words: String
    public var isUsers: Bool
    public var pictures: [FaceResolvedAttachment]
    public var morePictures: Int

    public init(id: String, row: Int, began: Date, words: String, isUsers: Bool, pictures: [FaceResolvedAttachment], morePictures: Int) {
        (self.id, self.row, self.began, self.words, self.isUsers) = (id, row, began, words, isUsers)
        (self.pictures, self.morePictures) = (pictures, morePictures)
    }

    public static func read(at row: Int, in sittings: [TalkSitting]) -> TalkSitting? {
        sittings.last { $0.row <= row } ?? sittings.first
    }
}

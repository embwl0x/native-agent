import PersistenceCore
// Blueprint: | `PhotoEntry.swift` | `PhotoEntry`: a photo or video in Photos; `PhotosAnswer`: how many there are, and the page of them that was read |

struct PhotoEntry: DoorThing {
    static let kind = "photo"

    struct Place: Codable, Sendable {
        let latitude: Double
        let longitude: Double
    }

    let id: String
    let date: String?
    let mediaType: String
    let width: Int
    let height: Int
    let favorite: Bool
    let location: Place?
}

struct PhotosAnswer: DoorAnswer {
    var count: Int
    var total: Int?
    var photos: [PhotoEntry]?
    var hasMore: Bool?
    var nextOffset: Int?
    let limitedAccess: Bool
    let coverage: String
}

// Blueprint: | `FaceDestination.swift` | Destination identity and target item |

public struct FaceDestination: Codable, Sendable, Equatable {
    public var page: String
    public var item: String?
    public var session: String?
    public var message: String?
    public init(page: String, item: String?, session: String?, message: String?) {
        self.page = page
        self.item = item
        self.session = session
        self.message = message
    }
}

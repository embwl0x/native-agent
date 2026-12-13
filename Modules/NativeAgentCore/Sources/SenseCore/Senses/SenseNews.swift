import Foundation
import PersistenceCore
// Blueprint: | `SenseNews.swift` | Sense source change and generation notice |

public struct SenseNews: Codable, Sendable, Hashable {
    public var id: UUID = UUID()
    public var senseID: String
    public var version: Int
    public var address: String
    public var summary: String
    public var at: Date
    public var observationID: String?
    public var changeID: String?
    public var watch: String?

    public init(senseID: String, version: Int, address: String, summary: String, at: Date,
                observationID: String? = nil, changeID: String? = nil, watch: String? = nil) {
        self.senseID = senseID; self.version = version; self.address = address; self.summary = summary; self.at = at
        self.observationID = observationID
        self.changeID = changeID
        self.watch = watch
    }
}

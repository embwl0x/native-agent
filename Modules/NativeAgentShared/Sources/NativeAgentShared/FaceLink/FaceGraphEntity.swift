import Foundation
// Blueprint: | `FaceGraphEntity.swift` | Graph entity identity, detail, weight and last observation |

public struct FaceGraphEntity: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var kind: String
    public var detail: String?
    public var weight: Double?
    public var lastSeen: Date?
    public init(id: String, name: String, kind: String, detail: String?, weight: Double?, lastSeen: Date? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.detail = detail
        self.weight = weight
        self.lastSeen = lastSeen
    }
}

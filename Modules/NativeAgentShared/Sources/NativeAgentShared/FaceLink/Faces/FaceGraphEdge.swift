// Blueprint: | `FaceGraphEdge.swift` | Graph edge endpoints, label and weight |

public struct FaceGraphEdge: Codable, Sendable, Equatable {
    public var from: String
    public var to: String
    public var kind: String
    public var weight: Double?
    public init(from: String, to: String, kind: String, weight: Double?) {
        self.from = from
        self.to = to
        self.kind = kind
        self.weight = weight
    }
}

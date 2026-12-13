import Foundation
// Blueprint: | `FaceEffectReceipt.swift` | Scoped renderer-effect settlement |

public struct FaceEffectReceipt: Codable, Sendable, Equatable {
    public var operation: UUID?
    public var disposition: FaceEffectDisposition
    public var reason: String?
    public init(operation: UUID?, disposition: FaceEffectDisposition, reason: String?) {
        self.operation = operation
        self.disposition = disposition
        self.reason = reason
    }
}

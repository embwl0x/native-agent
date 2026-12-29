// Blueprint: | `ContextQueryReadings.swift` | `ContextQueryReadings`: what was asked, as vectors: one for each passage of the message |

public struct ContextQueryReadings: Codable, Equatable, Sendable {
    public let message: [[Float]]

    public init(message: [[Float]]) {
        self.message = message
    }

    public var areUsable: Bool {
        guard let width = message.first?.count, width > 0 else { return false }
        return message.allSatisfy { $0.count == width && $0.allSatisfy(\.isFinite) }
    }
}

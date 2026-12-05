import Foundation
// Blueprint: | `UpdatePresentationRequest.swift` | Update operation and presentation event |

public struct UpdatePresentationRequest: Codable, Sendable, Equatable {
    public var operation: UUID
    public var event: UpdatePresentationEvent
    public init(operation: UUID, event: UpdatePresentationEvent) {
        self.operation = operation
        self.event = event
    }
}

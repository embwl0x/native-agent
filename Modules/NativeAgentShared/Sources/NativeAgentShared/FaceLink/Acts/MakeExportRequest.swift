import Foundation
// Blueprint: | `MakeExportRequest.swift` | Make reference, version and export destination |

public struct MakeExportRequest: Codable, Sendable, Equatable {
    public var reference: String
    public var version: String
    public var destination: MakeExportDestination
    public var operation: UUID
    public init(reference: String, version: String, destination: MakeExportDestination, operation: UUID) {
        self.operation = operation
        self.reference = reference
        self.version = version
        self.destination = destination
    }
}

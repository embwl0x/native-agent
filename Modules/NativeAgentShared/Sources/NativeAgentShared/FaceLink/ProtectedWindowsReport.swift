import Foundation
// Blueprint: | `ProtectedWindowsReport.swift` | Renderer-protected window inventory |

public struct ProtectedWindowsReport: Codable, Sendable, Equatable {
    public var connection: UUID
    public var windows: [ProtectedWindow]
    public init(connection: UUID, windows: [ProtectedWindow]) {
        self.connection = connection
        self.windows = windows
    }
}

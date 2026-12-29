import Foundation
// Blueprint: | `ProtectedWindowsReport.swift` | Renderer-protected window inventory and the process it speaks for |

public struct ProtectedWindowsReport: Codable, Sendable, Equatable {
    public var connection: UUID
    public var processID: Int32
    public var windows: [ProtectedWindow]
    public init(connection: UUID, processID: Int32, windows: [ProtectedWindow]) {
        self.connection = connection
        self.processID = processID
        self.windows = windows
    }
}

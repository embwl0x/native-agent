import Foundation
// Blueprint: | `SurfaceLayoutFailure.swift` | Layout repair location, detail and action |

public struct SurfaceLayoutFailure: Codable, Sendable, Equatable, LocalizedError {
    public let path: String
    public let detail: String
    public let instruction: String

    public init(path: String, detail: String, instruction: String) {
        self.path = path; self.detail = detail; self.instruction = instruction
    }

    public var errorDescription: String? { "\(path): \(detail) \(instruction)" }
}

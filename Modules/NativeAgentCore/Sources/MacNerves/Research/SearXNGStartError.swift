import Foundation
// Blueprint: | `SearXNGStartError.swift` | Local SearXNG setup failure |

public struct SearXNGStartError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

import Foundation
// Blueprint: | `CognitiveBridgeCapsuleSummary.swift` | Summarize the bridge's cognitive capsule |

public struct CognitiveBridgeCapsuleSummary: Sendable {
    public var source: String
    public var generatedAt: Date?
    public var hasBodyLine: Bool
    public var bodyLine: String?
    public var dynamicContextCharacters: Int
    public var truncated: Bool?
}

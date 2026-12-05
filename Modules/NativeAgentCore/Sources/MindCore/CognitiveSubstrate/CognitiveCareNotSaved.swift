import Foundation
// Blueprint: | `CognitiveCareNotSaved.swift` | Care persistence failure and affected identities |

public struct CognitiveCareNotSaved: Error, LocalizedError, CustomStringConvertible {
    public let detail: String
    /// Resident changes whose durability is still owed, without reapplying them.
    public let ids: [UUID]
    public init(detail: String, ids: [UUID] = []) {
        self.detail = detail
        self.ids = ids
    }
    public var description: String { "the agent's cares were not all saved: \(detail)" }
    public var errorDescription: String? { description }
}

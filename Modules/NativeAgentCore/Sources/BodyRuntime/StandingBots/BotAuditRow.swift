import Foundation
// Blueprint: | `BotAuditRow.swift` | Helper definition change evidence. |

public struct BotAuditRow: Codable, Equatable, Sendable, Identifiable {
    public enum Operation: String, Codable, Sendable { case create, update, pause, resume }
    public let id: UUID
    public let at: Date
    public let operation: Operation
    public let definition: BotDefinition
}

import Foundation
// Blueprint: | `BotDefinition+Cadence.swift` | Standing helper cadence and scheduled job timing. |

public enum BotCadence: Codable, Equatable, Sendable {
    case manual
    case interval(seconds: TimeInterval)
    case cron(expression: String)
}

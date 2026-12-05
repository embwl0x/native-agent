import PersistenceCore
// Blueprint: | `StandingBotArgs.swift` | Common argument contract for standing helper actions |

protocol StandingBotArgs: DoorArgs {}

extension StandingBotArgs {
    static var rootSchemaConstraints: [String: JSONValue] { ["additionalProperties": .bool(false)] }
    static func isTransportMetadata(_ key: String) -> Bool { key == "__session_id" || key == "session_id" }
}

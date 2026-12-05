import Foundation
// Blueprint: | `StandingBotsError.swift` | Standing helper storage and scheduling errors. |

public enum StandingBotsError: Error, Equatable {
    case invalidValue(String)
    case notFound(UUID)
    case alreadyExists(UUID)
    case staleDefinition(UUID)
    case invalidCursor
    case corruptStore(String)
}

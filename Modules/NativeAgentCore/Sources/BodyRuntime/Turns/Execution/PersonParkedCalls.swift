import Foundation
import PersistenceCore
import Synchronization
// Blueprint: | `PersonParkedCalls.swift` | `PersonParkedCalls`: the cards a call the user decided waits on, so the call resumes as the user's when the user answers |

public enum PersonParkedCalls {
    private struct Key: Hashable {
        let root: String
        let card: String
    }
    private static let parked = Mutex<[Key: (tool: String, input: [String: JSONValue])]>([:])

    public static func park(_ card: String, dataRoot: URL, tool: String, input: [String: JSONValue]) {
        parked.withLock { $0[Key(root: dataRoot.standardizedFileURL.path, card: card)] = (tool, input) }
    }

    public static func agentAnswered(_ card: String, dataRoot: URL) { _ = take(card, dataRoot: dataRoot) }

    public static func take(_ card: String, dataRoot: URL) -> (tool: String, input: [String: JSONValue])? {
        parked.withLock { $0.removeValue(forKey: Key(root: dataRoot.standardizedFileURL.path, card: card)) }
    }
}

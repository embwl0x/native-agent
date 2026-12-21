import Synchronization
import Foundation
import PersistenceCore
// Blueprint: | `PersonAct.swift` | User act evidence held for tool dispatch and delivery |

public final class PersonAct: Sendable {
    public enum By: Sendable, Equatable {
        case tap(door: String, device: String?, chat: String?, page: String, row: String)
        case card(id: String)
        case word(quote: String)
    }
    public enum Form: Hashable, Sendable { case call, folded, body, step(Int) }
    public let by: By
    public let tool: String
    public let input: [String: JSONValue]
    private let spent: Mutex<Set<Form>>

    public init(by: By, tool: String, input: [String: JSONValue], spent: Set<Form> = []) {
        self.by = by; self.tool = tool; self.input = input; self.spent = Mutex(spent)
    }

    public func covers(tool: String, input: [String: JSONValue]) -> Bool {
        guard tool == self.tool else { return false }
        guard tool == "app" else { return input == self.input }
        return Self.sameAppCall(input, self.input)
    }

    public static func sameAppCall(_ one: [String: JSONValue], _ other: [String: JSONValue]) -> Bool {
        action(one) == action(other) && (one["args"] ?? .object([:])) == (other["args"] ?? .object([:])) && one["actions"] == other["actions"]
    }

    public func admitsBody(tool: String, input: [String: JSONValue]) -> Bool {
        guard case .card = by, tool == self.tool, tool != "app",
              input.filter({ !$0.key.hasPrefix("__") }) == self.input.filter({ !$0.key.hasPrefix("__") }) else { return false }
        return spend(.body)
    }

    public func isSpent(_ form: Form) -> Bool {
        return spent.withLock { $0.contains(form) }
    }

    public func spend(_ form: Form) -> Bool {
        return spent.withLock { $0.insert(form).inserted }
    }

    public var door: String? { if case .tap(let door, _, _, _, _) = by { door } else { nil } }
    public var device: String? { if case .tap(_, let device, _, _, _) = by { device } else { nil } }
    public var chat: String? { if case .tap(_, _, let chat, _, _) = by { chat } else { nil } }
    public var words: String? { if case .word(let quote) = by { quote } else { nil } }

    private static func action(_ input: [String: JSONValue]) -> String? {
        input["action"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

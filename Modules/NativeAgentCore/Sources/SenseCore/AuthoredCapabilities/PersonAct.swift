import Synchronization
import Foundation
import PersistenceCore
// Blueprint: | `PersonAct.swift` | User act evidence held for tool dispatch and delivery |

/// The user decided this exact call: a tap on a row the stem composed (a lever, a key lever, a stem page's row, a page owner's packet),
/// the replay of a card they approved, or their own ask in a turn they started. Only the stem sets it (`PartFaces.act`'s run, the gate's
/// verified replay, the gate's reading of the user's turn); model output never can. It answers for one run of that call: the gate
/// spends it once for the call itself and once for the tool the call folds into, so the same call made again inside that run (a part's own
/// call) is judged as the agent's.
public final class PersonAct: Sendable {
    public enum By: Sendable, Equatable {
        /// A tap at one of the user's doors (`mac`, `phone`, `telegram`), on a page's row. `device` is the paired phone its router verified,
        /// or Telegram's verified sender, with `chat` the Telegram chat it came from.
        case tap(door: String, device: String?, chat: String?, page: String, row: String)
        case card(id: String)
        /// The call was made in a turn the user started at a door that is theirs; `quote` is their own message, the ask it runs on
        /// (`Turn.personsAsk`).
        case word(quote: String)
    }
    /// The forms of the call one run admits: the call as the door takes it, the tool it folds into, and each call of a list the user
    /// approved together (`app {actions:[…]}`), by its place in the list.
    public enum Form: Hashable, Sendable { case call, folded, step(Int) }
    public let by: By
    public let tool: String
    public let input: [String: JSONValue]
    private let spent: Mutex<Set<Form>>

    /// `spent` names forms already admitted (a card's replay is admitted by its verified approval, so its call form starts spent).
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

import Foundation
// Blueprint: | `SessionContextStatus.swift` | Observed provider input, turn deltas and share of the selected model's window |

public struct SessionContextStatus: Codable, Hashable, Sendable {
    public var session_id: String
    public var used_tokens: Int
    public var previous_turn_tokens: Int?
    public var turn_delta_tokens: Int?
    public var budget: Int
    public var percent: Double
    public var model: String
    public var context_loaded: Bool?
    public var context_mode: String?
    public init(session_id: String, used_tokens: Int, previous_turn_tokens: Int? = nil,
        turn_delta_tokens: Int? = nil, budget: Int, percent: Double, model: String,
        context_loaded: Bool? = nil, context_mode: String? = nil) {
        self.session_id = session_id
        self.used_tokens = used_tokens
        self.previous_turn_tokens = previous_turn_tokens
        self.turn_delta_tokens = turn_delta_tokens
        self.budget = budget
        self.percent = percent
        self.model = model
        self.context_loaded = context_loaded
        self.context_mode = context_mode
    }
}

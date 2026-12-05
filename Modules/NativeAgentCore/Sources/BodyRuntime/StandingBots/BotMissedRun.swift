import Foundation
// Blueprint: | `BotMissedRun.swift` | Evidence of a missed scheduled helper run. |

/// Record expired occurrences without retrying them; the scheduler advances to the next occurrence.
public struct BotMissedRun: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable {
        case autonomyOff, appClosed, asleep, queueBusy, overBudget, notRun
        /// Refused before any turn began; detail preserves the gate's observed reason.
        case blocked
        public var words: String {
            switch self {
            case .autonomyOff: return "Autonomy was off"
            case .appClosed: return "the app was closed"
            case .asleep: return "the Mac was asleep"
            case .queueBusy: return "the queue was busy"
            case .overBudget: return "the daily token ceiling was reached"
            case .notRun: return "not run"
            case .blocked: return "could not run"
            }
        }
    }
    public var dueAt: Date
    public var reason: Reason
    public var detail: String? = nil
    public init(dueAt: Date, reason: Reason, detail: String? = nil) {
        self.dueAt = dueAt; self.reason = reason; self.detail = detail
    }
    public var words: String {
        [reason.words, detail].compactMap { $0 }.joined(separator: ": ")
    }
}

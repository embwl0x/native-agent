import Foundation
import DeskCore
import NativeAgentCore
// Blueprint: | `PhoneTurnPresence.swift` | `PhoneTurnPresence`: one turn's events folded into its shared presentation; the phone's presence line, given only when it changes |

struct PhoneTurnPresence: Sendable {
    private var presentation = TurnPresentationReducer.initialState(at: Date())
    private var replyLength = 0
    private var shown: String?
    private let names = ShownToolNames()

    mutating func heard() -> String? { changedLine() }

    mutating func line(after event: TurnStreamEvent) -> String? {
        guard let event = SessionTurnDelivery.presented(event, names: names) else { return nil }
        if case .delta(let chunk) = event {
            let (length, overflow) = replyLength.addingReportingOverflow(chunk.utf16.count)
            if !overflow { replyLength = length }
        }
        presentation = TurnPresentationReducer.reduce(presentation, progress: event,
            accumulatedUTF16Length: replyLength, at: Date())
        return changedLine()
    }

    private mutating func changedLine() -> String? {
        let line = presentation.presenceLine
        defer { shown = line }
        return line == shown ? nil : line
    }
}

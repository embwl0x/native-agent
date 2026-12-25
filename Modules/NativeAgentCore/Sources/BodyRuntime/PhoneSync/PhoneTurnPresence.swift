import Foundation
import DeskCore
import NativeAgentCore
// Blueprint: | `PhoneTurnPresence.swift` | `PhoneTurnPresence`: one turn's events folded into its shared presentation and whether the phone's presence line changed |

struct PhoneTurnPresence: Sendable {
    private var presentation = TurnPresentationReducer.initialState(at: Date())
    private var replyLength = 0
    private let names = ShownToolNames()

    var line: String? { presentation.presenceLine }

    mutating func receive(_ event: TurnStreamEvent) -> Bool {
        guard let event = SessionTurnDelivery.presented(event, names: names) else { return false }
        let before = line
        if case .delta(let chunk) = event {
            let (length, overflow) = replyLength.addingReportingOverflow(chunk.utf16.count)
            if !overflow { replyLength = length }
        }
        presentation = TurnPresentationReducer.reduce(presentation, progress: event,
            accumulatedUTF16Length: replyLength, at: Date())
        return before != line
    }
}

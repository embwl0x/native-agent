import Foundation
// Blueprint: | `ConversationTrip.swift` | When each step of one message's way happened, from the press to the answer drawn on this phone |

struct ConversationTrip: Identifiable, Equatable, Sendable {
    let id: String
    let pressed: Date
    let saved: Date?
    let taken: Date?
    let firstWord: Date?
    let finished: Date?
    let drawn: Date?

    var line: String {
        [("in iCloud", saved), ("taken", taken), ("first word", firstWord), ("finished", finished), ("drawn here", drawn)]
            .compactMap { step, at in at.map { "\(step) \(max(0, $0.timeIntervalSince(pressed)).formatted(.number.precision(.fractionLength(1)))) s" } }
            .joined(separator: " \u{00B7} ")
    }
}

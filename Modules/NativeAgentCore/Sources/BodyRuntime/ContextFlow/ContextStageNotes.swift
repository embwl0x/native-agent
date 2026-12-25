import Foundation
import MindCore
import NativeAgentCore
import SenseCore
// Blueprint: | `ContextStageNotes.swift` | What one opening read has to say beside its value: its times and why recall was unavailable, spoken only when the opening takes that read |

struct ContextStageNotes: Sendable {
    var trace: ContextStageTrace
    private(set) var unavailable: [String] = []

    init(turn: Turn?) {
        trace = ContextStageTrace(turn: turn)
    }

    mutating func recallUnavailable(_ error: Error, input: String, operation: String) {
        let reason = error.localizedDescription.split(whereSeparator: \.isNewline).joined(separator: " ")
        unavailable.append("\(input): \(reason)")
        trace.setLabel(operation + ".unavailable", reason)
    }
}

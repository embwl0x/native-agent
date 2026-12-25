import SwiftUI
// Blueprint: | `TranscriptSizeCommands.swift` | The size of a conversation's words in the View menu: Bigger and Smaller while there is room in the range, and Actual size |

struct TranscriptSizeCommands: Commands {
    @AppStorage(TranscriptTextScale.defaultsKey) private var stored = 0.0
    private var size: Double { Double(TranscriptTextScale.zoom(stored)) }

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Bigger") { TranscriptTextScale.nudge(1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(size >= TranscriptTextScale.range.upperBound)
            Button("Smaller") { TranscriptTextScale.nudge(-1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(size <= TranscriptTextScale.range.lowerBound)
            Button("Actual size") { TranscriptTextScale.set(1) }
                .disabled(size == 1)
        }
    }
}

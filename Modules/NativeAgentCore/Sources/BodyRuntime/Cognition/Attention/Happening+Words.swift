import NativeAgentCore
import NativeAgentShared
// Blueprint: | `Happening+Words.swift` | Give a turn whose words the news that opened it carried |

extension Happening {
    func tell(_ turn: Turn) {
        turn.wordsRead?.bring(brought, text: [admittedWords, content, shows].compactMap { $0 }.joined(separator: "\n"))
    }
}

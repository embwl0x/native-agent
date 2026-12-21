import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+ChatHistoryGroup.swift` | ChatHistory action declarations |

extension AppActions {
    static func chatHistoryGroup() throws -> [AppAction] {
        try [
        .fold("search_chat_history", "chat", read: true, answer: ["hits"]),
        .fold("read_chat_message", "chat", read: true, answer: ["text"]),
        .fold("chat_reply", "chat"),
        .fold("tool_result_page", "*", """
            In a script this turn, an observation handle alone returns its held value. For retained results, untrusted-steered turns read \
            only their conversation's results, other turns any retained handle. \
            Bodies over 4 MiB retain the head with the cut named. Each answer's next_call is the exact call that reads on; page, query, raw \
            and select choose a read; source_continues says a source goes on past the part its answer held and names the call that reads on when there is one
            """, read: true, answer: ["sections", "matches", "content", "selected", "value"]),
        ]
    }
}

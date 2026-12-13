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
        .fold("search_chat_history", "chat", read: true),
        .fold("read_chat_message", "chat", read: true),
        .fold("chat_reply", "chat"),
        .fold("tool_result_page", "*", """
            Page a retained result without rerunning its action; untrusted-steered turns read only their conversation's results, other turns any handle. \
            Bodies over 4 MiB retain the head with the cut named. Each answer's next_call is the exact call that reads on; page, query, raw \
            and select choose a read; source_continues says a source goes on past the part its answer held and names the call that reads on when there is one
            """, read: true),
        ]
    }
}

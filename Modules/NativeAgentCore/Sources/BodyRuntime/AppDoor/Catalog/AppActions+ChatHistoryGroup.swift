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
        .fold("search_chat_history", "chat", examples: [["speaker": .string("owner")]],
              read: true, brief: "speaker:owner for the user, full:true for text", answer: ["hits", "conversations"]),
        .fold("read_chat_message", "chat", read: true, brief: "Use the exact chat.search or work.context locator", answer: ["text"]),
        .hosted("chat_reply", "chat", nil, [.required("conversation_session_id", .thing(ConversationEntry.self)),
                                            .required("last_message_id", .thing(SavedMessage.self)), .required("text")], answers: ReplySent.self),
        .fold("tool_result_page", "*", """
            Read a kept result. In a script this turn, an observation handle alone returns its held value. For retained results, untrusted-steered turns read \
            only their conversation's results, other turns any retained handle. \
            Bodies over 4 MiB retain the head with the cut named. Each answer's next_call is the exact call that reads on; page, query, raw \
            and select choose a read; source_continues says a source goes on past the part its answer held and names the call that reads on when there is one
            """, read: true, brief: "An observation handle alone in this script gives its value. next_call continues a kept result",
              answer: ["sections", "matches", "content", "selected", "value"]),
        ]
    }
}

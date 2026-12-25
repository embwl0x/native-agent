import PersistenceCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+TraceGroup.swift` | Trace action declarations including conversation and cutoff for kept calls |

extension AppActions {
    static func traceGroup() throws -> [AppAction] {
        try [
        AppAction("home.arrive", "desk", """
            Tell the agent something; from a part's run: one line for my attention, weighed by the turn program; event_key deduplicates this occurrence durably within this \
            part, otherwise the same line is offered once per local day
            """,
                  [.required("line"), .optional("event_key")], answers: HostWords.self, tool: "home_arrive", versionExempt: true),

        .fold("time_now", "*", read: true, answer: ["iso_local"],
              whole: ["iso_local": [:]]),
        .fold("context_expand", "chat", """
            Read more of what came to mind; by its offered atom id, history: id, body: joint, memory: id, a retained result: handle, or \
            kg: entity id; atoms, history: and memory: page by characters (offset/max_characters/next_offset; 12000-character cap on atoms and \
            history:), result: pages by section (page/next_page), and kg: returns the entity's default neighborhood (use graph.search for custom limits)
            """,
              [.required("atom_id"), .optional("max_characters", .integer), .optional("offset", .integer), .optional("page", .integer)], read: true,
              argumentReferences: ["message_id": .init(parameter: "atom_id", prefix: "history:", qualifiers: ["agent"]),
                                   "history": .init(parameter: "atom_id", prefix: "history:", qualifiers: ["agent"])],
              brief: "Atom, history:, body:, memory:, result: or kg: id. result: pages by section"),
        .fold("inner_state", "personality",
              "Read my inner state, from my organs' record; asked how you feel, read this first, then speak. To show it: page.show {\"page\":\"cognition\"}",
              [.optional("window_hours", .integer), .optional("detail", .options("compact", "full"))], read: true,
              brief: "Read first when asked how I feel", looked: ["generated_at"]),
        .fold("agent_introspect", "diagnostics", "Read how I am running; live runtime, provider and conversation identity",
              [.optional("detail", .options("compact", "full"))], read: true),
        .fold("recent_trace_summary", "diagnostics", """
            Read what I did: recorded events, this conversation's when there is one, otherwise everything; scope:all reads every \
            conversation and the background life. since scans the retained window. coverage counts matches and marks gaps; \
            next_call continues the page
            """, read: true, brief: "This conversation when present, scope:all includes background activity", answer: ["traces"]),
        .fold("trace_receipts", "diagnostics", """
            My dispatch outcomes, non-reads first. fields:["result","result_recovery"] for saved output
            """, read: true, brief: "Across conversations, one receipt_id or a list", answer: ["traces"]),
        .fold("trace_usage", "diagnostics", """
            My model usage by provider, purpose, model, surface, day or turn
            """, read: true, brief: "Named turn or today unless dated"),
        .fold("trace_calls", "diagnostics", read: true, answer: ["calls"]),
        ]
    }
}

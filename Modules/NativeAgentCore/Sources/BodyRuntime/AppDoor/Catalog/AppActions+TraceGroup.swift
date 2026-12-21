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
            From a part's run: one line for my attention, weighed by the turn program; event_key deduplicates this occurrence durably within this \
            part, otherwise the same line is offered once per local day
            """,
                  [.required("line"), .optional("event_key")], tool: "home_arrive", versionExempt: true),

        .fold("time_now", "*", "The date and time now: local, UTC, epoch, weekday and day of year", read: true, answer: ["iso_local"],
              whole: ["iso_local": [:]]),
        .fold("context_expand", "chat", """
            Read deeper context by its offered atom id, history: id, body: joint, memory: id, a retained result: handle, or \
            kg: entity id; atoms, history: and memory: page by characters (offset/max_characters/next_offset; 12000-character cap on atoms and \
            history:), result: pages by section (page/next_page), and kg: returns the entity's default neighborhood (use graph.search for custom limits)
            """,
              [.required("atom_id"), .optional("max_characters", .integer), .optional("offset", .integer), .optional("page", .integer)], read: true,
              argumentReferences: ["message_id": .init(parameter: "atom_id", prefix: "history:", qualifiers: ["agent"]),
                                   "history": .init(parameter: "atom_id", prefix: "history:", qualifiers: ["agent"])]),
        .fold("inner_state", "personality",
              "My inner state, from my organs' record; asked how you feel, read this first, then speak. To show it: page.show {\"page\":\"cognition\"}",
              [.optional("window_hours", .integer), .optional("detail", .options("compact", "full"))], read: true),
        .fold("agent_introspect", "diagnostics", "My live runtime, provider and conversation identity",
              [.optional("detail", .options("compact", "full"))], read: true),
        .fold("recent_trace_summary", "diagnostics", """
            Read traces from the life record. Events require a verified conversation or a nonblank session_id unless scope:all, which reads every \
            conversation and the background life. Receipts and a receipt_id span all conversations unless scoped to one. Receipt pages \
            show one line per dispatch, up to 50, with non-read actions first. since scans the retained window. coverage counts matches and marks \
            gaps; next_call continues the page.
            """,
              [.optional("view", .receiptView), .optional("effects_only", .boolean), .optional("since"), .optional("limit", .integer), .optional("before"), .optional("offset", .integer), .optional("completed_turns", .integer), .optional("kind"), .optional("name"),
                  .optional("status"), .optional("scope", .options("conversation", "all")), .optional("session_id"), .optional("turn_id"), .optional("receipt_id"), .optional("fields", .shortStrings)],
              read: true, answer: ["traces"]),
        .fold("recent_trace_summary", "diagnostics", id: "trace.model_calls", """
            Model calls: per-turn counts by purpose and rounds per turn (p50, p90) for the last 24 hours and 7 days, the top five purposes by total \
            milliseconds, and the week's five heaviest asks with their first six calls; reads retained traces without a model call
            """,
              [], input: ["view": .string("model_calls")], read: true),
        .fold("recent_trace_summary", "diagnostics", id: "trace.usage", """
            Recorded model usage: exact retained call, input, cache read/creation/write and lifetime splits, output token and duration sums by model, \
            surface, local day or turn (newest turns first, up to limit; turn_id reads one turn); reports each cache counter separately with its \
            provider semantics; since defaults to today and accepts a local date word or an ISO-8601 timestamp. Reports missing measurements and \
            retention coverage
            """,
              [.optional("since"), .optional("by", .options("model", "surface", "day", "turn")), .optional("turn_id"), .optional("limit", .integer)],
              input: ["view": .string("usage")], read: true),
        .fold("recent_trace_summary", "diagnostics", id: "trace.calls", """
            My landed calls of one action across all conversations unless scoped to one, newest first through an optional cutoff (default 1, max 20). \
            Secret, redacted or over 16 KiB args are excluded. In scripts app.past(action) gives the newest and .again(changes) repeats it
            """,
              [.required("action"), .optional("limit", .integer), .optional("before"),
               .optional("scope", .options("conversation", "all")), .optional("session_id")], input: ["view": .string("calls")], read: true,
              resultSchema: traceCallsResultSchema, answer: ["calls"]),
        ]
    }

    private static let traceCallsResultSchema: JSONValue = {
        let string = ToolSchema.strSchema()
        return nestedResultReceipt(resultObject([
            "status": string, "action": string,
            "calls": resultArray(resultObject(["action": string, "args": .object(["type": .string("object")]), "at": string])),
            "why": string,
        ]))
    }()
}

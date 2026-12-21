import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+AgentGroup.swift` | Agent action declarations |

extension AppActions {
    static func agentGroup() throws -> [AppAction] {
        try [
        .fold("agent_contacts", "agents", read: true),
        .fold("agent_message", "agents", subject: ["agent"], argumentNames: ["agent": ["to"]], answer: ["reply"],
              whole: ["reply": ["reply_truncated": .bool(false), "completed": .bool(true)]]),
        .fold("agent_read", "agents", read: true, answer: ["session_history", "exchanges", "reply", "conversation"],
              whole: ["reply": ["reply_truncated": .bool(false), "completed": .bool(true)]]),
        AppAction("codex.sessions", "agents", "Find local Codex chats by title or list recent sessions across projects, with exact thread IDs",
                  [.optional("agent"), .optional("search"), .optional("archived", .boolean), .optional("limit", .integer), .optional("cursor")],
                  capabilities: [.toolCall, .appDataRead, .processSpawn], warn: """
                      Omit agent for the one connected Codex. Up to 25 chats. Read one with codex.read. Start a new chat with agent.job and its \
                      agent and brief. To continue one, add codex_thread to agent.job. A saved thread can still be active in another window.
                      """, tool: "codex_sessions", read: true, answer: ["sessions"]),
        AppAction("codex.read", "agents", "Read a Codex thread's recent user messages and final answers, or find an exact queued reply",
                  [.required("thread"), .optional("agent"), .optional("client_id"), .optional("archived", .boolean),
                   .optional("limit", .integer), .optional("cursor")], subject: ["thread"],
                  capabilities: [.toolCall, .appDataRead, .processSpawn], warn: """
                      Full thread UUID from codex.sessions. Browse newest first, 1–10 turns per page, with next_cursor for older turns. \
                      A client_id from codex.queue checks up to four pages for that reply and returns next_call if older turns still need checking. \
                      Saved status cannot prove another window has stopped.
                      """, tool: "codex_sessions", read: true, answer: ["turns"],
                  whole: ["turns": ["status": .string("ok"), "next_cursor": .null]]),
        AppAction("codex.queue", "agents", "Queue one follow-up in an existing Codex chat for its own client to run under that chat's permissions",
                  [.required("thread"), .required("text"), .optional("agent"), .optional("continue"), .optional("pickup_by")], subject: ["thread"], toolClass: .send,
                  capabilities: [.toolCall, .externalSend, .processSpawn, .shell, .outsideAppDataWrite, .networkWrite],
                  warn: """
                      Full Mac and an elevation-enabled Codex contact. Use continue only for an unjudged ending of this commission. Omit it after acceptance. Use only for a requested send. Queued means pending. The job brings \
                      a decision request or the ending back to this conversation by itself, once, with the question you asked: file no wait \
                      and do not check in between. For time-sensitive work, pickup_by (future ISO 8601) asks for one notice if still queued then. \
                      An unloaded chat needs its client to run it. If observation \
                      is unavailable, read the exact client_id with read_with. Never repeat an unconfirmed send.
                      """, tool: "codex_sessions"),
        AppAction("codex.stop", "agents", "Withdraw an exact queued Codex message or interrupt an exact turn on its owning local Codex server",
                  [.required("thread"), .optional("agent"), .optional("client_id"), .optional("turn")], subject: ["thread"],
                  capabilities: [.toolCall, .processSpawn, .outsideAppDataWrite, .externalSend],
                  warn: "Use client_id for pending input or turn for a live turn. On a queued send, agent.cancel with job only stops watching.",
                  tool: "codex_sessions"),
        AppAction("claude.sessions", "agents", "Find local Claude Code sessions and see which are loaded",
                  [.optional("search"), .optional("archived", .boolean), .optional("limit", .integer), .optional("cursor")],
                  capabilities: [.toolCall, .appDataRead, .processSpawn],
                  warn: "Up to 25 sessions, live first and newest within each group. Use the exact session ID for claude.read or claude.send.",
                  tool: "claude_sessions", read: true, answer: ["sessions"]),
        AppAction("claude.read", "agents", "Read a Claude Code session's recent user and assistant text",
                  [.required("session"), .optional("limit", .integer), .optional("cursor"), .optional("after")], subject: ["session"],
                  capabilities: [.toolCall, .appDataRead, .processSpawn],
                  warn: "Use the ID from claude.sessions. Up to 10 messages, newest last. Use read_with from claude.send to check the saved reply.",
                  tool: "claude_sessions", read: true, answer: ["messages"],
                  whole: ["messages": ["status": .string("ok"), "next_cursor": .null]]),
        AppAction("claude.send", "agents", "Send one message to an exact loaded Claude Code session",
                  [.required("session"), .required("text"), .optional("continue")], subject: ["session"], toolClass: .send,
                  capabilities: [.toolCall, .externalSend, .processSpawn, .shell, .outsideAppDataWrite, .networkWrite],
                  warn: "Full Mac and an elevation-enabled Claude Code contact. Use continue only for an unjudged ending of this commission. Omit it after acceptance. Use for a requested send. The job brings a decision request or the ending back to this conversation by itself, once, with the question you asked: file no wait and do not check in between. Use agent.read {job} for the full saved answer. Held messages require acceptance.",
                  tool: "claude_sessions"),
        AppAction("claude.worklog", "agents", """
            Read what Claude has been doing and working on, newest first: the worklog of shipped features, fixes, builds and work in progress
            """,
                  [.optional("since", .dateTime), .optional("limit", .integer), .optional("time")],
                  warn: """
                      Pass time alone exactly as listed for a whole entry, including older history. For recent leads use since (local date word \
                      or ISO 8601 timestamp with timezone) and limit (1–50, default 10). Recent leads and refs are bounded. Reading sends nothing.
                      """,
                  tool: "claude_worklog", read: true),
        .fold("agent_connect", "agents"),
        AppAction("agent.rename", "agents", "Rename an agent: call it by a new name or nickname when the user asks; its identity and handles stay the same",
                  [.required("agent"), .required("name")], subject: ["agent"], tool: "agent_connect", scope: "call it name it nickname rename an agent"),
        AppAction("agent.recipe", "agents", "Read a host's connection recipe and the version a write replaced; omit host for all hosts",
                  [.optional("host")], subject: ["host"],tool: "agent_contacts", read: true),
        AppAction("agent.recipe_write", "agents", """
            Create a recipe using agent.recipe's shape and a new host.id, or replace at the version read; keeps the prior version for undo
            """,
                  [.required("host"), .required("recipe", .fromOwner)], subject: ["host"], reach: .person, capabilities: [.otherAppSettingsWrite, .toolCall], tool: "agent_connect",
                  schema: arguments("agent_connect", ["host": ToolSchema.strSchema(), "recipe": AgentRecipeStore.writeArgumentSchema])),
        AppAction("agent.discovery_dismiss", "agents", "Decline an agent found on this Mac; it is not offered or connected automatically again",
                  [.required("name")],tool: "agent_discovery_dismiss"),
        AppAction("agent.verify", "agents", """
            Dry-run a host recipe or contact settings, handshake or window controls; sends nothing. A pass proves only the named checks; a reply needs \
            separate proof
            """,
                  [.required("agent"), .optional("workspace")], subject: ["agent"], tool: "agent_message"),
        .fold("agent_cancel", "agents", "Stop the reply an agent is working on in the conversation with it"),
        AppAction("agent.job", "agents", """
            Give another agent, or myself as a separate piece of my own work (agent self), a whole piece of my work: what it makes comes back to the agent as its own, checked by \
            done, and wakes the agent here when it ends unless I already read my line whole with await_jobs in an unsteered turn here (a duplicate \
            can still arrive); several at once run side by side; agent.read and agent.cancel with job:<job id> read or stop it, \
            agent.read with await_jobs:[<job id>] waits for my own line without sleeping. My own line can be shaped at birth: as one of my saved \
            helpers or on a pinned model, born knowing this conversation (from here), answering in a schema (result). An ended line of mine started \
            here takes its next turn with continue:<job id> and brief, under the same id, keeping what it was born with. For the same worker and commission, continue:<prior job id> requires an unjudged ending. For Codex omit \
            codex_thread for a new chat or give the exact UUID from codex.sessions for a new turn in that chat
            """,
                  [.required("agent"), .required("brief"), .optional("continue"), .optional("codex_thread"), .optional("instructions"), .optional("as"),
                   .optional("provider"), .optional("model"),
                   .optional("effort"), .optional("from"), .optional("result", .fromOwner), .optional("where"), .optional("reach", .fromOwner),
                   .optional("done", .fromOwner), .optional("desk")], subject: ["agent"], toolClass: .send,
                  capabilities: [.appDataWrite, .externalSend, .networkRead, .networkWrite, .processSpawn, .shell, .toolCall],
                  tool: "agent_job", schema: agentJobSchema),
        AppAction("agent.accept", "agents", "Accept the exact ending from the return or agent.read after judging the result. Leave it open while unverified.",
                  [.required("ending")], subject: ["ending"], capabilities: [.appDataWrite, .toolCall], tool: "agent_job"),
        AppAction("agent.apply", "agents", """
            Merge a finished repo job's branch into the repository's current branch with my own git; read its diff first with agent.read. A conflict is \
            reported and changes nothing
            """,
                  [.required("job")], subject: ["job"], capabilities: [.appDataWrite, .processSpawn, .toolCall], tool: "agent_job"),
        AppAction("agent.discard", "agents", """
            Drop a repo job's worktree, uncommitted work included, and delete its branch; the repository's own branches stay, and its patch stays in Make
            """,
                  [.required("job")], subject: ["job"], irreversible: true, capabilities: [.appDataWrite, .filesystemDelete, .processSpawn, .toolCall],
                  tool: "agent_job"),
        AppAction("agent.reply", "agents", "From a contact's connecting ability, answer as that contact in its conversation; done:false marks progress",
                  [.required("text"), .optional("done", .boolean), .optional("agent"), .optional("exchange")], tool: "agent_message"),
        .fold("delegation_status", "agents", read: true),
        ]
    }
}

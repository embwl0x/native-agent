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
        let live: [DoorActionArguments.Field] = [
            .required("text"), .optional("desk", .thing(DeskEntry.self)), .optional("done", .any), .optional("destination", .object(Projects.Destination.field)),
            .optional("continue", .thing(JobEntry.self)), .optional("attempt")
        ]
        let sending = """
            Only on request with Full Mac and contact elevation. desk links the work. I check done:{file} (changed) or {grep,in} (match) by absolute path. \
            Use continue only for this commission's unjudged ending. Questions and results return automatically. Skip waits and polling.
            """
        return try [
        .fold("agent_contacts", "agents", read: true),
        .fold("agent_message", "agents", subject: ["agent"], argumentNames: ["agent": ["to"]], answer: ["reply"],
              whole: ["reply": ["reply_truncated": .bool(false), "completed": .bool(true)]]),
        .fold("agent_read", "agents", ways: [.init("job", ["job"]), .init("wait", ["await_jobs"]),
              .init("thread", ["agent"]), .init("send", ["exchange"]), .init("exact", ["conversation_id"]), .init("", ["message_id"]), .init("", ["cursor"]),
              .init("", ["task_id"]), .init("", ["conversation"])], read: true, argumentNames: ["exchange": ["id"]], brief: "Work or messages by id", answer: ["exchanges"],
              whole: ["exchanges": ["next_cursor": .null, "clipped": .bool(false)]], looked: ["elapsed_seconds"]),
        AppAction("codex.sessions", "agents", "Find local Codex chats: standing, last ask and outcome. One match includes its story",
                  [.optional("agent", .thing(AgentContactEntry.self)), .optional("search"), .optional("archived", .boolean), .optional("limit", .integer), .optional("cursor")], answers: CodexThreads.self,
                  capabilities: [.toolCall, .appDataRead, .processSpawn], warn: """
                      Omit agent for the only connected Codex. Up to 25 chats. One clear match gives picked and its story. Use codex.read for others. \
                      Start with agent.job and a brief, adding codex_thread to continue a chat. A saved chat can be active elsewhere.
                      """, brief: "One clear search hit includes its story",
                  tool: "codex_sessions", read: true, answer: ["sessions"]).holding(.others("agent session")),
        AppAction("codex.read", "agents", "Read a Codex thread: what was asked, what came of each and where it stands, or find an exact queued reply",
                  [.required("thread", .thing(CodexThread.self)), .optional("agent", .thing(AgentContactEntry.self)), .optional("client_id"), .optional("archived", .boolean),
                   .optional("limit", .integer), .optional("cursor"), .optional("since")], answers: CodexThread.self, subject: ["thread"],
                  capabilities: [.toolCall, .appDataRead, .processSpawn], warn: """
                      Thread ID or unique prefix from codex.sessions. Newest first. since: a time, or the prior through for updates. Page with next_cursor. \
                      Open one exchange with its cursor and limit 1. client_id checks up to four pages for a queued reply, then next_call continues. \
                      Saved status cannot prove another window has stopped.
                      """, brief: "client_id checks a queued reply", tool: "codex_sessions", read: true, answer: ["exchanges"],
                  whole: ["exchanges": ["status": .string("ok"), "next_cursor": .null, "clipped": .bool(false)]]).holding(.others("agent session")),
        AppAction("codex.queue", "agents", "Queue one follow-up in a Codex chat; for its own client to run under that chat's permissions",
                  [.required("thread", .thing(CodexThread.self)), .optional("agent", .thing(AgentContactEntry.self)), .optional("pickup_by")] + live,
                  answers: JobEntry.self, subject: ["thread"], toolClass: .send,
                  capabilities: [.toolCall, .externalSend, .processSpawn, .shell, .outsideAppDataWrite, .networkWrite],
                  warn: """
                      \(sending) Current ID or unique prefix. Queued awaits pickup. pickup_by (future ISO 8601) asks for one notice if still queued. \
                      If unconfirmed use read_with, never resend.
                      """, tool: "codex_sessions"),
        AppAction("codex.stop", "agents", "Stop Codex or take back a queued message; an exact turn or queued message, on its owning local server",
                  [.required("thread", .thing(CodexThread.self)), .optional("agent", .thing(AgentContactEntry.self)), .optional("client_id"), .optional("turn")], answers: CodexStopped.self,
                  ways: [.init("queued", ["client_id"], without: ["turn"]), .init("live", ["turn"], without: ["client_id"])], subject: ["thread"],
                  capabilities: [.toolCall, .processSpawn, .outsideAppDataWrite, .externalSend],
                  warn: "Use client_id for pending input or turn for a live turn. agent.cancel with job only stops watching a send.",
                  tool: "codex_sessions").stopping { AgentCancelArgs.reading($0, codex: true) },
        AppAction("claude.sessions", "agents", "Find local Claude Code sessions: standing, last ask and outcome. One match includes its story",
                  [.optional("search"), .optional("archived", .boolean), .optional("limit", .integer), .optional("cursor")], answers: ClaudeSessionList.self,
                  capabilities: [.toolCall, .appDataRead],
                  warn: """
                      Up to 25, live first, newest within each group. Includes pending questions. Search title, name, folder or ID. \
                      One clear match gives picked and its story. Use the full ID for claude.send.
                      """, brief: "One clear search hit includes its story",
                  tool: "claude_sessions", read: true, answer: ["sessions"]).holding(.others("agent session")),
        AppAction("claude.read", "agents", "Read a Claude Code session: what was asked, what came of each and where it stands",
                  [.required("session", .thing(ClaudeSession.self)), .optional("limit", .integer), .optional("cursor"), .optional("after"), .optional("since")], answers: ClaudeSession.self, subject: ["session"],
                  capabilities: [.toolCall, .appDataRead],
                  warn: """
                      Session ID or unique prefix from claude.sessions. Newest first. since: a time, or the prior through for updates. Page with next_cursor. \
                      Open one exchange with its cursor and limit 1; earlier_cursor opens what was said before its lines. Check a send with its job’s agent.read.
                      """, tool: "claude_sessions", read: true, answer: ["exchanges"],
                  whole: ["exchanges": ["status": .string("ok"), "next_cursor": .null, "clipped": .bool(false)]]).holding(.others("agent session")),
        AppAction("claude.send", "agents", "Send one message to a Claude Code session; an exact loaded one",
                  [.required("session", .thing(ClaudeSession.self))] + live, answers: JobEntry.self, subject: ["session"], toolClass: .send,
                  capabilities: [.toolCall, .externalSend, .processSpawn, .shell, .outsideAppDataWrite, .networkWrite],
                  warn: "\(sending) Held messages need acceptance. agent.read {job} gives the full answer.",
                  tool: "claude_sessions"),
        AppAction("claude.worklog", "agents", """
            Read what Claude has been doing and working on, newest first: the worklog of shipped features, fixes, builds and work in progress
            """,
                  [.optional("since", .dateTime), .optional("limit", .integer), .optional("time")], answers: WorklogRead.self,
                  warn: """
                      The file is the one Claude Code's own recipe names as host.worklog; without one there is nothing to read. \
                      Pass time alone exactly as listed for a whole entry, including older history. For recent leads use since (a local day, \
                      a length like 3h or an ISO time with a timezone) and limit (1–50, default 10). Recent leads and refs are bounded. Reading sends nothing.
                      """,
                  brief: "time alone for a whole entry", tool: "claude_worklog", read: true).holding(.others("agent session")),
        .fold("agent_connect", "agents"),
        AppAction("agent.rename", "agents", """
            Rename an agent, or keep what else the user calls it: also_called is every nickname, understood wherever its name is; its identity \
            and handles stay the same
            """,
                  [.required("agent", .thing(AgentContactEntry.self)), .optional("name"), .optional("also_called", .strings)], answers: AgentRenamed.self, subject: ["agent"], tool: "agent_connect", scope: "call it name it nickname rename an agent"),
        AppAction("agent.recipe", "agents", "Read how an agent connects; its host's recipe and the version a write replaced; omit host for all hosts",
                  [.optional("host", .thing(RecipeEntry.self))], answers: RecipeRead.self, subject: ["host"],tool: "agent_contacts", read: true),
        AppAction("agent.recipe_write", "agents", """
            Save how an agent connects; a new host.id in agent.recipe's shape, or replace at the version read; keeps the prior version for undo
            """,
                  [.required("host", .thing(RecipeEntry.self)), .required("recipe", .fromOwner)], answers: RecipeEntry.self, subject: ["host"], reach: .person, capabilities: [.otherAppSettingsWrite, .toolCall], tool: "agent_connect",
                  schema: arguments("agent_connect", ["host": ThingArgument.schema(RecipeEntry.self), "recipe": AgentRecipeStore.writeArgumentSchema])),
        AppAction("agent.discovery_dismiss", "agents", "Decline an agent found on this Mac; it is not offered or connected automatically again",
                  [.required("name")], answers: AgentDeclined.self,tool: "agent_discovery_dismiss"),
        AppAction("agent.verify", "agents", """
            Check an agent's connection without sending; a host recipe or contact settings, handshake or window controls; sends nothing. A pass proves only the named checks; a reply needs \
            separate proof
            """,
                  [.required("agent", .thing(AgentContactEntry.self)), .optional("workspace")], answers: AgentChecked.self, subject: ["agent"], tool: "agent_message"),
        .fold("agent_cancel", "agents", "Stop one target", ways: AgentCancelArgs.ways).stopping { AgentCancelArgs.reading($0) },
        AppAction("agent.job", "agents", """
            Give work to another agent or start a line of my own (agent self). Results return here, checked by done. Several run side by side. \
            agent.read and agent.cancel with job:<job id> read or stop it. agent.read with await_jobs:[<job id>] waits for any job given here. \
            My own line can be shaped at birth: as one of my saved \
            helpers or on a pinned model, born knowing this conversation (from here), answering in a schema (result). An ended line of mine started \
            here takes its next turn with continue:<job id> and brief, under the same id, keeping what it was born with. For the same worker and commission, continue:<prior job id> requires an unjudged ending. For Codex omit \
            codex_thread for a new chat or give the exact UUID from codex.sessions for a new turn in that chat
            """,
                  [.required("agent", .thing(AgentContactEntry.self)), .required("brief"), .optional("continue", .thing(JobEntry.self)), .optional("attempt"), .optional("codex_thread", .thing(CodexThread.self)), .optional("instructions"), .optional("as", .thing(BotEntry.self)),
                   .optional("provider"), .optional("model"),
                   .optional("effort"), .optional("from"), .optional("result", .fromOwner), .optional("where"), .optional("reach", .fromOwner),
                   .optional("done", .fromOwner), .optional("destination", .fromOwner), .optional("desk", .thing(DeskEntry.self))], answers: JobEntry.self, subject: ["agent"], toolClass: .send,
                  capabilities: [.appDataWrite, .externalSend, .networkRead, .networkWrite, .processSpawn, .shell, .toolCall],
                  tool: "agent_job", schema: agentJobSchema),
        AppAction("agent.accept", "agents", "Accept a verified ending from agent.read or a return. Give the observation relied on as basis.",
                  [.required("ending"), .optional("attempt"), .optional("basis")], answers: JobRuling.self, subject: ["ending"], capabilities: [.appDataWrite, .toolCall], tool: "agent_job"),
        AppAction("agent.release", "agents", "Let an agent's ended work go without accepting it; the exact ending and attempt from agent.read. Work I stopped myself is already let go.",
                  [.required("ending"), .required("attempt"), .optional("basis")], answers: JobRuling.self, subject: ["ending"], capabilities: [.appDataWrite, .toolCall], tool: "agent_job"),
        AppAction("agent.check", "agents", "Run a finished job's own check once more when it was stopped, cut off or could not run; use check_again_with from agent.read. The work is not done again.",
                  [.required("job", .thing(JobEntry.self)), .required("attempt"), .optional("agent", .thing(AgentContactEntry.self))], answers: JobEntry.self, subject: ["job"], capabilities: [.appDataWrite, .processSpawn, .shell, .toolCall], tool: "agent_job"),
        AppAction("agent.apply", "agents", """
            Merge an agent's finished code; its job's branch into the repository's current one, with my own git; read its diff first with agent.read. A conflict is \
            reported and changes nothing
            """,
                  [.required("job", .thing(JobEntry.self))], answers: JobMerge.self, subject: ["job"], capabilities: [.appDataWrite, .processSpawn, .toolCall], tool: "agent_job"),
        AppAction("agent.discard", "agents", """
            Throw away an agent's code; the job's worktree, uncommitted work included, and delete its branch; the repository's own branches stay, and its patch stays in Make
            """,
                  [.required("job", .thing(JobEntry.self))], answers: JobDiscard.self, subject: ["job"], irreversible: true, capabilities: [.appDataWrite, .filesystemDelete, .processSpawn, .toolCall],
                  tool: "agent_job"),
        AppAction("agent.reply", "agents", "Bring in a contact's reply; from its connecting ability, answers as that contact in its conversation; done:false marks progress",
                  [.required("text"), .optional("done", .boolean), .optional("agent", .thing(AgentContactEntry.self)), .optional("exchange")], answers: AgentReplied.self, tool: "agent_message"),
        .fold("delegation_status", "agents", read: true, brief: "detail now for sessions and jobs", looked: ["elapsed_seconds"]),
        ]
    }
}

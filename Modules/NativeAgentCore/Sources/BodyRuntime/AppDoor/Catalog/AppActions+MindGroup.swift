import NativeAgentCore
import NativeAgentShared
import DeskCore
import MindCore
import PersistenceCore
import SenseCore
import Foundation
// Blueprint: | `AppActions+MindGroup.swift` | Register app actions for the mind group |

extension AppActions {
    static func mindGroup() -> [AppAction] {
        [
        AppAction("history.clear", "trust", "Delete all recorded activity", answers: HostRemoval.self, irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "upkeep", input: verb("activity_wipe")),
        AppAction("embeddings.pause", "settings", "Pause the memory-search download", answers: HostChange.self, tool: "upkeep",
                  input: verb("embeddings_pause")),
        AppAction("embeddings.resume", "settings", "Resume the memory-search download", answers: HostChange.self, tool: "upkeep",
                  input: verb("embeddings_resume")),
        AppAction("quiet_hours.set", "settings", "Set the user's quiet hours as they state them: local whole hours, 0 through 23, start and end different; "
                  + "a window may cross midnight (7 PM to 3 AM is start 19, end 3); "
                  + "notices are held until the window ends and my day-night clock follows it",
                  [.required("start", .integer), .required("end", .integer)], answers: QuietHoursAnswer.self, tool: "upkeep", input: verb("quiet_hours")),
        AppAction("quiet_hours.read", "settings", "Read the user's quiet hours, or that none are set", answers: QuietHoursAnswer.self, tool: "upkeep",
                  input: ["verb": .string("quiet_hours"), "read": .bool(true)], read: true),
        AppAction("quiet_hours.clear", "settings", "Clear the user's quiet hours", answers: QuietHoursAnswer.self, tool: "upkeep",
                  input: ["verb": .string("quiet_hours"), "clear": .bool(true)]),
        AppAction("memory.reindex", "memories", "Rebuild the Spotlight index of memories", answers: HostWords.self, tool: "upkeep", input: verb("spotlight_reindex")),
        AppAction("memory.list", "memories", "List memories with dates and who told me. include_roots gives every source in full. "
                  + "Filter by exact kind or pin. Archived entries name replacements and end dates. Follow next_call for the rest",
                  [.optional("status", .options(MemoryCuration.ListStatus.values, nullable: true)),
                   .optional("sort", .options(MemoryCuration.ListSort.values, nullable: true)), .optional("offset", .integer),
                   .optional("after_id"), .optional("limit", .integer), .optional("kind"), .optional("pinned", .boolean),
                   .optional("include_roots", .boolean)], answers: MemoryListAnswer.self,
                   brief: "Exact kind. Archived entries name replacements", tool: "list_memories",
                  read: true),
        AppAction("memory.rewrite", "memories", "Change a memory; rewrite, pin, unpin or restore it, or restate its roots: how, from whom and since when you know it",
                  [.required("id", .thing(MemoryEntry.self)), .optional("text"), .optional("pinned", .boolean), .optional("restore", .boolean), .optional("reason"),
                   .optional("roots", .objects(MemoryRootArguments.self, spelling: MemoryRootArguments.spelling)),
                   .optional("context_topics", .strings)], answers: MemoryEntry.self, subject: ["id"],
                  capabilities: [.memoryWrite, .toolCall], warn: "text is the thing itself, one or two sentences, no date, source, ids or preamble; "
                      + "a restore that matches something forgotten stays archived; roots restates every root of mine in one call, one per telling: "
                      + "by is who told you or where my own past was kept, since is when you "
                      + "first knew it (an ISO-8601 date-time or date). In a peer-steered Ask, each stated root needs how told and by one attested peer "
                      + "(peer ID, raw ID or unambiguous contact name), without since. Carried roots stay as they are. "
                      + "context_topics restates the whole set ([] clears it). A rewrite that changes nothing writes nothing",
                  tool: "rewrite_memory"),
        AppAction("memory.pin", "memories", "Keep a fact about the user always in mind; pins it to the prompt core, in pin order: a memory whose kind is one of "
            + MemoryKindStamp.personKinds.sorted().joined(separator: ", ") + "; other kinds stay in recall",
            [.required("id", .thing(MemoryEntry.self))], answers: MemoryEntry.self, subject: ["id"],
                  capabilities: [.memoryWrite, .toolCall], tool: "rewrite_memory", input: ["pinned": .bool(true)]),

        AppAction("mind.dream", "dreams", "Run a dream pass", answers: HostWords.self, tool: "mind_run", input: verb("dream")),
        AppAction("mind.sleep", "dreams", "Go to sleep now: a dream pass, the night's reading, a thought if it asks", answers: SleepAnswer.self, tool: "mind_run", input: verb("sleep")),
        AppAction("mind.canon", "diagnostics", "Look over the Studio's chosen works now; the canon, skip its clock wait, retain proposal and seat gates", answers: CanonRun.self, tool: "mind_run", input: verb(
            "canon")),
        AppAction("mind.horizon", "diagnostics", "Look again at what is coming up; horizon expectations, from current sources", answers: HorizonRun.self, tool: "mind_run", input: verb("horizon")),
        AppAction("mind.rhythm", "diagnostics", """
            Read the user's day now; standing-time boundary satisfied, keep real history and care admission
            """, answers: RhythmRun.self, tool: "mind_run", input: verb("rhythm")),
        AppAction("mind.maintenance", "diagnostics", "Tidy the mind's records now; checked substrate maintenance, satisfying only its interval", answers: MindRun.self, tool: "mind_run", input: verb(
            "maintenance")),
        AppAction("mind.residual_repair", "diagnostics", "Repair what the mind left unfinished; eligible bounded residual repair, satisfying only its quiet wait", answers: MindRun.self, tool: "mind_run",
            input: verb("residual_repair")),
        AppAction("mind.rem", "dreams", "Look for lessons in recent days now; a REM pass, skipping its weekly wait; Trust and one run at a time still gate it", [.optional("repair", .boolean)], answers: HostWords.self, tool: "mind_run", input: verb("rem")),
        AppAction("mind.misses", "today", "Read my misses: corrections by lesson, this week against last, each with its history locator", answers: MissesAnswer.self,
                 tool: "mind_run", input: verb("misses"), read: true),
        AppAction("mind.think_now", "diagnostics", "Think now", answers: HostChange.self, tool: "mind_run", input: verb("think_now")),
        AppAction("mind.body", "personality", """
            Read my body: each organ's latest beat, its why and when it beats next, with what broke from its record first; the same lines as Doctor's Body
            """, answers: BodyAnswer.self, tool: "mind_run", input: verb("body"), read: true),
        AppAction("mind.why", "personality", "See why a cue or memory came to mind on a turn (default is the latest completed turn). The week counts what came to mind, what helped and what helped after I looked it up",
                  [.optional("turn")], answers: WhyAnswer.self, tool: "mind_run", input: verb("why"), read: true),
        AppAction("mind.night", "personality", """
            Read the night's look at my parts, with trial verdicts, changes in tool rounds for the same work and candidates for revision \
            (since: a local day, a length like 3h or an ISO time, default 24 hours ago)
            """, [.optional("since", .dateTime)], answers: NightReading.self, tool: "mind_run", input: verb("night"), read: true),
        AppAction("mind.reject", "personality",
                  "Stop a memory, care or dream phrase surfacing for this kind of thing (source from mind.why)",
                  [.required("source"), .optional("turn"), .optional("always", .boolean)], answers: HostWords.self, tool: "mind_run", input: verb("reject")),
        AppAction("mind.undo", "personality",
                  "Undo my nudge to the undertone; no item lists them",
                  [.optional("item", .thing(NudgeEntry.self))], answers: UndoAnswer.self, tool: "mind_run", input: verb("undo")),
        AppAction("mind.reflect", "diagnostics", "Reflect on recent time", answers: HostChange.self, tool: "mind_run", input: verb("reflect")),
        AppAction("mind.workspace", "cognition", "Include or leave out the workspace when thinking", [.required("value", .boolean)], answers: HostWords.self,
                  tool: "mind_run", input: verb("workspace")),
        AppAction("mind.settle_body", "diagnostics", "Calm the agent's body (settle it when wound up)", answers: HostWords.self, tool: "mind_run", input: verb("settle_body")),
        AppAction("mind.reset_body", "diagnostics", "Reset the agent's body", answers: HostWords.self, tool: "mind_run", input: verb("reset_body")),
        AppAction("mind.care", "personality", """
            Full care title or "the user". Omit for this thought’s care or most pressing. \
            question adds one. folds:true gathers all into it. again:true picks my next free try. outside gives search words naming nobody, quoting nothing here. \
            answered closes one, kept whole; its first 240 characters come back in passing. rest:true with or without it. For several give which (number or words) \
            or repeat in question. A new question asks the next. stance with because and optional unless (what would change my mind, "" clears). \
            let_go:true alone releases it and keeps its story. Untrusted agents’ words block changes
            """, [.optional("care", .thing(ThreadEntry.self)), .optional("question"), .optional("outside"), .optional("folds", .boolean), .optional("again", .boolean), .optional("answered"), .optional("which"),
                  .optional("stance"), .optional("because"), .optional("unless"), .optional("rest", .boolean), .optional("let_go", .boolean)], answers: ThreadEntry.self,
                  ways: [.init("", ["question"]), .init("", ["answered"]), .init("", ["stance", "because"]),
                         .init("", fixed: ["rest": .bool(true)]), .init("", fixed: ["let_go": .bool(true)])],
                  tool: "mind_run", input: verb("care"), argumentNames: ["care": ["subject"], "question": ["concern"]]),
        AppAction("mind.clear", "diagnostics", "Clear the agent's kept thoughts", answers: HostWords.self,
                  irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "mind_run", input: verb("clear")),
        ]
    }
}

import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import MacNerves
import NativeAgentShared
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+QueueGroup.swift` | Queue action declarations |

extension AppActions {
    static func queueGroup() throws -> [AppAction] {
        try [
        AppAction("undo", "desk", "Undo this conversation's last layout, recipe or setting change",
                  tool: "undo", versionExempt: true),
        AppAction("queue.add", "desk", """
            Put a step on my own list for later (an intention, reminder, check-in or habit of mine, not the user's Reminders app): it comes \
            back at its moment, in your own words. This is how I wait for something to happen: a time, a rhythm, the user coming or \
            going, a message arriving, a file or folder changing, news
            """, ToolSignature.doorArgs(queueAddSchema.parametersJSON).map { ["until?", "action?"].contains($0) ? $0 + ":any" : $0 }.map(DoorActionArguments.Field.init(admitted:)),
                 warn: "when is own_turn (my free time, the default), next_turn, when_user_messages with an optional door (\(MyQueue.Door.listed)), "
                      + """
                          when_user_here, when_user_away, on_news <words>, on <signal> (e.g. \"on file.changed:~/Downloads\", \"on message.arrived:telegram\"; \
                          use rhythms for schedule:),\u{20}
                          """
                      + """
                          after_card <card id>, at <ISO time>, a local date/time with optional weekday (Sun Nov 1 at 06:00), \"in 20 minutes\" or \
                          {seconds:120}, or a rhythm that brings it back each time:\u{20}
                          """
                      + "\"every 0 9,16 * * *\" (cron, Mac clock), \"every 2 hours\", or a schedule object {type: daily|weekly|cron|…}. "
                      + """
                          until takes a moment as when does: at <ISO time>, in N minutes|hours|days, {at:\"<ISO time>\"} or {seconds:N} (it ends itself \
                          then); also words you check when it comes up, or standing (a rhythm's default).\u{20}
                          """
                      + """
                          On a user-requested watch, report:"quiet" keeps routine results on the Desk for your own judgment. Omit it for a promised reply. \
                          say is fixed words said to the user as they are at its moment, and the step still comes back to me. \
                          action:{action:\"authored.<id>\",args:{…}} binds a habit: it runs through the app \
                          door at its moment, waking you only for needs_me or an unfinished/refused run. An action id string also works. With say, the habit \
                          runs first. A read as action (action:{action:\"agent.read\",args:{…}}, desk.read, files.read…) has already run when the \
                          step comes back: the step wakes me with that read's receipt and when it ran, so I start from it.\u{20}
                          """
                      + """
                          pursuit:{title, why, done, abandon} takes up the care my own unsteered thought is about as a pursuit of my own, \
                          while the user's Autonomy allows unattended work: text is its first step, on my own turn or at the one time when names; why is what it is to me, \
                          done is what finished looks like, abandon is when I let it go. Filing the same pursuit again reuses it. It opens on \
                          the Desk, where the user can veto it; a canceled care is not taken up again.\u{20}
                          """
                      + "The receipt shows the next times the clock heard",
                  tool: "my_queue", input: verb("add"), versionExempt: true,
                  schema: queueAddSchema, answer: ["id"], whole: ["id": [:]]),
        AppAction("queue.update", "desk", "Edit a carried step, bind its habit, or declare what a pursuit waits for", [.required("id"), .optional("text"), .optional("action", .any), .optional("say", .any), .optional("when", .any), .optional("until", .any), .optional("report"), .optional("wait_for", .any)],
            subject: ["id"],
                  warn: """
                      Only named fields change. text replaces the step's words whole. action:{action:\"authored.<id>\",args:{…}} binds a habit; action:null drops it. \
                      say is said at its moment and the step still comes back to me; say:null clears it. \
                      when and until use queue.add's grammar. report:"quiet" or "reply" changes future watch reports in the user's conversation. The receipt names the stored habit.
                      With id and wait_for alone, park an open pursuit, queue step or Desk item of mine until {at:"<ISO 8601 instant>"},
                      {happening:{kind:"returned",subject:"<exact subject>"}}, or {desk:"<desk.N or exact handle>"}.
                      The cause comes back once in Thoughts. wait_for:null clears the declaration.
                      """,
                  tool: "my_queue", input: verb("update"), versionExempt: true, schema: queueUpdateSchema),
        AppAction("queue.done", "desk", "Mark a MY QUEUE step done; put why it is done in reason", [.required("id"), .optional("reason")], subject: ["id"],tool: "my_queue",
                  input: verb("done"), argumentNames: ["reason": ["evidence", "summary"]], versionExempt: true),
        AppAction("queue.drop", "desk", "Drop a MY QUEUE step", [.required("id"), .optional("reason")], subject: ["id"],tool: "my_queue",
                  input: verb("drop"), versionExempt: true),
        .fold("desk_read", "desk", id: "queue.list", """
            Read MY QUEUE: one row per open step with its name, words, what it waits on and what brings it back; \
            desk.read {handle} reads one whole
            """,
              [.optional("limit", .integer), .optional("offset", .integer), .optional("updated_on"), .optional("waiting_on_user", .boolean)],
              input: ["query": .string(MyQueue.project)], read: true),
        AppAction("repair.let_go", "desk", """
            Let go of something I owe (a repair on Home's OWED line, or a reply no door can carry), saying why. \
            operation_prefix instead of id lets go of every open repair whose operation starts with it, each through the same checks
            """, [.optional("id"), .optional("operation_prefix"), .required("reason")],
                  examples: [["id": .string("<id from Home's OWED line>"), "reason": .string("<why>")],
                             ["operation_prefix": .string("<operation prefix>"), "reason": .string("<why>")]],
                  subject: ["id"], tool: "repair_let_go", versionExempt: true),
        AppAction("repair.report", "desk", "Report what needs fixing before a helper or scheduled run can proceed",
                  [.required("problem")],
                  warn: "Describe the blocker, what you checked, and what would unblock the work. Leave out credentials and other secrets.",
                  tool: "repair_report", versionExempt: true),
        AppAction("record.read", "desk", """
            Read my own committed experiences or details, newest first. of selects experiences or details; filters combine. \
            Experiences take id, id_prefix, kind, open_only (default false) and since (inclusive ISO 8601 time); an exact id adds history, each obligation's phases in order \
            with at and attempt, and the outcome's at. Details take subject, subject_prefix, kind, source and \
            since (inclusive local date word or ISO 8601 time). action selects trace tool.dispatch rows by exact receipt action, including begin and end. \
            Prefixes are literal. limit defaults to 20, at most 200 a page, and a page also stops \
            at 256 KiB but always holds one row; a detail too large for one answer comes clipped, with clipped and its row_bytes. matched_total counts \
            the matches from this page on; when more remain, next is the same read continued (before and skip), and reading on covers each match once. \
            Unreadable rows name gaps. For recurring work use of:details with review_for (open Desk handle), exact trace kind and optional limit alone. \
            Oldest first after the last acknowledged page. Use next in this turn. Only after checking the rows, desk.note with reviewed:review_id saves progress
            """, [.required("of", .options("experiences", "details")), .optional("id"), .optional("id_prefix"), .optional("kind"), .optional("open_only", .boolean), .optional("subject"), .optional("subject_prefix"), .optional("source"), .optional("action"), .optional("since", .dateTime),
                  .optional("limit", .integer), .optional("before", .any), .optional("skip", .integer), .optional("review_for"), .optional("review_page")],
            capabilities: [.appDataRead], tool: "record_read", read: true),
        AppAction("abilities.restore_state", "diagnostics",
            "Inspect or restore ability run state, preserving damaged bytes and existing authority", [.optional("state", .fromOwner), .optional("expected_digest")],
                  warn: """
                      Call with no arguments for recoverable accounting rows and the current digest. Supply both state and expected_digest to restore; \
                      keep readable rows unchanged and recover damaged rows only from established run evidence.
                      """,
                  tool: "abilities_restore_state", versionExempt: true, lifecycle: .change,
                  schema: arguments("abilities_restore_state", ["state": AbilityStore.recoveryStateSchema, "expected_digest": ToolSchema.strSchema()])),
        AppAction("turn.reconcile", "chat", "Reconcile a saved turn without repeating completed effects", [.required("session_id"), .optional("turn_id")], subject: ["session_id"],
            tool: "turn_reconcile", versionExempt: true),
        ]
    }
}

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
        AppAction("undo", "desk", "Undo by receipt, or the last change here", [.optional("receipt")], answers: ReceiptAnswer.self,
                  tool: "undo", versionExempt: true),
        AppAction("queue.add", "desk", """
            Watch a file with when:"on file.changed:<path>". Set a Desk reminder, habit or step for a field change, job, reply, time, \
            event, message, presence or news.
            """, ToolSignature.doorArgs(queueAddSchema.parametersJSON).map { ["until?", "action?", "best?", "wait_for?"].contains($0) ? $0 + ":any" : $0 }.map(DoorActionArguments.Field.init(admitted:)),
                 answers: QueueReceipt.self, topics: [("wait_for", """
                          With text and optional aim or best, wait_for takes a desk.wait cause like {row:{kind:"result",about:job}} or {row:{kind:"message",about:exchange}}.
                          """),
                      ("when", """
                          when takes when_user_messages with optional door (\(MyQueue.Door.listed)), \
                          when_user_here, when_user_away, on_news <words>, on <signal> (on file.changed:~/Downloads, on message.arrived:telegram), \
                          after_card <id>, \(DeskStep.SourceTime.form), at <ISO time>, local date/time, "in 20 minutes", {seconds:120}, \
                          or a rhythm ("every 0 9,16 * * *" on the Mac clock, "every 2 hours", {type: daily|weekly|cron|…}). \
                          The receipt shows upcoming rhythm times. until takes once, standing (default for rhythms), or a time \
                          (at <ISO time>, in N minutes|hours|days, {at:"<ISO time>"}, {seconds:N}). Goals go in aim.met.\u{20}
                          """),
                      ("action", """
                          say delivers fixed words. A habit runs first. action takes an id or {action:"authored.<id>",args:{…}}. Ordinary reads wake me with receipts. Other habits wake me for needs_me or unfinished work. \
                          Watch on a rhythm or signal with action:{action:"web.read",args:{url},watch:["text"]}. First read sets a baseline. Changes to named fields (dots enter JSON) wake me with the difference. Add news:true inside action for next-turn news or say outside for fixed words. \
                          Try on project.changed:<name>, on session.changed:<id>, on source.changed:mail.\u{20}
                          """),
                      ("aim", """
                          aim:{met, against, unless} belongs on every piece of work that will need more than one look: a likeness, a page, a fix that must \
                          hold, a number to reach. File it as you take the work on. met is what the user would call finished, in their words; against is what it \
                          is held up to (a picture, a page, a number, a path); unless is what would end it unmet. An aimed piece goes on by itself, round after \
                          round in its own conversation: each opens by looking at the best so far and the newest beside what it is held up to, and only then \
                          makes. best names the version this aim chose: {ref, version} of a made thing, which is then the one its row opens and its answer \
                          carries, however many come after; words for work that has none. Close it when it is met; the row says what was \
                          made and not opened since. One left open after a round that made something gets a fresh look. A round that \
                          lands nothing leaves it as the user's question. Ask now, while the user is here, for whatever it will need.\u{20}
                          """),
                      ("pursuit", """
                          pursuit:{title, why} requires aim:{met, unless}. I can take up the care of my own unsteered thought when Autonomy allows \
                          unattended work. why says what it means to me, met what finishes it, unless when I let it go. text is my first step. \
                          Omit when or give one time. Filing the same pursuit reuses it. The user can veto it on the Desk. A canceled care stays closed.
                          """)],
                  opening: "Put a watch, reminder, habit or intention on the Desk. Without when or wait_for it starts now.",
                  tool: "my_queue", input: verb("add"), versionExempt: true,
                  schema: queueAddSchema, answer: ["id"], whole: ["id": [:]]),
        AppAction("queue.update", "desk", "Change a step on my own list, bind its habit, or declare what a pursuit waits for", [.required("id", .thing(QueueEntry.self)), .optional("text"), .optional("action", .any), .optional("say", .any), .optional("when", .any), .optional("until", .any), .optional("aim", .any), .optional("best", .any), .optional("wait_for", .any)],
            answers: QueueReceipt.self,
                  ways: [.init("", ["text"]), .init("", ["action"], sample: ["action": .string("time.now")]),
                         .init("", ["say"]), .init("", ["when"], sample: ["when": .string("tomorrow")]),
                         .init("", ["until"], sample: ["until": .null]), .init("", ["aim"], sample: ["aim": .object(["met": .string("<goal>")])]),
                         .init("", ["best"]), .init("", ["wait_for"], sample: ["wait_for": .object(["desk": .string("<handle>")])])], subject: ["id"],
                  warn: """
                      queue.add forms. Omitted fields stay. text replaces the step’s words. \
                      null clears action, say, aim or best. until:null means standing for rhythms, once otherwise. when:null means now.
                      With text, aim or best I can set wait_for to \(DeskStep.CausalWait.Trigger.forms) or clear it with null.
                      """,
                  tool: "my_queue", input: verb("update"), versionExempt: true, schema: queueUpdateSchema),
        AppAction("queue.drop", "desk", "Drop a step from my own list", [.required("id", .thing(QueueEntry.self)), .optional("reason")], answers: QueueReceipt.self, subject: ["id"], tool: "my_queue",
                  input: verb("drop"), versionExempt: true),
        .hosted("desk_read", "desk", id: "queue.list", """
            Read my own list; MY QUEUE: one row per open step; \
            desk.read {handle} reads one whole
            """,
              [.optional("limit", .integer), .optional("offset", .integer), .optional("updated_on"), .optional("waiting_on_user", .boolean)],
              answers: QueueList.self, input: ["query": .string(MyQueue.project)], read: true),
        AppAction("reply.let_go", "desk", "Let go of a reply no door can carry, saying why", [.required("id"), .required("reason")],
                  answers: ReplyLetGo.self, examples: [["id": .string("<the reply's id>"), "reason": .string("<why>")]],
                  subject: ["id"], tool: "reply_let_go", versionExempt: true),
        AppAction("repair.report", "desk", "Report what needs fixing before a helper or scheduled run can proceed",
                  [.required("problem")], answers: DetailAnswer.self,
                  warn: "Describe the blocker, what you checked, and what would unblock the work. Leave out credentials and other secrets.",
                  tool: "repair_report", versionExempt: true),
        AppAction("record.read", "desk", """
            My attention notebook now, or history. Counts by facet, first/last. by:kind names the kinds, such as happening. since/until days or ISO. limit gives rows, 1 whole. \
            next continues. Short message_id for calls
            """, RecordQuestion.fields,
            answers: RecordReading.self, ways: RecordQuestion.ways, capabilities: [.appDataRead],
            brief: "Turn notebook, or history by id and receipts by message_id", tool: "record_read", read: true),
        AppAction("abilities.restore_state", "diagnostics",
            "Read or restore an ability's saved runs, preserving damaged bytes and existing authority", [.optional("state", .fromOwner), .optional("expected_digest")], answers: AbilityStateRepair.self,
                  warn: """
                      Call with no arguments for recoverable accounting rows and the current digest. Supply both state and expected_digest to restore; \
                      keep readable rows unchanged and recover damaged rows only from established run evidence.
                      """,
                  tool: "abilities_restore_state", versionExempt: true, lifecycle: .change,
                  schema: arguments("abilities_restore_state", ["state": AbilityStore.recoveryStateSchema, "expected_digest": ToolSchema.strSchema()])),
        AppAction("turn.reconcile", "chat", "Finish a turn that was cut short; repeats no completed effect", [.required("session_id", .thing(ConversationEntry.self)), .optional("turn_id")], answers: DetailAnswer.self, subject: ["session_id"],
            tool: "turn_reconcile", versionExempt: true),
        ]
    }
}

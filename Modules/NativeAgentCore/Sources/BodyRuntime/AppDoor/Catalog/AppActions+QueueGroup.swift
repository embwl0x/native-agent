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
            Give text for a reminder, habit or step on a question, change, job, reply, time or news. \
            when:"on file.changed:<path>" watches a file. Give the goal in until or aim.met.
            """, ToolSignature.doorArgs(queueAddSchema.parametersJSON).map { ["until?", "action?", "best?", "wait_for?"].contains($0) ? $0 + ":any" : $0 }.map(DoorActionArguments.Field.init(admitted:)),
                 answers: QueueReceipt.self, topics: [("needs", DeskRoom.form + " Try without filing via queue.list what_if."),
                      ("wait_for", """
                          Same as when. Give either or both, or a list. The first arrival brings the step back.
                          """),
                      ("when", """
                          Give \(DeskStep.CausalWait.Trigger.forms), or a rhythm like "every 2 hours", "every Sunday at 8 PM" or "0 9 * * *". \
                          Examples include "in 20 minutes", {start:eventID,minutes:-30}, when_user_messages about:words, on_news <words>, on <signal>. \
                          until takes once, standing (default for rhythms), a time or the aim in words. A time wakes me whether or not anything changed. \
                          To look again and wake only on a change, use action with watch, as in when:"every 10 minutes", \
                          action:{action:"github.read",args:{repo,number},watch:["checks_state"]}.
                          """),
                      ("action", """
                          action takes an id or {action,args?}. Reads and unfinished habits wake me. On a rhythm or signal, watch:[fields] adds a baseline then differences (dots enter JSON). \
                          Or action:{watch:{reads,code}} as pane.show. on:["source.changed:calendar"] refreshes one read. Return kit.all or kit.any of kit.fact(i.reads,"build",v=>v.green) from face(i). True or false settles, null waits. \
                          First settled answer and changes wake me. news:true beside watch keeps news instead. Outer say gives fixed words (questions speak on yes).\u{20}
                          """),
                      ("aim", """
                          File aim:{met, against, unless} as you take on work needing more than one look. met says finished in the user's words, \
                          against names the comparison (picture, page, number, path), unless what ends it unmet. Each round in its own conversation \
                          compares the best and newest before making. best:{ref, version} picks what the row opens and answer carries even after \
                          later versions, or give words for work without one. Close when met. The row names unopened work. New work left open gets \
                          a fresh look. A round landing nothing leaves the user a question. Ask for what you need while the user is here.\u{20}
                          """),
                      ("pursuit", """
                          pursuit:{title, why} needs a goal. I can take up the care of my own unsteered thought when Autonomy allows \
                          unattended work. why says what it means to me, met what finishes it, unless when I let go. text is my first step. \
                          Reusing a pursuit keeps its timing. The user can veto it on the Desk. A canceled care stays closed.
                          """)],
                  opening: "File a Desk step with needs for time or amounts. Starts now unless given when or wait_for.",
                  tool: "my_queue", input: verb("add"), versionExempt: true,
                  schema: queueAddSchema, answer: ["id"], whole: ["id": [:]]),
        AppAction("queue.update", "desk", "Change a step, bind its habit or say what a pursuit waits for", [.required("id", .thing(QueueEntry.self)), .optional("text"), .optional("action", .any), .optional("say", .any), .optional("when", .any), .optional("until", .any), .optional("aim", .any), .optional("best", .any), .optional("needs", .any), .optional("wait_for", .any)],
            answers: QueueReceipt.self,
                  ways: [.init("", ["text"]), .init("", ["action"], sample: ["action": .string("time.now")]),
                         .init("", ["say"]), .init("", ["when"], sample: ["when": .string("tomorrow")]),
                         .init("", ["until"], sample: ["until": .null]), .init("", ["aim"], sample: ["aim": .object(["met": .string("<goal>")])]),
                         .init("", ["best"]), .init("", ["needs"]), .init("", ["wait_for"], sample: ["wait_for": .object(["desk": .string("<handle>")])])], subject: ["id"],
                  warn: """
                      queue.add forms. Omitted fields stay. text replaces the step’s words. \
                      null clears action, say, aim, best or needs. until:null means standing for rhythms, once otherwise. when:null means now.
                      when and wait_for take the same moments. First arrival wins. wait_for:null clears the wait.
                      """,
                  tool: "my_queue", input: verb("update"), versionExempt: true, schema: queueUpdateSchema),
        AppAction("queue.drop", "desk", "Drop a step from my own list", [.required("id", .thing(QueueEntry.self)), .optional("reason")], answers: QueueReceipt.self, subject: ["id"], tool: "my_queue",
                  input: verb("drop"), versionExempt: true),
        .hosted("desk_read", "desk", id: "queue.list", """
            MY QUEUE. what_if tries extra needs, [] for current fit. \
            desk.read {handle} reads one whole
            """,
              [.optional("limit", .integer), .optional("offset", .integer), .optional("updated_on"), .optional("waiting_on_user", .boolean), .optional("what_if", .any)],
              answers: QueueList.self, input: ["query": .string(MyQueue.project)], read: true),
        AppAction("reply.let_go", "desk", "Let go of a reply no door can carry, saying why", [.required("id"), .required("reason")],
                  answers: ReplyLetGo.self, examples: [["id": .string("<the reply's id>"), "reason": .string("<why>")]],
                  subject: ["id"], tool: "reply_let_go", versionExempt: true),
        AppAction("repair.report", "desk", "Report what needs fixing before a helper or scheduled run can proceed",
                  [.required("problem")], answers: DetailAnswer.self,
                  warn: "Describe the blocker, what you checked, and what would unblock the work. Leave out credentials and other secrets.",
                  tool: "repair_report", versionExempt: true),
        AppAction("record.read", "desk", """
            Notebook or history. id opens a row. about:subject or thing. by groups. since/until days or ISO. limit gives rows, 1 whole. \
            next continues. message_id for calls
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

import PersistenceCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+DeskGroup.swift` | Desk action declarations |

extension AppActions {
    static func deskGroup() throws -> [AppAction] {
        try [
        .fold("desk_read", "desk", """
            With handle, read the live item in record and its children, notes and linked_evidence alongside. \
            Without handle, read items. Search with query or list what I promised or still owe the user with query "my queue". \
            Use waiting_on_user:true for waits on the user. \
            limit/offset page the list and sort changes order only.
            """, subject: ["handle"], read: true, answer: ["items", "record"]),
        AppAction(DeskError.repairAction, "desk", """
            Recover the readable Desk records. Preserve damaged files, list the journal lines set aside, and note which items may be stale.
            """, toolClass: .write, capabilities: [.ledgerWrite, .toolCall], tool: "desk_repair", versionExempt: true, lifecycle: .change),
        .fold("desk_add_item", "desk"),
        .fold("desk_note", "desk", subject: ["handle"], proves: "desk.read", answer: ["handle"], whole: ["handle": [:]]),
        .fold("desk_set_status", "desk", subject: ["handle"], proves: "desk.read"),
        .fold("desk_wait", "desk", subject: ["handle"], proves: "desk.read", answer: ["handle"], whole: ["handle": [:]]),
        .fold("desk_update_item", "desk", subject: ["handle"]),
        .fold("desk_add_ref", "desk", subject: ["handle"]),
        .fold("desk_blocked_on", "desk", subject: ["handle"], proves: "desk.read"),
        .fold("desk_defer", "desk", subject: ["handle"]),
        .fold("desk_close", "desk", subject: ["handle"], argumentNames: ["reason": ["evidence", "summary"], "canceled": ["status"]],
              argumentValues: ["canceled": ["canceled": .bool(true), "cancelled": .bool(true), "done": .bool(false)]],
              proves: "desk.read", answer: ["handle"], whole: ["handle": [:]]),
        .fold("desk_work_log", "desk", subject: ["handle"], proves: "desk.read"),
        .fold("desk_set_cadence", "desk", subject: ["handle"]),
        .fold("desk_set_notify", "desk", subject: ["handle"]),
        .fold("desk_nag_control", "desk"),
        .fold("scheduler_list_jobs", "desk", read: true),
        .fold("scheduler_create_job", "desk", """
            Schedule a watch or proactive scan. For intentions, check-ins and reminders use queue.add.
            """),
        .fold("scheduler_cancel_job", "desk", "Cancel future delivery of a scheduled read"),
        .fold("scheduler_cancel_job", "desk", id: "schedule.delete"),
        ]
    }
}

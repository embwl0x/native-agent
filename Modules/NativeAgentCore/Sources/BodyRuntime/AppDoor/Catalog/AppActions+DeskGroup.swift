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
        let times: [(String, JSONValue)] = [("schedule", .string("every 30 minutes")), ("in_minutes", .int(30)), ("interval_seconds", .int(3600))]
        let schedules: [DoorActionArguments.Way] = ["connector_action", "proactive_scan"].flatMap { kind in
            times.map { key, time in
                var sample = [key: time]
                let watch = kind == "connector_action"
                if watch { sample["payload"] = .object(["actionId": .string("<a read>"), "input": .object([:])]) }
                return DoorActionArguments.Way("", watch ? ["payload", key] : [key], fixed: ["kind": .string(kind)],
                                               without: times.map { $0.0 }.filter { $0 != key }, sample: sample)
            }
        }
        return try [
        .fold("desk_read", "desk", """
            Read the Desk. With handle, the live item in record and its children, notes and linked_evidence alongside. \
            Without handle, read items. Search work and notes with query or list what I promised or still owe the user with query "my queue". \
            Use waiting_on_user:true for waits on the user. \
            limit/offset page the list and sort changes order only.
            """, subject: ["handle"], read: true,
              brief: "handle gives record, otherwise items. query 'my queue' lists what I owe. waiting_on_user filters waits", answer: ["items", "record"]),
        .fold("desk_add_item", "desk", proves: "desk.read"),
        .fold("desk_note", "desk", subject: ["handle"], proves: "desk.read", answer: ["handle"], whole: ["handle": [:]]),
        .fold("desk_set_status", "desk", subject: ["handle"], proves: "desk.read"),
        .fold("desk_wait", "desk", subject: ["handle"], proves: "desk.read", answer: ["handle"], whole: ["handle": [:]]),
        .fold("desk_update_item", "desk", ways: DoorActionArguments.Way.each("title", "summary"), subject: ["handle"]),
        .fold("desk_add_ref", "desk", subject: ["handle"]),
        .fold("desk_blocked_on", "desk", subject: ["handle"], proves: "desk.read"),
        .fold("desk_defer", "desk", subject: ["handle"]),
        .fold("desk_close", "desk", subject: ["handle"],
              argumentValues: ["canceled": ["canceled": .bool(true), "cancelled": .bool(true), "done": .bool(false)]],
              proves: "desk.read", answer: ["handle"], whole: ["handle": [:]]),
        .fold("desk_work_log", "desk", subject: ["handle"], proves: "desk.read"),
        .fold("desk_set_cadence", "desk", subject: ["handle"]),
        .fold("desk_set_notify", "desk", subject: ["handle"]),
        .fold("desk_nag_control", "desk"),
        .fold("scheduler_list_jobs", "desk", read: true),
        .fold("scheduler_create_job", "desk", """
            Schedule a watch or a look around. For intentions, check-ins and reminders use queue.add.
            """, ways: schedules),
        .fold("scheduler_cancel_job", "desk", "Cancel future delivery of a scheduled read"),
        .fold("scheduler_cancel_job", "desk", id: "schedule.delete"),
        ]
    }
}

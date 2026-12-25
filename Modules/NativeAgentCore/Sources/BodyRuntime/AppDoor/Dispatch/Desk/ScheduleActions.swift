import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `ScheduleActions.swift` | Register scheduler actions and their private input shapes |

enum ScheduleActions {
    private struct SchedulerCreateJobArgs: ForwardedIntegrationArgs {
        static let kindField = DoorFieldDescriptor("kind", ToolSchema.enumStringSchema(["connector_action", "proactive_scan"], """
            connector_action (a watch) or proactive_scan. Use queue.add for something you mean to do later, with say for fixed \
            reminder words.
            """), required: true)
        static let payloadField = DoorFieldDescriptor("payload", ToolSchema.nullable(ActionDescriptor.looseObjectSchema("""
            connector_action requires actionId (a read) and takes input; proactive_scan accepts only reason, limit (integer \
            1–50), surfaceLimit (integer 0–12) and staleDays (positive integer).
            """)), required: false)
        static let nameField = DoorFieldDescriptor("name", ToolSchema.nullable(ToolSchema.strSchema("A name for the read (at most 160 characters).")), required: false)
        static let idField = DoorFieldDescriptor("id", ToolSchema.nullable(ToolSchema.strSchema("An id for the read; omit for a new one.")), required: false)
        static let inMinutesField = DoorFieldDescriptor("in_minutes", ToolSchema.nullable(ActionDescriptor.numSchema("""
            One read after this many minutes. Supply this alone instead of schedule or interval_seconds.
            """)), required: false)
        static let scheduleField = DoorFieldDescriptor("schedule", ActionDescriptor.stringOrLooseObjectSchema("""
            When to read. Supply this, in_minutes or interval_seconds; omit or null unused fields. A local date word or ISO-8601 datetime (one read), \
            every N minutes|hours|days, cron <5 fields>, or an object with type once/every/hourly/daily/weekly/monthly/cron. Cron \
            accepts expression or cron. Times are on this Mac's local clock and follow it when it changes zone; there is no \
            timezone field. Example: {\"type\":\"every\",\"minutes\":30}. Use {\"type\":\"on_change\"} for local_reminders_watch with reminders.query \
            or local_calendar_watch with calendar.upcoming and an hours_ahead window.
            """), required: false)
        static let intervalSecondsField = DoorFieldDescriptor("interval_seconds", ToolSchema.nullable(ToolSchema.intSchema("Repeating interval in seconds when schedule is omitted or null. Example: 86400.",
            minimum: 60)), required: false)
        static let doorFields = [kindField, payloadField, nameField, idField, inMinutesField, scheduleField, intervalSecondsField]
        let wire: [String: JSONValue]
    }

    private struct SchedulerCancelJobArgs: ForwardedIntegrationArgs {
        static let jobIDField = DoorFieldDescriptor.thing("job_id", ScheduleEntry.self, "The read, or its id from schedule.list, with or without its watch: or scan: prefix.", required: true)
        static let doorFields = [jobIDField]
        let wire: [String: JSONValue]
    }

    static let schedulerActions: [ActionDescriptor] = {
        [
            ActionDescriptor(EmptyPersonalIntegrationArgs.self, name: "scheduler_list_jobs", answers: ScheduleList.self,
                run: EmptyPersonalIntegrationArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.scheduler, .read),
                description: """
                    List scheduled reads; pending ones and those awaiting their owner's result. oldest_owed gives the oldest outstanding \
                    occurrence. next is missing when there is no next scheduled time. A watch's last_fire shows when it fired (at) and \
                    what woke it (wake: change or clock). EventKit \
                    watches show delivery on_change. Calendar's next time is its next window entry when known. The Scheduler has only a \
                    Write switch, so this read needs no switch.
                    """
            ),
            ActionDescriptor(SchedulerCreateJobArgs.self, name: "scheduler_create_job", answers: ScheduleCreated.self,
                run: SchedulerCreateJobArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.scheduler, .write),
                description: """
                    Schedule connector_action for new rows as news or proactive_scan. To watch selected fields, wake or tell the user on change, use queue.add with action.watch. \
                    Parts take schedule:<cron>, helpers take schedule/cadence. Intervals ≥60 seconds. Requires Scheduler → Write (defaults on).
                    """
            ),
            ActionDescriptor(SchedulerCancelJobArgs.self, name: "scheduler_cancel_job", answers: ScheduleCanceled.self,
                run: SchedulerCancelJobArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.scheduler, .write),
                description: """
                    Cancel a scheduled read; a pending or unsettled one, by its id from schedule.list. Drop an intention with queue.drop. \
                    Requires Scheduler → Write permission (defaults on).
                    """
            ),
        ]
    }()
}

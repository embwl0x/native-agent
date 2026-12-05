# Automated systems

This map answers what wakes work, who carries a scheduled occurrence to its
owner, and where to read health and failure evidence.

## The clock

`OneClock.at` resolves the clock for a data root. A `OneClock.Time` holds its
owner-prefixed ID, timing fields and payload. The clock
persists occurrence delivery and withdrawal in its [canonical record](canonical_data_paths.md)
and hands due work to the registered owner. The owner checks its input, runs
or offers the work, and records its outcome. `ScheduledReads` uses
`OneClock.deliverNow` to read a watch baseline during creation. The immediate
delivery preserves any scheduled occurrence. The first completed read can
establish the baseline when the creation read could not complete. The
[manual cognition controls](SUBCONSCIOUS.md#run-a-clock-owner-now) have
their own owner admission.

`OneClock` rejects duplicate saved IDs and saves consumption and the next
occurrence before delivery. A failed next-occurrence calculation leaves that
time pending with named repair while healthy siblings proceed. Live zone
changes preserve the pending civil date and minute of a calendar rhythm and
save its reprojected instant before delivery. Intervals and explicit one-shot
instants stay absolute. `SchedulerJobNormalizer` places a skipped spring-forward
minute at the first minute after the gap, counts a repeated fall-back minute
once and bounds the recurrence search to one 400-year Gregorian cycle.

| Work | Delivery owner |
|---|---|
| Timed authored parts | `NativeAgentEngine` receives `part` deliveries and signals the named part through `AbilityStore`. |
| Scheduled reads and scans | `ScheduledReads` declares `watch` and `scan` records. `OneClock` delivers timed reads and Calendar window entries. `ConnectorReadiness` coalesces EventKit changes for the Calendar and Reminders catalog watches. `NativeAgentEngine` and `ClockWork` read and compare evidence. |
| The agent's intentions | `NativeCognitionRuntime` registers the `MyQueueReady` clock owner, which offers due work through the [intentions contract](INTENTIONS.md). |
| Standing contacts | `BotRunnerScheduler` binds saved bot cadence to the clock and holds its delivery. |
| Continued agent conversations | `AgentConversationContinuation` declares and handles its next wake. |

### Watches

The `local_reminders_watch` and `local_calendar_watch` recipes use
`schedule: {"type":"on_change"}` with `reminders.query` and
`calendar.upcoming` respectively. Both read on creation, mind attach and
coalesced EventKit changes. Reminders also reads on checked access recovery.
Calendar uses an `hours_ahead` window. Each successful Calendar read sets one
OneClock deadline for the next event to enter the window, or clears the deadline
when the EventKit read finds no next entry within its four-year query window.
The ID, input, baseline and any deadline live in the same record.

`schedule.list` shows `delivery: "on_change"` and explains that the watch
fires on change. A listed deadline is a backstop re-read at the next Calendar
window entry, or fifteen minutes after a Calendar read that failed. `schedule.cancel` withdraws the binding and its
deadline together. The Calendar catalog labels its recipe **When the calendar
changes**. The Mail recipe and existing timed watches keep their schedules.

`ScheduledReads` checks that the action and its arguments are read-only at
declaration. `NativeAgentEngine` checks them again at delivery before calling
the app door. `ClockWork` compares observed rows by ID fields and change stamp,
or by content digest when there are no IDs. News uses the watch ID as its
observation ID. A failed read or news save keeps the prior baseline. After
news is durably accepted, `ScheduledReads` advances the baseline only if the
saved entry still has the delivery's `made` identity, even when an ID is reused.

The [dream and REM contract](COGNITION_WIRING.md#the-subconscious-loops--times-artifacts-re-entry)
owns night evidence and settlement. Events such as sense news reach
`Attention` as [happenings](EXPERIENCE.md) when their owner observes them.

## Background services

`NativeAgentEngine` starts launch-owned work. `BackgroundLoopLifetimes`
owns registration and teardown for managed services. `SwiftNativeLoopScheduler`
holds their wakes and joins a manual request to the active tick. Change-driven
registrations have no periodic tick. A `LoopRunner` reports its own outcome.
`LoopTickOutcome` distinguishes completed, skipped and failed work. A
registered service can still be off, waiting, or unavailable. The doctor's
judgment uses evidence from the owner and its receipt history.

`MacSyncEngine` owns the paired-device bridge lifetime. The
[mobile companion contract](mobile_companion.md) explains its request,
snapshot and delivery paths. Derived data belongs with the source owner,
such as `UserMDGenerator` on [memory](MEMORY_SYSTEM_MAP.md).

## Doctor

Start with the data root of the body under inspection. `SwiftNativeDoctorChecks`
runs the registered checks and applies their repair scope. `DoctorReadout`
projects the resulting observations. Read the named row as evidence about the
thing it measured.

`app {"page":"diagnostics"}` reads Doctor's latest findings. Add
`item:"doctor"` for the report summary.

| Reading | Evidence owner |
|---|---|
| `live.background_loops` and `live.background_loop.<id>` | `NativeAgentEngine` reads manager status and receipts. `DoctorLoopHealth` reports an executing tick as active, with its start and wait evidence, and `DoctorLoopRecovery` holds repair state. |
| `live.memory` | `NativeAgentEngine` queries the mounted store and checks graph reconciliation. It caches completed integrity readings. `MemoryStorage` runs `quick_check` on a fresh snapshot, can rebuild damaged derived FTS indexes and rechecks afterward. An interrupted rebuild or recheck retains confirmed damage. |
| `live.search` | `NativeAgentEngine` reads retained SearXNG evidence for live refresh. An explicit check probes the configured endpoint. |
| `live.agent_connections` | `NativeAgentEngine` reads contact and reply-path evidence and open repairs. An explicit check also refreshes `AgentContactHealth`. |
| `live.providers`, `live.bridges`, `live.telegram` | `NativeAgentEngine` reads provider status, listener snapshots and Telegram poll evidence. Collection launches no new connection test or poll. |
| `live.tools`, `live.autonomy`, `install.data_root` | `NativeAgentEngine` reads part inventory, autonomy state and the installation marker. Collection starts no tools or unattended work. |
| `live.mac_operation_recovery`, `live.browser_operation_recovery` | `NativeAgentEngine` reads the [launch recovery states](INTERNAL_WORKINGS.md#operation-recovery); collection performs no recovery. |
| `live.pulses` | `NativeAgentEngine` projects the `OrganBody` readings. |
| `live.inspector_feed` | `InspectorFeedHealth` measures the observation attached to the renderer's Inspector. |
| `live.embedding_download` | `DoctorEmbeddingDownloadCheck` reads the installed distribution and retained transfer evidence. |
| `live.cognition.*`, `live.phone_notifications` | `NativeAgentEngine` reads cognition runtime, persistence, receipts, readouts, body, capacity, associations, Context Flow, pairing and notification evidence. Collection starts no cognition pass, source reconciliation or push. |
| `status.desk_attention`, `status.activity` | `DoctorFacade` reads Desk waits and hierarchy, then activity, trace and experience settlement. These readings launch no replay. |

`DoctorAutoRunLoop` takes the automatic repair path through the
`DoctorSafeRepairPolicy` scope. Failed checks and repairs name their cause.
Use the domain owner and its [experience and repair record](EXPERIENCE.md#repair-is-owed)
for the outcome of an effect.

## 8. Bounded inspection

Read pending declarations through `OneClock.times`. See
[The one clock](INTENTIONS.md#the-one-clock) for declared and held sleepers
and time-zone changes.
Read a loop or Doctor status through its owner for the installed root.
Scheduling and stored status are evidence of their respective steps.

# Automated systems

What wakes work, who carries a scheduled occurrence to its owner, and where to read
health and failure evidence.

## The clock

`OneClock.at` resolves the clock for a data root. A `OneClock.Time` holds its
owner-prefixed ID, timing fields and payload. The clock hands due work to the registered
owner, and [the one clock](INTENTIONS.md#the-one-clock) owns how an occurrence is consumed, owed,
accepted and carried across time zones. The [manual cognition controls](SUBCONSCIOUS.md#run-a-clock-owner-now)
have their own owner admission.

`SchedulerJobNormalizer` places a skipped spring-forward minute at the first minute after the
gap, counts a repeated fall-back minute once and bounds the recurrence search to one 400-year
Gregorian cycle. A next occurrence that cannot be calculated leaves that time pending and says so
on its own row while healthy siblings proceed.

An unreadable clock file stops scheduled delivery. When the saved bytes do not
decode into a clock (malformed JSON or a duplicate ID), a new declaration
preserves the damaged file and starts a readable clock with that declaration.
A file that cannot be read at the moment, or a saved time that cannot be
projected into the current zone, fails the new declaration instead and leaves
every saved declaration as it is. Use `schedule.create` to redeclare watches
and scans.

| Work | Delivery owner |
|---|---|
| Timed authored parts | `NativeAgentEngine` receives `part` deliveries and wakes the named part through `PartWakeCoordinator`. The clock checks a schedule before its part is on, and one that does not reach it reads as wrong on that part. |
| Scheduled reads and scans | `ScheduledReads` declares `watch` and `scan` records. `OneClock` delivers timed reads and Calendar window entries. `ConnectorReadiness` coalesces EventKit changes for the Calendar and Reminders watches. `NativeAgentEngine` and `ClockWork` read and compare evidence. |
| The agent's intentions | `NativeCognitionRuntime` registers the `MyQueueReady` clock owner, which offers due work through the [intentions contract](INTENTIONS.md). |
| Scheduled helpers | `BotRunnerScheduler` binds saved bot cadence to the clock and holds its delivery. |
| Continued agent conversations | `AgentConversationContinuation` declares and handles its next wake. |

### Watches

The app offers no ready-made watches: what the user granted is already
[a sense](SENSES.md#what-the-user-granted). A [watch on the Desk](INTENTIONS.md#watching-a-read)
compares selected fields for an intention and follows that step's delivery and ending.
A scheduled connector watch over a granted source has that sense read first and leaves out what the sense already heard since the watch
last read, so a change is told once; what only time brought, such as an event entering its window, is the watch's own
news. News from such a watch carries someone else's words, as the sense's does.
The `local_reminders_watch` and `local_calendar_watch` IDs use
`schedule: {"type":"on_change"}` with `reminders.query` and
`calendar.upcoming` respectively. Both read on creation, mind attach, Mac wake
and coalesced changes to EventKit, the system clock or the time zone.
Reminders also reads on checked access recovery.
Calendar uses an `hours_ahead` window. Each successful Calendar read sets one
OneClock deadline for the next event to enter the window, or clears the deadline
when the EventKit read finds no next entry within its four-year query window.
The ID, input, baseline and any deadline live in the same record, and a read
saves its deadline and baseline together in one save after its news is accepted.

`schedule.list` shows `delivery: "on_change"` and explains that the watch
fires on change. A listed deadline is a backstop re-read at the next Calendar
window entry, or fifteen minutes after a Calendar read that failed. `schedule.cancel` withdraws the binding and its
deadline together. Timed watches keep their schedules.

`ScheduledReads` checks that the action and its arguments are read-only at
declaration. `NativeAgentEngine` checks them again at delivery before calling
the app door. A first or unchanged baseline advances the watch's place in what the granted sense heard without asking the sense to
read the source again. `ClockWork` compares observed rows by meaning: ID fields and a
usable change stamp (a nonblank string or number) when both are present, and
the whole row otherwise. One occurrence of a recurring event has one identity,
its ID fields with its normalised start, for coming, changing and going. At every depth, a time field the Calendar and Reminders
readers render (`LocalPIMConnectorActions.isoFields`) is taken as its absolute
instant when it carries a zone or offset. Change-driven reads compare the rows alone,
so rendering the same instant in another offset is not news. Day and floating values keep
their wall-clock form; IDs, titles and every other field compare as they are.
Timed and source watches check the saved action, input and `seen` keys before reading.
Identified `row:` hashes carry their ID. Older hashes still compare by content. A baseline holding a key of
another form is replaced by the current reading without news. When the
change-driven Calendar or Reminders read covers everything it asked for (not
truncated, no further page), the baseline also keeps each row's ID fields
(`id:`, with the row's end instant when it has one). An ID from the last read
that is gone, and whose end had not passed, is news, unless the granted sense heard
from that source since: the item was removed,
completed or moved out of what the watch reads. A partial read keeps unseen hashes and the last complete ID set without
reporting removals. When an ID identifies one row in both readings, its latest hash replaces the previous one,
so changing back is news. If rows share an ID, a partial read keeps their unmatched hashes.
The creation receipt counts observations, not IDs. A
read cancelled before its news posts nothing and saves no baseline.
News shows the first five changed rows and is heard by every changed row, its
times and states included, each value shortened only as far as the bound
requires. IDs, change stamps, the time zone and the read's own clock and window
stay out, since they move by themselves.
A scheduled scan names the oldest approval in the way that it has not named yet, by its own reference,
one a pass, and forgets it when it stops waiting. An approval's or a Desk
step's sources go on [the news itself](SENSES.md#live-news-and-provenance).
News uses the watch ID as its observation ID. A failed read or news save keeps
the prior baseline. After news is durably accepted, `ScheduledReads` advances
the baseline only if the saved entry still has the delivery's `made` identity,
even when an ID is reused.
Studio recall watches compare the requested result window after Studio checks
the journal history and amendments. A read with coverage gaps keeps the prior
baseline, and the watch's own row says why.

The [dream and REM contract](COGNITION_WIRING.md#the-subconscious-loops--times-artifacts-re-entry)
owns night evidence and settlement. Events such as sense news reach
`Attention` as [happenings](EXPERIENCE.md) when their owner observes them.

## Background services

`NativeAgentEngine` starts launch-owned work. `BackgroundLoopLifetimes`
owns registration and teardown for managed services. `LoopScheduler`
keeps periodic schedules and failure backoff. A manual request joins an active pass. Manual and event passes leave the scheduled periodic date in place.
Reply recovery and Desk notices have no periodic tick. The first change starts
a pass. Changes and deadlines that arrive during it share one more pass,
then the owner sets the next date, if any. Passes start at least a quarter of a second apart, and a failure waits longer.
Wall-clock and time-zone changes reschedule work. Only input delivered by the event stream clears a listener
warning. `LoopTickOutcome` distinguishes completed, skipped and failed work.
`doctor.run` reports the latest outcome and elapsed time measured this launch.
A registered service can still be off, waiting or unavailable. Doctor reports
replacement results and failure reasons. Telegram repair replaces a
missing poll runner before observing a successful poll.

The scheduler keeps the newest 32 beats per organ in memory. If a beat's
encoded outcome, note, yield, cadence and progress match the last row queued for that
organ in this process, the scheduler skips the Experience write for one hour
from that row's timestamp. This includes failed and held beats. A pass that found nothing
to do, after another that found nothing, is skipped too. A failed write stops suppressing later beats. After relaunch,
the scheduler rebuilds the history from retained rows and new live beats, so
failure counts and stuck verdicts can differ. Quit joins admitted beat writes
after their producers finish.

`MacSyncEngine` owns the paired-device bridge lifetime. The
[mobile companion contract](mobile_companion.md) explains its request,
snapshot and delivery paths. Derived data belongs with the source owner,
such as `UserPicture` on [memory](MEMORY_SYSTEM_MAP.md).

## Doctor

Start with the data root of the body under inspection. `DoctorChecks`
runs the registered checks and applies their repair scope. `DoctorReadout`
projects the resulting observations. Read the named row as evidence about the
thing it measured.

`DiskRoom` checks the data volume at launch and as turns come and go. **App Storage**
reports a shortage when the largest available capacity reading (ordinary or important usage)
is below 1 GiB. With neither reading it cannot infer a shortage. It tells the agent once
a day while the shortage lasts and names it on a failed save.
A write that reports a full disk or quota, including a database write, says where to free space
even if the volume reading is unavailable.

`app {"page":"diagnostics"}` reads Doctor's latest findings. Add
`item:"doctor"` for the report summary. Its `item_reads` lists the individual
findings available in the current report. Use `item:"doctor:session_identity"`
or another exact check ID or title for one redacted finding with its measurement
status and report availability. `report_availability: "current"` refers to the
saved report at `report_completed_at`. A focused read runs no scan or repair.
For duplicate names use the exact retained ID.

The Doctor summary and `doctor:live.background_loop.offdisk_backup` include
`backup_now` alongside the dated report. It reads only that loop and the standing of the
newest usable copy off this Mac: the worst of its own archive and every pack it names, by
their presence, size and upload state, and whether every pack's digest was read since the app
opened ([copies](canonical_data_paths.md#a-copy-of-the-agent)). The check
never unpacks or rehashes a copy. The [Mac activity read](CAPABILITIES.md) takes just the
automatic loop state, current check start and last completed capture from that same observation.
A running check may skip making a copy. An iCloud result for an older folder form covers its
manifest, not every file inside.

Prompt prefix health, subconscious vitals and model compensations measure from
the running build's first launch within the retained evidence window; when
retention has cut the window after that launch, the finding says it measures
the evidence kept since the cutoff and still names the true launch time. The
build identity owner checks `build_launch.json` for Doctor and at launch. A missing stamp or a verified
different build starts a new window. A version change at launch is told once with the agent's own changes. An unreadable or invalid stamp stays
on disk and leaves the window unmeasured. Doctor takes one fresh measurement
of these three after the first durable turn with a chance to supply evidence.
A completed turn with zero provider rounds leaves the refresh armed. A silent
turn that reached the provider still counts. An automatic scan can pick up a
pending turn after live checks and before repair decisions. It remeasures
only these three readings, updating their normal scan caches. It holds the
run until the snapshot is saved. Doctor
saves those rows and publishes the same rows. A later arrival or a turn during a manual
scan stays pending for a separate refresh. A failed refresh stays pending
until the next Doctor scan.

| Reading | Evidence owner |
|---|---|
| `live.background_loops` and `live.background_loop.<id>` | `NativeAgentEngine` reads manager status and receipts. `DoctorLoopHealth` reports an executing tick as active, with its start and wait evidence, and `DoctorLoopRecovery` reads whether a restart is due. The off-disk backup row adds its owner's evidence: the newest usable copy off this Mac, its standing, and any newer copy it cannot use. |
| `live.memory` | `NativeAgentEngine` queries the mounted store and checks graph reconciliation. It caches completed integrity readings. `MemoryStorage` runs `quick_check` on a fresh snapshot, can rebuild damaged derived FTS indexes and rechecks afterward. An interrupted rebuild or recheck retains confirmed damage. |
| `live.search` | `NativeAgentEngine` reads retained SearXNG evidence for live refresh. An explicit check probes the configured endpoint. |
| `live.agent_connections` | `NativeAgentEngine` reads contact and reply-path evidence. An explicit check also refreshes `AgentContactHealth`. |
| `live.providers`, `live.bridges`, `live.telegram` | `NativeAgentEngine` reads provider status, listener snapshots and Telegram poll evidence. Collection launches no new connection test or poll. |
| `live.tools`, `live.autonomy`, `install.data_root` | `NativeAgentEngine` reads part inventory, autonomy state and the installation marker. Collection starts no tools or unattended work. |
| `live.mac_operation_recovery`, `live.browser_operation_recovery` | `NativeAgentEngine` reads the [launch recovery states](INTERNAL_WORKINGS.md#operation-recovery); collection performs no recovery. |
| `live.pulses` | `NativeAgentEngine` projects the `OrganBody` readings. |
| `live.inspector_feed` | `InspectorFeedHealth` measures the observation attached to the renderer's Inspector. |
| `session_identity` | `SessionIdentityLedger` uses the checked session index and the source counts of the rows the history index holds, judged only while they are the transcript's revision on disk. The agent's own work conversations have no door to compare. |
| `live.embedding_download` | `DoctorEmbeddingDownloadCheck` reads the installed distribution and retained transfer evidence. |
| `live.cognition.*`, `live.phone_notifications` | `NativeAgentEngine` reads cognition runtime, persistence, receipts, readouts, body, capacity, associations, Context Flow, pairing and notification evidence. Collection starts no cognition pass, source reconciliation or push. |
| `status.desk_attention`, `status.activity` | `DoctorFacade` reads Desk waits and hierarchy, then activity, trace and experience settlement. These readings launch no replay. |

For `session_identity`, a missing index gets the first-run result. `SessionIdentityCheck` asks the
history index for each transcript's revision, first source and source counts (`ChatHistoryIndex.integrity(of:)`)
and opens no transcript itself; damaged, missing or changed evidence stays unjudged for that run. The ledger
keeps its summaries by transcript revision.

`DoctorFacade` publishes the aggregate loop check and per-loop verdicts from one reading.
Each reading replaces the whole family. Repair receipts stay with their checks even if verification fails.
Background work shows an explicit failure when its failure history is unreadable.
Stop preserves confirmed repair receipts. An interrupted run is incomplete and has no completion time.

`DoctorAutoRunLoop` takes the automatic repair path through the
`DoctorSafeRepairPolicy` scope. Failed checks and repairs name their cause.
A repair row keeps three facts apart: `repairApplied` is true only when the
repair's owner confirms it ran, the row's status is the fresh reading taken
after it, and what was wrong is gone with a fresh healthy reading, whoever fixed it.
A skipped or refused repair is never credited because the reading recovered.
Set automatic checks, startup checks and the interval through the
[Automatic Doctor settings](SETTINGS.md#automatic-doctor-and-search-service).
Use the domain owner and its [experience record](EXPERIENCE.md#one-record)
for the outcome of an effect.

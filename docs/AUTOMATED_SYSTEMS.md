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
delivery runs in the declaration's own queue, after any scheduled read of it,
and preserves any scheduled occurrence. Creation returns the saved watch ID
even if baseline verification fails, and the receipt reports that failure.
The first completed read can establish a baseline that was never saved. The
[manual cognition controls](SUBCONSCIOUS.md#run-a-clock-owner-now) have
their own owner admission.

`OneClock` rejects duplicate saved IDs and saves consumption, the next
occurrence and the owed instant in one write before offering it. The owed
instant belongs to the declaration that made it (its `made` or `since` mark):
a reused ID never inherits it, a withdrawal retires it, and a marked
declaration's offers run one at a time, in a queue of its own, against its
saved record. A scheduled read that ended while still owing an occurrence
holds its ID until the occurrence is taken or `schedule.cancel` retires it;
cancelling stops and joins the read's queue first. The owner
accepts with its own durable record (helper claim or missed run and part wake
claim, keyed by the instant; a MY QUEUE pass that read the Desk past the
instant and landed or ruled out everything due; for watches, scans and contact
conversations, which read now and ignore the instant, a completed read, a
recorded failure or saved reply rows), and
only then does a checked save clear the owed instant; anything short of that
leaves it owed and offered again on attach and after the next save
([The one clock](INTENTIONS.md#the-one-clock)). A failed save, of a consumed
occurrence or of a zone change's projection, keeps the other declarations
armed and tries again a minute later. A failed next-occurrence calculation leaves that
time pending with named repair while healthy siblings proceed. With a saved
projection zone or explicit calendar day, zone changes preserve the pending
civil date and minute of a calendar rhythm or the day of a deferred item,
including changes while the app is quit. Older rows missing both fields open at
their saved instant and assume the first live read's zone for later moves in
that run. The clock saves the reprojected instant before delivery. Intervals and
explicit one-shot instants stay absolute. `SchedulerJobNormalizer` places a
skipped spring-forward minute at the first minute after the gap, counts a repeated
fall-back minute once and bounds the recurrence search to one 400-year Gregorian cycle.

An unreadable clock file stops scheduled delivery. When the saved bytes do not
decode into a clock (malformed JSON or a duplicate ID), a new declaration
preserves the damaged file and starts a readable clock with that declaration.
A file that cannot be read at the moment, or a saved time that cannot be
projected into the current zone, fails the new declaration instead and leaves
every saved declaration as it is. Use `schedule.create` to redeclare watches
and scans.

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
The ID, input, baseline and any deadline live in the same record, and a read
saves its deadline and baseline together in one save after its news is accepted.

`schedule.list` shows `delivery: "on_change"` and explains that the watch
fires on change. A listed deadline is a backstop re-read at the next Calendar
window entry, or fifteen minutes after a Calendar read that failed. `schedule.cancel` withdraws the binding and its
deadline together. The Calendar catalog labels its recipe **When the calendar
changes**. The Mail recipe and existing timed watches keep their schedules.

`ScheduledReads` checks that the action and its arguments are read-only at
declaration. `NativeAgentEngine` checks them again at delivery before calling
the app door. `ClockWork` compares observed rows by meaning: ID fields and a
usable change stamp (a nonblank string or number) when both are present, and
the whole row otherwise. At every depth, a time field the Calendar and Reminders
readers render (`LocalPIMConnectorActions.isoFields`) is taken as its absolute
instant when it carries a zone or offset, and the reader's `timeZone` is left
out, so a move between time zones is not news. Day and floating values keep
their wall-clock form; IDs, titles and every other field compare as they are.
Each saved key names that form (`meaning:`); a baseline holding a key of
another form is replaced by the current reading without news. When the
change-driven Calendar or Reminders read covers everything it asked for (not
truncated, no further page), the baseline also keeps each row's ID fields
(`id:`, with the row's end instant when it has one, and a recurring event's
normalised start so each occurrence is its own). An ID from the last read
that is gone, and whose end had not passed, is news: the item was removed,
completed or moved out of what the watch reads. A partial read never calls
anything gone and keeps the last complete set of IDs for the next complete
read to compare. The creation receipt counts observations, not IDs. A
read cancelled before its news posts nothing and saves no baseline.
News uses the watch ID as its observation ID. A failed read or news save keeps
the prior baseline. After news is durably accepted, `ScheduledReads` advances
the baseline only if the saved entry still has the delivery's `made` identity,
even when an ID is reused.
Studio recall watches compare the requested result window after Studio checks
the journal history and amendments. A read with coverage gaps keeps the prior
baseline and leaves its repair owed.

The [dream and REM contract](COGNITION_WIRING.md#the-subconscious-loops--times-artifacts-re-entry)
owns night evidence and settlement. Events such as sense news reach
`Attention` as [happenings](EXPERIENCE.md) when their owner observes them.

## Background services

`NativeAgentEngine` starts launch-owned work. `BackgroundLoopLifetimes`
owns registration and teardown for managed services. `LoopScheduler`
holds their wakes and joins a manual request to the active tick. Change-driven
registrations have no periodic tick. Wall-clock and time-zone changes
reschedule work. Only input delivered by the event stream clears a listener
warning. A `LoopRunner` reports its own outcome. `tick()` discards that outcome,
and Telegram's `tickAndWaitForTurns()` explicitly waits for admitted turns.
`LoopTickOutcome` distinguishes completed, skipped and failed work. A
registered service can still be off, waiting, or unavailable. Doctor reports
the replacement result and its failure reason. Telegram repair replaces a
missing poll runner before observing a successful poll.

The scheduler keeps the newest 32 beats per organ in memory. If a beat's
encoded outcome, note, yield and cadence match the last row queued for that
organ in this process, the scheduler skips the Experience write for one hour
from that row's timestamp. This includes failed and held beats. After relaunch,
the scheduler rebuilds the history from retained rows and new live beats, so
failure counts and stuck verdicts can differ. Quit joins admitted beat writes
after their producers finish.

`MacSyncEngine` owns the paired-device bridge lifetime. The
[mobile companion contract](mobile_companion.md) explains its request,
snapshot and delivery paths. Derived data belongs with the source owner,
such as `UserMDGenerator` on [memory](MEMORY_SYSTEM_MAP.md).

## Doctor

Start with the data root of the body under inspection. `DoctorChecks`
runs the registered checks and applies their repair scope. `DoctorReadout`
projects the resulting observations. Read the named row as evidence about the
thing it measured.

`app {"page":"diagnostics"}` reads Doctor's latest findings. Add
`item:"doctor"` for the report summary. Its `item_reads` lists the individual
findings available in the current report. Use `item:"doctor:session_identity"`
or another exact check ID or title for one redacted finding with its measurement
status and report availability. `report_availability: "current"` refers to the
saved report at `report_completed_at`. A focused read runs no scan or repair.
For duplicate names use the exact retained ID.

The Doctor summary and `doctor:live.background_loop.offdisk_backup` include
`backup_now` alongside the dated report. It reads only that loop, its latest
verified capture this launch and the current upload flags. An archive's
identity is compared with the current profile and self. A missing reading
does not establish coverage. The check never unpacks or rehashes a backup.
A folder-only iCloud result cannot confirm every file inside a legacy copy.

Prompt prefix health, subconscious vitals and model compensations measure from
the running build's first launch within the retained evidence window; when
retention has cut the window after that launch, the finding says it measures
the evidence kept since the cutoff and still names the true launch time. The
build identity owner checks `build_launch.json` for Doctor and at launch.
Older stamps that predate `firstLaunchedAt` use their saved `writtenAt` when
their identity matches the running build. A missing stamp or a verified
different build starts a new window. An unreadable or invalid stamp stays
on disk and leaves the window unmeasured. Doctor takes one fresh measurement
of these three after the first durable turn with a chance to supply evidence.
A completed turn with zero provider rounds leaves the refresh armed. A silent
turn that reached the provider still counts. An automatic scan can pick up a
pending turn after live checks and before repair decisions. It remeasures
only these three readings, updating their normal scan caches. It holds the
run until the snapshot is saved. Doctor adds the list of repairs owed once,
saves those rows and publishes the same rows. A later arrival or a turn during a manual
scan stays pending for a separate refresh. A failed refresh stays pending
until the next Doctor scan.

| Reading | Evidence owner |
|---|---|
| `live.background_loops` and `live.background_loop.<id>` | `NativeAgentEngine` reads manager status and receipts. `DoctorLoopHealth` reports an executing tick as active, with its start and wait evidence, and `DoctorLoopRecovery` holds repair state. The off-disk backup row adds its owner's evidence: the newest verified copy and its capture time, and any copy it cannot read now. |
| `live.memory` | `NativeAgentEngine` queries the mounted store and checks graph reconciliation. It caches completed integrity readings. `MemoryStorage` runs `quick_check` on a fresh snapshot, can rebuild damaged derived FTS indexes and rechecks afterward. An interrupted rebuild or recheck retains confirmed damage. |
| `live.search` | `NativeAgentEngine` reads retained SearXNG evidence for live refresh. An explicit check probes the configured endpoint. |
| `live.agent_connections` | `NativeAgentEngine` reads contact and reply-path evidence and open repairs. An explicit check also refreshes `AgentContactHealth`. |
| `live.providers`, `live.bridges`, `live.telegram` | `NativeAgentEngine` reads provider status, listener snapshots and Telegram poll evidence. Collection launches no new connection test or poll. |
| `live.tools`, `live.autonomy`, `install.data_root` | `NativeAgentEngine` reads part inventory, autonomy state and the installation marker. Collection starts no tools or unattended work. |
| `live.mac_operation_recovery`, `live.browser_operation_recovery` | `NativeAgentEngine` reads the [launch recovery states](INTERNAL_WORKINGS.md#operation-recovery); collection performs no recovery. |
| `live.pulses` | `NativeAgentEngine` projects the `OrganBody` readings. |
| `live.inspector_feed` | `InspectorFeedHealth` measures the observation attached to the renderer's Inspector. |
| `session_identity` | `SessionIdentityLedger` uses the checked session index and source counts from the same transcript revision used for chat integrity. |
| `live.embedding_download` | `DoctorEmbeddingDownloadCheck` reads the installed distribution and retained transfer evidence. |
| `live.cognition.*`, `live.phone_notifications` | `NativeAgentEngine` reads cognition runtime, persistence, receipts, readouts, body, capacity, associations, Context Flow, pairing and notification evidence. Collection starts no cognition pass, source reconciliation or push. |
| `status.desk_attention`, `status.activity` | `DoctorFacade` reads Desk waits and hierarchy, then activity, trace and experience settlement. These readings launch no replay. |

For `session_identity`, a missing index gets the first-run result. Damaged
transcript evidence leaves its source comparison unmeasured. The ledger retains
source summaries by transcript revision. During a full check, chat integrity
validates each physical row and records the first non-system source, its time
and source counts for a clean, unchanged file. Session identity runs after it
and checks the file revision again. Damaged, missing or changed evidence stays
unjudged for that run, even when the file would fit the independent read budget.
Independent reads use the same message identity, role, content and provenance
checks within the 16 MiB per-file and 128 MiB total limits.
A matching summary lets the ledger judge a longer conversation without opening
the file again. A changed revision must supply fresh evidence.

`DoctorFacade` publishes the aggregate loop check and per-loop verdicts together, including on repair
rechecks. Background work shows an explicit failure when its failure history is unreadable.
A committed Desk reopening keeps its receipt in the repair result if follow-up fails or is stopped.

`DoctorAutoRunLoop` takes the automatic repair path through the
`DoctorSafeRepairPolicy` scope. Failed checks and repairs name their cause.
A repair row keeps three facts apart: `repairApplied` is true only when the
repair's owner confirms it ran, the row's status is the fresh reading taken
after it, and a fresh healthy reading settles the owed repair whoever fixed it.
A skipped or refused repair is never credited because the reading recovered.
Set automatic checks, startup checks and the interval through the
[Automatic Doctor settings](SETTINGS.md#automatic-doctor-and-search-service).
Use the domain owner and its [experience and repair record](EXPERIENCE.md#repair-is-owed)
for the outcome of an effect.

## 8. Bounded inspection

Read pending declarations through `OneClock.times`. See
[The one clock](INTENTIONS.md#the-one-clock) for declared and held sleepers
and time-zone changes.
Read a loop or Doctor status through its owner for the installed root.
Scheduling and stored status are evidence of their respective steps.

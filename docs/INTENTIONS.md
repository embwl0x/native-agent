# Intentions

This explains where the agent holds work it means to do, what returns that work to attention, and
which owner decides a moment or commitment has settled.

## Intention readiness

A change earns the agent a thought when it gives the agent a move toward something it holds.
Until that move is spent, answered or genuinely handed away, it belongs to the agent.
Free time makes the move possible and creates no reason of its own.

`DeskStep` holds the words, `when`, `until`, optional fixed `say` or carried `action`, and the
source and reply route. `MyQueue` interprets the step and uses the `DeskStore` revision
check to edit it. `AppToolExecutor` exposes `queue.add`, `queue.update`, `queue.done`,
`queue.drop` and `queue.list`. The Desk owns dependencies, closure, notes and archives.

`MyQueueReady` decides what is due. Home reads the between-turn decision and labels carried Desk
rows due for another look as held. Turn-triggered steps appear as waiting on Home until a matching
turn can take them. An invalid saved condition or unreadable evidence can report `unavailable`.
An unrecognized saved status string stays on its Desk item as unreadable and keeps the step from
running. A card-specific release must match the step's `after_card` condition. The legacy marker
still uses completion evidence for that condition. A non-string status fails the Desk read. Steps
restored from a prior life are shown as stopped.
A presence condition with no known transition stays `waiting`.

<a id="as-built-10-30"></a>

### Moments

| Moment | Owner and evidence |
|---|---|
| Once or recurring time | `IntentionClock` interprets `at` and `every` against the step's filing and end. `MyQueueReady` supplies the declaration to `NativeCognitionRuntime`. |
| User presence or message | `MyQueueReady` checks a newer [presence transition](mobile_companion.md#where-the-user-is) or a matching user turn. Who filed the step and whose arrival satisfies it are separate: the user's next message brings back a promise to the user in the conversation where it is owed, and a step the agent filed for itself from its own unsteered thought on a turn `TurnRunner.isUsersTurn` verifies as the user's (local Mac chat, signed phone, the saved Telegram owner), in any conversation. A channel turn admitted by membership alone never brings it back. |
| News | `NativeCognitionRuntime` receives committed `world` words and `CognitiveSubstrate` checks meaning against open topics. `MyQueue` writes the matching condition's release note under the revision check. |
| Body signal | `PartWakeCoordinator` routes observed signals and shares the file watch index with open intentions. `MyQueue` ties the release to the exact filed condition. See the [wake vocabulary](skill_manifest_spec.md#wake-signals). |
| Next turn, own turn, quiet or after a card | `MyQueueReady` checks the matching turn after filing, free time, or the exact card's completion evidence. |

A news or signal release is consumed only by a note recorded against an occurrence: the habit run
or speech settled for it, or the moment posted for it (`MyQueue.consumeRelease` notes the exact
release the moment's occurrence names, on its first post and on every retry, before the moment's
repair is settled). Releases are consumed through that occurrence's time; a later release shown
in the same moment comes back in its own. Any other note on the item leaves a release pending.

`queue.add` and `queue.update` check a new `file.changed:<path>` watch before filing it. This includes
clearing a causal wait or extending an expired step when that brings its file condition back into use.
The agent's save or enable of an active ability with a file wake uses the same check. The call returns
`file_watches` with the path and coverage after the Desk or ability catalog adopts the subscription.
Failure returns the reason and accepted input in that call, with the saved declaration if filing already
succeeded. The user's direct keep can proceed while its wake source is unavailable. A checked missing
path with an armed ancestor reports `waiting_for_path` and wakes on creation. Saved declarations use
the same [file source](SENSES.md#live-news-and-provenance) when rearmed.

A card continuation is offered an `after_card` step only while the Desk lets it proceed and it
has not ended; otherwise the card releases it to MY QUEUE, whose readiness brings it back. An
`after_card` step offered to a card continuation stays on the Desk until the receiving turn
acknowledges the handoff. `MyQueue` closes the offered revision. An inline refusal leaves the
step for **Try again**. A chat-tool approval refused before admission leaves its reporting turn
pending for reconciliation. An uncertain outcome holds the step for review without replay.

`NativeCognitionRuntime` rechecks readiness just before admission. A step that needs judgment
posts a due `moment` per occurrence to [attention](SUBCONSCIOUS.md#attention). Its short
heading stays within 280 characters. The same record keeps any remaining task text, including
the handle, separately from the receipt budget. A thought or a conversation return reads the
admitted words once. Scheduled recall can use the whole task without the heading. File limits
intersect across the steps that reached the turn. Older records keep their original text.

A request in the user's conversation normally returns there. For a watch the user explicitly
wants kept quietly, `queue.add` and `queue.update` accept `report:"quiet"` from the verified
user's own unsteered turn in that conversation. Future checks then open in private thought,
where the agent can record observations and judge whether anything warrants reaching out.
`report:"reply"` restores the normal route. Neither choice changes who asked. Fixed speech,
next-turn and user-message triggers cannot take a quiet report. Omitting the field on an edit
keeps the current agreement. Steps filed elsewhere open in the agent's own thoughts.

An interrupted personal return can carry verified changes and dated reads from earlier attempts
at the same occurrence. They leave its original digest and outstanding reply intact.
A moment whose step was refiled after it was made is let go
when next offered. A moment a thought holds (a member of an open attention batch)
is that thought's: its completion settles the moment, and nothing re-offers it meanwhile. For an
ordinary moment still owed and held by no thought (its thought stopped or never started, or its
Desk evidence was unreadable), the runtime uses one `OneClock` declaration to re-offer it 1, 2, 4,
8, 16 and 32 minutes after birth, then every 30 minutes, so a freed moment returns even when nothing
else changes, and later than at once after the user's Stop. The next Desk refresh after a thought ends (the turn's idle
edge) re-reads who holds what, and relaunch reopens every owed moment. The declaration is
withdrawn when no unheld ordinary moment remains owed; when what is owed or which thought holds it
cannot be read, the existing declaration is kept.

Between-turn `own_turn` and `quiet` work waits for 30 minutes since the last activity and for all
live conversations to close. An unassigned ordinary Desk item belongs to the agent just like one assigned
to it. Filing the same work under the agent's own name reuses the row.

For ordinary work, `MyQueueReady` compares the item's revision, the end of a deferral and
the closure of named dependencies with the latest occurrence recorded for that item.
Releasing an experience dependency revises the item. A new occurrence can bring work back
even if the previous thought left it open. A one-time `at` step first comes due at its
declared time. A later revision can bring it back in free time. Standing steps and habits
keep their own occurrences.

The [Desk next move](DESK.md#my-queue-and-waits) takes precedence over the stored timing.
A party wait suppresses turn triggers, free-time pickup, block review and outstanding offers.
A plain block eligible for review gets one look per revision in free time. A new local day
can satisfy a dated deferral or a rhythm. Midnight alone leaves a block unchanged.

`MyQueue.spoken` permits fixed words only on an eligible self-origin or user-owed step without
a worded end.
`TurnRunner.speakProactively` can append them to the user's current
conversation by a deduplicated delivery key. A retry reconciles the original destination. A
once-only step without a habit or rhythm has one delivery, the step as filed with those words
(`MyQueueReady.delivery`), however often it comes back; it stays spent until its words or timing
change. A speech settled before this identity existed, recorded against an occurrence since the
step's filing with the same words, counts as that delivery. A later pass can post the spent speech as a moment for judgment without saying the
words again. The moment carries the saved delivery verdict.
A bound [habit](HABITS.md) runs first. An uncertain or judgment-seeking result
travels on the moment with its receipt. A clipped receipt keeps effect uncertainty visible and
directs inspection to existing evidence. A step with an acknowledged [work review](EXPERIENCE.md#work-reviews)
can pick up the latest reviewed trace kind at its next ordinary moment. This adds no new wake.

### Until

A once step can close with admitted evidence of completion. An explicit end time controls expiry.
A condition in words can be settled with quoted evidence that it was met. A standing step remains
open after an occurrence. The filing default is once for an ordinary step and standing for a
rhythm. `MyQueue` settles saved carried results before choosing a step's ending for `queue.done`,
`queue.drop` and `desk.close`. Quiet alone leaves it open.

## Promises the agent makes

The [lived moment](SUBCONSCIOUS.md#lived-moments) digest judges each undertaking against
the whole exchange, [completed act accounts](EXPERIENCE.md#what-an-act-keeps) and shown open steps. Standing conduct without an ending
creates no work; conduct the agent undertakes to the user is [held in its self](AGENT_IS_THE_APP.md#the-self) instead. A report already given in the answer or an act already completed can leave
nothing owed. `MemoryManagerPromise` checks the undertaking's exact reply words and any
[completion evidence](EXPERIENCE.md#delivery-and-face) before passing on only remaining work.
An ending for an existing step goes in `settled` with its exact handle, evidence and reviewed
revision. A settled target cannot also receive a promise from the same judgment.

For an addition or restatement the digest names the exact open handle once and uses `keep`
unless the condition changes. A check or report that belongs to work already held goes on that
item. [Desk capture](DESK.md#my-queue-and-waits) keeps the instructions and records the
addition. The source quote travels with the session and turn in which it was
heard, independently of where the reply is owed. A new responsibility can file directly when the digest saw the full carried set
at its current revisions. The digest sees queue entries. The matcher also sees other carried
items, including those without steps.

`AdaptiveMemoryPromoter` files resolved groups independently. Only unresolved candidates
and their source excerpts go to the matcher, including uncertain grouping, partial or unseen
work, a changed revision, and older candidates without a recorded choice. It checks the wider
Desk and work already closed by this exchange. On a route that caches only whole earlier
inputs, the matcher sends its stable rules first and the changing evidence last.
It can group candidates, keep a condition or take an exact candidate condition.
A row without a step needs a candidate condition.
A conflicting target or invalid group condition leaves that group owed until a route change
or a newer successful answer on that route. A provider refusal waits the same way.
Capture identities use the original moment and candidate position through retries, closure
and archive. A changed revision cannot authorize a stale write.

Promise capture resolves an `at` condition through `MyQueue.When` and saves its absolute instant
before filing. Recovery uses that instant even if the Mac's time zone changes. Older promises
that saved local date words still load and resolve those words when filed.

A reply that ends on work the agent could have done in that turn ("Next I'm sending…") is read as a
promise for `now`: `MemoryManagerPromise` files it at the moment it was said, so it returns to the
agent in that conversation at once, with no 30-minute wait, to be done or given what it waits on.
A new commitment that waits on something not here yet takes `own_turn`.

`AdaptiveMemoryPromoter` can count a saved, nonempty reply as delivery on a local route in a
direct or channel conversation when it answers the user or the agent's own moment. Slack,
Telegram and phone delivery happen later and supply no such proof at this after-turn boundary.

Filing the agent's promises and settling open moments are separate after-turn obligations.
If matching promises to the Desk is rejected, the next drain reuses the captured promises
and gives the matcher the validator's complaint. Completed settlements remain settled
and the matcher can recognize those commitments on retry.

## When the last pursuit step ends

When the last live `lane_of` step finishes, is dropped or is canceled, the
open pursuit gets one decision on the agent's next own turn. The Desk records
the step handle, closing operation and outcome with the pursuit. A terminal
status alone supplies the status and any progress note. A later step ending
has its own operation, even when the same step reopened. Notes, free time and
relaunch cannot renew a spent ending.

The existing Desk refresh reads that ending at launch and on changes.
`MyQueueReady` applies the same free-time and readiness checks as for
`own_turn`. The pursuit stays outside ordinary pickup. The exact causal
offer carries the step and pursuit's steering and the closing sources. For
older journal entries without those sources, the experience record matches
the changed handle and operation ID. Missing evidence retains unknown steering.
The thought keeps the applicable file restrictions and goes through the same
unattended-work and [causal admission](#declared-pursuit-waits) checks.

At delivery and again under the Desk lock before spending the offer, a
closed pursuit, a new live step or a declared wait retires that return.
The private opening shows why the pursuit matters, what finishes it, when
to abandon it and how the step ended, within the usual space limit. It
shows them whoever's turn ended the step: the pursuit is the agent's own
and the thought is its own stream, while that turn's steering still rides
the thought and governs what it may do. The agent can continue with another `lane_of` step, name a
wait, finish the pursuit, let it go or tell the user. The ending alone
neither closes the pursuit nor sends a message.

## Declared pursuit waits

`queue.update {id, wait_for}` or `desk.wait {handle, on}` files one exact cause on an open
pursuit, queue step or Desk item the agent carries (assigned to the agent or to no one); an
item without a step gets one with no words of its own, so its wake always reads the item's current
title. `MyQueue` owns it and ordinary timing waits behind it, and the item no longer comes back on
free time. Declaring a cause on an item blocked by a described wait clears that block, so the wake
can happen. When the user's first promise lands on such an item, the promise keeps its origin,
conversation and reply route, and the wait, steering and narrowed file access stay. A time uses `{at: "<ISO instant with offset>"}`,
a committed happening uses its exact `kind` and `subject` (for example
`{happening: {kind: "returned", subject: "<exact subject>"}}`), and a Desk dependency uses
`{desk: "<handle>"}`. `wait_for: null` clears it. A step with a habit, fixed speech or a rhythm
takes no cause. A named or descriptive wait holds until the agent changes it.
`desk.wait {handle, on:"agent"}` hands ordinary work back for free time in one act.

A [live session send](agent-communication.md#live-session-jobs) is a job and
files no wait: the job returns its answer once to the commissioning conversation.

The queue reads the local offset shown in a result.

`NativeCognitionRuntime` matches the source's checked occurrence, and `ExperienceStore` records
its causal offer. A contact's delivery receipt or not-sent notice is not a conversation's return
and never answers a declared wait. For a time wait, a clock wake prompts a Desk refresh. `MyQueue` checks the
clock's saved delivery for the exact declaration, so a later refresh can offer it once the Desk
allows the step to proceed, including after relaunch or a clock rollback. The attended turn
saves its opening checkpoint with the step's authority, rechecks the declaration, and commits
consumption with the thought's reading claim before model work.
A stopped or empty thought after acceptance spends that cause. Other turns and unrelated changes
leave an unready wait parked. A current causal offer whose item is unready stays owed and is
offered again when the item is ready; only an obsolete declaration or finished work lets it go.
A cause that arrives while its item is blocked is not lost: when a Desk refresh finds a waiting
item ready that was not ready at the previous reading's own time, `NativeCognitionRuntime`
replays only those declarations, each with one offer for its latest committed happening and one
check of its Desk target. A replay whose lookup failed is kept in memory and looked up again at
the next refresh until it succeeds; relaunch matches every declared wait once at opening.

## The agent's words for it

File an intention with `queue.add {text, when?, until?, say?, action?, pursuit?}`. Filing reuses an
open step only for the whole same commitment: the same words, origin, conversation and reply
destination (its stable route fields, not per-message ids), timing, habit, speech and ending. Any
other filing is its own step; `queue.update` changes a step. Update only the named
fields. `pursuit: {title, why, done, abandon}` (all four required, nothing else) takes up the care a thought
is about as the agent's own pursuit. It opens only from the [thought about that care](SUBCONSCIOUS.md#a-thought-about-a-care)
itself (`MindStream.boundThoughtID`, with the turn's care wake), never from a turn another agent steered, and only
while the user's Autonomy admits unattended work (`UnattendedWork`); each refusal is plain and opens nothing.
`DeskStore.openPursuit` opens the pursuit, citing the care, and its first step (`text`, on `own_turn` or at one
time; any other `when` is refused) in one locked batch, writing the same step history `queue.add` writes. In that lock an open pursuit with
the same care, title, why, done and abandon is reused, a care cited by a canceled pursuit (the user's veto or one let
go) is refused, and the two-open limit refuses with no effect. The user can veto it from the Desk. The agent's
ambitions are its own words, and nothing in Swift chooses or writes one. A null action drops the binding, a null `say` clears fixed words, a null `until` clears
the explicit end, and an omitted `when` on add or a null `when` on update
selects `own_turn`. An explicit `next_turn` keeps its conversation rule. `queue.list` reads one compact row per
open step from `MyQueue.readout`: its name, bounded words, next move, effective condition, what holds it, what
brings it back (read against release evidence, so a released card or news step reads as released)
and any end, each field bounded; `updated_on` and `waiting_on_user` filter it as they filter `desk.read`. `desk.read` shows the same
reading, with the step's whole words and declared wait, on each step's item, and `desk.read {handle}`
reads one whole. [Desk](DESK.md) owns reading work and archives.

For turn-triggered steps, NativeAgent checks the visible queue against the
turn and the step's own conditions first. If any step qualifies, one readiness
plan covers the entire Desk snapshot, including parents and dependencies
outside the visible queue. Wake descriptions and resident-work recall use
the planner's direct blocker rule without calculating readiness. Closed work
keeps its history on the Desk. Only open items carry current waits and
blockers into recall or a wake.

`TurnEngine` shows up to six intention rows in the prompt. On the user's turn
those rows show only due steps, with a remainder count and `queue.list` for more.
A message verified by `TurnRunner.isUsersTurn` with no other agent steering
also shows up to six recent owner waits from that Desk read, with
`desk.read {waiting_on_user:true}` for the rest. These are questions to
check against the message. They stay held until the agent judges the answer
and hands the item back or closes it. A bound
thought opens with a `# What woke me` section for each distinct carried step it can
show from the same live Desk read. Each section gives that step's own words, the
current trigger for a step listed in the queue, `until` and any stopped reason or
unreadable status. It gives the item's live Desk status, purpose, blocker,
outstanding dependencies and decision need. A pursuit lane can also show
its pursuit's purpose, reason, finish and abandonment conditions. The sections share 4 KiB of UTF-8 and
clip longer fields after accounting for the shorter sections. An unavailable step
leaves the others eligible. A step shown in the opening is omitted from the
intention rows and its resident-work atom is suppressed before selection. For a
turn another agent steered, the opening shows only steps belonging to a resolved
peer on the turn and omits their pursuits. The context trace times the
[audience decision](agent-communication.md#identity-and-authority) on peer
turns inside `context.intentions` as `context.intentions.audience`.

Thought admission assigns work identity `carry.<handle>` only for a single
distinct carried step. A turn carrying that identity suppresses the item's
resident-work atom before selection. A batch has no work identity or single-step
habit attribution. The [working set](ANATOMY_OF_A_TURN.md#recall-unavailability)
owns the unavailable projection.

## What stays a rhythm

Part schedules, timed connector watches, proactive scans and helpers' cadences are time declarations
served by their respective owners. The [Calendar and Reminders catalog watches](AUTOMATED_SYSTEMS.md#watches)
follow EventKit changes. Calendar also declares its next window entry. A morning brief part can be called or bound to a queue step.
Its bundled manifest declares no wake time. The [agent's hour](SUBCONSCIOUS.md#the-hour) begins at
a presence edge.

<a id="the-one-clock-source-built-11-05"></a>

## The one clock

`OneClock` owns declared times in `clock/times.json` and runtime-held deadlines. EventKit
watch bindings and the Calendar watch's next window entry share the durable record. A due
occurrence is consumed and owed in one save: the next occurrence or one-shot end, and `owed` holding
the due instant on that time. An owed instant belongs to the declaration that made it, named by its
`made` mark (a watch or scan) or `since` stamp (a timed cause): a redeclaration under the same ID
with another mark starts with nothing owed, a withdrawal retires what its declaration owed, and a
restore merges owed instants only between the same declaration. A scheduled read that fired and
ended while its occurrence is still owed keeps its ID: `schedule.create` refuses the ID until the
occurrence is taken, and `schedule.cancel` retires it. The clock offers each owed instant
to its owner's handler with that instant, handing it the declaration as it is saved at that
moment. A marked declaration's occurrences, and the read `schedule.create` takes at creation, run
one at a time in one queue per declaration, so a second timed watch read compares against the
baseline the first one saved, and a replacement never waits behind its predecessor.
`schedule.cancel` stops and joins that queue before it retires the declaration, so a cancelled read
posts no news and saves no baseline under a later declaration of the same ID.
Acceptance is the owner's own durable record, never a clock row. A helper's run claim or missed
run and a part's wake claim are keyed by the instant, so a repeated offer finds them and does
nothing more. MY QUEUE accepts after a Desk pass that read past the instant at the current Desk
revision, posted every moment that came due or found it no longer due, and recorded no failure: a
moment that did not reach attention, or fixed words that did not land, keep the occurrence owed.
A re-offer of a settled occurrence keeps the original handoff. New provenance applies to
subsequent work. At launch, a stale posting repair for a recurring check can settle against
the exact saved occurrence and its earlier acceptance evidence. A closed card alone is
insufficient. Signal releases, habit receipts and fixed speech retain their own settlement.
Several owed instants of one recurring intention are answered by its latest occurrence, which is
the intention's own meaning of a missed time. Watches, scans and contact conversations read now:
they ignore the instant, and their record is a completed read, a recorded failure, or the contact's
saved reply rows. Only after the handler returns does a checked save clear the instant. A throw, a
stop, a quit or process death leaves it owed. Attaching a handler and every later successful clock
save offer each owed instant again. A failed clearing save leaves the instant owed for the next
offer. Quit cancels offers without joining them. A Calendar read saves its next window entry with
its baseline, in one save after its news is accepted, so a failed read or news save sets its retry
only over the deadline it read. Older rows without `owed` load and behave as before.
The clock advances from the current time and applies the Helpers spacing floor before saving the
next occurrence of a helper's cron or interval. An unchanged rhythm keeps its pending date during
redeclaration when the date meets the floor. A new date must be at least one spacing floor past the
last consumed occurrence. If the floor is unreadable, the due occurrence stays pending.
A preference change in NativeAgent, helper redeclaration, or relaunch rechecks the pending rhythm.
An unreadable clock or failed save leaves the occurrence pending. A failed save, of a consumed
occurrence or of a zone change's projection, keeps every other declaration's deadline armed and
tries again a minute later, with its repair owed. One invalid recurrence can report its own repair while healthy siblings proceed. An offered occurrence opens the owner's work. Its
outcome belongs to that owner.

`schedule.list` includes pending reads and reads that still owe an occurrence.
`oldest_owed.at` is the oldest outstanding occurrence and its status is
`awaiting_owner_result`. A fired one-shot has `next: null` and keeps its ID
in the list for `schedule.cancel` until settlement or cancellation clears the
occurrence. A recurring read can show both `next` and `oldest_owed`.
An unreadable payload reports the affected ID and reason on its own row. If
the read still has its saved declaration mark, `schedule.cancel` can retire
it and returns an unavailable readout under `withdrawn`. The clock checks
the same mark when withdrawing the declaration.

`schedule.list` identifies source-driven watches as firing on change. A
listed next time is a backstop re-read. For the Calendar watch it is when the
next event enters the watched window, or fifteen minutes after a read that failed. Watch rows carry `last_fire` with
`at` and `wake` (`change` or `clock`) when a fire has been recorded.
The model reads these instants and the next time with the Mac's current offset.
A saved clock delivery still supplies evidence for a source-driven watch.
The creation baseline and launch refresh are excluded. Missing or unreadable
evidence gives `last_fire` a status of `unknown` and a reason.

`OneClock` arms a separate sleeper for each set. A system clock change rechecks both sets.
A time-zone change resets the process's cached system zone first, so the turn's clock line, `time.now`, date words and
Calendar reads all follow a Mac that travels, then rechecks declarations, including pending civil occurrences.
`clock/zone.json` records the zone last shown in the turn's clock line. When the zone moves, the line reports the prior zone and the
move time for twelve hours, dated by the system's own zone link so a move made while the app was quit counts too.
Only a missing record starts a new history. If the record is unreadable or malformed, the clock line reports the history as unavailable
and preserves the saved bytes. It also reports the history as unavailable and preserves the prior record if the zone has changed and
the system zone link's modification time cannot be read.
On launch and during live zone changes, `OneClock` uses each saved time's projection zone or explicit calendar day to recover the
pending civil occurrence. Older rows missing both fields open at their saved instant and assume the first live read's zone for later
moves in that run.

`ScheduledReads` can ask the registered watch handler to take a baseline at creation using
`OneClock.deliverNow`. This preserves any declared occurrence. When no handler can read it
or the baseline cannot be verified, the result returns the saved watch ID and names the gap.
The first completed read takes the baseline if one was never saved.

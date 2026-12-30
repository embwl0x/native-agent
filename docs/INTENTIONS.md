# Intentions

For a filed step, check [the call](#the-agents-words-for-it), [ending](#until)
and [readiness](#intention-readiness) before [work in hand](#the-thing-in-hand).
For a missing round, follow [the work conversation](#a-piece-of-work-has-its-own-conversation),
[its wait](#declared-pursuit-waits), [the clock](#the-one-clock) and [return](#a-return-always-ends).
For a commitment inferred from a reply, start at [promises](#promises-the-agent-makes).

## The agent's words for it

`queue.add` takes `text`, [`when` or `wait_for`](#declared-pursuit-waits), `until`, `aim`, `best`, `needs`, `say`, `action` and `pursuit`.
`MyQueue` edits `DeskStep` under a `DeskStore` revision check.
Reuse an open commitment only for matching words, owner, origin, conversation,
stable reply route, timing, habit, speech, [needs](#what-can-still-be-spent), [ending](#until) and supplied wait
and aim. A missing aim fits any. `queue.update` changes named fields only.
`reused` keeps the saved choice and leaves Make untouched. If Make cannot mark a changed
choice, the receipt reports that alongside the saved step. Null clears `action`, `say`,
`aim`, `best` or `needs`. Omitting `when` on add or resetting it to null on update means now.

`aim: {met, against?, unless?}` defines [success](#work-goes-on-until-it-is-what-was-asked).
For `pursuit: {title, why}` require `met` and the [care thought](SUBCONSCIOUS.md#a-thought-about-a-care)
itself (`MindStream.boundThoughtID`). `DeskStore.openPursuit` locks care, aim
and first step together, due now or on the first declared cause. Reuse by
care, title, why and aim keeps the original timing. Respect the user's refusal.
Opening leaves a Desk row the user can veto without ringing.

`queue.list` gives compact steps including releases and blockers. Filter
by `updated_on` or `waiting_on_user` as in `desk.read`. Open the full
[Desk](DESK.md) item with `desk.read {handle}`. Use `desk.close` to close
or `queue.drop` to remove the step.

### What can still be spent

Give `queue.add` or `queue.update` the user's remaining `needs` as a whole.
Each key names one need on this step. Optional `after` names another key here.
Each need takes one option, for example

```json
[{"key":"photo","one_of":[{"start":"2027-01-07T10:00:00-05:00","end":{"start":"<event id>","minutes":-30},"minutes":20}]},
 {"key":"print","after":"photo","one_of":[{"pool":"print credits","take":2,"capacity":6}]}]
```

Either edge takes an ISO instant or [an event edge](#following-an-event-or-reminder).
Windows take uninterrupted minutes on one calendar of the user's time. Endpoints may touch.
Amounts use whole units shared by exact pool name. Every declaration must agree on capacity.
Unfiled and old steps contribute nothing. Stop, expiry or closure removes a step. Deferral keeps it.

The receipt's `room` checks all visible open needs together. `queue.list {what_if:[…]}`
tries extra needs without filing. Use `[]` for the current fit. This can reveal private commitments and
Calendar availability. Outside the user’s own turn in a verified conversation it refuses without listing steps.
Options count from one. Two steps might each use either opening yet need both between them.
Each spare window or amount can go **on its own**. A witness makes no booking.
`calendar.free_busy` keeps Calendar's literal answer and reports what spending the
queried window elsewhere would change. Create and move compare before and after.
Only verified user conversations get the comparison, in the current conversation alone
when cross-conversation recall is off.

`DeskRoom` tries each choice and each permitted time order. For a fixed order
starting each block at its first gap can only leave more time for the rest.
It checks each supported window again as busy and measures spare amounts across
all feasible choices. A failed fit names a conflicting subset. Beyond eight needs,
32 options, 512 busy intervals, 31 days of coverage or 100,000 search steps per
calculation, the answer is unknown. So are filtered, incomplete or ungranted reads
and unresolved edges. Replace an unbound occurrence with `queue.update`.

`QueueSourceTime` checks on Desk and Calendar changes. Recording the last proved
fit preserves the filing. A loss asks the agent once per affected step to reconsider
without executing it, delivering a reminder or changing the schedule. A wait still
needs its own trigger, even in the same batch. Admission requires readiness and
fresh proof. Unknowns stay quiet. Recovery lets a later loss count.

### Until

`MyQueue.Until` in `MyQueue+Waiting.swift` controls lifetime. `aim.met`
holds the goal. On add or update, words in `until` describe that aim, including with speech,
an action or a rhythm. A time still sets expiry. `unless` ends the aim unmet.

| Call | Omitted | `null` | `once` | `standing` | Future time |
|---|---|---|---|---|---|
| `queue.add` | Default | Default | One completion | Keep open | Expire then |
| `queue.update` | Keep saved end even if timing changes | Default | One completion | Keep open | Expire then |

Default means `standing` for the resulting rhythm and `once` otherwise.
A once step can close on admitted completion even on a rhythm. Silence proves
nothing. Settle carried results before closing or dropping. The receipt previews
up to three rhythm times before expiry, only one for `once`.

## Intention readiness

`MyQueueReady` decides when the agent has a move. A [Desk wait](DESK.md#my-queue-and-waits)
takes precedence over timing. Party waits suppress pickup, turn triggers,
review and outstanding offers. Review a plain block once per revision. Midnight
can satisfy a deferral or rhythm but cannot release a block by itself.

Compare revision, deferral and closed dependencies with the last occurrence and
handled revision. The turn's own edits cannot wake it again. A user edit can,
even after the first due `at`. Unassigned ordinary work counts as assigned to
the agent. Naming the agent again reuses it.

Home names the awaited message. Unknown presence waits.
Invalid conditions or unreadable evidence can show `unavailable`. An unfamiliar
status string blocks the item. A non-string fails the Desk read. Prior-life
restores show as stopped.

### Moments

| Moment | Owner and evidence |
|---|---|
| Calendar or Reminders | [One source time](#following-an-event-or-reminder) resolves to one ordinary `at`. |
| Once or recurring time | `MyQueueReady` reads `at`, and `IntentionClock` reads `every` against the step's filing and end; `MyQueueReady` supplies the declaration to `NativeCognitionRuntime`. |
| Presence or message | A new [transition](mobile_companion.md#where-the-user-is) or [user row](#a-wait-is-a-row-that-can-arrive). Any conversation can wake the original work, with its steering intact. |
| News | [Hearing](SUBCONSCIOUS.md#what-someone-is-counting-on) checks since filing or last handling, up to seven days back. `MyQueue` records the release quote and source under revision check. Untrusted words cannot release fixed speech or a write. |
| Body signal | `PartWakeCoordinator` routes observed signals and shares the file watch index with open intentions. `MyQueue` ties the release to the exact filed condition. See the [wake vocabulary](skill_manifest_spec.md#wake-signals). |
| Now | A step with neither `when` nor `wait_for` is due as soon as the turn that asked for it has ended and the Desk lets it proceed. |
| After a card | `MyQueueReady` checks the exact card's completion evidence. |

See [Until](#until) for recurrence and [fixed speech](#fixed-speech) for reminders.
After sleep a rhythm brings back the latest intended occurrence before the step expires.
A repeated local minute counts once. For a queue rhythm that follows local time, moving the Mac
to another zone cannot repeat an accepted date and time. Intervals and fixed instants keep their
absolute timing. Home shows the next time once the clock accepts
the current occurrence. The step’s own end closes it as expired. Today shows an
outstanding time beside the next one.

Consume news and signals only through the named occurrence's time, on a
settled habit or speech note or the posted moment. `MyQueue.consumeRelease`
checks the exact release on every attempt before settlement. Later releases
and unrelated notes leave work pending.

Check `file.changed:<path>` before filing or reactivating, including removal of
a blocking wait, extension past expiry and agent saves or enables of abilities.
`file_watches` reports adopted coverage. Report failures with any already saved
declaration. The user may keep directly despite unavailable coverage. An armed
ancestor gives `waiting_for_path` until creation. See [file source](SENSES.md#live-news-and-provenance).

`after_card` follows the exact [replacement](EXPERIENCE.md). Missing or cyclic
links wait. If unready or ended, leave release to queue readiness. Close the
offered revision only after the receiving turn acknowledges it. Inline refusal
leaves **Try again**. Pre-admission chat approval refusal leaves reporting owed.
Unknown effects require review without replay.

`NativeCognitionRuntime` rechecks before admission. Post one judgment `moment`
per occurrence to the work conversation, keeping full task evidence beyond
the short heading. `MyQueue.narrow` intersects file limits and accumulates
steering from filing and every release before running. Later work inherits both.

### Fixed speech

`MyQueue.spoken` requires eligible self-origin or user-owed work without an
aim. Track user requests for words and action separately through edits, using
saved origin for older steps. Only the scheduled action carries that authority,
with no settings elevation. [Habits](HABITS.md#binding-and-running-a-habit) run first.

For a requested timed reminder with fixed words and no action, recheck the
Desk revision and time, then file one matter. Its alert can ring mid-turn
with the due time and no message text. Opening it leaves the transcript copy
owed in due order. Each destination keeps its receipt. Other speech files and
posts together.

`TurnRunner.speakProactively` deduplicates by delivery key. Keep the requested
conversation from filing or save the dispatch choice before append. The
transcript can confirm delivery even after claim expiry. Without habit or
rhythm, a once step stays spent until words or timing change. A committed
reminder can return for judgment with its verdict without speaking again.

### Watching a read

A step filed for a time wakes the agent whether or not anything changed, and its receipt says so.
A watch looks without a thought and wakes the agent on a change. A Desk watch compares one answer. For selected fields use
`action:{action:"web.read",args:{url},watch:["text.editions"]}`. Dots enter objects or JSON text.
Whole JSON text compares as data, multiline text by line. The first read sets a baseline.
`WorkRows` compares rows within each list’s coverage. Leaving a page proves no removal.
A `github.read` pull binds to its repository and number at filing. Watch its `checks_state` to wake
when the checks on its head pass or fail, once for the whole set.

A step that comes back shows its two latest notes. A habit that returned `needs_me` leads with that reason.

For one question use [pane reads and code](ONE_DOOR.md#views), up to eight named reads.

```js
{action:"queue.add",args:{text:"Check release readiness",when:"every 2 hours",
  action:{watch:{reads:{build:{action:"web.read",args:{url}},
    notes:{action:"files.read",args:{path},on:["file.changed:"+path]}},
    code:`function face({reads:r}) {
      return kit.all(
        kit.fact(r,"build",v=>JSON.parse(v.text).green),
        kit.fact(r,"notes",v=>v.content?.trim()==="approved" ? [true,"approved"] : null))
    }`}}}}
```

Each test returns true, false, null for pending, or `[boolean,short words]`. Give each name
one test. Missing, failed, partial, clipped or stale reads stay unknown. `kit.all` and `kit.any`
keep only relevant unknowns. The first decisive answer and later changes carry both
verdicts and the facts that moved them. Failures report once. Reads skipped after
a decisive answer stay due, including earlier failures.

Without `on`, reads follow the step’s signal or rhythm. Signals refresh matching reads.
After `every` seconds the next look refreshes that read. `MyQueueCarried` keeps masked
readings until due, rebound or retimed. `desk.changed` includes round outcomes and
next moves. Bookkeeping and circular watch links stay quiet.
Use `file.changed:<path>`, `project.changed:<name or path>` (one project root),
`session.changed:<id>` (with its peer), `source.changed:<source>` (granted calendar,
reminders, messages, mail or files), `desk.changed:<id>` or `happening:<kind>:<subject>`.

`queue.list` names fields or reads. Open with `desk.read`, rebind with `queue.update`,
end with `queue.drop` or close on the Desk. Unchanged costs no thought. Use `news:true`
beside `watch` for next-turn news or outer `say` for fixed words on field change or yes.
An aim needs judgment. News or delivery can end a once step. Use `until:"standing"` or a deadline to continue.

<a id="a-piece-of-work-has-its-own-conversation"></a>

## A piece of work has its own conversation

`WorkConversation` opens a `builder` conversation when work outlives a turn.
The Desk links to it on both devices. “What started this work” opens the
[original message](conversation-context-history.md). Moments, causes, helper
and job answers return here. A user message here is still the user's turn.

Reserve by asking message and session. A later ask before admission supersedes it.
A watch claims the asking route once (`WorkConversation.answerRoute`). Report only
requested results, changes, updates or action the user must take. Only completed
reports go there, even after restart. Check the asking chat first. Save chat
and phone returns there once with their ground.

Pieces run beside chat. `MindStream.takeSeat` respects cores, heat and Low
Power Mode. `MacActSerial` hands over the screen one act at a time, releasing
held keys and buttons. Settling the piece can end model rounds (`TurnEngine+WorkSettled`).
A routed return with only commentary still gets to answer or choose silence.
A user or unidentified reading still needs an answer.

<a id="a-piece-opens-already-looked-at"></a>

### Repeating reads

`WorkLooks` rebuilds up to six looks from the latest prior turn's closing
`tool.dispatch` details and `TurnTraceEvent.calledKey`. Require successful
effect-free reads, still read-only within file limits. Skip untrusted steering.
For Claude Code or Codex heads with saved positions, ask for [updates](agent-communication.md#codex-sessions)
once per peer and session regardless of counts. Compare the saved ask before reporting a new head. Follow a Claude send by its job.
Job looks read the current attempt without waiting and retire on its accepted ending. Other calls keep arguments.
Version evidence opens only on demand.
once per peer and session. Compare the saved ask before reporting a new head. Other calls keep arguments.
For pictures check access and revision only. Keep the receipt IDs together in `mind.picture_check`
so a later wake can offer the same page or crop. A changed or unknown revision breaks silence.

`WorkRows` compares [held reads](ONE_DOOR.md#scripts) and complete answers still in this turn.
Match exact JSON first, then name or ID in order, preserving duplicates. Compare Chrome lines
across actions on the same tab, document, address and scope. A clipped page or changed coverage cannot establish removal. GitHub's
moving overview is a page. Ignore its automatic start shift, elapsed age and
`AppAction.looked` metadata. Preserve explicit `since` and deadline changes.

Record looks for next time. On a rhythm alone after silence, the bundled
turn ends on CPU only if the work stands and all reads match with complete coverage
on both sides, including the session head before an empty update. Otherwise show
the evidence. Aimed work omits the prior act summary. A [fresh look](#a-fresh-look)
omits all of it. A user message in the work conversation or identifying the
piece by row, linked Make item, handle or all meaning words of its title
starts looks alongside opening. Include them when ready without delaying speech.

A refiled step retires an old moment at offer. An open batch owns its moment
until settlement. Reoffer unheld debt at post-turn Desk refresh and relaunch.

<a id="work-goes-on-until-it-is-what-was-asked"></a>

## Work goes on until it is what was asked

A piece of work that needs more than one look has an **aim** (`DeskAim`, one field on the step):

| Field | What it holds |
|---|---|
| `met` | What the user would call finished, in their words. |
| `against` | What it is compared against: a picture, page, number or path. |
| `unless` | What would make the agent let it go. |

A pursuit's finish and its condition for letting go are these same fields.

On work the user asked for, the end of one round can open the next in the work's own
conversation. The same holds for the agent's own work at **Whenever I like**. `DeskRound` on the item says how the last one ended, read from that round's own acts (`WorkRound`), never from its words:

| The round | What follows |
|---|---|
| `made` something that landed, or took in what came back to the piece, and left the piece open | A [fresh look](#a-fresh-look), at once. |
| `looked`: a fresh look that found it not there yet | The next round that makes, at once, with what the look said. |
| `behind`: a job, helper, awaited send or command it set going is still running | The piece waits for that result, which opens the next round. |
| silent, landed `nothing` | Stay open, even after a fresh look. Wait for edits, changed files or sessions, returns, filed times or the user. Deletion before watch attachment counts. |
| otherwise landed `nothing` | Ask the user about the chosen version. An own pursuit rests until [an hour of its own](SUBCONSCIOUS.md#the-hour). Two consecutive such rounds let it go (`DeskItem.ranDry`). |
| `stopped` by the user | Nothing, whatever it was set to wait for. The stop stays over the ending of any round that was running, until the user says to go on: that hands the piece back (`resumed`), and the next round opens. Only what they said after the Stop does; a decision made before it leaves the Stop standing and says so. |

**An own thing.** The filing turn gives a step its owner. Work begun in the agent's own thought stays
the agent's through edits, rounds, commands and helpers. A user request keeps its own timing, even in
a pursuit's conversation. A requested return there leaves the pursuit's round untouched. For an older
step with no saved owner, only a pursuit counts as the agent's own work (`DeskItem.isOwnWork`).

[Own-work limits](SETTINGS.md#my-inner-life) apply under every Trust mode.
Off declines new own steps and preserves open ones. [Work in hand](#the-thing-in-hand)
decides what can run. No round budget ends a piece. Continue until success,
[expiry](#until) or reasoned release. A [declared wait](#declared-pursuit-waits)
pauses it.

### What counts as progress

`WorkRound.left` records a hand's first success, a made thing or a finding
kept, sent or made with a reference to a site or file read outside the agent's
records that round. Reply prose alone proves nothing. Keep the finding, source
answer and checked outputs across later making. New Make work inherits the
verified Desk handle unless another item is named. At close retain the chosen
revision and its matching check. User-continued results reach What changed.
[Care settlement](SUBCONSCIOUS.md#a-thought-about-a-care) also covers release.
A round that makes opens with the work's history, the aim, what it is compared against, the version
chosen so far (`best` on the step) and the newest. What a round did is read from what each act says it did (`ActDid`): looking, keeping
the agent's own record and not known are never making.

<a id="a-fresh-look"></a>

### A fresh look

After making without closing, `TurnArrival.fresh` keeps the same agent, model,
conversation and Stop behavior. Show the aim, comparison, versions, opening
calls, [check addresses](ONE_DOOR.md#one-made-thing) and user feedback by
version and spot. Omit history, Desk account, held notes, lived moments and
prior reads. New words in the asking chat reach a return. Keep tries private.
Choose the closest version without making. Close on success or tell the next round what is off and
where. A provider limit holds the look until service resumes.

`best` is one exact version of a made thing, `{ref, version}`, or words where the work has none
(`DeskChoice`). It belongs to the aim, not to the thing: two pieces of work can choose different versions of the same thing. Make keeps a
chosen version while the work is on the Desk, the piece's row opens that version and says what the latest is, and `reply.attach {ref}` in
the piece's conversations carries it. A chosen version that is gone is said to be gone.

### Evidence at close

`WorkRound.sight` reports missing looks, unchecked outputs and vanished choices
without blocking closure. Keep Make outputs and named files, otherwise the
newest. Ignore unnamed temporary scratch. At settlement and close record
each distinct owed or chosen revision opened after its last change. File
writes invalidate prior path checks. Make checks stay with their versions.
For a new choice consult retained work acts. A complete `files.list` can verify
a folder or deletion at the matching revision. Listings, searches, nearby
commands and user taps never prove opening a file.

[Promise judgment](#promises-the-agent-makes) needs the user's words to close
aimed work. Round proofs and next steps stay on the piece. In the asking turn
file unrelated proofs separately. Save the answer destination with the answer
so recovery still delivers it.

### Before the user leaves

On a verified user turn, inspect [open aims](#what-the-turn-sees) when the
user is leaving or starts work that will run without them. Ask together for
decisions only they can make and state what silence would mean. Approaching
[quiet hours](RHYTHM.md) prompts inspection alone.
A piece gets its aim at `queue.add {aim}` or when the reply admits unfinished work
(`basis: "unfinished"`). Quote the ask and the reply. A user, peer or helper can ask.
Keep the sender and answer route. App prompts and thoughts cannot ask.
A finished answer, a real choice for the user and a suggestion about something else file nothing. "Keep going" from the user is the
same ask continued. A piece the user asked for goes on whether or not Autonomy allows unattended work, because it is not unattended;
the agent's own pursuits need it. Trust judges every act either way.

`WorkPieceRow` under the initiating reply opens the conversation and shows
the quoted ask, current progress, chosen versus latest version and Mac
[Stop](STOP.md#stop-a-piece-of-work). Flag changed words or aim since filing.
An account with a usage or billing limit, missing sign-in or no model [holds the round](TURN_RESILIENCE.md#provider-liveness), which goes on by itself. When a round ends on another failure, a piece owed to the user
asks them, naming what the provider said. `BodyAwake` keeps the Mac awake while such work is going (the screen may sleep) and
otherwise only holds off App Nap. A pursuit at rest does not keep the Mac awake. It weighs that again when the Desk, own work level or unattended switch changes and when any turn opens or ends, a stopped one
too; Diagnostics says what it is awake for, since when and on which power, and what it was awake for before. Closing the lid still sleeps the Mac, and on battery the row says so.

### Commands that outlive a call

`BodyCommands` takes `run_id` in the same conversation and shell to inspect,
[stop](STOP.md#stop-the-identified-run) or see a recent ending. A background run reports
“settling” until its redacted output and any `result.page` handle are ready.
Redact before clipping and save before posting.
Stop quiets the return. Launch recovers only unheld returns and reports an
unknown ending if only launch was recorded.

<a id="a-return-always-ends"></a>

### A return always ends

What comes back is given to its conversation in one batch, and the batch has one ending. [What went
wrong](EXPERIENCE.md#a-fault-is-read) is said by that ending and kept nowhere else.

- **It is read again at admission.** Once the conversation's line is held, the item is read again. Work that
  was closed, stopped, put off or changed meanwhile does not run its old words: a stopped or unready item's
  moment waits, and a changed item is read afresh. A helper's or contact's answer to work that has since
  closed or stopped is kept as evidence against the item and starts no turn, unless its job or message was sent after the close.
- **It goes back where it was asked.** A batch holds one address. Direct job and contact answers need the
  saved address, even when another door opened that chat. Desk and peer conversations keep their own routes.
- **Its place is gone, or it no longer fits.** The agent is told in its own stream, with the reason and what
  came back, under the same limits.
- **Its attempt was lost** (no answer and no resumable checkpoint). The batch ends as lost and its members are
  offered again in a new batch that says an earlier attempt left no record, so the agent checks before doing
  anything again.
- **It was lost twice.** That pass offers the batch no more. An aimed piece the user is owed says so to them as its question.
- **The user pressed Stop.** The cause an aimed piece waited on is spent. Quit, relaunch and failure never spend one.

The ending clears the one-shot wait its accepted moment names, compared under the Desk lock, and marks the
revision the turn handled (`MyQueue.handled`), both in the same settlement and before the batch closes. A wait
declared since is left alone. When `job.receivedIn` shows an answer was read whole in either conversation that
gave the job, it starts no turn. The commissioning room's `agent.accept` on that exact ending
also receives it. A separate reply, question or Desk occurrence keeps its own obligation.

A command or job can finish while the return pass is choosing a batch or waiting for a turn to answer.
If another handoff arrives during selection, the pass checks for unclaimed results before waiting.
The pass offers the new evidence at that conversation's [next round boundary](ANATOMY_OF_A_TURN.md#an-arrival-joins-a-running-turn),
with no second Desk opening. A fresh look or a different reply address keeps its own admission.
Only a confirmed reading spends the joined batch. If the reader stops first or cannot take it, the pass
still owns the open batch.

## Promises the agent makes

`MemoryManagerPromise` finds each clause in the [exchange](SUBCONSCIOUS.md#lived-moments)
across differences in case, spacing, quotes and dashes. Keep the reply's characters.
Check [act accounts](EXPERIENCE.md#what-an-act-keeps) exactly. Record and omit only the
faulty row. File remaining work. Lasting conduct belongs in [the self](AGENT_IS_THE_APP.md#held-or-recalled).
An ending in `settled` requires a reviewed revision, exact handle and
[proof](EXPERIENCE.md#proof-of-delivery). Never add a promise to that same target.

### Proof after a change

A claim that something now works owes a `prove` step only for changes the
turn made and has yet to check. Bind `subjects` to exact `about` names and
their last changes. An unsupported name files nothing. Older subjectless
proofs stay unverified.

`MemoryManagerAct.proved` checks order at judgment and filing. Require a
completed look after each subject's last change and quote an outcome covering
one of them. A command can change a file. Naming it cannot establish a look.
Script reads count through their own acts. The person who heard the claim
can settle it. After-turn closure of an aim needs the user's words.

Link the exact quote to an unfinished ask by original zero-based candidate
position or to the checked revision of an open aim or proof. Preserve aim
and condition. Recognize closed proof only by exact handle and verified
settlement in this exchange. Without a link file separately.

### Matching and recovery

Digest and matcher share the carried `desk.N` reading. Require unique resolution
to handle and revision. Expand whole redacted rows shortest first. A cut or
redaction makes a row `partial` and prevents binding. Items without queue
steps are `attach_only`. Add to existing work with `keep` unless timing changes.
Retain source session and turn independently of reply destination.

`AdaptiveMemoryPromoter` files resolved groups independently after revision
checks, including closures verified against Desk or archive. Send only
unresolved candidates and excerpts to the matcher, including older candidates
without saved choices. Use the current Desk and this exchange's closures.
A new step needs an exact candidate condition. A proof separated from a
changed target takes its own turn even after `keep`.

Conflicts, invalid group conditions and provider refusals await a route
change or newer successful answer on that route. Preserve original moment
and candidate position across retries, closure and archive.

Keep the condition as said and save the absolute instant of an `at` time for recovery.
`DeskWaitReading` binds it like a queue step, counting from the reply. A known ending
or elapsed time opens the work immediately. Card completion follows its decision.

Unfinished work the agent could do now returns now, once the conversation it was said in has
finished any turn already under way and that turn's judgment: what is being done there is never
opened beside it (`HeardPromises`). When the turn that filed an item says it again and judgment
reads that back after the item's visit, the words are kept on it and it stays at rest, unless
they change its time, wait, aim or proof (`DeskItem.hasHeard`). For words, name the user,
the speaker answered or a contact or helper. Subjects can be paraphrased.
Bind a report to the job or send outstanding here. Other words wait for news by meaning.

`AdaptiveMemoryPromoter` can count a saved, nonempty reply as delivery on a local route, in a
direct or channel conversation or wherever the user spoke. A verified caller reply can settle
only that caller's report. Slack, Telegram and phone delivery happen later.

Filing the agent's promises and settling open moments are separate after-turn obligations.
If matching promises to the Desk is rejected, the next drain reuses the captured promises
and gives the matcher the validator's complaint. Completed settlements remain settled
and the matcher can recognize those commitments on retry.

## The thing in hand

`WorkInHand` says which one piece the agent is in the middle of and where it stands: going, or waiting and on what. It is read from
the Desk every time and written nowhere. The piece is an open one whose conversation has begun, or an own thing from the moment it is opened, that is no habit, fixed speech or
rhythm: the one last moved among those that can go, else among those at rest after a round, else among those that wait. Home shows it under
My mind, opening its conversation, and the presence lines read the same value.

`WorkInHand.forHour` selects only [own work](SETTINGS.md#my-inner-life).
The user must enable it and allow unattended work under Autonomy.
At either daily level, reserve a matching occurrence for the next permitted
[hour](SUBCONSCIOUS.md#the-hour). Take a single round, fresh look, released
habit, fixed speech or rhythm occurrence with its original identity. At
Whenever, rounds can follow each other while away. A running round can finish
on return. Wait for departure before the next. Reoffer on level change.

An already going piece needs no hour. A resting pursuit names its live care
held alone. A waiting result may travel with a work wake on **My hour**.
Fixed acts keep ordinary settlement. With no piece, owed input or another
agent's words at opening, keep the hour with its care.

## When the last pursuit step ends

When the final live `lane_of` step ends, the Desk keeps its handle, closing
operation and outcome on the open pursuit. A terminal status alone provides
only status and progress. Reopening can produce a new ending. Notes and
relaunch cannot renew a spent one.

At launch and on change `MyQueueReady` applies ordinary readiness and
[causal checks](#declared-pursuit-waits). Combine steering from pursuit,
step and closing sources, preserving unknowns and intersecting file limits.
Retire the return on pursuit closure, new live step or declared wait.
Recheck after acquiring the conversation.

The private opening gives purpose, aim, any abandonment condition and ending.
The agent can continue, wait, finish, release or speak. The ending alone
neither closes the pursuit nor messages the user.

## A wait is a row that can arrive

A `DeskWaitRow` names the experience that moves work by kind, speaker and subject.

| `{row: {…}}` | Arrives with |
|---|---|
| `kind:"message", who, about` | The user's or a contact's next message, optionally by door, conversation or exchange ID. A mail address or phone number in `who` waits for their next [letter or text](SENSES.md#what-the-user-granted), whatever its subject. A sent letter ID in `about` requires its reply. |
| `kind:"act", about` | The agent's next successful use of that action, such as `agent.send`. |
| `kind:"answer", about` | The user's decision. Withdrawal or expiry tells work waiting on that card it closed unanswered. |
| `kind:"result", who, about` | A job, helper or contact coming back. A full job ID or unique short ID here waits for a terminal return, including failure. Questions and pickup notices leave the wait open. A supplied contact must match the job. |
| `kind:"arrival", about` | The user being `here` or stepping `away`. |

`when_user_messages` waits for the verified user at any door or a named one;
in Slack, for whoever writes there.
Append `reply:<id>` for a question or message they point to (`reply:this`
in interpretation), `conversation:<id>` for a record or thread, `card:<id>` for a
decision. For `about:<words>`, local memory selection weighs the promise's
words against the message. Keep each declaration’s decision by message ID.
Unchosen subjects stay quiet. Standing waits advance by time and row.

`DeskWaitReading` binds a named report to one outstanding local job, then looks
for the latest unanswered send here. Otherwise wait for the next message. Reject mismatched contact
and message. A bound exchange cannot be passed over or replaced by later
traffic. Report its actual ending, including cancellation, failure or loss
of contact. Filing another wait replaces the binding.

Match the same identity at filing, commit (`NativeCognitionRuntime.committed`)
and catch-up from declaration, including rows received while closed.
Use sender address, letter ID and reply link or the text's number. Require
read access. A withdrawn text cannot release a wait. Bind `mail.recent` to
the row and available header and account evidence. Older groups without spans
give no attributed passage. Comparison needs no model. For meaning see
[`on_news`](SUBCONSCIOUS.md#what-someone-is-counting-on).

Rows and times are spent once. A lone happening or `{desk:id}` stands
until replaced or cleared. Direct commands refuse impossible or ended waits and
word-only blocks by the agent. `DeskWaitRow` names malformed fields.
Ask via `on:"owner"` with the question in `note` or release with a reason.
The user can still block work. Older word-only waits on agent work become
notes to take up (`DeskItem.takeUpWordWait`).

## Declared pursuit waits

`DeskWaitReading` reads `when` and `wait_for` on `queue.add` and `queue.update`, and `on` in `desk.wait`.
Name a time, a duration (`in 20 minutes`, `{minutes:20}`), an [event edge](#following-an-event-or-reminder),
a contact, a conversation, a subject, a signal, news, a [row](#a-wait-is-a-row-that-can-arrive)
or a happening by `{kind,subject}`. Words about what someone says need a contact I know; for news of it, give `{news:"…"}`.
In a message, `about` words name a subject unless they
identify a door, conversation or exchange. A Desk id waits for closure, `{desk:id}` for change.
A record or return id waits for settlement. An exchange waits for its answer and a
[job](agent-communication.md#live-session-jobs) for its terminal result, even if stopped.

Give a list or both fields for whichever comes first; a list of one is that one. First is when each thing happened: a Desk
item's first change since the wait, not its latest edit. A queue rhythm alone repeats.
In a list its next occurrence competes once. Two rhythms and past times are refused.
For example `on:[{contact:name},{minutes:5}]` brings the work back once and says which came.
The window starts before validation. Each Desk target has its own baseline and each event
its own binding. The earliest time uses [saved clock delivery](#the-one-clock).
`NativeCognitionRuntime` compares committed arrivals on release, readiness and relaunch.
The winner supplies the evidence and limits. `ExperienceStore` saves one offer per race.
Recheck the declaration, readiness and unattended authority before model work.
[Settlement](#a-return-always-ends) spends the whole race.

A declared wait can accompany other edits. `MyQueue` files it on a carried item, creating a step
if needed, and clears a prior party hold or described block under the same revision check.
A matching edit keeps the start and baselines. `wait_for:null` removes the declared wait,
revealing any underlying timing. A new `when` replaces timing. The first promise added to a
waiting item keeps its own origin, conversation and reply route and the item's wait and limits.

## Following an event or reminder

For a brief half an hour before a meeting, use `queue.add` with
`when:{start:"<event id>", minutes:-30}`. The same object works in `queue.update` as
`when` or `wait_for`, and in `desk.wait` as `on`. Use one of `start`, `end` or
`due` (a Reminder id). For a repeat, include `occurrence` with that event's
`start_at` or that Reminder's `due_at` from the source read. Calendar's original
occurrence date survives detachment. Reminders exposes the individual item id,
so completion ends the wait even if another copy comes due.

Signed whole `minutes` count elapsed time, zero if omitted. A day stays a local
calendar date. Count from the start of that day in the Mac's current zone, or
from the exclusive end day for an all-day event's `end`.

`QueueSourceTime` checks the existing read grants. A new wait needs a definite
reading. The Desk keeps each identity and resolved instant, rechecked at
launch, on changes, wake and zone changes, then at admission. A title never
selects an item. If a calendar is unavailable or a range misses the occurrence,
the last time stands, marked unverified with the age of the saved time. Confirmed
removal, cancellation, completion or loss of a due date brings the step back for
judgment once, without running its habit or delivering its fixed words.
The source time holds the next round of work until release, even if the last round
would have continued automatically. The Desk locks in the checked occurrence for handoff. Later edits in Calendar or
Reminders cannot create another delivery. Keeping the condition in promise capture
keeps the link. Replacing the timing with a fixed time removes it.

## What the turn sees

Opening and joined messages carry matching promises once under full authority.
After reader and judgment finish, open exact waits reach their work conversations.
Weigh only subjects the reader missed, together against the original words,
including before a competing deadline. Without authority only the work
conversation receives the result under the combined limits.

A verified user turn without agent steering can review six recent owner waits
(`desk.read {waiting_on_user:true}`) and six actionable user aims, excluding
pursuits and untrusted work. Owner waits need a handback.

The work conversation opens with its live item, trigger, aim, ending and
blockers, including stopped or unreadable status and relevant pursuit context.
Clip longer fields first within 4 KiB. Suppress duplicate intention rows and
resident-work atoms before selection. Under peer steering show only work of
a resolved peer on the turn and omit pursuits except on their own return.
See `context.intentions.audience` for the [decision](agent-communication.md#identity-and-authority).

The [working set](ANATOMY_OF_A_TURN.md#recall-unavailability) says what a turn is told when this cannot be read.

## What stays a rhythm

Part schedules, timed connector watches, proactive scans and helpers' cadences are time declarations
served by their respective owners. A rhythm is said (`every 2 hours`, `every Sunday at 8 PM`, `weekdays at 9:00`)
or given as five cron fields; helper schedules read the same days and times. Cron steps must be positive integers. Invalid saved rhythms stay visible for repair. The [Calendar and Reminders watches](AUTOMATED_SYSTEMS.md#watches)
follow EventKit changes. Calendar also declares its next window entry.
[The agent's hour](SUBCONSCIOUS.md#the-hour) follows presence and rhythm.

## The one clock

`OneClock` owns durable declarations in `clock/times.json` and deadlines
held in memory. Keep EventKit bindings and Calendar window entries in the
durable record. Firing alone proves no acceptance.

### From due to accepted

1. Save the next occurrence or one-shot end together with `owed` for the due
   instant. Bind debt to the declaration's `made` mark or `since` stamp.
   Reusing an ID with a new mark starts clean. Withdrawal retires its debt.
2. Wake the Desk once for queue times. Deliver other instants with their
   declarations. Serialize creation reads and timed reads per declaration
   so each sees the last baseline. `schedule.cancel` stops and joins that
   queue before retirement. Replacements have separate queues.
3. Require the owner's durable evidence. Preserve exact accepted instants
   and gaps, grouping local rhythms by zone even during expiry or deferral.
   Older groups can take the saved projection zone. Preserve acceptances
   and cancellations under original marks. Restore merges only matching
   debt, subtracts acceptances and honors cancellation. A copied Desk filing
   can establish the mark before the clock has recorded it.

### Evidence by owner

- **My Queue.** Use one Desk revision for times and answers. Match moments,
  held offers, notes and handoffs by declaration and instant. Only the latest
  missed rhythm needs fresh action. Acceptance settles its elapsed deferral.
  Reconcile interrupted habits from their original receipt. Preserve blocked
  debt. Commit projection and answers together, acknowledging fresh handoffs
  against the same revision.
- **Helpers and parts.** Key run, missed-run and wake claims by instant.
  Advance helper cron and intervals from now under the spacing floor.
  Preserve a compliant pending date on unchanged rhythm. Recheck at preference
  change, redeclaration and launch. An unreadable floor leaves the date pending.
- **Watches, scans and contacts.** Read current state. Clear only after return
  and checked save of completed read, recorded failure or saved reply rows.
  Throw, Stop, quit or failed clearing leaves debt. Handler attachment and
  later successful saves reoffer it. When an old handler releases an offer,
  any debt passes to the new handler. Quit cancels offers and joins source-driven
  ones. Calendar saves baseline and window entry together after news acceptance.
  A failed read or news save sets retry only over the deadline read.

An unreadable clock leaves work pending. A failed consumption or zone save
keeps other deadlines armed and retries after a minute. Invalid recurrence
affects its row alone.

### Reading scheduled work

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
Wake and changes to the system clock or zone also prompt the Calendar and Reminders watches
to compare against the saved baseline through the same queue.
The creation baseline and launch refresh are excluded. Missing or unreadable
evidence gives `last_fire` a status of `unknown` and a reason.

### A change of time or zone

`OneClock` rechecks durable and in-memory deadlines on system clock change.
A time-zone change resets the process's cached system zone first, so the turn's clock line, `time.now`, date words and
Calendar reads all follow a Mac that travels, then rechecks declarations, including pending civil occurrences.
`clock/zone.json` records the zone last shown in the turn's clock line. When the zone moves, the line reports the prior zone and the
move time for twelve hours, dated by the system's own zone link so a move made while the app was quit counts too.
Only a missing record starts a new history. If the record is unreadable or malformed, the clock line reports the history as unavailable
and preserves the saved bytes. It also reports the history as unavailable and preserves the prior record if the zone has changed and
the system zone link's modification time cannot be read.
On launch and during live zone changes, `OneClock` uses each saved time's projection zone or explicit calendar day to recover the
pending civil occurrence. A row with neither opens at its saved instant and assumes the first live read's zone.

`ScheduledReads` can ask the registered watch handler to take a baseline at creation using
`OneClock.deliverNow`. This preserves any declared occurrence. When no handler can read it
or the baseline cannot be verified, the result returns the saved watch ID and names the gap.
The first completed read takes the baseline if one was never saved.

# Intentions

This explains where the agent holds work it means to do, what returns that work to attention, and
which owner decides a moment or commitment has settled.

## Intention readiness

`DeskStep` holds the words, `when`, `until`, optional fixed `say` or carried `action`, and the
source and reply route. `MyQueue` interprets the step and uses the `SwiftNativeDeskStore` revision
check to edit it. `AppToolExecutor` exposes `queue.add`, `queue.update`, `queue.done`,
`queue.drop` and `queue.list`. The Desk owns dependencies, closure, notes and archives.

`MyQueue.readiness` checks the actual condition. An invalid saved condition or a throwing
readiness check can report `unavailable`. A presence condition with no known transition stays
`waiting`. A stopped or expired step remains ineligible. `MyQueueReady` and
`NativeCognitionRuntime` determine which ready steps can be offered between turns. The turn can
also read ready work and intentions that come to mind from what it is reading.

<a id="as-built-10-30"></a>

### Moments

| Moment | Owner and evidence |
|---|---|
| Once or recurring time | `IntentionClock` interprets `at` and `every` against the step's filing and end. `MyQueueReady` supplies the declaration to `NativeCognitionRuntime`. |
| User presence or message | `MyQueue` checks a `PersonPresence` transition newer than filing or the recorded user message that matches the condition. See the [presence contract](mobile_companion.md#where-the-user-is). |
| News | `NativeCognitionRuntime` receives committed `world` words and `CognitiveSubstrate` checks meaning against open topics. `MyQueue` writes the matching condition's release note under the revision check. |
| Body signal | `EnginePartWake` routes observed signals and shares the file watch index with open intentions. `MyQueue` ties the release to the exact filed condition. See the [wake vocabulary](skill_manifest_spec.md#wake-signals). |
| Next turn, own turn, quiet or after a card | `MyQueue` reads the turn condition or the exact card's completion evidence. |

`NativeCognitionRuntime` rechecks readiness just before admission. A step that needs judgment
posts a due `moment` per occurrence to [attention](SUBCONSCIOUS.md#attention). A promise can
return to the conversation where it is owed. For an ordinary moment still owed, the runtime
uses one `OneClock` declaration to re-offer it 1, 2, 4, 8, 16 and 32 minutes after birth, then
every 30 minutes. It withdraws the declaration when no ordinary moment remains owed.
Between-turn `own_turn` and `quiet` work waits for 30 minutes since the last activity and for all
live conversations to close.

`MyQueue.spoken` permits fixed words only on an eligible self-origin or user-owed step without
a worded end.
`SwiftNativeChatOrchestrationClient.speakProactively` can append them to the user's current
conversation by a deduplicated delivery key. A retry reconciles the original destination. A
later pass can post the spent speech occurrence as a moment for judgment without saying the
words again. A bound [habit](HABITS.md) runs first. An uncertain or judgment-seeking result
travels on the moment with its receipt.

### Until

A once step can close with admitted evidence of completion. An explicit end time controls expiry.
A condition in words can be settled with quoted evidence that it was met. A standing step remains
open after an occurrence. The filing default is once for an ordinary step and standing for a
rhythm. `queue.done` and `queue.drop` close the named step through the Desk after saved carried
settlement. Quiet alone leaves it open.

## Promises the agent makes

`MindMemoryJudgment` can return promise and settlement candidates from the shared
[lived moment](SUBCONSCIOUS.md#lived-moments). `AdaptiveMemoryPromoter` uses the recorded origin,
shown evidence and current open Desk rows to adjudicate filing, updates and closure. A promise
requires a delivered reply or the applicable recorded evidence. It keeps the existing step when it
restates already held work. Stable capture identity survives closure and archive. Interrupted
filing or settlement keeps the work owed, and a retry reconciles the captured identity. The Desk
remains the authority for whether the step is open.

`AdaptiveMemoryPromoter` can count a saved, nonempty reply as delivery on a local route in a
direct or channel conversation when it answers the user or the agent's own moment. Slack,
Telegram and phone delivery happen later and supply no such proof at this after-turn boundary.

## Declared pursuit waits

`queue.update {id, wait_for}` files one exact cause on an open eligible step. `MyQueue` owns it
and ordinary timing waits behind it. A time uses `{at: "<ISO instant with offset>"}`, a committed happening
uses its exact `kind` and `subject` (for example
`{happening: {kind: "returned", subject: "<exact subject>"}}`), and a Desk dependency uses
`{desk: "<handle>"}`. `wait_for: null` clears it.

The queue reads the local offset shown in a result.

`NativeCognitionRuntime` matches the source's checked occurrence and `ExperienceStore` records its
causal offer. The accepted attended turn rechecks the declaration and consumes that offer before
model work. A stopped or empty thought after acceptance spends that cause. Other turns and
unrelated changes leave the wait parked.

## The agent's words for it

File an intention with `queue.add {text, when?, until?, say?, action?}`. Update only the named
fields. A null action drops the binding, a null `say` clears fixed words, a null `until` clears
the explicit end, and a null `when` returns it to `next_turn`. `desk.read` shows the recorded
condition and its effective outstanding waits. [Desk](DESK.md) owns reading work and archives.

`SwiftNativeTurnEngine` shows up to six intention rows in the prompt. The user's turn shows
only due steps, with a remainder count and `queue.list` when more are held. The
[working set](ANATOMY_OF_A_TURN.md#recall-unavailability) owns the unavailable projection.

## What stays a rhythm

Part schedules, timed connector watches, proactive scans and helpers' cadences are time declarations
served by their respective owners. The [Calendar and Reminders catalog watches](AUTOMATED_SYSTEMS.md#watches)
follow EventKit changes. Calendar also declares its next window entry. A morning brief part can be called or bound to a queue step.
Its bundled manifest declares no wake time. The [agent's hour](SUBCONSCIOUS.md#the-hour) begins at
a presence edge.

<a id="the-one-clock-source-built-11-05"></a>

## The one clock

`OneClock` owns declared times in `clock/times.json` and runtime-held deadlines. EventKit
watch bindings and the Calendar watch's next window entry share the durable record. A registered
handler receives a due declaration after the next occurrence or one-shot end is saved. A missed
recurring declaration delivers the saved due occurrence once when the handler is available, then
uses the next occurrence after the current time. An unreadable clock or failed save leaves
delivery unconfirmed. One invalid recurrence can report its own repair while healthy siblings
proceed. A delivered clock occurrence opens the owner's work. Its outcome belongs to that owner.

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
Calendar reads all follow a Mac that travels, then rechecks declarations, including pending civil occurrences. The clock keeps the zone it was last read in (`clock/zone.json`); when that zone moves, for twelve hours the turn's clock line
says which zone it moved from and when, dated by the system's own zone link so a move made while the app was quit counts too. On launch,
`OneClock` reads the saved next instant in the current zone. The record lacks the prior zone
needed to recover the pending civil minute after a zone change while the app was quit.

`ScheduledReads` can ask the registered watch handler to take a baseline at creation using
`OneClock.deliverNow`. This preserves any declared occurrence. When no handler can read it
or the baseline cannot complete, the result names the gap and the first reading that
completes takes the baseline.

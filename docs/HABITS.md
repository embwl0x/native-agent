# Habits

This explains how the agent chooses to bind a repeated handling to a moment, how the run settles,
and how repeated hand work reaches the turn.

## Binding and running a habit

`MyQueue` stores the optional `DeskStep.action` beside the step's timing and ending.
`queue.update` binds that call under the Desk revision check, or drops it with `action: null`. An
omitted field retains its stored value. [Intentions](INTENTIONS.md) owns the step and its
readiness.

On an eligible occurrence, `NativeCognitionRuntime` asks `PartWakeCoordinator` to run the carried
action as a gated self-call. The call carries step provenance and the admitted model binding. The
habit runs before any fixed words. A refusal, failure, pending decision, unknown effect, a
read-only gathering run without an authored action, or a returned `needs_me` leaves a moment for
judgment with the existing receipt. Completed handling can leave a note and close a once step. A
standing or recurring step stays open.

`MyQueueCarried` reserves an unknown-outcome receipt before effects. If readiness changes before
dispatch, it withdraws only the unstarted reservation matching the occurrence, receipt and
data-root life. Once dispatched, `NativeCognitionRuntime` settles the observed receipt even if
readiness changes. If the result needs an `already_looked` handback, it awaits that handback under
the original occurrence and route before moving on. The handback omits the instruction to act
again. A clipped receipt leads with the recorded status, reported effects and any remaining
uncertainty. When the dispatch supplied a receipt ID it points to that receipt through
`trace.recent` under the current turn's authority. The read can show only retained evidence.
Missing output never calls for rerunning the habit. An interruption preserves uncertain work for
reconciliation. An action waiting on speech or Desk settlement continues from the saved result.
The owner keeps owed notes and closure idempotently by occurrence. A moment for spent speech
carries its delivery's saved verdict; a once-only step with fixed speech and no habit or rhythm has
one delivery however often it comes back ([Intentions](INTENTIONS.md#moments)). A rebind carries a separate occurrence identity.

## Learning a handling

`EngineCarriedHabits` joins the terminal and dispatch closure of a mind-stream turn in either
order. Only the later saved sequence can start learning, and only with a single
`work.identified` key of `carry.<handle>`. The ordinary `turn.ended` wake stays independent.
Only that turn's pending trace writes need to settle. Learning requires a clean trace with
mind-stream acceptance and a completed terminal record with no failed or timed-out tool slot. One
`tool.dispatch.closed` must account for contiguous dispatch ordinals held by that turn through
closure. Closure seals the count, and the turn handed to after-turn memory promotion holds no
coverage: the digest and other work correlated to the turn take no ordinal, are not part of the
handling, and their memory model calls are not counted in its cost. Each included begin needs
a matching end with a successful, complete, nonpreview receipt. Direct part wakes and standalone
card settlements emit dispatch receipts without turn coverage. Explicit `partial` or `unknown` effects disqualify
the trial. A missing `effects` field is allowed. The handling follows begin order.
The [hand's receipt rule](ONE_DOOR.md#one-door-every-action) identifies a successful
top-level `app` batch or script and its deliberate immediate children in the same turn.
The handling includes both native and authored children. Authored parts contribute
their own ID. Each included action keeps a digest of its recorded arguments
without the door's own fields. A recorded call too long to read back whole
leaves the trial's inputs unkept. Automatic calls are skipped.
`CarriedHabits` retains the last eight trials per step, for up to 256 steps, in
`mind/habits.json`. More than 64 actions leave the trial without a handling. Damaged ledger bytes
are preserved.

`CarriedHabits` compares repeated handlings through [Expectation](SURPRISE.md#the-law). Two
handlings are the same when they used the same set of actions, whatever their order or repetition;
the offer names that set. The hit cost is the repeated handling's mean model-call count. The miss cost is one run plus the
trials' mean model-call count. A standing handling can be offered on an eligible moment once per
local day. A single authored action can be offered directly when every trial behind it ran it once
with no arguments, since the offer carries none; otherwise the offer says so and asks the agent to
keep the arguments and repetition it needs in what it binds. Mixed hand work can be kept as an
ability first. The agent chooses whether to bind it. Partial, unidentifiable or unreadable
evidence earns no standing.

<a id="h4--one-crystallizer"></a>

### H3 — keep what repeats, not what happened once

`TurnEngine` meets ordered action names through the bounded `FamiliarLines` record. The first
meeting records the sequence. A later meeting refreshes it and can attach `practice` to a tool
result once per turn, traced in `practice.keep`. A resumed turn reads the saved result events
to keep that limit. The bundled turn carries the note into its next model call if it continues.
When the stem substitutes a practice recognition into a note, it preserves
other words the turn program composed.

Practice checks completed operations of active, callable authored abilities at their current
versions. A successful script or batch, or consecutive direct actions, can bring one to mind
after two or more steps including a fresh read. All steps must qualify together. A preview,
held answer, a read that did not return its whole page or a failed step breaks the sequence; a page with more after it is a whole step. Only action names enter
familiarity. They cannot establish that the arguments or intent were the same.

- A finished read-only script or batch can match a single ability's **whole** call sequence,
  even when it read the same way twice. Two abilities with that exact sequence stay unnamed.
- To recognize an **opening**, at least two different actions must start a completed run in
  order. Every matching beginning must point to one ability and one remaining sequence.
  A run that ends there also competes. Repeating one generic read never predicts an ending.
  The note names the ability and how to call it. The agent decides whether it fits what
  remains and which effects have already happened.

Read sequences without a match stay quiet. Landed hand work across at least two different
actions (excluding `ability.save` from that count) still qualifies on its own, as does one
call repeated in at least three consecutive rounds under that call's identity. For landed
work the note can name up to three parts in catalog order that used the same consecutive
actions. An intervening read in the recorded operation breaks that match. Recognition
never runs or changes a part.

Without a match the usual hand-work note still invites the agent to keep the handling via the
[ability lifecycle](skill_manifest_spec.md) when the work will come again.
The request's specifics become inputs, nothing made during the run is built in, and the ability runs
once on this request before the agent relies on it. A one-off needs no ability.

# Habits

This explains how the agent binds a handling to a moment, how the run settles,
how a lesson becomes the way an act is done, and how work that comes again meets what it took before.
A **habit** is bound to a moment; a **hand** stands before an act.

## Binding and running a habit

`MyQueue` stores the optional `DeskStep.action` beside the step's timing and ending.
`queue.update` binds that call under the Desk revision check, or drops it with `action: null`. An
omitted field retains its stored value. [Intentions](INTENTIONS.md) owns the step and its
readiness.

On an eligible occurrence, `NativeCognitionRuntime` asks `PartWakeCoordinator` to run the carried
action as a gated self-call. The call carries step provenance and the admitted model binding. The
habit runs before any fixed words. A refusal, failure, pending decision, unknown effect, a
read-only gathering run without an authored action or a [watch](INTENTIONS.md#watching-a-read), or a returned `needs_me` leaves a moment for
judgment with the existing receipt. Completed handling can leave a note and close a `once` step,
even on a rhythm. A standing step or one with a future cutoff stays open.

`MyQueueCarried` saves an unknown-outcome receipt before any effect, and `NativeCognitionRuntime` settles it with what was
observed, even when readiness changed meanwhile. Missing output never calls for running the habit again: an interruption keeps
what is uncertain for reconciliation, a handback (`already_looked`) is awaited under the same occurrence and leaves out the
instruction to act, and a clipped receipt leads with the status, the effects and what is still uncertain. Owed notes and closure
are kept once for each occurrence, and a rebind is a separate one. A moment for spent speech carries its delivery's verdict; a
once-only step with fixed speech and no habit or rhythm has one delivery however often it comes back
([Intentions](INTENTIONS.md#moments)).

## A hand

What the agent learned about an act comes before a call it would change, or after one that did not go through, and
never after one that went right ([when a lesson comes](MEMORY_SYSTEM_MAP.md)). It can also become how the agent does that act. **A hand is an ability that answers one of the
body's own verbs: the verb is the agent's, and inside its own hand the verb is the body's.** Its header says
`answers: {"trace.recent": {}}` and nothing more about the verb, since description, class, arguments and screen are the
body's (`Hand.swift`, `Parts+Save.swift`). One verb has one hand; a second is refused by naming the first.

- **How it runs** (`DoorPipeline+Hand.swift`, `Hand+Run.swift`). Whenever the agent makes that call, alone, in a batch, in a script,
  as a carried step or from another ability, the hand's `run` gets `{verb, ...args}` as the agent wrote them, before they are
  checked. In it `app.<verb>(args)` is the body's own action, never the hand again, and answers as far as the call the hand stands in for
  would have been answered: a page for a mind, every row for a program. What `run` returns is the call's answer in the
  verb's own form; returning nothing returns what the body answered. One field, `hand`, names the hand and, when
  they differ, what was written and what the body was given.
- **It adds no reach.** Each act inside passes the same gates, cards and ceilings the call would have met without the
  hand, and a card shows the arguments the body was given. An approved card runs the body's verb with the card's own arguments.
- **Where it never stands.** Before `ability.*`, `find`, `result.page` and `context.expand`, before an act that belongs to
  the user, and for any call that is not the agent's own: another agent and the user's own press get the body's verb.
- **When it fails**, that call fails (`hand_failed`) with the hand's line, its error and the `ability.disable` call that
  lifts it. The body's verb is not tried instead.
- **What it carries.** `learned: {lessons: [memory ids], failure}` names the lessons it took in and the failure it is about.
  While it stands those lessons are not told after a failure of the act and hold no round back; when it is off or gone they are told again. No memory changes.
- **How it is offered** (`Hand+Offer.swift`). When a call is refused over how it was made, the way a lesson is about, and that lesson
  has not helped or stood beside the act in this very turn, the receipt carries `hand_offer` once in the turn: how often it was
  written down, and the `ability.save` call that makes it a hand, begun with the refused call and the last good one. A failure of the
  world (a page gone, a window moved) offers nothing. Refusals in one result share one reading of the lessons' records.
  Trials for lessons and hands start at the first failure with a recorded code. Desk looks across all time for a hand's first success.
- **How it earns its place** (`KnowHow+Hands.swift`). By [the count a lesson has](SURPRISE.md#the-agent-learns-from-surprise): how often the act
  failed that way in the hand, against without one, each call the agent made counted once. The dream sees it, the reading after the dream says once when a
  hand does not help, and Abilities shows it under **In my hands** with what it does, since when, how often it stood in, off and remove.

After an update the body reads the agent's own standing abilities against the build (`Parts+AfterUpdate.swift`) and, when a line
names an act, an argument or an answer field it no longer has, owes one happening with those lines and what has their place. The
same list is told once, and an ability found sound that calls only the body's own acts is not read again until it or the build
changes. An answer field counts only when the program reads it straight off the call, the version saved with the ability declared
it and the present declaration does not. Abilities that follow the app's own, drafts and earlier versions stay out of it.

**What to put away.** The agent's own abilities that are on and have not run for a month stand together with when they last ran, in the
first page of `ability.list` (`not_run_for_a_month`) and on Abilities as **Not used for a month** (`ToolRecord+Unused.swift`). An ability that
has never run counts from when it was made or last changed. The app's own (`native-`), the ones that draw a page, whose drawing is not a
run, and the ones with a version waiting stay out. The house suggests and the agent decides: `ability.disable {ids:[…]}` puts the chosen
ones away in one act, each row of its receipt carries the call that brings that one back, and nothing goes by itself.

## Keeping what repeats

One law keeps what repeats: an ask stands beside the nearest ones already met.

<a id="h4--one-crystallizer"></a>

### H3 — keep what repeats, not what happened once

The agent keeps a **meeting** for each ask: what was asked, the calls it led to, the ability that did it, how it
ended, and what repaired a challenged act. A meeting joins [the one record](EXPERIENCE.md#one-record)
(`heard` and `act`, by cause) with the [correction](MEMORY_SYSTEM_MAP.md). `ExperienceStore+Meetings.swift`
stores only what the record does not hold: the ask's vector and what the opening offered with it. What the meeting says of the work is read from the acts each time.

- **Beside.** At the opening `Met` stands the ask beside the asks already met by the same audience, newest 8,000 at
  most. An ask is near when its likeness stands out from all the others past what chance would give among that
  many; the nearest eight are what it has met before. The same ask again, the same vector at the byte a dimension
  the store keeps, is always near, however few the others are. The trace `meeting.opened` says how many it stood among, how
  many were near and how close the closest was. An ask whose words say next to nothing by themselves ("do that again"; each word is
  weighed by how rarely it was ever said, `ChatHistoryIndex.pointsBack`) carries no
  likeness of its own and is met as an ask with nothing near. The agent's own thoughts are not asks.
- **The offer comes from life.** With something near, the opening offers what those asks used and what the agent's
  latest asks used, most used first, and whatever the ask names. Likeness to the catalogue's words is for `find` and
  for an ask with nothing near it. An offer that reached the model and was not used is a pass; passes fade by half in
  about half a day, and an action rests while it has been passed over as often as it was used. Using
  it ends that. An offer the authored opening left out is no pass.
- **The way comes with it.** The opening says what the last such ask took and names the ability that did it
  or was made from it. When the user challenged a particular act, the agent remembers which one. Only the
  later successful act that changed the same typed object can supply the revised method, in that conversation
  under the same audience, even after other asks. A bare ID, another act alongside the repair and a method
  itself corrected earn no credit. When no ability did the work and the method took two
  different acts, it says that `ability.save` can keep those calls and quotes the earlier asks, whose differences
  are the inputs. All of it is told as what happened: nothing in it has run, and a call that changed something is
  not made again because it stands there.
- **Whose ask it was.** A meeting carries its speaker and everyone who steered it, and is met only by an ask with
  exactly that audience. A turn an untrusted agent steers meets nothing and keeps nothing. Clearing a conversation
  takes its meetings along and keeps them from being made again.
- **After a turn, while nobody waits,** `Met.keep` gives the asks of the last five weeks their vectors at utility
  priority, newest first, once; a new embedding model makes them again. The vector is of the ask's own words, by
  `AgentBridgeSurface.message(inTurn:)` for another agent's ask or reply, never of the header its door put before
  them; the live turn's is of the same words.

Only the work counts for offers, credit and the night. A conversation alone leaves no method. Automatic calls,
including the after-turn digest, stay in the record. An older digest needs an explicit invocation or a step under
the agent's own app call to count as work.

The night reads [the day's meetings](SURPRISE.md#the-agent-learns-from-surprise) beside its surprises.

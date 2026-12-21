# Surprise

This explains when recorded expectations can spare deliberation, which outcomes teach them, and
how surprise reaches the dream.

## The law

`Expectation.stands` admits a claim when the Wilson lower bound of its hit rate strictly exceeds
`cMiss / (cMiss + cHit)`. A finite positive hit cost and finite nonnegative miss cost are
required. Supplying `among` adjusts the bound for simultaneous comparisons. The bound describes
the comparisons at hand. `Expectation.withholding` uses `(tries - hits + 1) / (tries + 2)` where
the caller samples quiet cases. [Rhythm](RHYTHM.md) and [Habits](HABITS.md) use the same standing
check.

`MindStream` reads the no-op outcomes for attended thoughts. The bundled turn may end a thought on
CPU when its no-op reading says `silent`. That reading uses a hit and miss cost of one and
requires a thought with no owed happening or night repair. An hour whose absence has ended by
the time its thought is admitted reads `silent` whatever the record
([the hour](SUBCONSCIOUS.md#the-hour)). A learned silence applies only where it
was learned: the reading counts an earlier evidence thought of the class only when its contributing
doors include every door contributing now, a contributing door being one whose member landed
positive worth in its `attention.weigh` row; a positive-worth landing with no door is an unreadable
record, never an empty door set. A thought through a contributing door with no earlier evidence on
that class has no standing, so it thinks; the first such thought that completes as `hit` or `empty`
establishes that door's history. The reading's `noop.doors` and the thought's saved
[`contributingDoors`](SUBCONSCIOUS.md#attention) come from the same check. Unreadable thought rows count toward
the number of tries for any class they could belong to, without adding to its empty outcomes.
`AdaptiveMemoryPromoter` reads yielded and empty reflection outcomes by what the judgment may
decide, speaker and reply size. A settlement-only judgment's class carries a `settles:` prefix,
so its outcomes never teach the whole-turn expectation; a row saved before the prefix keeps the
class it was saved under until it leaves the horizon.
A settled judgment with a kept product (a memory decision other than skip, an affect reaction or
register, a caring kind, a care entry, a promise or a settlement) records `yielded`; one with none
records `empty`. A judgment whose only product is `careFaults` lines records no outcome and
trains neither count; its fault lines stay in the trace. The row also carries the turn id and a
`yield` list naming what the judgment made, with no words of the turn: `memory` (candidates the
settling run accepted), `care`, `promise`, `settlement`, `affect`, `caring` and `fault`.
An eligible routine self moment, and a settlement-only moment in a known conversation, can skip
reflection with standing at a miss cost of four and a hit cost of one, subject to the withholding
sample. A settlement-only turn always acted, so its class does not wait for a routine turn; its
quiet draw holds only after the promoter has read a completed act and a live My Queue entry for
that turn, and unreadable evidence keeps the judgment.
Missing or unreadable evidence leaves the ordinary judgment in place.
[Lived moments](SUBCONSCIOUS.md#lived-moments) owns the interpretation and settlement.

`TurnEngine` can offer quiet close after the agent has spoken, or in a thought of the agent's
own that owes nobody words (no delivery destination and no arrival read in it), and an eligible
round of writes to its own records has settled. `AdaptiveMemoryPromoter` reads the prior outcomes for that
action class with a miss cost of two and a hit cost of one. A wait, uncertain effect, pending
arrival, card, or closing words requested or returned by a script retains the read-back. The learning window is the
retained [experience detail horizon](EXPERIENCE.md#storage), with up to 4,096 outcomes per
reading. A CPU quiet close skips the model and contributes no observation. A closing model
round that runs and completes with a truly empty answer can teach `empty`; malformed output teaches nothing.

## The agent learns from surprise

`SurpriseReading` gathers retained failed dispatches, violated predictions, admitted corrections
and turn-program surprises. An experience changes the agent only in proportion to what it
contributed to. A failed dispatch is felt once: a wrapper whose failure carries no code of its
own, or a generic one, or repeats a nested failure's code, inherits that failure and is not
counted again; a wrapper with its own distinct code counts. Every receipt stays in the record.
The reading assigns each correction to the latest preceding settled turn in the same session,
crediting the abilities whose runs ended before that turn's handling sealed, at its dispatch
closure or settling record, whichever comes first, or, if none did, its turn program. An ability
that runs after, such as the after-turn digest, takes no blame for the reply. A correction
with no matching turn has no part owner. `DreamCycleRunner` reads that material for the dream.
The bundled `native-dream-cycle` part shapes the request and can return lessons. A lesson's
`from` must be one entry of the supplied surprise block, copied exactly (a heading is not an
entry), and the lesson keeps that supplied entry as its `from`; `DreamCycleRunner` refuses any
other lesson as a dropped optional item, so with no surprise block it admits none. After the diary
saves, lessons pass through `MemoryStore`'s normal memory admission. A new lesson is inferred
by the agent, with that recorded surprise entry as evidence. `how` maps to `skill` and `fact` to
`fact`. The `dream.lessons` receipt counts offered, saved and terminally refused lessons once
all lesson writes have settled. For older journals, counting starts with the lessons still queued
on upgrade. `DreamPendingWork` retains the progress and receipt ID until the ledger and trace
acknowledge the receipt or Clear discards it. A successful canonical save can reassert an existing memory.
New lesson receipts keep each successful save's canonical ID in `savedMemoryIds`, in save order.
An older pending batch without these IDs retains its original receipt. Match IDs to later
context selections and the work that followed. Selection alone establishes no benefit.

`EngineSleep` reads the same surprise evidence for version accounting. Multiple surprise kinds on
one settled turn count as one affected use. Heals can remain diagnostic for the source set aside.
[Habits](HABITS.md) owns repeated hand work, and
[Intentions](INTENTIONS.md#promises-the-agent-makes) owns commitment evidence.

## Thinking on Today

`TurnTraceThinkingReader` counts retained model calls with a known turn ID. The Today ratio
divides those calls by distinct IDs with purpose `turn`. Its seven-day reading uses the trace
writer's calendar and deduplicates the denominator across midnight. Unreadable model-call
evidence makes the reading unavailable.

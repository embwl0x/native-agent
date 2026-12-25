# Cognition wiring

How an exchange or happening reaches the agent's inner life, what enters the next
turn, and which owners settle the work between turns.

## Shared after-turn interpretation

Before returning a settled reply, `TurnEngine` awaits the
`AdaptiveMemoryPromoter` recording attempt: `LivedMomentDoor` durably records
an eligible exchange before it is judged. [Lived moments](SUBCONSCIOUS.md#lived-moments) owns which
are judged at once, which stay owed and how each section settles. The promoter
drains owed exchanges when idle after live interpretation, at wake and at
night, and coalesces overlapping idle requests into another look. The night
drain joins an active drain before the dream reads the day. Due rows follow
journal order on the same queue as live interpretation and yield between
passes to incoming work.

`MindMemoryJudgment` supplies one redacted evidence packet to
`native-turn-digest`. The digest uses the checked
Memory route. A settlement judges only open entries the completed acts could end.
A care wake uses the same selection when the acts are readable, even when none ran.
The agent still judges the shown cares and chosen register. An exchange judges all of it. `MemoryManagerRequest`
says which parts those are, and the parts a moment was not asked for take their
quiet values: an answer to one is counted and left out. Rows that did not fit the
input are counted beside it, so a cut history does not read as the whole one, and a
relayed caring event is refused when the earlier encounters it must be told apart from
did not fit. Open moments that were not read say so instead of showing none.
`EvidenceFrame` sets what others said between marks longer than any run of quotes in it,
here, in a dream, in a helper's thread and around a peer's words that arrive mid-turn,
so no words can end their own frame. When the redacted user words in an exchange exactly match the
incoming block, the settlement record points to that block. Quote validation still
checks the user’s words.
The reusable exchange rules include care questions and movements when the agent judges
shown cares. A care wake keeps its own rules. The exchange rules also say how to judge
recall use and a conversation title when supplied. The rows, title, care evidence and
repair details stay with the exchange. Both the model answer and the digest return
resolve references against that one packet before any decision is saved.

The routing snapshot inherits Chat's choice when the Memory and
mind group has no saved override. A partial or conflicting group reports its
configuration fault before the judgment sends evidence. The digest can
return facts, affect, caring, care movements, promises or intention
outcomes, according to the input's eligibility. `MemoryManagerLane` checks
fact decisions and validates their evidence against the exchange. The
[parse contract](MEMORY_SYSTEM_MAP.md#the-memory-manager-lane) owns the fact
shape and bounds. The [intention contract](INTENTIONS.md#promises-the-agent-makes)
owns promise admission and outcome evidence. An exchange also answers which of the memories and lived moments
the turn was shown its reply stood on ([what use teaches](MEMORY_SYSTEM_MAP.md#what-use-teaches)); that
answer is never owed on its own: it is asked again only beside parts that are. An exchange the user spoke in also says what
the conversation is about now, when its [title](session-conversations.md#what-a-conversation-is-called) no longer does.

A malformed or refused section stays owed with its validation detail, and the next drain
returns that detail to the judge. Unavailable
memory evidence leaves the memory judgment owed while other eligible parts proceed.
A promise matcher waiting for its provider or Desk can resume when that dependency
changes. Local writes and other owed judgments on the same moment can proceed during
the wait. A promises-only retry still reads the turn's [outcome accounts](EXPERIENCE.md#what-an-act-keeps) for proof.
The promoter's `mind.why` interpretation detail records the outcome. Quiet sampling of
eligible own-work reflection follows [Surprise](SURPRISE.md#the-law).

## Attention into circulation

`Attention` commits a `Happening` to `ExperienceStore` and offers the record to
`NativeCognitionRuntime`. Owed happenings can open a thought directly.
Unasked happenings reach `TurnWeigh`, which runs the agent's `weigh` entry
point with a checked felt reading. The runtime accrues drive by subject and
can admit a thought when it crosses the threshold. Open debt, restored
drive and thought settlement stay in the [experience record](EXPERIENCE.md#attention-settlement).
[Attention](SUBCONSCIOUS.md#attention) owns the admission and drive rules.

`CognitiveSubstrate` owns affect, cares and the fitted cue candidates.
`OrganismKernel` owns the body reading used in that projection.
[Subconscious](SUBCONSCIOUS.md#what-reaches-the-model) owns the cue and feeling
presentation, [Organism](ORGANISM.md) owns the body laws, and the
[personality evidence and controls](personality-ablation.md) map what can be inspected.

## The subconscious loops — times, artifacts, re-entry

`NativeAgentEngine` asks `MindStream` to admit a night through attention
or an explicit sleep request. Its night body offers the dream, REM, then
the rest of the night reading. `DreamBackgroundWork` drains owed moments
before the dream and supplies the cycle's effect handlers.
The dream's model request keeps the initiating turn's watch when present.
It uses the dream's provider routing and stays outside the conversation's
provider cache scope and reply budget.

`DreamCycleRunner` publishes the dream, [held in mind](AGENT_IS_THE_APP.md#dreams-in-mind), from `DreamPendingWork` before trying
its dependent effects. It visits lessons and reflection, then the goals it judged, care, mood,
Studio citation and completion effects. The journal retains work that has
not settled. The night's cares [settle once](BECOMING.md) under the dream's work ID, and a lesson is looked up by its own mark
before it is written again; both marks are kept until that dream's journal is done, and go with it. Independent steps can proceed when one fails, while Stop or a
shared journal failure ends that pass. Recovery resumes the same work.
Diary sections use reserved headings at the start of a line. Validation
rejects those headings in generated prose, including indented versions.
Saved prose containing an indented section heading leaves peer provenance
unknown. See
[Automated systems](AUTOMATED_SYSTEMS.md) for the clock and
[Subconscious](SUBCONSCIOUS.md#between-turns) for the projection into later turns.

One decision, `DreamMemoryReading.eligible`, says which memories a dream may read: admitted, disclosable, not over and
steered by no source current Trust withholds. Every read of the night uses it: what changed in memory, the lessons already
kept on the acts that surprised the agent, and [the goals no turn has touched in weeks](MEMORY_SYSTEM_MAP.md#a-memory-that-is-over), which the dream
says still hold or not. A memory takes its number in that reading (`dream_memories`)
in the transaction in which it can first be read, or changes. They are read in that order, at most 150 entries and 20,000
characters, each whole, and the dream's boundary (`dream_boundary`) moves only to the last one read: the rest is told as a
count and stays owed to the next dream. A lesson that
`replaces` an ID the dream was not shown is dropped and counted before it can claim anything. One that answers a failure a shown lesson already
answers replaces that lesson too, and every other shown about [the same failure](SURPRISE.md#the-agent-learns-from-surprise). One that `replaces` a line is bound to that line's ID and the
fingerprint of the text the dream reviewed, for an act the line the lesson cites names. What it replaces is checked
again when it is replaced, also when that waits for a vector. If the line has changed since, or two lessons claim it, it
stays as it is and the new lesson is saved beside it. The lesson's receipt says what happened to it: admitted,
pending, folded into a memory already kept, or refused, and what was not replaced.

A long day dreams in several passes of one night. The first read fixes the settled
exchanges through the start of the night, ordered by settlement time, conversation
and opening position. A page takes whole groups within 600 messages and 160,000
characters. A long group shares the text budget across its messages. A group over
600 messages stays unread and the report names it. Each citation keeps the original
message, run and day. Only publishing the diary records the revisions covered by
that pass. An older diary's cutoff supplies the initial lower bound. A later settlement
or a changed answer remains for another night, even across a tie in time.
Each pass's journal keeps its night (the scheduled night, or the dream itself when it
dreamed by day) and its weight, fixed when the pass is made; discovery treats a saved weight
outside (0, 1] as an unreadable journal, and a journal with none weighs 1. The first pass
counts the night's backlog: the messages it covers plus those still beyond the cutoff it
commits. Each pass weighs the messages it covers against that backlog, never more than the
night has left, so a night's weights sum to at most 1; a pass with nothing left to weigh
does not dream, and a dream by day or a single-pass night weighs 1. A pass's reflection and
dream tone each nudge the disposition once, with both the homeostatic relaxation and the
nudge scaled by the pass's weight, and a late or repaired effect uses the weight its journal
saved. The dream completion signal carries the night's identity, so the body rests once per
night, and a body-only reset keeps the nights it has rested. A merge cluster a pass of the
night already presented is not offered for merging to a later pass unless a member's care
changed in any way merge validation compares; its members still feed the self reading.

The dream's short-lived influence on affect lasts up to eight hours. Each of the next two
lived reply completions applies it once and spends one turn. Closing and reopening the app
still changes arousal and task pressure, but leaves the dream's influence and turn count alone.

### REM proposal replacement evidence

`DreamREMCycle` limits each primary excerpt to 320 Unicode scalars
and the whole evidence block to 4,096 UTF-8 bytes. A supporting quote binds
to an exact dated claim or a unique normalized span of at least 24 characters
on that date, in both the original and shown claim. A damaged section stays
out of the evidence. `REMConsolidator` processes readable siblings and can
report the named gaps as `dream_evidence_unavailable`.

`REMConsolidator` stages lessons. The model is asked for the lesson, its confidence and the dated passages it rests on.
The owner names GROWTH as the target and reads the evidence dates from the passages it could verify. The model may leave both
out; a proposal that names another document, or a date outside the entries it was given, is dropped and counted. A lesson stands
when those rest on two separate experiences or two dates, which the request says. `REMProposalStore` holds the proposal's
optional `replaced` evidence with the exact quote and its source. Missing
evidence says nothing. `ApprovalRecord` shows it in approval review.
`CognitiveSubstrate` reads it from the proposal history for replay lineage and
growth-week detail. Both views use the same decision verdict. Growth takes the
timeline event's outcome from the current decision, independently of its evidence
IDs. Adoption requires an application receipt. An unfamiliar decision status reads
as unavailable. Approval binds the reviewed lesson text, which `REMGrowthWriter`
appends to GROWTH in [the self the agent holds in mind](AGENT_IS_THE_APP.md#the-self).
When an approved standing lesson graduates a memory, the store checks the quoted source and its active
eligibility. If the source changes after the paragraph lands, graduation
remains owed on the application. `REMConsolidator` builds the pins from a
checked proposal read and current GROWTH. `REMGrowthWriter` supplies the
exact standalone-paragraph match used for pins and for the night's rest. Only live
approved paragraphs and the ways of being the agent undertook ([the self](AGENT_IS_THE_APP.md#the-self))
count toward the 20,000-character allowance. Past it, the night rests the oldest run of
those paragraphs, up to 5,000 characters, one paragraph at a time: each leaves mind and
becomes a memory. The run joins them across whitespace and stops at other authored text.
A paragraph no longer held is passed over.
An unreadable required source leaves the prior index intact.
`REMPinsReader` serves it only when it matches the projection for the current
proposal revisions and, when approved proposals exist, the GROWTH revision.
An absent index supplies no pins or repair evidence. `REMLessonOrigin` checks the source
conversation for eligibility before writing an origin moment. When a source needs a
contact lookup and the saved address book is unreadable, origin capture remains owed
through the approval's repair record.

### Shared work-slot admission

`NativeCognitionRuntime` asks `BackgroundWorkLease` for the persisted
two-hour work window before waking reflection. A dream can proceed when
the shared claim is unavailable to waking work, subject to the substrate's
own reflection admission. `CognitiveSubstrate` shares an in-flight reservation
across reflection paths that blocks for up to ten minutes. Each admitted call
keeps its settlement identity until it returns or releases the reservation.
The substrate counts waking calls against a rolling 24-hour budget. A zero budget
also disables dream reflection. `BackgroundWorkLease` retains spent claims. Only the holder's
newest unused claim can be released after admission fails before provider or
tool work. Explicit manual reflection still checks substrate admission.
Reflection settles its judgment and opens no Desk work; a care becomes a pursuit only when a
[thought about it](SUBCONSCIOUS.md#a-thought-about-a-care) takes it up.

All effects through the door use the [action authority contract](ONE_DOOR.md#authority-and-receipts).

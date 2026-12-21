# Cognition wiring

This map answers how an exchange or happening reaches the agent's inner life,
what enters the next turn, and which owners settle the work between turns.

## Shared after-turn interpretation

Before returning a settled reply, `TurnEngine` awaits the
`AdaptiveMemoryPromoter` recording attempt. `LivedMomentDoor` durably records
eligible owed exchanges before judgment. The promoter judges an exchange at
once when the stored `SessionConversation` kind identifies the
user's conversation and the turn carries neither a peer speaker nor a
standing agent. It leaves other recorded exchanges owed. The promoter
drains owed exchanges when idle after live interpretation, at wake and at
night. It coalesces overlapping idle requests into another look. The night
drain joins an active drain before the dream reads the day. Due rows follow
journal order on the same queue as live interpretation and yield between
passes to incoming work. A thought about a care uses the
[care-wake rule](SUBCONSCIOUS.md#a-thought-about-a-care).

`MindMemoryJudgment` supplies one redacted evidence packet to
`native-turn-digest`. The digest and recall relevance judgments use the checked
Memory route. The routing snapshot inherits Chat's choice when the Memory and
mind group has no saved override. A partial or conflicting group reports its
configuration fault before either judgment sends evidence. The digest can
return facts, affect, caring, care movements, promises or intention
outcomes, according to the input's eligibility. `MemoryManagerLane` checks
fact decisions and validates their evidence against the exchange. The
[parse contract](MEMORY_SYSTEM_MAP.md#the-memory-manager-lane) owns the fact
shape and bounds. The [intention contract](INTENTIONS.md#promises-the-agent-makes)
owns promise admission and outcome evidence.

For explicit `memory.recall`, the first relevance request can take the rest
of a short window instead of sending a second request. The window must fit
within two ordinary batches and 100 candidates, each on one page. The remaining
rows must fit the route's byte budget even fully escaped. Larger windows and
paged evidence keep bounded batches. Both paths use the same candidate order,
judgment reuse and early completion.

The promoter saves accepted sections before applying their effects. Each section
settles through its owner and the moment journal records the result. A malformed
or refused section stays owed with its validation detail. The next drain asks
only for owed judgments and returns those details to the judge. Accepted
judgments with unfinished writes resume from the saved meaning. Unavailable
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
its dependent effects. It visits lessons and reflection, then care, mood,
Studio citation and completion effects. The journal retains work that has
not settled. Independent steps can proceed when one fails, while Stop or a
shared journal failure ends that pass. Recovery resumes the same work.
Diary sections use reserved headings at the start of a line. Validation
rejects those headings in generated prose, including indented versions.
Saved prose containing an indented section heading leaves peer provenance
unknown. See
[Automated systems](AUTOMATED_SYSTEMS.md) for the clock and
[Subconscious](SUBCONSCIOUS.md#between-turns) for the projection into later turns.

A long day dreams in several passes of one night. A scheduled night's passes cover only the
messages from before the night began; messages that arrive during the night wait for a later
dream. Each pass's journal keeps its night (the scheduled night, or the dream itself when it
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

`REMConsolidator` stages lessons. `REMProposalStore` holds the proposal's
optional `replaced` evidence with the exact quote and its source. Missing
evidence reads as unrecorded. `ApprovalRecord` shows it in approval review.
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

# Cognition wiring

Start with the owner of the evidence, then follow [judgment](#shared-after-turn-interpretation),
[attention](#attention-into-circulation) or [night work](#dream-publication).

## Continuity between turns

| Question | Owner |
|---|---|
| What ran and under whose authority? | [TurnAdmission and TurnEngine](ANATOMY_OF_A_TURN.md), [Trust](ONE_DOOR.md#authority-and-receipts) and [Stop](STOP.md) |
| What happened and what remains owed? | [ExperienceStore](EXPERIENCE.md) |
| What is remembered or held? | [MemoryStore](MEMORY_SYSTEM_MAP.md), including [the self](AGENT_IS_THE_APP.md#the-self) |
| What moves the agent? | [CognitiveSubstrate](SUBCONSCIOUS.md) for drive, [CognitiveCare and CognitiveSelfKnowledge](BECOMING.md) for cares and relationships, [OrganismKernel](ORGANISM.md) for body state |
| What comes due? | [MyQueue and OneClock](INTENTIONS.md) |

Context (`NativeContextFlowRuntime`), attention and Face read these owners.
[Inner life settings](SETTINGS.md#my-inner-life) govern defaults and suspension.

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
owns promise admission and outcome evidence. Take `leaned` directly from the model
answer. Ask about [recall use](MEMORY_SYSTEM_MAP.md#what-use-teaches) only on the first
judgment. Its write still gates [completion](SUBCONSCIOUS.md#lived-moments).
A verified user exchange can update its [title](session-conversations.md#what-a-conversation-is-called) even with parts owed.

Bind provider, model, Think level and service tier before the call. Credit
the answer, failure or recovery wait to that route. Save one current answer
ID per route in `moment_route_answers` with a usable interpretation or
promise match. Pruning its moment removes the ID only if still current.
Missing evidence never releases a provider wait.

A rejected section gets one correction with its complaint, rules, fields and evidence.
Keep readable rows. A second rejection settles without effects (`dropped`) and
`mind.why` names the omissions in `careFaults`. Unavailable evidence still holds its part.
An empty reply owes no promises. A promises array settles row by row even on the first
answer. A correction still reads [outcome accounts](EXPERIENCE.md#what-an-act-keeps) for proof.
Promise matching waits separately on its provider or Desk while other work proceeds. Quiet sampling of
eligible own-work reflection follows [Surprise](SURPRISE.md#the-law).

## Attention into circulation

`Attention` hands a committed `Happening` to `NativeCognitionRuntime`.
[Sound](SUBCONSCIOUS.md#what-reaches-the-model) reads whole replies from `LaidHistory.Speech`
in delivery order, including posts and returned answers. Follow [admission](SUBCONSCIOUS.md#attention),
[settlement](EXPERIENCE.md#attention-settlement) and [request evidence](personality-ablation.md).

## The subconscious loops — times, artifacts, re-entry

`NativeAgentEngine` asks `MindStream` to admit a night through attention
or an explicit sleep request. Its night body offers the dream, REM, then
the rest of the night reading. `DreamBackgroundWork` drains owed moments
before the dream and supplies the cycle's effect handlers.
The dream's model request keeps the initiating turn's watch when present.
It uses the dream's provider routing and stays outside the conversation's
provider cache scope and reply budget.

### Dream publication

1. `DreamCycleRunner` saves the entry and previous diary in `DreamPendingWork`
   under `dream_diary/work` before publication.
2. `MemoryStorage.publishDream` commits the [diary](MEMORY_SYSTEM_MAP.md#dreams)
   and boundary together. An existing identity marks publication. A changed
   prior diary blocks an overwrite.
3. When `dreamt` is present, post to [attention](SUBCONSCIOUS.md#attention)
   under the pass ID. Only then clear pending publication and save.
   A published row can still owe this post. The report quotes only confirmed sections.
   Dream health reads the latest diary publication.
4. Resume dependent effects from the journal. Check lesson marks before
   writing again. `DreamBackgroundWork` uses `delivery.id` for [care settlement](BECOMING.md)
   per pass and `delivery.night` for body rest once per night across body resets. See [reset](ORGANISM.md#continuity-and-felt-consequences).
   Independent effects can proceed past a failure. Stop or a shared journal
   failure ends the pass.

### Memory evidence

`MemoryRecord.mayDream` checks admission, active recall eligibility, end date, nonblank text and Trust
for changed memories, correction counts and examples, earlier lessons and
[quiet goals](MEMORY_SYSTEM_MAP.md#a-memory-that-is-over). A memory takes its number in that reading (`dream_memories`)
in the transaction in which it can first be read, or changes. They are read in that order, at most 150 entries and 20,000
characters, each whole, and the dream's boundary (`dream_boundary`) moves only to the last one read: the rest is told as a
count and stays owed to the next dream.

### Lesson replacement

`DreamPayload` drops a lesson if its citation or any `replaces` ID was not shown.
Fold lessons about one failure together. Automatically claim shown lessons about
[the same failure](SURPRISE.md#the-agent-learns-from-surprise).
Bind each target to the cited act, ID and fingerprint of reviewed text.
Recheck at write, including after waiting for a vector. A changed or contested
line stands and the new lesson saves beside it. The receipt distinguishes
admission, pending work, folding and refusal and names any missed replacement.

### Passes and weight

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
saved. Each nudge commits with its stamped undo. A merge cluster a pass of the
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

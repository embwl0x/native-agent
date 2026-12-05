# Cognition wiring

This map answers how an exchange or happening reaches the agent's inner life,
what enters the next turn, and which owners settle the work between turns.

## Shared after-turn interpretation

Before returning a settled reply, `SwiftNativeTurnEngine` awaits the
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
`native-turn-digest`. The part asks the checked Memory route, with Chat
used when the routing snapshot carries no Memory choice. The same judgment
can return facts, affect, caring, care movements, promises or intention
outcomes, according to the input's eligibility. `MemoryManagerLane` checks
fact decisions and validates their evidence against the exchange. The
[parse contract](MEMORY_SYSTEM_MAP.md#the-memory-manager-lane) owns the fact
shape and bounds. The [intention contract](INTENTIONS.md#promises-the-agent-makes)
owns promise admission and outcome evidence.

The promoter records the checked meaning before applying it. Recovery reads
the saved meaning if present and settles its remaining effects. A judgment
waiting on a named dependency is due when that dependency changes. A retained
local write remains due on the next drain without another model judgment.
The promoter's `mind.why` interpretation detail records the outcome. Quiet sampling of
eligible own-work reflection follows [Surprise](SURPRISE.md#the-law).

## Attention into circulation

`Attention` commits a `Happening` to `ExperienceStore` and offers the record to
`NativeCognitionRuntime`. Owed happenings can open a thought directly.
Unasked happenings reach `TurnWeigh`, which runs the agent's `weigh` entry
point with a checked felt reading. The runtime accrues drive by subject and
can admit a thought when it crosses the threshold. Open debt, restored
drive and thought outcomes stay in the [experience record](EXPERIENCE.md).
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

`DreamCycleRunner` publishes the diary from `DreamPendingWork` before trying
its dependent effects. It visits lessons and reflection, then care, mood,
Studio citation and completion effects. The journal retains work that has
not settled. Independent steps can proceed when one fails, while Stop or a
shared journal failure ends that pass. Recovery resumes the same work. See
[Automated systems](AUTOMATED_SYSTEMS.md) for the clock and
[Subconscious](SUBCONSCIOUS.md#between-turns) for the projection into later turns.

### REM proposal replacement evidence

`SwiftNativeDreamREMCycle` limits each primary excerpt to 320 Unicode scalars
and the whole evidence block to 4,096 UTF-8 bytes. A supporting quote binds
to an exact dated claim or a unique normalized span of at least 24 characters
on that date, in both the original and shown claim. A damaged section stays
out of the evidence. `REMConsolidator` processes readable siblings and can
report the named gaps as `dream_evidence_unavailable`.

`REMConsolidator` stages lessons. `REMProposalStore` holds the proposal's
optional `replaced` evidence with the exact quote and its source. Missing
evidence reads as unrecorded. `ApprovalRecord` shows it in approval review.
`CognitiveSubstrate` reads it from the proposal history for replay lineage and
growth-week detail. Approval binds the reviewed lesson text and
`REMGrowthWriter` appends the approved paragraph. When an approved standing
lesson graduates a memory, the store checks the quoted source and its active
eligibility. If the source changes after the paragraph lands, graduation
remains owed on the application. `REMConsolidator` builds the pins from a
checked proposal read and current GROWTH. `REMGrowthWriter` supplies the
exact standalone-paragraph match used for pins and eviction. Only live approved
paragraphs count toward the 20,000-character allowance. An eviction can join
approved paragraphs across whitespace and stops at authored text.
An unreadable required source leaves the prior index intact.
`REMPinsReader` reads that index for the turn. `REMLessonOrigin` checks the source
conversation for eligibility before writing an origin moment.

### Shared work-slot admission

`NativeCognitionRuntime` asks `BackgroundWorkLease` for the persisted
two-hour work window before waking reflection. A dream can proceed when
the shared claim is unavailable to waking work, subject to the substrate's
own reflection admission. `CognitiveSubstrate` shares an in-flight reservation
across reflection paths that blocks for up to ten minutes. It counts waking
calls against a rolling 24-hour budget. A zero budget also disables dream
reflection. `BackgroundWorkLease` retains spent claims. Only the holder's
newest unused claim can be released after admission fails before provider or
tool work. Explicit manual reflection still checks substrate admission.

All effects through the door use the [action authority contract](ONE_DOOR.md#authority-and-receipts).

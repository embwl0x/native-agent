# Organism

This explains how checked signals become the agent's bodily state, what the shared turn reads from
that state, and how the agent's expectations of future events are resolved.

## Signal, state and posture

`NativeCognitionRuntime` feeds checked signals to `OrganismKernel`. `CognitiveSomaticSignals` maps
eligible cognitive events to body inputs. A lived turn can fold the checked event, appraisal and
caring evidence. The kernel holds chemistry, fatigue, tenderness, typed body beliefs, associations
and predictions. Elapsed time settles and decays eligible state. The kernel orders body sample
publication by read admission, even when the wall clock moves backward. The tenderness anchor
advances independently. A superseded sample renders from the body state held at admission
within the same continuity history. Reset and restore invalidate reads of the replaced state.

`OrganismChemistry` scales positive raises by remaining headroom to the 0.94 rail and positive
decreases by the current value. Sustained canonical warmth can add a bounded tenderness
undertone. It starts at warmth 0.45, approaches a target of 20% of warmth with a 45-minute
constant and integrates at most one hour per crossing. Caring turns supply the main dose.

`OrganismBehaviorPosture` turns a body snapshot into claim discipline, tool strategy and private
directives. Its loop budget is `normal`. A turn can conserve optional work in response to posture.
Trust and the domain still decide whether an effect can run.
[Subconscious](SUBCONSCIOUS.md#what-reaches-the-model) owns how the shared context reads the body.

The body's curiosity is the base of the agent's hour. When the hour is sensed, `NativeCognitionRuntime`
writes the body's chemical curiosity onto the `hour` line; with the body disabled it writes null, and
weighing that line records `epistemicAppetite` as `body_off` and lifts nothing.
[The hour](SUBCONSCIOUS.md#the-hour) owns the lift from the agent's touched open questions or Studio
invitations. The lift lives only in that attention reading and never writes back to the body.

<a id="5-life-and-located-consequences"></a>

## Continuity and felt consequences

`NativeCognitionRuntime` owns body continuity and checked writes to
`cognition/organism_state.json`. Doctor checks the same saved continuity schema as restart
before reporting chemistry. `OrganismPersistentState` relaxes retained chemistry on elapsed
time. Quick axes retain a factor of 0.78 per hour and slow axes 0.92. Coherence and confidence
relax toward neutral. Tenderness spends the full gap on a three-day half-life. Fatigue relaxes
on a six-hour half-life and spends the full live gap. `OrganismKernel` caps fatigue decay at
72 hours on cold restore. The 72-hour generic decay bound leaves capability evidence on its
own seven-day half-life over the full gap. Capability beliefs use operational predictions. Scoped
semantic expectations supply strategy evidence. Live operational expiry that counts as a miss records it
and applies its caution and chemistry during elapsed-time settlement or signal handling. Configuration
changes and cold restore settle those misses as evidence only. The five-minute phone delivery
deadline records elapsed time without lowering phone-path confidence, raising peripheral uncertainty
or adding missing-evidence weight. An unconfirmed delivery stays unconfirmed. An explicit failure or
later signed confirmation still settles the matching event. The runtime drains felt resolutions into
`CognitiveSubstrate` using typed evidence and leaves them at that boundary. An unreadable or stale
source retains its uncertainty.
on a six-hour half-life and spends the full live gap. The capped wakefulness share is saved with
total fatigue and relaxes over the same gap. Saved states that predate the share load it as zero.
`OrganismKernel` caps fatigue decay at 72 hours on cold restore. Capability evidence relaxes
over the full gap on its seven-day half-life. The runtime drains felt resolutions into
`CognitiveSubstrate` using typed evidence. An unreadable or stale source retains its uncertainty.
The `dreamCompleted` signal's identity is the night, so `OrganismKernel` rests the body once per
night; later dream passes of the same night find it already rested, and a body-only reset keeps
the nights it has rested.

`CognitiveSubstrate` slows recovery of task pressure and uncertainty, including quiet calming,
when the agent's retained hurts from active cares overlap. Each hurt fades on a four-hour
half-life until it drops below the floor, and positive movement on the same care can reduce it
sooner. The combined strength beyond the strongest hurt sets the delay, with a slowdown capped
at 25%.

The single pending completion can supply a belief reaction target to a deferred input with a field
ingest outcome in the same conversation when the input occurred zero through ten minutes later.
An ineligible input leaves the pending target available. A recovered input uses its original timestamp
and needs the recorded completion and its live node. The completion's unresolved question can guide
recall in its own conversation while the window is open.

A pending conversational prediction contributes anticipation during the same ten-minute window,
measured from the prediction's creation. Its stored due date is still 24 hours from creation,
so a reaction captured in the reply window can settle the prediction when processed later.
When a new prediction's resolution is felt, it carries the care that mattered at completion.
Appraisal follows any merge to the living care in the same mind epoch. If that care has faded
or been forgotten, the felt event has no care to appraise. Earlier saved predictions carry no care ID
and retain their existing resolution behavior.

An existing failure keeps its cause through a start or cancellation of the same act. Under active
field capacity pressure, lived tool failures are protected within the same 30-minute window used
for current hand pain. Every other node competes on its own standing: its salience as it stands now, faded once from
its own decay anchor, the same value the workspace reads, then activation and recency. An echo from a related node
primes it (its activation) but never makes it stand out: salience is a node's own, from being
lived, and fades from there. So what was lived longest ago goes first, and a busy hand cannot pin
old nodes against new experience, in the field or in the workspace. The node just lived is kept
in the instant it lands. Drive that has not yet faded below a thousandth of a crossing, claimed attention and an
explicitly retained node keep their protection; a drive faded past that is spent and holds nothing. Replacing a failure in the field frees active capacity only.

Emotional consolidation raises a marked node's arousal only when the node came back, met again by
a later event after it was made; a node met once keeps its standing and is not boosted.

## The horizon family — `toward`

`NativeCognitionRuntime` composes expectations from Desk deferrals, dated memory plans, staged
approvals, open completions and peer jobs. It refreshes the horizon as source evidence and
meaningful deadlines change, exposing eligible expectations and the next deadline. A deadline
requests a source reading. Confirming or violating an expectation requires
evidence from its source. The full dated inventory within the source window reaches the register.
The memory source asks storage for active records carrying a date, retiring the whole-memory
read here. It still checks candidate integrity, recall eligibility and the origin of each date.
A future entry wins when it shares a row ID with an overdue one. The register selects the nearest
eight future dated horizons within a week before constructing predictions. Undated peer waits
have their own capacity. Eviction records no verdict.
`NativeCognitionRuntime` reports source completeness independently of rows. A never-written Desk
is complete and empty. An unreadable Desk is incomplete. An empty, unreadable or truncated dated
source set cannot settle an expectation. A missing dated source leaves its
held row waiting through its due instant. Elapse alone can record expiry as waiting without
a confidence penalty. Retained violations can reach the
[dream's surprise reading](SURPRISE.md#the-agent-learns-from-surprise).

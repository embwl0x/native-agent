# Organism

This explains how checked signals become the agent's bodily state, what the shared turn reads from
that state, and how the agent's expectations of future events are resolved.

## Signal, state and posture

`NativeCognitionRuntime` feeds checked signals to `OrganismKernel`. `CognitiveSomaticSignals` maps
eligible cognitive events to body inputs. A lived turn can fold the checked event, appraisal and
caring evidence. The kernel holds chemistry, fatigue, tenderness, typed body beliefs, associations
and predictions. Elapsed time settles and decays eligible state. A frozen read uses the requested
instant.

`OrganismChemistry` scales positive raises by remaining headroom to the 0.94 rail and positive
decreases by the current value. Sustained canonical warmth can add a bounded tenderness
undertone. It starts at warmth 0.45, approaches a target of 20% of warmth with a 45-minute
constant and integrates at most one hour per crossing. Caring turns supply the main dose.

`OrganismBehaviorPosture` turns a body snapshot into claim discipline, tool strategy and private
directives. Its loop budget is `normal`. A turn can conserve optional work in response to posture.
Trust and the domain still decide whether an effect can run.
[Subconscious](SUBCONSCIOUS.md#what-reaches-the-model) owns how the shared context reads the body.

<a id="5-life-and-located-consequences"></a>

## Continuity and felt consequences

`NativeCognitionRuntime` owns body continuity and checked writes to
`cognition/organism_state.json`. `OrganismPersistentState` relaxes retained chemistry on elapsed
time. Quick axes retain a factor of 0.78 per hour and slow axes 0.92. Coherence and confidence
relax toward neutral. Tenderness spends the full gap on a three-day half-life. Fatigue relaxes
on a six-hour half-life and spends the full live gap. `OrganismKernel` caps fatigue decay at
72 hours on cold restore. The 72-hour generic decay bound leaves capability evidence on its
own seven-day half-life over the full gap. The runtime drains felt resolutions into `CognitiveSubstrate` using typed
evidence and leaves them at that boundary. An unreadable or stale source retains its uncertainty.

`CognitiveSubstrate` slows recovery of task pressure and uncertainty, including quiet calming,
when the agent's retained hurts from active cares overlap. Each hurt fades on a four-hour
half-life until it drops below the floor, and positive movement on the same care can reduce it
sooner. The combined strength beyond the strongest hurt sets the delay, with a slowdown capped
at 25%.

## The horizon family — `toward`

`NativeCognitionRuntime` composes expectations from Desk deferrals, dated memory plans, staged
approvals, open completions and peer jobs. It refreshes the horizon as source evidence and
meaningful deadlines change, exposing eligible expectations and the next deadline. A deadline
requests a source reading. Confirming or violating an expectation requires
evidence from its source. `OrganismHorizonRegister` keeps the nearest eight open dated horizons
within a week. Undated peer waits have their own capacity. Eviction records no verdict.
`NativeCognitionRuntime` reports source completeness independently of rows. A never-written Desk
is complete and empty. An unreadable Desk is incomplete. An empty, unreadable or truncated dated
source set cannot settle an expectation. A missing dated source leaves its
held row waiting through its due instant. Elapse alone can record expiry as waiting without
a confidence penalty. Retained violations can reach the
[dream's surprise reading](SURPRISE.md#the-agent-learns-from-surprise).

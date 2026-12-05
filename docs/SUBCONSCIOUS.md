# Subconscious

This explains how a lived turn becomes meaning, how happenings reach attention, and what the agent
can read of its inner state.

## Lived moments

`SwiftNativeTurnEngine` submits after-turn work to `AdaptiveMemoryPromoter`.
`NativeCognitionRuntime` provides the `LivedMomentDoor`, which associates the durable moment with
its serving turn. `CognitiveSQLiteStore` holds the owed input, retained interpretation and
settlement state. An `owed` row becomes `meant` when the interpretation saves and `lived` when
its fold and owed effects settle. A missing or invalid judgment leaves it owed for a later
drain. Refusal records a reason, including a row from a different data-root life. A terminal row
keeps its identity and drops its payload except when a damaged refusal retains the payload for
repair. At wake, the runtime prunes only payload-free terminal rows settled more than 30 days
ago.

`AdaptiveMemoryPromoter` can judge a recorded turn immediately when its conversation is
verified as the user's and the turn has neither a peer speaker nor a standing helper. Other
admitted moments stay owed for the owner's drain.

`MindMemoryJudgment` invokes the admitted judgment using checked moment evidence, including the
words, completed action evidence and the eligible care reading. `AdaptiveMemoryPromoter` applies
the fact verdict through MemoryV2 and asks the cognition owner to fold the saved meaning. The same
interpretation can settle [promises](INTENTIONS.md#promises-the-agent-makes).

`NativeCognitionRuntime` assigns the meant moment one durable fold sequence, under the same
hold as Clear, Reset Body and restore. It checks a named feeling against the quoted evidence and
folds `CognitiveSubstrate` before `OrganismKernel`. Affect, continuity nodes, cares and body each
save their own fold watermark. A refold skips mutations already applied at that sequence.
The runtime saves fold completion after the mind share saves and the body share settles. An
empty, refused or forgotten body share settles without saving body state. A fold sequence
alone cannot settle the row. Facts-only rows need no fold.
The opening refolds interrupted sequenced rows before newer admission, using the saved meaning.
`AdaptiveMemoryPromoter` finishes fact decisions by their saved operation identities and checks
remaining promise and settlement obligations before closing the row.
[Surprise](SURPRISE.md) owns when routine deliberation can be omitted.

## Cares

`CognitiveSubstrate` holds `CognitiveCare` values. A care holds its meaning, provenance, story,
charge, stance and any open question. A shown care or one that stands out by meaning can receive
an appraisal. Birth uses the eligible inventory and stable moment identity. A steered appraisal
can have narrower effects; the runtime checks the attested source before applying its judgment.
[Becoming](BECOMING.md) owns care birth, stance, depth, merges and the self and relationship
reading.

### A thought about a care

Cares can receive attention when a happening touches their meaning or crosses their named
evidence. The program reads the care evidence alongside its charge and the body's posture. After
judgment, a lived change can add a story entry and a `self` happening, which can be weighed like
other perceptions.

## What reaches the model

A turn reads one fixed-time `CognitionAtTurn` through `NativeCognitionRuntime`.
`CognitiveSubstrate` prepares a bounded capsule with the chosen register, the feeling frame,
eligible cues and any supported self or relationship line. `OrganismKernel` contributes posture
from the same reading. The result enters the
[working set](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel).

The prepared capsule carries a presentation commit. Provider delivery of a live injection can
advance presentation. A line cut by the capsule budget stays eligible for the next reading. A
completed, non-silent reply can advance the feeling comparison when its cognitive context reached
the provider. Inspection reads the owner projection without spending that presentation.

## Attention

`Attention` posts a happening to the [experience record](EXPERIENCE.md). `NativeCognitionRuntime`
routes owed happenings to `MindStream`, to the conversation owed a reply, or to the night owner. A
world happening can release a matching [news intention](INTENTIONS.md#moments) even while asleep.
A user arrival or owed happening can wake attention. Other unasked happenings wait while asleep.

For unasked happenings, `TurnWeigh` runs the selected program's CPU `weigh` with resident care,
novelty and body evidence. A missing or failed `weigh` leaves the reading outstanding and reports
its cause. Background thinking must be enabled to land a reading. Weight lands on a care, watch or
subject through `CognitiveSubstrate`. Drive decays on the node's time.

At one unit of drive, `NativeCognitionRuntime` asks `Attention` for complete membership from
committed weigh and return rows after the last accounted ignition. It preserves drive and owes
repair when membership cannot be checked. Explicitly recorded older drive can carry named
happenings and a `fromBeforeRecord` gap for membership the record no longer holds.
The runtime drains the node only after this check and writes `attention.ignite` durably before
handoff. A held claim survives a failed ignition write.

`MindStream` records a CPU-withheld thought as `withheld`, which adds no no-op evidence.
A thought interrupted by failure returns the payload with zero drive. Stop or declined
admission returns the payload and its held drive. `Attention` retains the ordered return
evidence.
[Declared pursuit waits](INTENTIONS.md#declared-pursuit-waits) use an exact causal offer.

## Between turns

### Run a clock owner now

`NativeCognitionRuntime` exposes named immediate passes for canon, horizon, rhythm, maintenance
and residual repair through `MindClockVerb`. The run calls the actual owner, returning its result
and recording `mind.run_now`. These owners refuse preview before entering their live operation.
The wait follows the owner and caller cancellation. [OneClock](INTENTIONS.md#the-one-clock) owns
durable time declarations.

### The hour

`NativeCognitionRuntime` considers the agent's hour on a committed departure from
`PersonPresence`. `StudioWanderLane` owns enablement. The runtime requires a current known
departure and an observed active share of at least one half, then publishes at most one
opportunity per local day. Rest, curiosity and eligible care evidence go to the same `weigh` path.
[Rhythm](RHYTHM.md) owns the evidence about the user's day. The bundled program weighs night
separately from the hour.

## Reading and acting on the agent's state

Use `mind.inner_state` for the checked current reading and `record.read` for committed attention
provenance. The Today and Personality faces are projections of owner readings. An unasked post
uses the existing speech and delivery owner when a turn or due intention elects to speak.

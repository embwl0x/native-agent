# Subconscious

This explains how a lived turn becomes meaning, how happenings reach attention, and what the agent
can read of its inner state.

## Lived moments

`TurnEngine` submits after-turn work to `AdaptiveMemoryPromoter`.
`NativeCognitionRuntime` provides the `LivedMomentDoor`, which associates the durable moment with
its serving turn. `CognitiveSQLiteStore` holds the owed input, retained interpretation and
settlement state. An `owed` row becomes `meant` when the interpretation saves and `lived` when
every section and its effects settle. An invalid or refused section retains its complaint
for the next drain. Other accepted sections fold independently. Refusal of a whole row
records a reason, including a row from a different data-root life. A terminal row
keeps its identity and drops its payload except when a damaged refusal retains the payload for
repair. The journal row owns the mind and body epochs. A saved admission must match both, and
an admission rebuilt from the turn takes both epochs from the row. At wake, the runtime prunes
only payload-free terminal rows settled more than 30 days ago.

`AdaptiveMemoryPromoter` can judge a recorded turn immediately when its conversation is
verified as the user's and the turn has neither a peer speaker nor a standing helper. Other
admitted moments stay owed for the owner's drain. A mind-stream care wake with a nonblank reply is
a whole moment, as is a turn with a message ID outside the agent's own work with no person
speaking; otherwise settlement-only admission requires completed action evidence (a read counts)
and a live My Queue entry when checked. Evidence that cannot be read at admission leaves the
moment owed as settlement alone rather than dropping it; act records that cannot be read count as
unreadable evidence when no readable act remains, while readable acts still count. The owner checks both facts
again before the call; with either missing nothing is judged and no reflection outcome is saved.
The judgment's route (provider, model, Think level and service tier) is read once before the call;
the request runs on it, and its answer, failure and recovery wait are credited to it.

`MindMemoryJudgment` invokes the admitted judgment using checked moment evidence, including the
words, completed action evidence and the eligible care reading. `AdaptiveMemoryPromoter` applies
the fact verdict through MemoryV2 and asks the cognition owner to fold the saved meaning. The same
interpretation can settle [promises](INTENTIONS.md#promises-the-agent-makes).
In completed action evidence an act whose inner acts are shown carries no arguments; each inner act
names the act it ran within and carries its own. Every act keeps its receipt and result.

`NativeCognitionRuntime` sequences caring, affect and cares independently under the
same hold as Clear, Reset Body and restore. It checks named feeling evidence and folds
`CognitiveSubstrate` before `OrganismKernel` for the effects each section carries.
Each effect owner saves a receipt for the exact sequence with the mutation. A later
sequence can settle while an earlier one is owed. When an interrupted fold resumes,
the owners use its receipt to skip effects already applied. The affect snapshot retains
the reaction still owed to the body. An empty, owner-refused or forgotten body effect
settles without a body write. Facts-only rows need no cognition fold.
Opening resumes interrupted sequences from saved meaning before newer admission.
`AdaptiveMemoryPromoter` uses saved operation identities for facts and Desk evidence for
promise filing and settlements. The journal closes the row when all six sections settle.
[Surprise](SURPRISE.md) owns when routine deliberation can be omitted.

## Cares

`CognitiveSubstrate` holds `CognitiveCare` values. A care holds its meaning, provenance, story,
charge, stance and any open question. A shown care or one that stands out by meaning can receive
an appraisal. Birth uses the eligible inventory and stable moment identity. A steered appraisal
can have narrower effects; the runtime checks the attested source before applying its judgment.
[Becoming](BECOMING.md) owns care birth, stance, depth, merges and the self and relationship
reading.

`CognitiveCareJudgment` checks each returned care entry assertion by assertion. The movement is
the entry: a shown care id, or `new` with its about and an explicit `between` of true or false
(who a care is held with is never defaulted), and the moved amount, mover, felt word and note. An
entry missing any of these is left out. `open`, `closes`, `acted`, `stance` and `shared` are each
checked on their own. One that fails is dropped and the parser keeps the rest of the entry. An
invalid `open` also drops an accompanying `closes: true`: a malformed replacement question is no
evidence of closure. `acted: true` requires the agent as mover; other movers omit it. On another
mover, or beside a blank reply, it is dropped and the movement is kept. `shared` needs a nonzero
movement and an exact quote from a delivered reply. Each failure is one `careFaults` line naming
the entry and field. A `cares[i]` line ending `dropped, the rest of the entry kept` marks an entry
the parser retained; the care-wake filter and the provenance checks that apply every judgment
still decide whether it is written. Any other `cares[i]` line marks an entry left out.

### A thought about a care

Cares can receive attention when a happening touches their meaning or crosses their named
evidence. The program reads the care evidence alongside its charge and the body's posture. After
judgment, a lived change can add a story entry and a `self` happening, which can be weighed like
other perceptions.

The thought hears the care in its own words (what it is about, the stance and what is still open)
and that it may take the care up as a pursuit of its own with `queue.add {text, pursuit}`, its first
step on its own turn ([the agent's words for it](INTENTIONS.md#the-agents-words-for-it)). Only that
thought, unsteered by another agent and while the user's Autonomy allows unattended work, can open it.
While every pursuit the agent may hold is open the thought says so in place of that offer, and a
filed step or opened pursuit is an act whose effects occurred, so it counts for the care that moved it.
Whether a care becomes an ambition, and what that ambition is, is the agent's call alone; reflection
opens no pursuit.

A thought on a care is credited with moving it only on evidence: the movement (a felt change,
a closed question or a changed stance) was judged of that thought's own turn (its source names the message the thought's turn heard). The `care.moved`
claim carries the care movement and that message as its evidence. Being near a movement in time
is not evidence, and no credit is written without it. A thought on a care since merged credits
the survivor. A movement stays unread until its credit resolves from written records: while the
thought, its answer or its heard record is not yet written, the next care change reads it again;
an unreadable candidate is passed over and the others are still checked. Attention's yield and
no-op counts, and Home's `mattered`, count only a claim that carries evidence. Cares move as
judged either way.

## What reaches the model

A turn reads one fixed-time `CognitionAtTurn` through `NativeCognitionRuntime`.
`CognitiveSubstrate` prepares a bounded capsule with the chosen register, the feeling frame,
eligible cues and any supported self or relationship line. `OrganismKernel` contributes posture
from the same reading. The result enters the
[working set](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel).

The prepared capsule carries a presentation commit. A complete cue in a live injection can spend
its cadence when the provider receives it. A cue cut by the capsule budget stays eligible for the
next reading. When the provider receives a complete feeling frame and the non-silent reply
completes, each reading updates its comparison. Unread dimensions keep their last reading.
After a successful checkpoint write, those comparisons survive relaunch. Inspection reads the
owner projection without spending that presentation.

## Attention

`Attention` posts a happening to the [experience record](EXPERIENCE.md). `NativeCognitionRuntime`
routes owed happenings to `MindStream`, to the conversation owed a reply, or to the night owner. A
world happening can release a matching [news intention](INTENTIONS.md#moments) even while asleep.
A user arrival or owed happening can wake attention. Other unasked happenings wait while asleep.

For unasked happenings, `TurnWeigh` runs the selected program's CPU `weigh` with resident care,
novelty and body evidence. A missing or failed `weigh` leaves the reading outstanding and reports
its cause. Background thinking must be enabled to land a reading. Weight lands on a care, watch or
subject through `CognitiveSubstrate`. Drive decays on the node's time. A worth of zero lands
nothing: the field is left as it was, and the `attention.weigh` row still names the node.

The `weigh` reading's `yield` counts earlier evidence thoughts on the same node that came through
the happening's door. A thought counts for a door only when one of its members through that door
landed positive worth in its `attention.weigh` row. A thought keeps its whole membership and
`through` list, but a door that was present only at zero worth, or only on an owed happening that
was never weighed, gains neither a hit nor a miss from it. The same contribution bounds the
thought's [no-op reading](SURPRISE.md#the-law): its quiet standing counts only earlier evidence
whose contributing doors include every door contributing now, so a door new to the node is never
silenced by the node's history.

At one unit of drive, `NativeCognitionRuntime` asks `Attention` for complete membership from
committed weigh and return rows after the last accounted ignition. It preserves drive and owes
repair when membership cannot be checked. Explicitly recorded older drive can carry named
happenings and a `fromBeforeRecord` gap for membership the record no longer holds.
The runtime drains the node only after this check and writes `attention.ignite` durably before
handoff. A held claim survives a failed ignition write.

`MindStream` holds the thought's recorded membership before the model can read it.
The thought's opening words carry what moved it. A member is silent there only when its
`attention.weigh` row records a numeric worth of zero and did not cross a stance; every other
member speaks, including those never weighed (owed happenings, returns, moments). A silent member
keeps its place in the membership, the batch and the structured `attended` reading; the opening
names only how many were weighed at nothing, in one line saying they stay in the thought's record.
A thought on a node with no care, whose subject words may come from a silent member, then opens
with the neutral lead instead of those words.
A completed or waiting reply settles the carried inputs, as does a failed or stopped turn
with a confirmed effect. A CPU-withheld thought records `withheld`, which adds no no-op evidence.
The [experience record](EXPERIENCE.md#attention-settlement) commits the terminal and owed inputs
together. A failed settlement holds the membership for recovery.
A failed live thought whose inputs remain owed returns the payload with zero drive. Stop or
declined admission returns the payload and its held drive when the accepted evidence permits it.
[Declared pursuit waits](INTENTIONS.md#declared-pursuit-waits) use an exact causal offer.
An attended night claims the same kind of batch. Its recorded verdict lets `MindStream` settle
the original inputs after a write failure without repeating the night.

## Between turns

### Run a clock owner now

`NativeCognitionRuntime` exposes named immediate passes for canon, horizon, rhythm, maintenance
and residual repair through `MindClockVerb`. The run calls the actual owner, returning its result
and recording `mind.run_now`. These owners refuse preview before entering their live operation.
The wait follows the owner and caller cancellation. [OneClock](INTENTIONS.md#the-one-clock) owns
durable time declarations. Even when a clock refresh supersedes its deadline, a residual repair
that commits attempts to save continuity and records whether the save succeeded in its beat.

### The hour

`NativeCognitionRuntime` considers the agent's hour on a committed departure from
`PersonPresence`. `StudioWanderLane` owns enablement. The runtime requires a current known
departure and an observed active share of at least one half, then publishes at most one
opportunity per local day. Rest, curiosity and eligible care evidence go to the same `weigh` path.
[Rhythm](RHYTHM.md) owns the evidence about the user's day. The bundled program weighs night
separately from the hour.

## Reading and acting on the agent's state

Use `mind.inner_state` for the checked current reading and `record.read` for committed attention
provenance. The inner-state reading reserves history and the user's day for the verified user.
An authenticated Mac send is the user's turn even in an agent conversation.
A verified peer can read compact current feeling and cares held with that peer alone or held
by the agent alone. An unresolved speaker receives compact current feeling without care details.
The separate `next_night` field reports presence and activity evidence on turns without
untrusted steering.
The reading distinguishes a disabled setting, an absent runtime and a failed cognition restore.
The Today and Personality faces are projections of owner readings. An unasked post
uses the existing speech and delivery owner when a turn or due intention elects to speak.

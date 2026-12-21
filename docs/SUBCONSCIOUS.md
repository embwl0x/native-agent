# Subconscious

This explains how a lived turn becomes meaning, how happenings reach attention, and what the agent
can read of its inner state.

## Lived moments

`TurnEngine` submits after-turn work to `AdaptiveMemoryPromoter`.
The queue carries sensory reads and a count in place of the full chat
preparation and dispatch records. Admission skips conversation classification
when it cannot change the share. Live interpretation uses a single checked
moment for its speaker, replay decision and judgment input. Recovery still
reads its own evidence.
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

When a recalled memory moves affect again, its node and the records that moved it each rest
for one hour. The affect checkpoint saves their IDs and the time of that movement. Restoring
keeps the remaining time, including when the same record comes back through another node.
Merely showing a record starts no cooldown. Forgetting a record removes its clock and the
clocks of the evicted nodes. Older checkpoints without these times start with no cooldowns.

### Recall of lived moments

A care's story is the agent's episodic memory of what it cares about, and recall reads it where it
lives. Once its cares are restored, `NativeCognitionRuntime` hands `LivedMomentContext` the live
cares (not faded, not merged away, each its own merge survivor) whenever a story or its about changes, naming the touched cares in
a `cares` source change. Until the cares are restored nothing is handed and no moment is delivered;
when the mind is disabled or closes, the stories are cleared, their atoms leave the generation and
none is delivered. Every moment sourced to an exchange (`exchange:<conversation>/<message>`) or a
reflection (`reflection:<id>`) becomes one memory atom, its id fixed by the care, the moment's
source, its time, its felt word and its place among moments sharing all of those, so a takeaway and
an open question from one exchange are both kept. Its body is the agent's own words: the care's
about, what it understood (else its note) and the felt word; no transcript text. Its time is the
moment's, so it reads with a memory's age.

An exchange moment is an atom only when the exchange is shown clean: its heard experience was spoken
by the user (attributed to the owner; a heard from before attribution was recorded counts only when it
came through the chat or iOS door with no other speaker named) and nothing steered it, at least one
finished answer caused by it is recorded and unsteered, and no answer caused by it was steered (peer,
elevated or agent sources). A heard with no answer yet, or only an unfinished one, is left out until
the next care story change recompiles every moment; the story moment an exchange leaves is folded
after its answer is recorded. A moment whose exchange cannot be shown that way is left out.
The evidence read uses the [experience indexes](EXPERIENCE.md#storage) to
find possible messages and answers. It checks the recorded source and
message together. Every linked heard ID and all answers to it still
count, including unfinished answers when checking steering. This is
read again on every compile and again for each moment chosen for delivery, where the live story is
read once more after that check; a moment whose exchange turned out steered is withheld and
recompiled away. A moment pruned
from the story or merged away leaves recall with it.

The atoms take the memory lane: vector-scored, standout, reachability and habituation as any
memory, at most one moment per care in a turn: the memory lane allows one atom per source, a care is
the source, and what comes to mind mid-turn never brings a second moment of a care the turn already
holds. They ride with memory recall and reach only the user: a turn without memory recall (Remember
across conversations off, or an untrusted-steered turn) gets none, and neither does a turn whose
audience is not the user by the same person-continuity check that admits Elsewhere (a Telegram group
member who is not the owner, any agent caller, trusted peers included, a helper's working turn or a
helper's conversation). They are private to the
user's own surfaces. Vectors are the derived-context embedding of the words, kept with the atom in
the Context Flow generation; one is reused only while the moment's words and the embedding epoch are
unchanged, and a moment without a current one is not vector-scored yet. When the live stories
return to an empty generation for this owner, the app first rebuilds each moment from its
current story and checks the exchange evidence. It can reuse just the vector from the most
recent retained version of that atom if it was retired in a healthy source of the same owner
and the source, exact body bytes, active model epoch and dimensions match. A damaged
vector withholds its care from that publication. Other cares can reuse verified
vectors. A failed database read leaves the whole restore unverified. This read
never restores a story or an admission. The ordinary generation pruning policy is unchanged.
Up to 64 new vectors are calculated per publication, only while the embedder is resident.
Each prediction covers at most eight moments
so a turn's own request can run between predictions. One resident model serves the whole batch.
The publisher receives its ordered result only when complete. Each moment's outcome is kept on
its own, so a body the embedder confirms unembeddable is skipped for that epoch while the rest land,
and a failed batch leaves its cares' previous atoms standing with the failure on their source.
On a partial publication, only the changed sources can show progress. The generation's
index of all lived sources says whether any other moment still needs a vector. A
published generation in which some atom gained a vector, or a new epoch's or new words' vector, and
that still owes some asks for the next batch; the embedder becoming resident and a new
embedding epoch activating each wake the owed ones. `mind.why` names an exchange moment's source as
`exchange:<conversation>/<message>`, and when it comes to mind it carries
`[chat.message session_id:<conversation> message_id:<message>]` so the agent can open that exchange.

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
evidence. The program reads the care evidence alongside its charge and the body's posture.
The care records a judged movement immediately. When its recorded pressure rises from below
`careReleasePressure` to that level or higher, `NativeCognitionRuntime` posts a `self` happening
unless the movement came from a mind-stream exchange (`exchange:mind/`). That exclusion applies
to every such exchange, before weighing. A silent care thought with no act supplies no new
care judgment under [lived moment admission](#lived-moments); it can still move its care itself,
without words, with `mind.care`.

An open question listens. Curiosity is the agent's own open questions being touched: a care of
its own (held with no one) whose `open` is set hears what the agent lives. When a turn's cares
part settles, the user's own words on it, whole (not a peer's, not a relayed turn, not one whose
recorded steering is missing or names another agent), are compared by embedding with each open
question's own words, each embedded as its own vector and cached by the care.
When an unsteered thought settles, successful direct reads and individual batch
reads contribute the source words their reader identifies. These include
attributed conversation text, contact replies, file passages, web content,
calendar entries and reminders. Search terms, IDs, routes and receipt notes
stay out. A preview, write, script return, mind page, assistant or tool row
and the agent's own stream cannot supply those words. Hidden full results
behind a shortened answer stay out too. The agent's own care words are
removed before comparison. A thought recovered from its saved reply rebuilds those
reads from its saved tool receipts. Nothing is embedded while no open question listens. A question
whose cosine stands out by the chance bar against every live care and question (as a stance's
would-change-mind words do when a care is touched by text) records one `touched` moment by `world`,
moved 0.1 at the bar up to 0.2, with a clip of what touched it as its note (a moment's note length)
and the turn or thought as its source, once per question and source. The mind epoch the turn or
thought began under is checked before and after the embedding; one that was forgotten touches
nothing. The touch is saved before the resident care takes it, so a failed save moves nothing. With
no embedder at all (`embeddingEpoch` gives none: none set up yet, or embeddings off) the touch settles
as no comparison possible and nothing is owed; a passing unavailability (an epoch, but the resident
embedder returns nothing, or the embed call throws) leaves the turn's cares part owed until it can
compare; a settled thought whose reads cannot be compared loses them. A question the same thought attends, or one that turn or
thought already moved itself, is not touched by it. The touch records its pressure transition like
any movement, so only a touch that carries the question across `careReleasePressure` posts the
`self` happening above; below it nothing reaches attention. A thought that opens on the care shows
what touched it since the agent last moved it.

`mind.care` is how a turn moves a care of the agent's own from inside: `care` names it in its own
words (omitted, the care the thought attends, else what presses most; unmatched words grow a new
care), `question` opens or refines its open question, `answered` says what answered it (an
answered, gap-closing movement whose words become what is understood), `stance` with `because`
changes where it stands and `rest: true` lets the question rest unanswered; `answered` with
`question`, or `rest` with either, is refused before anything moves. It records one trusted,
app-authored judgment by the agent, moved 0.2 (−0.2 for a rest), sourced to the message the turn
heard, so a thought that calls it is credited with moving its care as below. A care moves once per
message: a repeated call re-saves the movement already made, and the care-wake fold of the same
thought leaves that care alone. A turn steered by another agent is refused before anything moves,
and the care-wake fold refuses a thought whose recorded steering names another agent or is missing.
`mind.pin_concern` answers as `mind.care`, in a script's discovered names too, its `concern` as
`question`.

On a posted care movement, `self` identifies what moved. It does not identify the thought that
caused it. The bundled `weigh` takes the absolute movement divided by 0.35, multiplies by 1.5
when a question is open, and applies the learned yield for that node and door. A movement
without an open question can reach a thought on its own.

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
from the same reading. The feeling frame says what the agent feels now; it carries no standing
dream sentence. A dream's feeling reaches it through the disposition and affect the dream moved,
and the agent's sleep and dreams stay readable where it reaches for them (`mind.inner_state`,
`mind.dream_diary`, the Mind page) and in each dream's own thought. The result enters the
[working set](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel).

When the feeling frame names the same care movement as the selected reminder, the capsule
can carry its longer detail, feeling and age together in the frame. A complete combined
frame starts the movement's repeat window and preserves the next separate reminder opportunity.
If the combined frame exceeds the budget, the capsule uses the ordinary frame and reminder fit.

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
A happening can name the earlier happening it `matures`. It is weighed like any other and lands
on the earlier one's node, but only what it adds: its worth less the worth the earlier one's
committed `attention.weigh` row recorded, never below zero. Its row keeps that landed `worth`
beside the whole `weighed` worth and the happening it `matures`, so the two are one opportunity:
together they never land more than the later reading's whole worth, and a thought that ignites on
the node while both are there carries them as one membership, the later one speaking for both.
A maturation waits while the happening it matures is still unweighed.

The `weigh` reading's `yield` counts earlier evidence thoughts on the same node that came through
the happening's door. A thought counts for a door only when one of its members through that door
landed positive worth in its `attention.weigh` row. The opening checks those rows once. It gives
the care wake the first contributing door in sorted order, and the thought keeps the sorted
`contributingDoors` beside its whole membership and `through` list. An empty list records that
none contributed. For older thoughts without that field, attention reads the original weigh rows.
A door present only at zero worth or only on an unweighed obligation gains neither a hit nor a
miss. The thought's [no-op reading](SURPRISE.md#the-law) counts only earlier evidence
whose contributing doors include every door contributing now, so a door new to the node is never
silenced by the node's history.

At one unit of drive, `NativeCognitionRuntime` asks `Attention` for complete membership from
committed weigh and return rows after the last accounted ignition. It preserves drive and owes
repair when membership cannot be checked. Explicitly recorded older drive can carry named
happenings and a `fromBeforeRecord` gap for membership the record no longer holds; a
thought given that gap is stamped as steered by an unrecorded source.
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
[Declared pursuit waits](INTENTIONS.md#declared-pursuit-waits) and
[the end of the last live pursuit step](INTENTIONS.md#when-the-last-pursuit-step-ends)
use exact causal offers. The latter waits for the agent's own turn.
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

### Residual field repair

Each pass captures up to four charged nodes and four noisy edges. The kernel checks admission
and the live field again before applying the verified plan. Only a change earns a residual
receipt. Its `progress` names the captured targets, the ones that moved and all targets still
at a repair threshold or above across the field, including those beyond the pass limit. A target
can move and still need another pass. Elapsed time relaxes charge and eligibility but raises
edge uncertainty. The field acknowledges the generation when no repairable target remains.
The [experience beat](EXPERIENCE.md#residual-repair-beats) carries the same progress for each
scheduled or requested pass that commits.

### The hour

`NativeCognitionRuntime` considers the agent's hour on a committed departure from
`PersonPresence`, and again each time [Rhythm](RHYTHM.md) closes an hour of the user's day while
the user stays away, on the same refresh that senses the night. `StudioWanderLane` owns enablement.
The runtime requires a current known departure and an observed active share of at least one half
for that hour, then publishes at most one opportunity per hour of the day: the hour's start
identifies it, however often the user leaves and returns inside it. The opportunity records the
departure it was offered on. When the same edges find that departure still standing later in the
hour with new evidence the `weigh` reads (the time away now past half an hour, or curiosity
risen), the runtime posts one maturing happening for the hour, keyed `hour:<start>:alone`, so what
the body learned after the hour was offered lands as only what it adds. When the hour's thought
is admitted, the absence is read again: if the user is back or another departure stands, the
hour is not offered, the thought's words leave out the hour's claim that the user is away, and
the no-op reading says `silent`, so a thought with nothing owed ends on CPU as `withheld`.
Each opportunity is weighed and lands on the same node, so the want of time of its own gathers
through the absence until it opens a thought, which drains it; nothing else caps how many hours an
absence holds.
Rest (with the minutes away), curiosity and eligible care evidence go to the same `weigh` path.
Curiosity counts the unfamiliar words last said to the agent, a newly grown care's first movement and
every `touched` moment on an open question, each fading by half every two hours, so an agent alone
with a question that keeps being touched stays curious. An hour a steered thought spends keeps no
question as the agent's own: its `still wondering:` line neither grows nor moves a care.
When nobody is speaking, the hour's curiosity can also come from what the agent's own open questions
met. The hour's encounter is its unshared open questions touched since it last took them up (a
`touched` moment after the agent's own latest moment on that care, as the care thought shows it; an hour
thought continuing the question by its `[w…]` key is such a moment, and a touch never is). A touch's
strength is `min(1, |moved| / 0.2)`, so a recorded touch is between one half and one, fading to nothing
across the 24-hour mood window; the strongest counts. A question whose touches have all faded is still
touched, at strength 0: it stays the encounter and is still offered first. Only when no open question
is touched does the hour read the Studio invitations in reach as its encounter, through the same
`studio-intake` path the thought reads them by: unfamiliarity is one minus the closest cosine between the invitation lines and the agent's live, unshared non-life cares. The
closure rate is the share of those cares' distinct sources in that window, not counting touches, that
moved, answered or changed a stance and closed a gap. The hour's curiosity rises by
`0.15 * max(touch, unfamiliarity * closureRate)`, capped at 1, so a touched question can draw an agent
whose closure rate is still zero. `attention.weigh.felt.epistemicAppetite` records
`{touch, unfamiliarity, closureRate}` (unfamiliarity null when a touched question was the encounter,
touch 0 when the invitations were) or the reason nothing was read, and the hour weighs on its base
curiosity: `no_encounter` (the invitations read empty), `studio_unread` (they could not be read),
`no_open_questions`, `no_embedder`, `embedding_failed` (the embedder threw; its repair stays owed),
`generation_changed`, `forgetting`, `mind_off` or [`body_off`](ORGANISM.md#signal-state-and-posture).
`felt.epistemicAppetiteDetail` carries what could not be read for `studio_unread` and `embedding_failed`.
Weighing reads only that encounter; the hour's full material (questions, invitations, journal) is
composed when its thought opens, touched questions first, each with what touched it since. A
successful composition settles an owed `attention.hour.material`, and the absence is read again after
it: a user back by then ends the hour as above.
Rhythm owns the evidence about the user's day. The bundled program weighs night separately from
the hour: an hour is worth twice the agent's curiosity, and a half more once the agent has
been alone half an hour. What an hour's node has gathered fades by half each hour, so a curious
agent takes its hour after an hour or two alone and an agent with no curiosity never does. An
authored turn keeps the weighing it has; an untouched seed follows the bundle at launch.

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

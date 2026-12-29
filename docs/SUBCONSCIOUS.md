# Subconscious

Why is a turn still owed? Start at [lived moments](#lived-moments).
For missing recall check [source and audience](#recall-of-lived-moments),
then [presentation](#what-reaches-the-model). Follow [commitments](#what-someone-is-counting-on)
or [care movement](#a-thought-about-a-care) into [attention](#attention).
[The hour](#the-hour) covers time the agent takes for itself.

## Lived moments

`AdaptiveMemoryPromoter` records eligible turns through `LivedMomentDoor` in
`CognitiveSQLiteStore`. An `owed` row becomes `meant` when its interpretation saves.
`NativeCognitionRuntime.settleMoment` requires a `meant` row, decodable meaning
without outstanding rejections and **every `AfterTurnPart` acknowledged** before
`lived`. See `CognitiveLivedMoment.swift`. A failed [recall use](MEMORY_SYSTEM_MAP.md#what-use-teaches)
write (`leaned`) can keep the row open after all judged parts settle.
Check `settleRecalled` and the reflection outcome write before seeking another
[model judgment](COGNITION_WIRING.md#shared-after-turn-interpretation).

### Admission and timing

- A mind-stream care wake with a nonblank reply qualifies as a whole moment.
  So does a message ID when the user spoke, even in an own-work conversation.
  Otherwise a message ID qualifies unless the conversation is own work.
  Older records without attribution use their speaker evidence.
- Settlement alone requires a completed act (a read counts) and a live
  My Queue entry it could settle. An unreadable check leaves work owed.
  Readable acts count even among damaged ones. Recheck both facts before
  judging. If absent, save no reflection outcome. [Promise evidence](INTENTIONS.md#promises-the-agent-makes)
  governs what an act proves.
- Judge a turn holding a matching promise immediately. Otherwise only the user
  speaking in a verified user conversation without a standing helper goes first.

### Resuming a fold

The journal supplies both mind and body epochs on reconstruction and checks
both on saved admission. Under the hold shared with Clear, Reset Body and
restore, resume interrupted sequences from saved meaning before new admission.
Caring, affect and cares settle independently, even out of sequence. Check named
feeling evidence, fold `CognitiveSubstrate` before `OrganismKernel` and save each
effect's sequence receipt with its mutation. Replay skips receipted effects.
The affect snapshot retains the reaction owed to the body. Empty, refused or
forgotten body effects need no write. Facts use saved operation IDs and promises
use Desk evidence. Facts alone need no cognition fold.

Whole-row refusal records why, including a different data-root life. Terminal
rows keep identity, dropping payload except for damaged refusals awaiting repair.
Wake prunes only payload-free terminals settled more than 30 days ago.

When a recalled memory moves affect again, its node and the records that moved it each rest
for one hour. The affect checkpoint saves their IDs and the time of that movement. Restoring
keeps the remaining time, including when the same record comes back through another node.
Merely showing a record starts no cooldown. Forgetting a record removes its clock and the
clocks of the evicted nodes.

### Recall of lived moments

`LivedMomentContext` reads restored, surviving cares. Story or about changes
refresh affected cares and retry omitted moments. Disabling the mind removes
story atoms. Closing stops delivery but preserves atoms and vectors.
Each exchange or reflection moment has its own identity even when several
come from one source. It carries the care's about, understanding or note,
felt word and original time. The transcript stays at the source.

#### Source

`ExperienceStore` requires an unsteered input attributed to the user or agent
(including a thought, hour or work round). An older unattributed chat or iOS
input qualifies only without another named speaker. Require a finished clean
answer and check **all** answers for steering, including unfinished ones.
Check the message in its own conversation and each joined input's attribution
and steering. Repeat at compilation and delivery, then recheck the live story.
Withhold and remove newly steered, pruned or merged-away moments.

#### Audience

Only the user's own surfaces with memory recall enabled receive these moments.
Exclude untrusted steering, other group members, agent callers (even trusted
peers), helper turns and helper conversations. A moment comes at the opening by the
[same tests](MEMORY_SYSTEM_MAP.md#what-comes-at-the-opening) as any memory. A care gets one place. [Mid-task](MEMORY_SYSTEM_MAP.md#mid-task)
uses its own bar and excludes cares already held.
[Use and rest](MEMORY_SYSTEM_MAP.md#what-use-teaches) apply as for memories.

`mind.why` identifies `exchange:<conversation>/<message>`. Group readings
only by the full verified pair under a short `chat.message` pointer. Refuse
ambiguous prefixes. One mid-turn moment gives the full pair.

#### Story vectors

Reuse a vector only for unchanged words and embedding epoch. Until current,
omit vector scoring. Report damage in the log and `saved_vectors` beat, mark
an affected published source degraded and rebuild from words. A resident
embedder supplies up to 64 per publication in predictions of at most eight
to let turns through. Require the complete ordered batch or retain the prior
atoms with the source failure. No permanent “cannot embed” verdict.
After progress, check the whole generation for remaining debt. Residency and
epoch activation also wake owed work.

## Cares

[Becoming](BECOMING.md) owns care identity, movement and relationships.
Check attested provenance before applying a judgment. `care.vector_lookup`
appears only on rebuild and distinguishes reused vectors from epoch changes.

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

### What someone is counting on

Something open is one form, `Counted`: its words, what would end it, who has the move, by when if said, and since when. It is
read from its owners each time and stored nowhere else: the user's [plans](MEMORY_SYSTEM_MAP.md#plans), the Desk steps that wait
[`on_news`](INTENTIONS.md#moments), and the agent's own open questions and what would change its stances. One law: whatever comes
in from the world with words is held against everything open, once. It ends it, breaks it, or is nothing to it.

What comes in with words is a letter, a text, a change in the calendar, reminders or a shared folder, a watch's or a page's news, work
or an agent's answer coming back, and, while the user or a piece of work is counting on something, one of the user's other agents'
sessions ending (`Presences+Endings.swift`). A signal has none: the phone, presence, the Mac's own state, another app installed or a tab taken
back is weighed as a fact and [waited on](INTENTIONS.md#a-wait-is-a-row-that-can-arrive) as a row, never held against anything here.

`NativeCognitionRuntime+Hearing` holds it. `CognitiveSubstrate.hear` compares the whole content, never the line it is shown as,
passage by passage, and picks at most five: first those whose move is the sender's or whose words name them, near or not (a contact
goes by its name, every nickname and the names its conversations took), then those nearer than the best of
chance among everything compared. None picked, nothing is asked. Otherwise one question goes to the agent's own model (`prompts/counted.md`) with the
content and those few: which does it end, which does it break, in which words. The words must stand in the content, or there is no
match. In a group of letters the quote must stand in the numbered source named in the answer, even when
two letters say the same thing. An older batch without boundaries has no known speaker for a quote.
`attention.heard` keeps the questions, matches, words and source indices. When a Mail summary fills in,
only the enriched letters are heard again against things still untouched as of the original arrival.

Each owner follows. A plan is ended with those words and what brought them, or marked broken, and then a `body` happening opens a thought
with the thing, the words and what they break: the agent tells the user once, in its own voice, and nothing rings by itself. A
Desk step is released. While a turn that this arrival woke is still
running, a released promise rests with it (`HeardPromises`) and that turn's judgment always runs, so the reply that keeps it closes it. A question
or a stance of the agent's is settled on its care, below. The words stay their sender's: they start no act,
and the user can take an ending back.

What the user sends themself, by mail or in Messages, is not heard.

### A thought about a care

[Hearing](#what-someone-is-counting-on) needs no match to a care to serve the user.
A stance crossing belongs to the exact view, reason and exception heard. Weigh an answered question on its care too.
Keep the matching passage or quote for the thought if the short line omits it.
Mac state signals never enter this comparison.
The care records a judged movement immediately. When its recorded pressure rises from below
`careReleasePressure` to that level or higher, `NativeCognitionRuntime` posts a `self` happening
unless the movement came from an exchange of the mind stream (`exchange:mind/`) or of a piece of work, or from a
happening whose own weighing already landed positive worth on that care. A silent care thought with no act supplies no new
care judgment under [lived moment admission](#lived-moments); it can still move its care itself,
without words, with `mind.care`.

#### What touches a question

`CognitiveSubstrate.bornWondering` seeds the user root with questions about the
user's life and what the agent should be for them. An older empty root with no
closure prompts the agent in its hour. All roots can hold questions with stable IDs and dates.
Only identical words coincide. Only multiple open questions require a shown number or identifying words. Faded cares still listen and revive with only
the new pressure. Released or merged-away cares stop listening.

For cares held alone, compare each question separately with the user's full
words at cares settlement. Exclude peers, relays, unknown steering and untrusted
agents. A trusted thought contributes only delivered source passages from
successful reads, including batch members and paged results. Exclude queries,
IDs, receipts, previews, writes, script returns, mind pages, assistant or tool
rows and the agent's own stream. Strip the care's own words. Preserve each
read boundary in the [delivery record](EXPERIENCE.md). Skip embedding without
open questions. A question whose best passage clears the chance bar across
comparisons gets one `world` touch per source. Save the closest sentence clip
and movement from 0.1 at the bar up to 0.2. Check the mind epoch around
embedding and save before moving the care. Skip a question already attended
or moved by that source. Show touches since the agent last moved it.

With no embedding epoch, settle the turn's touch without comparing. Temporary failure
leaves cares owed. A thought warms the embedder and keeps its `read` claim
on temporary failure until opening or residency. `MindStream+ReadQuestions.swift`
uses saved passages only. Missing evidence ends as `read:unavailable` even
when surviving passages could touch a question. Only a complete comparison
earns `read:compared`. Withhold comparison if steering loses trust.

What happens in the world is an answer waiting for its question. A happening's words are [held against](#what-someone-is-counting-on)
every open question on a care held with no one but the user; the nearest one they were found to answer is the reading's `touch.answers`
(the question, how far it stands out and the bar it was picked by). When the turn
program's `weigh` says it was that match that pulled (`answers: true`), the thought it opens names the question: "This
touches what you wanted to know". Until then no search leaves this Mac. A question can carry `outside`, the words the
agent wrote for searching beyond this Mac, naming nobody and quoting nothing of the user's; a thought on a care with an
open question is told to ask outside only in such words.

`mind.care` moves a care in the agent's own turn. `care` (also `subject`) names it by title. The title “the user” names the user's root.
Without it, an answer or rest finds its care by the words in `which` or `question` when they are one care’s open question or a care’s own
title. Otherwise it is the attended care or, without one, the most pressing grown care. An unmatched title starts a care for a question
or stance. `question` asks one more, `folds: true` gathers the others into it and `outside` gives it words for asking beyond this Mac.
`again: true` picks that question for the [next free try](#the-hour), replacing any earlier choice. Closing it or letting go clears the choice.
`answered` closes a question and is saved whole; a line in passing shows at most 240 characters of it, `mind.inner_state` all of it. `rest: true` allows silence.
`which` takes words or this turn’s number on the original care. It tracks the question ID through edits, merges and resume.
An unseen number or closed ID closes nothing. Without `which`, repeating an open question beside an answer or rest
selects that question without asking it again. Otherwise a single open question is implicit. A different `question` asks the next in
the same save. An invalid or ambiguous choice names the care it looked at and its open questions. Folding and outside words need a question to keep.
`stance` with `because` changes where the agent stands. `unless` says what would change its mind. Omit it to keep the same view’s
exception, or give `""` to clear it. A different view inherits none. `let_go: true` closes a non-root care’s questions and keeps its story.
Only a later turn can bring it back.

The agent's own movement is trusted and app-authored, +0.2 (−0.2 for rest, zero for release), sourced to the conversation and the
message or, for work without a message, the run. The care changes only once saved. Its receipt says `effects: occurred` even when a
later update to self-knowledge fails, naming that failure separately. It gives the title and open questions once and reports shortened
stances, reasons, exceptions and questions. Repeating the call on the same message returns current state with `changed: false` and
`effects: none`. The care-wake fold of the same thought leaves that care alone.
The turn records words from a trusted agent as reading without blocking the movement.
A turn that holds the words of an agent the user has not trusted is refused before anything moves. The care-wake fold refuses
a thought whose recorded steering names one or is missing.

On a posted care movement, `self` identifies what moved. It does not identify the thought that
caused it. The bundled `weigh` takes the absolute movement divided by 0.35, multiplies by 1.5
when a question is open, and applies the learned yield for that care. A movement
without an open question can reach a thought on its own.

The thought sees the care, its stance, open questions and recent movements. It can leave them there.
It names open pursuits on the care, their last finished step and what they wait on, or why they rest.
An unreadable Desk supplies no pursuit line. Only a care thought without untrusted steering can start
a [pursuit](INTENTIONS.md#the-agents-words-for-it) while own work and unattended work are allowed.
Reflection opens none.

A pursuit's work wake carries the agent's own attribution even though the wake adds no user message. At settlement
the opening thought, closing answer and answers behind the finding and outputs must all be known, answered and unsteered.
The agent records the result once per pursuit on each surviving care, including what was learned before letting a project go.
Only a verified finding or words supplied by the closing operation can say what was learned.
A mutable Desk summary supplies no evidence. When a care thought closes a pursuit, the same calculation
as a work round reads that thought's acts. A finding and named outputs keep their actual source exchange.
A verified cancellation there leaves the care free to begin again. The opening stays in the story. For recall and the care's recent words
the outcome takes the opening's place. The exchange atom points to the closing answer and carries the reason and the result's
location. Use in a later reply counts for the opening thought. No round needs a separate interpretation.

[Use on the user's asks](MEMORY_SYSTEM_MAP.md#where-it-has-served) gives a
thought its `Mattered` mark on Home and feeds attention and [the hour](#the-hour).
[Surprise](SURPRISE.md#the-law) distinguishes empty thoughts from unused work.

## What reaches the model

[Reply controls](personality-ablation.md) apply before selection. The chosen register
requires voice and feelings. Self and relationship cues need voice and associations. With feelings
off the agent ranks without current mood and uses the user's words for associations. With
associations or inner life off the agent skips personal cues, memory activation boosts and
[automatic associations in recall](MEMORY_SYSTEM_MAP.md#what-comes-at-the-opening). Deliberate recall,
standing instructions and promises remain available.

A turn reads one fixed-time `CognitionAtTurn` through `NativeCognitionRuntime`.
`CognitiveSubstrate` prepares a bounded capsule with the chosen register, the feeling frame,
eligible cues and any supported self or relationship line. `OrganismKernel` contributes posture
from the same reading. Dreams affect the frame through disposition and affect.
Read sleep and dreams in `mind.inner_state`, `mind.dream_diary` or Mind.
See [dream delivery](#attention) and the [working set](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel).

In personal chat, Sound reads [history](conversation-context-history.md) with feelings on.
The user carrying a word forward can recall one dated exchange. A recorded visible range
must cover the answer. Across the user’s doors a word, emoji or shape rising above its
usual rate in most nearby replies can surface whole with count and span. It must still
be present and grow to return. Shared words and standing corrections take precedence.

A feeling can bring back an earlier exchange. The feeling picks out a care within the capsule’s
reach. With feelings off, the request picks out the care. Within that care the opening request’s
[lived moment ranking](#recall-of-lived-moments) picks the occasion. The agent skips exchanges in
the replay, the current question, ordinary recall and any movement already named
in the feeling frame. A match needs a current vector, a live story, clean steering and a pointer
to the original message. Without a match the line stays out.

One care and one exchange make an occasion. The strongest matching movement can bring the
strongest matching movement of the opposite sign from that occasion. Each keeps its own atom ID.
The line holds both readings separately when space allows, with one `history:` pointer inside
144 characters. Only a complete delivered line spends the six-turn cadence and the occasion’s
24-hour place in the 16-entry ledger. Older keys by second still load and match no occasion.

The prepared capsule carries a presentation commit. A complete cue in a live injection can spend
its cadence when the provider receives it. A cue cut by the capsule budget stays eligible for the
next reading. When the provider receives a complete feeling frame and the non-silent reply
completes, each reading updates its comparison. Unread dimensions keep their last reading.
After a successful checkpoint write, those comparisons survive relaunch. Inspection reads the
owner projection without spending that presentation.

## Attention

`Attention` commits a happening to [experience](EXPERIENCE.md).
Owed means delivery is due. Waking, routing and model admission are separate.
A message or the user's arrival wakes sleep, as does an owed happening except
a dream. [Hearing](#what-someone-is-counting-on) can settle something even in sleep.

| Input in `NativeCognitionRuntime` | Decision in order |
|---|---|
| Owed dream or night invitation with Inner life off | Release as cancelled. |
| Remaining owed inputs | Require greeting, open admission and an installed stream. |
| Address outside the mind stream | Group by conversation for `returnTo`, even with Inner life off. |
| Remaining mind inputs | Hold while Inner life is off. Offer outstanding work when enabled. |
| Night invitation (`night` through `sense:night`) | Send to `rest`. See [Rhythm](RHYTHM.md#when-a-night-is-due). |
| Other owed inputs | Send to `think` without weighing. `MindStream` gathers outstanding dreams on the route into one dream-only batch ahead of other inputs. |
| Unasked input | Weigh while awake with background thinking enabled and a stream. See [care wakes](#a-thought-about-a-care). |

Opening new work needs the [provider choice](SETTINGS.md#mac--control--providers).
Joining a turn shares its choice. Missing or held routes preserve obligations
and drive while weighing continues. Account, choice and hold changes wake eligible work.

Failed comparisons stay on the record as unheard or unweighed. Opening
and embedder residency retry both. Hearing also resumes with model availability
or the next heard happening, weighing on thought settlement or waking.
Deliberately disabled embeddings allow weighing with that fact recorded.

### Drive and membership

For unasked happenings, `TurnWeigh` runs the selected program's CPU `weigh` with resident care,
novelty and body evidence. The [turn program](skill_manifest_spec.md#weigh) can read the preceding judgment
on the same node, kind, subject and door within the same route, recorded steering, elevation and file access.
The latest earlier member of this admission comes first, then the latest committed weighing by record sequence.
Ignition or a cleared mind ends the sequence. An absent predecessor stays absent in [replay](skill_manifest_spec.md#live-trials).
The seed gives repetition no extra weight. A missing or failed `weigh` leaves the reading outstanding and reports
its cause. Background thinking must be enabled to land a reading. Weight lands on a care, watch or
subject through `CognitiveSubstrate`. Drive decays on the node's time. A worth of zero lands
nothing: the field is left as it was, and the `attention.weigh` row still names the node.
When every landing adds zero and all those drives stay below one, the durable record write alone
commits the batch. Until it succeeds the happenings remain unweighed. Changed or ready nodes
keep their joint checkpoint with the pending rows.

Maturation waits for the original committed weighing. On the original node
land only a positive difference over the earlier worth. Keep the full `weighed`
value, landed `worth` and the ID it `matures` distinct. If both are present
at ignition the later speaks for both as one membership.

The `weigh` reading's `yield` is what came of the agent's own time on the care the happening lands on: `hits` are the user's asks a
reply stood on what that time left there, `tries` those and the ones that passed it over. A care whose leavings have not come up reads
none of either, so nothing is held against it. See [served history](MEMORY_SYSTEM_MAP.md#where-it-has-served) for retention.

A thought counts for a door only when one of its members through that door
landed positive worth in its `attention.weigh` row. The opening checks those rows once. It gives
the care wake the first contributing door in sorted order, and the thought keeps the sorted
`contributingDoors` beside its whole membership and `through` list. An empty list records that
none contributed.
[Surprise](SURPRISE.md#the-law) owns how contributing doors affect silence.

At one unit of drive, `NativeCognitionRuntime` asks `Attention` for complete membership from
committed weigh and return rows after the last accounted ignition. It preserves drive and owes
repair when membership cannot be checked. Drive whose membership the record no longer holds carries a
`fromBeforeRecord` gap, and a thought given it is stamped as steered by an unrecorded source.
The runtime drains the node only after this check and writes `attention.ignite` durably before
handoff. Each claim survives a failed ignition write and follows its thought until the drive is spent
or returned. Clearing the mind ends its claims.

`MindStream` holds the thought's recorded membership before the model can read it.
The thought and [work hour](INTENTIONS.md#the-thing-in-hand) use the same contributions.
A member weighed at zero without a stance crossing stays in the record and counts toward one
summary line. When a speaking member cites one of those earlier observations on the same subject
and under the same authority, its dated preview speaks as earlier evidence instead.
Membership, the structured reading and access limits still include quiet observations.
The hour itself supplies the occasion. Owed happenings, returns and moments need no weight to speak.
A thought on a node with no care, whose subject words may come from a silent member, then opens
with the neutral lead instead of those words.

[Attention settlement](EXPERIENCE.md#attention-settlement) decides which inputs
and drive return, including on Stop. [Pursuit waits](INTENTIONS.md#declared-pursuit-waits)
return to the work's own conversation.

## Between turns

### Run a clock owner now

`NativeCognitionRuntime` exposes named immediate passes for canon, horizon, rhythm, maintenance
and residual repair through `MindClockVerb`. The run calls the actual owner, returning its result
and recording `mind.run_now`. These owners refuse preview before entering their live operation.
The wait follows the owner and caller cancellation. [OneClock](INTENTIONS.md#the-one-clock) owns
durable time declarations. Even when a clock refresh supersedes its deadline, a residual repair
that commits attempts to save continuity and records whether the save succeeded in its beat.

### Residual field repair

The kernel measures pressure and selects up to four charged nodes and four noisy edges in one
pass per collection. It rechecks admission and the live field before applying the verified plan.
Only a change earns a residual receipt. Its `progress` names the captured targets, the ones that moved and all targets still
at a repair threshold or above across the field, including those beyond the pass limit. A target
can move and still need another pass. Elapsed time relaxes charge and eligibility but raises
edge uncertainty. The field acknowledges the generation when no repairable target remains.
The [experience beat](EXPERIENCE.md#residual-repair-beats) carries the same progress for each
scheduled or requested pass that commits.

### The hour

`NativeCognitionRuntime` considers an hour on departure, each [Rhythm](RHYTHM.md)
hour boundary while away and level changes. Require a known current departure,
daytime, a live care held alone, no work already going and room under
[What I start on my own](SETTINGS.md#my-inner-life). Day excludes the eight hours
around the middle of the user's quiet. Before rhythm is known every hour qualifies.
The hour start identifies one opportunity even across repeated departures.

`StudioWanderLane.resolveInstallation` requires Inner life and own work on.
Public safe mode also requires completed onboarding.
Check daily limits at offer and admission. Count hours
taken since local midnight, including open, `hit` and `empty` thoughts once.
Offers cost nothing. Recheck local day, departure and care at admission.
Strip stale hours, preserving underlying work and remaining inputs. No inputs,
no thought. Commit a work round and hour record together. A failed write
returns attention and a committed wake survives interruption.

[Work in hand](INTENTIONS.md#the-thing-in-hand) takes precedence. Follow its
live care or the shipped order. Only a free hour uses the agent's `chooseHour`.
The seed prefers `again` on a care held alone, then the newest unseen touch, outside movement or project result,
then an unseen question or stance. Otherwise it leaves the hour free. An authored turn may choose any eligible care or none.
Show the chosen question first. A trusted `hit` or `empty` thought keeps the IDs it met. Only the matching hour spends the choice.
That try needs new evidence to pick itself again. Age, reordering and the agent’s own commentary add nothing.
Check the choice against the offer and live cares. **My hour** shows [what is open](#a-thought-about-a-care).

In a trusted hour, the agent also sees open choices about the works that belong in the agent's canon.
The private line reads the pending `studio.canon` proposals, even before the first work is chosen.
Each proposal gives the work, the evidence and the ID for `studio.canon_resolve`. The agent alone can
approve, deny or leave it open. Only approval changes membership. The next reading omits decided
proposals. These choices neither wake the agent nor ask the user. A private journal reading in a trusted live turn
shows the same choice on entries for that work, matched by title and creator. A live recall counts
once per work actually returned, even when only part of a selection fits. Previews and unlimited
reads by code do not count. Retrieval alone says nothing about the agent's judgment.

#### When an offer matures

The shipped `weigh` in `Resources/abilities/turn.js` credits twice curiosity
even on the initial offer. With the body off curiosity contributes nothing.
A recent touch can lift curiosity. After 30 minutes away add the fraction
of eight hours since the last `hit` or `empty` hour, capped at one (full
credit without retained evidence). Drive fades on the care.

Only an unclaimed offer matures, after 30 minutes away on the **same departure**.
Either the absence crossed that threshold since the offer or curiosity rose.
Post `hour:<start>:alone` once on the same care. Only the [increment](#drive-and-membership)
lands. The agent can [author the vote](skill_manifest_spec.md#the-agents-own-part).

## Reading and acting on the agent's state

Use `mind.inner_state` for the checked current reading, `record.read {of:"notebook"}` for the turn program’s current attention values
and `record.read {of:"details",kind:"attention.weigh",limit:1}` for the latest retained weighing. The inner-state reading reserves history and the user's day for the verified user.
An authenticated Mac send is the user's turn even in an agent conversation.
A verified peer can read compact current feeling and cares held with that peer alone or held
by the agent alone. An unresolved speaker receives compact current feeling without care details.
The separate `next_night` field reports presence and activity evidence on turns without
untrusted steering.
The reading distinguishes a disabled setting, an absent runtime and a failed cognition restore.
The Today and Personality faces are projections of owner readings. An unasked post
uses the existing speech and delivery owner when a turn or due intention elects to speak.

# Subconscious

How a lived turn becomes meaning, how happenings reach attention, and what the agent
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
verified as the user's, the user spoke and no standing helper is present. Older records
without attribution retain their speaker evidence. Other admitted moments stay owed
for the owner's drain. A mind-stream care wake with a nonblank reply is
a whole moment, as is a turn with a message ID outside the agent's own work with no person
speaking; otherwise settlement-only admission requires completed action evidence (a read counts)
and a live My Queue entry those acts could settle. An act cannot settle an aim. A claim requiring proof
needs identified subjects and a check of each after its last change. Evidence that cannot be read at admission leaves the
moment owed as settlement alone rather than dropping it; act records that cannot be read count as
unreadable evidence when no readable act remains, while readable acts still count. The owner checks both facts
again before the call; with either missing nothing is judged and no reflection outcome is saved.
The judgment's route (provider, model, Think level and service tier) is read once before the call;
the request runs on it, and its answer, failure and recovery wait are credited to it.
Each route holds one answer ID in `moment_route_answers`, saved with the usable interpretation
or promise match. A retained judgment counts once, when saved. Pruning its moment removes the
ID if still current. Missing evidence never releases a provider wait on the same route.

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
clocks of the evicted nodes.

### Recall of lived moments

A care's story is the agent's episodic memory of what it cares about, and recall reads it where it
lives. Once its cares are restored, `NativeCognitionRuntime` hands `LivedMomentContext` the live
cares (not faded, not merged away, each its own merge survivor) whenever a story or its about changes, naming the touched cares in
a `cares` source change. Until the cares are restored nothing is handed and no moment is delivered;
when the mind is disabled, the stories are cleared, their atoms leave the generation and none is
delivered. A mind that closes lets its stories go: none is delivered, and the atoms stay with their
vectors for the mind that opens next, so a restart rebuilds none. Every recalled moment sourced to an
exchange (`exchange:<conversation>/<message>`) or a reflection (`reflection:<id>`) becomes one
memory atom, its id fixed by the care, the moment's source, its time, its felt word and its place
among moments sharing all of those, so a takeaway and an open question from one exchange are both
kept. Its body is the agent's own words: the care's about, what it understood (else its note) and
the felt word; no transcript text. Its time is the moment's, so it reads with a memory's age. Once recalled it is
marked by [the same use and rest](MEMORY_SYSTEM_MAP.md#what-use-teaches) as a memory.

An exchange moment is an atom only when the exchange is shown clean: its heard experience was the agent's
own (a thought, an hour or a round of its work) or spoken by the user (attributed to the owner; one with no attribution counts only when it
came through the chat or iOS door with no other speaker named) and nothing steered it, at least one
finished answer caused by it is recorded and unsteered, and no answer caused by it was steered (peer,
elevated or agent sources). A heard with no answer yet, or only an unfinished one, is left out until
the next care story change, which reads the changed cares and every care with a moment still left out; the story moment an exchange leaves is folded
after its answer is recorded. A moment whose exchange cannot be shown that way is left out.
The [evidence read](EXPERIENCE.md#storage) starts from the message in its own
conversation. Each joined input must carry its own attribution to the user or the
agent, and each message must be unsteered. All answers to the receiving turn
count when checking steering, even unfinished answers. This is
read again on every compile and again for each moment chosen for delivery, where the live story is
read once more after that check; a moment whose exchange turned out steered is withheld and
recompiled away. A moment pruned
from the story or merged away leaves recall with it.

The atoms take the memory lane: vector-scored, with reachability and
[the asks each has served](MEMORY_SYSTEM_MAP.md#where-it-has-served) as any memory, coming at two standard
deviations where a memory needs up to three. Ordinary recall gives a care one place at the opening. A second moment comes only
[under one it is nearly the same as](MEMORY_SYSTEM_MAP.md#recall-into-a-turn), and what comes to mind mid-turn never
brings another of a care the turn already holds. They ride with memory recall and reach only the user: a turn without memory recall (Remember
across conversations off, or an untrusted-steered turn) gets none, and neither does a turn whose
audience is not the user by the same person-continuity check that admits the agent's life to a room (a Telegram group
member who is not the owner, any agent caller, trusted peers included, a helper's working turn or a
helper's conversation). They are private to the
user's own surfaces. Vectors are the derived-context embedding of the words, kept with the atom in
the Context Flow generation; one is reused only while the moment's words and the embedding epoch are
unchanged, and a moment without a current one is not vector-scored yet. A saved vector that
comes back damaged is said (the log, the `saved_vectors` beat, and a degraded source when the
published generation held it) and made again from the moment's words in the same pass. The
action index follows the same rule, and so does the memory store: as it opens, each damaged
vector is set aside, said and owed, so the store opens and the vector is made again from the
memory's words. Up to 64 new vectors are calculated per publication, only while the embedder is
resident. Each prediction covers at most eight moments
so a turn's own request can run between predictions. One resident model serves the whole batch.
The publisher receives its ordered result only when complete. Every text has a vector: the
embedder returns one usable vector for each text it is given, in order, or throws the model's own
failure, which Doctor's memory model check finds. So no moment, memory or action is ever marked as
one that cannot embed. A failed batch leaves its cares' previous atoms standing with the failure on
their source.
On a partial publication, only the changed sources can show progress. The generation's
index of all lived sources says whether any other moment still needs a vector. A
published generation in which some atom gained a vector, or a new epoch's or new words' vector, and
that still owes some asks for the next batch; the embedder becoming resident and a new
embedding epoch activating each wake the owed ones. `mind.why` names an exchange moment's source as
`exchange:<conversation>/<message>`. At opening and mid-turn, several readings of that same verified pair
share a `chat.message` heading with the [short message id](ONE_DOOR.md). The full pair determines
which readings belong together. The reader checks scope and refuses an ambiguous prefix.
A single exchange moment mid-turn carries the conversation and full message id.

## Cares

`CognitiveSubstrate` holds `CognitiveCare` values. A care holds its meaning, provenance, story,
charge, stance and any open question. A judgment names a shown care or starts a new one with
its own title, note and stable replay identity. Likeness nominates relatives for the night. A steered appraisal
can have narrower effects; the runtime checks the attested source before applying its judgment.
[Becoming](BECOMING.md) owns care birth, stance, depth, merges and the self and relationship
reading.

A `care.vector_lookup` detail marks a batch that rebuilt care vectors. It records the embedding epoch,
the counts rebuilt and reused, whether the heard words supplied a vector and which old epochs changed.
A lookup that reused all the care vectors leaves no such detail.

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
sessions ending (`Presences+Endings.swift`). A signal has none: the phone, presence, the Mac's own state, an app installed or a tab taken
back is weighed as a fact and [waited on](INTENTIONS.md#a-wait-is-a-row-that-can-arrive) as a row, never held against anything here.

`NativeCognitionRuntime+Hearing` holds it. `CognitiveSubstrate.hear` compares the whole content, never the line it is shown as,
passage by passage, and picks at most five: first those whose move is the sender's, near or not, then those nearer than the best of
chance among everything compared. None picked, nothing is asked. Otherwise one question goes to the agent's own model (`prompts/counted.md`) with the
content and those few: which does it end, which does it break, in which words. The words must stand in the content, or there is no
match. In a group of letters the quote must stand in the numbered source named in the answer, even when
two letters say the same thing. An older batch without boundaries has no known speaker for a quote.
`attention.heard` keeps the questions, matches, words and source indices. When a Mail summary fills in,
only the enriched letters are heard again against things still untouched as of the original arrival.

Each owner follows. A plan is ended with those words and what brought them, or marked broken, and then a `body` happening opens a thought
with the thing, the words and what they break: the agent tells the user once, in its own voice, and nothing rings by itself. A
Desk step is released. A question or a stance of the agent's is settled on its care, below. The words stay their sender's: they start no act,
and the user can take an ending back.

What the user sends themself, by mail or in Messages, is not heard.

### A thought about a care

Cares can receive attention when a happening touches their meaning or crosses their named
evidence. What comes in with words is heard with the same comparison, nearness to a care being the agent's own wondering and no gate on what
the user counts on. The weigh row keeps the passage that was heard, or the words the question found, and a
thought shows it when the short line left it out. A happening that crosses what would change a stance lands
on that care, one that answers an open question is weighed the same way, and `yield` is read for the care it lands on: what the agent's own time left there, stood on or passed over [when it came up with the user](#attention). The program reads the care evidence alongside its charge and the body's posture.
A line of the Mac's own body (its network, its sleep and wake, the user coming and going, an app
installed, a Chrome tab taken back) says the same words every time, so it is weighed as news and
waited on by Desk steps, never compared with a care.
The care records a judged movement immediately. When its recorded pressure rises from below
`careReleasePressure` to that level or higher, `NativeCognitionRuntime` posts a `self` happening
unless the movement came from an exchange of the mind stream (`exchange:mind/`) or of a piece of work, or from a
happening whose own weighing already landed on that care. A silent care thought with no act supplies no new
care judgment under [lived moment admission](#lived-moments); it can still move its care itself,
without words, with `mind.care`.

An open question listens. Curiosity is the agent's own open questions being touched: a care of
its own (held with no one but the user) hears what the agent lives for every question open on it. A care can hold
several. The care for the user is the one root that holds questions: a new agent is born wondering what the user
wants it to be for them and how to sound with them, what fills their week, who matters to them, what waits on them and what they keep doing by hand
(`CognitiveSubstrate.bornWondering`). An agent whose care for the user holds no question and never closed one is told so in an hour of its own, and
asks its own there, in its own words; its care is never rewritten. Each has its own id and when it was asked, and a new one joins the others: each stands until it is
answered, let go or folded in words into another. Only the same words are the same question. A judgment that says a
question closed means the one it was shown; with several shown it gives that one's number, or nothing closes.
A care that went quiet still hears: fading lowers its pressure and leaves its questions listening, and a
touch makes it live again with only the touch's own pressure. A care the agent let go of, or one merged
into another, does not hear. When a turn's cares
part settles, the user's own words on it, whole (not a peer's, not a relayed turn, not one whose
recorded steering is missing or names an agent the user has not trusted), are compared by embedding with each open
question's own words, each embedded as its own vector and cached by the care.
When a thought no untrusted voice steers settles, successful direct reads and individual batch
reads contribute the source words their reader identifies. These include
attributed conversation text, contact replies, file passages, web content,
calendar entries and reminders. Search terms, IDs, routes and receipt notes
stay out. A preview, write, script return, mind page, assistant or tool row
and the agent's own stream cannot supply those words. The fitted request decides
which passages reached the agent. A bare handle supplies none. An opening,
the head or tail shown with a page and later `result.page` calls contribute only
the source passages shown. The agent's own care words are removed before comparison.
Each read keeps its own boundary and a long read is heard passage by passage.
Live settlement and recovery from a saved reply use the same
[delivery record](EXPERIENCE.md). Nothing is embedded while no open question listens. A question
whose best passage stands out by the chance bar, counted over every passage compared, against every live care and question (as a stance's
would-change-mind words do when a care is touched by text) records one `touched` moment by `world`,
moved 0.1 at the bar up to 0.2, with a clip of the passage that matched, from its closest sentence, as its note (a moment's note length)
and the turn or thought as its source, once per question and source. The mind epoch the turn or
thought began under is checked before and after the embedding; one that was forgotten touches
nothing. The touch is saved before the resident care takes it, so a failed save moves nothing. With
no embedder at all (`embeddingEpoch` gives none: none set up yet, or embeddings off) a turn's touch settles
as no comparison possible and nothing is owed; a passing unavailability (an epoch, but the resident
embedder returns nothing, or the embed call throws) leaves the turn's cares part owed until it can
compare. A settled thought warms the embedder first. A passing failure leaves the
thought's `read` claim owed until the next opening or the embedder's return.
`MindStream+ReadQuestions.swift` checks the saved passages again without reopening the source.
Only a complete comparison earns `read:compared`. Missing evidence, including an
older claim with no passage record, ends as `read:unavailable`. Verified passages
can still touch a question when another passage is missing. A thought whose
steering is no longer trusted stays uncompared. A question the same thought attends, or one that turn or
thought already moved itself, is not touched by it. The touch records its pressure transition like
any movement, so only a touch that carries the question across `careReleasePressure` posts the
`self` happening above; below it nothing reaches attention. A thought that opens on the care shows
what touched it since the agent last moved it.

What happens in the world is an answer waiting for its question. A happening's words are [held against](#what-someone-is-counting-on)
every open question on a care held with no one but the user; the nearest one they were found to answer is the reading's `touch.answers`
(the question, how far it stands out and the bar it was picked by). When the turn
program's `weigh` says it was that match that pulled (`answers: true`), the thought it opens names the question: "This
touches what you wanted to know". Until then no search leaves this Mac. A question can carry `outside`, the words the
agent wrote for searching beyond this Mac, naming nobody and quoting nothing of the user's; a thought on a care with an
open question is told to ask outside only in such words.

`mind.care` moves a care in the agent's own turn. `care` (also `subject`) names it by title. The title “the user” names the user's root.
Omit the title for the attended care or, without one, the most pressing grown care. An unmatched title starts a care for a question
or stance. `question` asks one more, `folds: true` gathers the others into it and `outside` gives it words for asking beyond this Mac.
`answered` records what the agent understood. `rest: true` puts a question down with or without an answer.
`which` selects the question to close by number or words. Without it, repeating an open question in `question` beside an answer or rest
selects that question without asking it again. Otherwise a single open question is implicit. A different `question` asks the next in
the same save. An ambiguous or invalid choice returns the open questions in order. Folding and outside words need a question to keep.
`stance` with `because` changes where the agent stands. `let_go: true` alone lets a non-root care go, keeping its story and the questions
closed. Only a later turn can bring it back.

The agent's own movement is trusted and app-authored, +0.2 (−0.2 for rest, zero for release), sourced to the conversation and the
message or, for work without a message, the run. The care changes only once saved. Its receipt says `effects: occurred` even when a
later update to self-knowledge fails, naming that failure separately. It gives the title and open questions once and reports shortened
answers, stances, reasons and question text. The same call on the same message returns current state with `changed: false` and
`effects: none`. The care-wake fold of the same thought leaves that care alone.
The turn records words from a trusted agent as reading without blocking the movement.
A turn that holds the words of an agent the user has not trusted is refused before anything moves. The care-wake fold refuses
a thought whose recorded steering names one or is missing.

On a posted care movement, `self` identifies what moved. It does not identify the thought that
caused it. The bundled `weigh` takes the absolute movement divided by 0.35, multiplies by 1.5
when a question is open, and applies the learned yield for that care. A movement
without an open question can reach a thought on its own.

The thought hears the care in its own words (what it is about, the stance and what is still open)
and, when own work is on and no pursuit from this care is open, that it may take the care up as a pursuit of its own with `queue.add {text, pursuit, aim}`, naming
what its last one from this care came to, its first step on its own turn ([the agent's words for it](INTENTIONS.md#the-agents-words-for-it)). Only that
thought, holding no words of an agent the user has not trusted and while the user's Autonomy allows unattended work, can open it.
When a pursuit from this care is already open the thought names it instead: what it is, any last finished
step and what it waits on. When the level holds a pursuit, the thought gives the reason once.
It offers none after the user has refused a pursuit from this care, and says nothing of pursuits when the Desk cannot be read.
Whether a care becomes an ambition, and what that ambition is, is the agent's call alone; reflection
opens no pursuit.

A pursuit's work wake carries the agent's own attribution even though the wake adds no user message. At settlement
the opening thought, closing answer and answers behind the finding and outputs must all be known, answered and unsteered.
The agent records the result once per pursuit on each surviving care, including what was learned before letting a project go.
Only a verified finding or words supplied by the closing operation can say what was learned.
A mutable Desk summary supplies no evidence. When a care thought closes a pursuit, the same calculation
as a work round reads that thought's acts. A finding and named outputs keep their actual source exchange.
A verified cancellation there leaves the care free to begin again. The opening stays in the story. For recall and the care's recent words
the outcome takes the opening's place. The exchange atom points to the closing answer and carries the reason and the result's
location. Use in a later reply counts for the opening thought. No round needs a separate interpretation.

Moving a care is memory, never proof that a thought was worth it. What proves it is use. A thought, an hour or a round of an own
thing leaves its lived moments on the care. When that subject comes up with the user and one of those moments is there, a reply that
stands on it is a hit and one that passes it over is a miss, read from [where it has served](MEMORY_SYSTEM_MAP.md#where-it-has-served) on the
user's own asks. Until it comes up it is neither. Attention's yield and the draw of [the hour](#the-hour) read those marks
(`NativeCognitionRuntime.use(of:)`), and Home says `Mattered` on a thought whose own moment a reply stood on. A thought's
[no-op reading](SURPRISE.md#the-law) counts it as nothing done only when it left no moment on its care either.

## What reaches the model

[What shapes my replies](SETTINGS.md#my-inner-life) applies before selection. Both prompt paths
leave out SOUL, VOICE, GROWTH and overnight growth pins when voice is off. The chosen register
also needs feelings, and self and relationship cues need voice and associations. With feelings
off the agent ranks without current mood and uses the user's words for associations. With
associations or inner life off the agent skips personal cues, memory activation boosts and
[automatic associations in recall](MEMORY_SYSTEM_MAP.md#what-comes-at-the-opening). Deliberate recall,
standing instructions and promises remain available.

A turn reads one fixed-time `CognitionAtTurn` through `NativeCognitionRuntime`.
`CognitiveSubstrate` prepares a bounded capsule with the chosen register, the feeling frame,
eligible cues and any supported self or relationship line. `OrganismKernel` contributes posture
from the same reading. The feeling frame says what the agent feels now; it carries no standing
dream sentence. A dream's feeling reaches it through the disposition and affect the dream moved,
and the agent's sleep and dreams stay readable where it reaches for them (`mind.inner_state`,
`mind.dream_diary`, the Mind page) and in each dream's own thought. The result enters the
[working set](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel).

A feeling can bring back an earlier exchange. The feeling picks out a care within the capsule’s
reach. With feelings off, the request picks out the care. Within that care the opening request’s
[lived moment ranking](#recall-of-lived-moments) picks the occasion. The agent skips exchanges in
the replay, the current question, earlier passages, ordinary recall and any movement already named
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

`Attention` posts a happening to the [experience record](EXPERIENCE.md). `NativeCognitionRuntime`
routes owed happenings to `MindStream`, to the conversation owed a reply, or to the night owner. A
world happening can end what [someone is counting on](#what-someone-is-counting-on) even while asleep.
The record is the queue for a comparison that could not happen: a weighing whose touch could not be read
stays unweighed, and one that could not be held against what is open stays unheard (`attention.heard` marks the
ones that were). Opening and the embedder's return take both up; what is unheard is also taken up when there is something to
think with again and by the next happening that is heard, and what is unweighed when a thought settles and on waking. With
embeddings switched off on purpose the weighing goes on and its reading says so.
A user arrival or owed happening can wake attention. Other unasked happenings wait while asleep.
With **Inner life** off the agent opens no thoughts of its own. A return addressed to a conversation
still goes there. When the master comes back on, attention offers what the mind still owes.

After the hello of a birth, attention checks the [choice for the work](SETTINGS.md#mac--control--providers)
before opening a thought, a return or a night. Work joining an open turn shares that turn's choice.
While a route is missing or held, weighing goes on, owed happenings stay owed and drive stays on
its node. A change to the account, choice or hold wakes attention for the routes that can go on.

For unasked happenings, `TurnWeigh` runs the selected program's CPU `weigh` with resident care,
novelty and body evidence. The [turn program](skill_manifest_spec.md#weigh) can read the preceding judgment
on the same node, kind, subject and door within the same route, recorded steering, elevation and file access.
The latest earlier member of this admission comes first, then the latest committed weighing by record sequence.
An ignition or a cleared mind ends the sequence. With no predecessor the field is absent.
The seed gives repetition no extra weight. A missing or failed `weigh` leaves the reading outstanding and reports
its cause. Background thinking must be enabled to land a reading. Weight lands on a care, watch or
subject through `CognitiveSubstrate`. Drive decays on the node's time. A worth of zero lands
nothing: the field is left as it was, and the `attention.weigh` row still names the node.
When every landing adds zero and all those drives stay below one, the durable record write alone
commits the batch. Until it succeeds the happenings remain unweighed. Changed or ready nodes
keep their joint checkpoint with the pending rows.
A happening can name the earlier happening it `matures`. It is weighed like any other and lands
on the earlier one's node, but only what it adds: its worth less the worth the earlier one's
committed `attention.weigh` row recorded, never below zero. Its row keeps that landed `worth`
beside the whole `weighed` worth and the happening it `matures`, so the two are one opportunity:
together they never land more than the later reading's whole worth, and a thought that ignites on
the node while both are there carries them as one membership, the later one speaking for both.
A maturation waits while the happening it matures is still unweighed.

The `weigh` reading's `yield` is what came of the agent's own time on the care the happening lands on: `hits` are the user's asks a
reply stood on what that time left there, `tries` those and the ones that passed it over. A care whose leavings have not come up reads
none of either, so nothing is held against it. There is no fading by the clock: a memory keeps its newest eight of each.

A thought counts for a door only when one of its members through that door
landed positive worth in its `attention.weigh` row. The opening checks those rows once. It gives
the care wake the first contributing door in sorted order, and the thought keeps the sorted
`contributingDoors` beside its whole membership and `through` list. An empty list records that
none contributed.
The thought's [no-op reading](SURPRISE.md#the-law) counts only earlier evidence
whose contributing doors include every door contributing now, so a door new to the node is never
silenced by the node's history.

At one unit of drive, `NativeCognitionRuntime` asks `Attention` for complete membership from
committed weigh and return rows after the last accounted ignition. It preserves drive and owes
repair when membership cannot be checked. Drive whose membership the record no longer holds carries a
`fromBeforeRecord` gap, and a thought given it is stamped as steered by an unrecorded source.
The runtime drains the node only after this check and writes `attention.ignite` durably before
handoff. A held claim survives a failed ignition write.

`MindStream` holds the thought's recorded membership before the model can read it.
The thought and [work hour](INTENTIONS.md#the-thing-in-hand) use the same contributions.
A member weighed at zero without a stance crossing stays in the record and counts toward one
summary line. When a speaking member cites one of those earlier observations on the same subject
and under the same authority, its dated preview speaks as earlier evidence instead.
Membership, the structured reading and access limits still include quiet observations.
The hour itself supplies the occasion. Owed happenings, returns and moments need no weight to speak.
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
use exact causal offers, returned to the work's own conversation.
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
the user stays away, on the same refresh that senses the night. A level change also brings the hour
up for consideration. [What I start on my own](SETTINGS.md#my-inner-life) sets the limit in every
Trust mode. Off offers no hour. At Once or A few, `StudioWanderLane` counts hours taken since local
midnight in the user's calendar, checking at offer and again when a thought takes the hour.
A thought that ended `hit` or `empty` counts, as does an open thought, once. A round given to
the work in hand and its hour record are written together. If the write fails, attention goes back
to its owner. A committed wake stays on the record even if handoff is interrupted. Before admission,
the original departure must still stand and the offer must belong to the current local day. A stale wake
expires while the underlying step or result stays owed. An offer alone spends nothing.
The runtime requires a current known departure and an hour of the agent's own day, then publishes at
most one opportunity per hour of the day: the hour's start
identifies it, however often the user leaves and returns inside it. The agent's day is all but the
eight hours around the middle of the user's quiet, read from the same clock its
[body](ORGANISM.md) keeps, so an agent whose user is gone for days still has a day; before any rhythm
is known, every hour is day.

An hour begins an own thing or goes back to the one in hand. A piece going on its own rounds needs no hour.
A resting piece uses its live care, or the shipped order if it has none. Only a free hour is the agent's to assign. The turn's
[chooseHour](skill_manifest_spec.md#weigh) picks one of the live cares held with no one but the user.
The shipped choice ranks them by what the care has meant (one for being held at all, plus
the size of every movement it has had, whichever way it went), times 1.5 while it holds an open question, times the part of what its own time left there that was stood on when it came up with the user
(`(hits + 1) / (tries + 2)`, a half until it has, so what paid off draws more than what was never tried), times the hours
since the agent last took it up, by its own movement there or by a thought that opened on it (one still
running counts, and so does one that came to nothing). So every care gets time in proportion to what it
means and what came of it, the deepest most often and none never. A care something touched since it was last taken up comes
before one nothing did, even if the touch has faded to zero. The greater UUID breaks ties.
The body checks the choice against the offer and the live cares. The opportunity names that care and lands on
its node, with everything else that touches the care, and records the departure it was offered on. When
the same edges find that departure still standing later in the hour with new evidence the `weigh` reads
(the time away now past half an hour, or curiosity risen), the runtime posts one maturing happening for
the hour, keyed `hour:<start>:alone`, on the same care, so what the body learned after the hour was
offered lands as only what it adds.

When the agent is [in the middle of a piece of work](INTENTIONS.md#the-thing-in-hand) of the agent's own that can go,
the hour goes on with that piece. A released habit or fixed speech uses the original occurrence.
A matching message or rhythm can wait for that hour. A [fresh look](INTENTIONS.md#a-fresh-look) on a pursuit takes an hour
at either daily level and opens by itself at Whenever. Otherwise the thought it opens is that care's own thought: the care, the agent's stance, what is still open, what
touched it and the last three moments lived with it, with its open pursuit or the offer of one, and `mind.care`. Its
first and last words differ. They say that the user is away and the hour is for that care, and send the
agent to it, never asking whether it wants the hour: when it may take the care up, to look only as far as it takes to choose the one thing
worth having at the end and begin it as a pursuit, whose rounds go on in their own conversation; with nothing open in the care, to begin
with what it most wants to know or make. It runs on the **My hour** model slot. Like any care thought
its words are a lived moment judged into the care, and it can open a pursuit. When the thought is
admitted, the absence is read again: if the user is back, another departure stands or the care is no
longer live, the hour is over and leaves the thought, and a thought left with nothing in it does not
open.

In a trusted hour, the agent also sees open choices about the works that belong in the agent's canon.
The private line reads the pending `studio.canon` proposals, even before the first work is chosen.
Each proposal gives the work, the evidence and the ID for `studio.canon_resolve`. The agent alone can
approve, deny or leave it open. Only approval changes membership. The next reading omits decided
proposals. These choices neither wake the agent nor ask the user. A private journal reading in a trusted live turn
shows the same choice on entries for that work, matched by title and creator. A live recall counts
once per work actually returned, even when only part of a selection fits. Previews and unlimited
reads by code do not count. Retrieval alone says nothing about the agent's judgment.

Rest (with the minutes away) and curiosity go to the same `weigh` path. Curiosity counts the unfamiliar
words last said to the agent, a newly grown care's first movement and every `touched` moment on an open
question, each fading by half every two hours, so an agent alone with a question that keeps being touched
stays curious. The hour's curiosity also rises by `0.15 * touch`, capped at 1, where `touch` is the
strongest touch on its care since it was last taken up: `min(1, |moved| / 0.2)`, fading to nothing
across the 24-hour mood window. The offer's facts carry `touch`; with the body off, curiosity is null and
nothing lifts it.

Rhythm owns the evidence about the user's day. The bundled program weighs night separately from
the hour. Time of its own is a need, as the night is: it grows from the last hour the agent took and
is met by taking one. Alone for half an hour, an hour is worth the part of eight hours gone by since
then (`felt.rest.hoursSinceHour`: the latest hour's thought that ended `hit` or `empty`, or null with
none in the seven days the record keeps, which counts as the whole), and twice the agent's curiosity
on top. What the offers leave on a care fades as that care does, so the hours of one absence add up. A
curious agent takes its hour after an hour or two alone, one nothing has stirred takes one about every
four hours of its day, and one that has had no time of its own all day takes it half an hour after the
user leaves, subject to the level the user chose. An
hour never needs the user to be usually active in it: an agent left alone for days would stop thinking. A
`weigh` of the agent's own stays as it wrote it; the app's follows the bundle at launch
([the agent's own part](skill_manifest_spec.md#the-agents-own-part)).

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

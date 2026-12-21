# Experience

This explains where the agent records what happened, how it reads that record in a turn, and how
delivery and repair are settled.

## One record

`ExperienceStore` owns `experiences/experiences.sqlite` for each data root. `Experience`
identifies a heard input, answer, act, decision, run, message, happening or thought. It records
its cause, the evidence attached by its owner, whom it addresses, any obligations and their
phases, and one outcome. The store checks identity reuse and permitted transitions. Producers
record through that owner and leave the producing result intact. A queued write storage refuses
is owed (see [Storage](#storage)); only a refusal by the record's own law is final. While the owed
file is unreadable, no write passes it: each waits durably behind it, named as the store's gap.

`Attention` commits a typed `Happening` once before handing it to `NativeCognitionRuntime`.
`returned`, `moment` and `body` are owed, unless the producer marks the happening `settled`: a record of
something the app already finished (a contact's delivery receipt with no conversation to return to, a
followed part updated with the app). A settled happening is saved and still releases a declared wait,
except a contact's delivery receipt or not-sent notice, which never answers one ([declared pursuit waits](INTENTIONS.md#declared-pursuit-waits)).
It and `world` and `self` are eligible for the attention weighing described in
[Subconscious](SUBCONSCIOUS.md#attention). The producer owns the facts and
route on a happening. The attention consumer owns its examination and thought.
The experience decodes a saved thought outcome as `hit`, `empty`, `withheld`, or `failed`.
An absent outcome stays absent. An unfamiliar word makes the experience row unreadable.

### Who spoke

`MessageAttribution` belongs to one message. It records the author, the relay that
brought the words and the evidence for that identification. Only verified direct
evidence identifies the user as the incoming speaker. A contact quoting the user
remains the speaker of the report. A name, title, role, prefix or grant cannot
establish authorship. A known relay can carry words whose author is unknown.
The optional `relay.reportedCodexThread` records a [Codex caller's report](agent-communication.md)
on that message. Speaker evidence applies only to the speaker. The reported thread
remains unverified and has no effect on routing or authority.

The heard experience keeps the incoming message’s optional `attribution` alongside
its face. After the conversation scope check, `record.read` shows the same
`speaker`, `relay` and `evidence` as [`chat.message`](ONE_DOOR.md), with contact
names beside their IDs when available. Older records without the field omit it.

The heard face and the moment for immediate or deferred memory judgment share
the same evidence. An absent historical field establishes no author. A saved
moment without the field keeps its original digest speaker and origin. For new
messages, attribution changes only the digest’s speaker presentation in memory
judgment. Recall, write eligibility, steering, disclosure and permission checks
keep their existing inputs.

### Attention settlement

`ExperienceStore` saves the ordered membership of a thought, an attended night, or a
conversational return before work. A delivery receipt without a return conversation is settled at
posting. A receipt routed back to an ordinary conversation stays owed until another return
can carry it or it ages out of the 20 newest eligible receipts. Older receipts are accepted
against the conversation without a turn.

For a receipt-only batch in `mind`, `MindStream` reads the live Desk once. An open item's
experience dependency on the exchange or its delivery, or the complete exchange identifier
in a saved wait, brings that receipt to the agent for judgment. The other receipts settle
against the recorded contact delivery without a thought and remain readable. An unavailable
Desk read leaves the receipts in the thought. Mixed batches, replies, failures and declared
causes keep their own admission rules. Delivery proves neither a reply nor completion of the work.

A batch with no members is valid. Non-owed happenings
carry no acceptance to write. Missing or unreadable membership leaves settlement owed.
`MindStream` supplies the checked reader claim and settlement evidence through `Attention`.
The return's completion ledger still owns its reply delivery.

The store commits the batch terminal, any thought outcome, and acceptance of its owed inputs in
one checked write. A failed write returns to `MindStream` and leaves the membership held.
A completed batch accepts its members once. Stop leaves unspent inputs owed.
A causal offer is spent with the checked admission claim for a
[declared wait](INTENTIONS.md#declared-pursuit-waits) or a
[last step ending](INTENTIONS.md#when-the-last-pursuit-step-ends).
[Turn recovery](TURN_RESILIENCE.md#process-continuation) returns saved evidence to `MindStream`.
An attended night keeps a verdict for the same batch before committing acceptance.
`MindStream` can retry that settlement from the verdict when attention reopens or Night is offered again.
A claimed night without a verdict stays held and owes repair.

## Reading the agent's own record

`AppToolExecutor` implements `record.read` using the store's checked recording readers. It accepts
`of: experiences` with exact `id`, literal `id_prefix`, `kind`, `open_only` and inclusive ISO `since`, or `of: details`
with `subject`, `subject_prefix`, `kind`, `source`, `action` and inclusive ISO `since`.
For example, `record.read {of:"details", action:"shell.run"}` selects trace dispatches
by exact `payload.receipt.action` before counting or paging. It includes both begin and end
rows with that action. It implies `source:"trace"` and `kind:"tool.dispatch"` and rejects
conflicting filters. Unreadable dispatch JSON leaves action coverage unchecked. Work
reviews keep their whole trace kind and reject `action`.

Results are newest first (experiences by birth time and insertion, details by seq) with a positive `limit` (default
20, at most 200 a page), `matched_total`, `returned`, `selected` and `has_more`. A page stops
before the row that would take its stored bytes past 256 KiB, sizes read before any row is, and
always holds one row. A detail larger than one answer keeps (the result retention limit less
64 KiB) comes as `row_clipped` text with `clipped: true` and its full `row_bytes`; in a scoped
read, or for a consent receipt, it is a gap instead. A detail whose stored JSON is unreadable is
its own gap in its place on the page. When more match, `next` is the same read with `before` (the
last shown row's seq or place) and `skip` (the rows after it this page selected without showing),
so a scoped page never names an anonymous row. `matched_total` counts the matches from the page's
position on, so every match is selected on exactly one page as the agent reads on, and only a row
the horizon pruned in between is missing from a later page.
Experiences report `unreadable` and details report `gaps`. An untrusted-steered read exposes only
matching conversation rows. It skips readable rows that fail the conversation check and reports
unreadable rows with an anonymous diagnostic. If any stored detail JSON cannot be checked for
conversation membership, every scoped detail read reports the same coverage warning regardless
of its filters, even when no rows match.
With no serving conversation the read returns an empty scoped result. Missing storage returns
`record_unreadable` and preserves absence. Consent details use the Security log's receipt validator. An unreadable consent
detail produces a gap while readable details still load.

### Work reviews

For one open Desk assignment, `record.read {of:"details", review_for:"desk.42", kind:"memory.promise"}`
reads that trace kind across conversations, oldest commit first. Untrusted steering cannot use this
view. Only a page limit, optional `source:"trace"` and the returned `review_page` continuation
combine with it. A late result about an earlier turn belongs to the next read by its committed sequence.
The read covers retained commitments only. An empty page says nothing about results still in progress.

Follow `next` in the same turn. After examining the evidence, the agent can give `desk.note`
the returned handle, its own words in `text` and the chosen page's `review_id` as `reviewed`.
This records only through the end of that page. Later rows remain available even if the agent
stops early. Reading alone leaves the position unchanged. An oversized row comes clipped, as on any detail page; an
unreadable one is a gap naming its sequence, and acknowledging the page moves past both. A changed or closed item invalidates an outstanding review.

The last acknowledgment for the kind travels on the existing note. Changing the next clock
wake keeps the saved review. A different dependency, assignment, steering, installed source
or expired boundary starts a visibly new review of retained evidence.
An expired boundary during paging stops continuation. With no retained note, coverage starts at
the first retained match. No review settles the assignment, a promise, or a delivery.

An install or restart receipt stays open while its launch obligation is owed.
The replacement process accepts that obligation on the original act and links
the recorded build happening. An exact `record.read` projects the launch verdict
and the PID and build identity from that evidence.

An exact `id` read of an experience adds `history`, collected during the read's
own checked replay of its stored rows: for each obligation, its phases in order from birth, each
with its `at` and `attempt`, and `outcome_at`, when its outcome was written.
A letting-go names no attempt. The history comes only for an experience the
read's conversation scope already shows, and it carries no evidence refs.
The page's byte budget already counts the event rows it is read from.

The next reading continues from what reached the model. Finishing an answer no longer
counts as having read everything up to that instant. An event arriving during the final
model call remains eligible at the next opening. The answer's `lifeReading` records how
far each reading reached. The saved assistant row carries the same value so recovery can
finish recording the answer. Provider output or an accepted silent round commits a complete
reading, including an empty one. An incomplete reading keeps its known lower bound. If
the bound is unknown or the reading never reached the model, its field is absent and the
next opening looks back to the previous qualifying answer.

`AgentScreen` uses one checked reading and renderer for Elsewhere and the turn's recent-life
words. `ExperienceStore.conversationLife` reads from the requested step or the latest nonempty
answer with an Elsewhere boundary indexed to that conversation (on a turn that reads the user's
[lineage](conversation-context-history.md#the-users-conversations-are-one-lineage), to any of the
user's conversations in it) or with a null address; a reading of the mind stream also takes the
latest answer that ended a thought of the agent's in silence, whichever is newer by the answer's time.
Such an answer counts only when its thought completed (`hit` or `empty`, never `failed` or
`withheld`) and settled by the reading's end, the thought and the answer each record an empty list of
who steered them, and the answer recorded the boundary: what
the agent read counts whether or not it then spoke, while a steered reading, which may have shown only
shapes, never retires the fuller one owed to a trusted turn, and an omitted reading establishes nothing.
It uses `lifeReading.elsewhereThrough`. Older answers without `lifeReading` supply their
recording time. Only when neither a step nor a qualifying answer supplies the boundary
does it use the last hour. It joins causal heard rows and
thought answers, and can include the latest completed unsteered thought. The
selection excludes `world` and `self`. When Elsewhere includes acts, the same
snapshot selects them within the reading window. Only ordinary acts with no recorded
effect, no later events, one evidence reference, string causes and steering IDs,
and empty addresses, claims and obligations skip reconstruction. The shared fold
reads other shapes so unreadable records count against coverage. A recorded effect counts even
when the act failed. The reader follows any missing causes by ID.
The renderer withholds words from steered or unstamped rows
and uses shapes on untrusted-steered turns. It uses the recorded speaker and relay
only when quoting the heard words, including when it pairs them with an answer.
A withheld quote reveals no attribution detail. Where a line would say “in another conversation,” it
can say “in conversation 7AA7B549” when it discloses words from clean rows on a non-peer turn; a line
that names its door (“on Mac chat”) adds the same “in conversation 7AA7B549”.
Remember across conversations gates this reading. The agent's own thought holds person continuity
too (a turn of its own in the mind stream that no one untrusted steered): it replays no lineage, so
the reading is how a thought knows what was said with the user since it last looked, in clipped
lines, and what the agent did in every conversation. On a turn that reads the user's lineage, what the request
[carries of it](conversation-context-history.md#the-users-conversations-are-one-lineage) is in front
of the model, so the reading does not retell that; what the fit released it reads like any other life. Another conversation gives one run at a time: an exchange (the user's question and every row carrying the same run id, through that run's answer) or what the agent said there unasked (a run with no question, through its last words to the user). A run is taken only on positive evidence: at most one question, spoken by the user at the user's own door and steered by no one untrusted, and the agent's words in the same run steered by no one untrusted; nothing else of that conversation enters, and the same run is taken once, the turn's own conversation first. The agent's mind stream gives its thoughts the same way, one run at a time: a thought the agent opened itself, whose settled record names no one who steered it, that ended in words of the agent's that replay, from what woke it through those words; a thought that ended without words, or whose record of who steered it is missing, gives nothing. A `heard` or
`answer` whose run the request carries, an act caused by such a turn, and a thought the request
carries (unless it still owes something) give no line, and such a thought is not repeated as the last
thought. What remains is what the request does not carry: thoughts the lineage did not take or the fit
released, sends to contacts, contact replies, owed happenings, and exchanges the lineage did not take
or the fit released.

`TurnEngine` reads Elsewhere at context opening and reads subsequent changes between
model rounds. Each reading makes one fresh audience decision. A restricted peer
gets only the peer view. The opening uses that same decision to withhold the
agent's last thought from that peer. An incomplete read between rounds keeps the
cursor in place. Both readings clip quoted words
to 280 characters and keep the newest whole lines within 4,000 characters, including any
shortening notice. When words or lines are cut, the notice
points to `app {page:"home", item:"elsewhere"}` and gives the `chat.search` call for a single
conversation using its short ID. It counts any omitted lines. The Elsewhere room keeps the wider
limits of 2,000 characters per quote and 12,000 characters total.

Only the opening reads changed acts, decisions and runs. Between-round Elsewhere reads
cannot advance that window. For recent acts, `ExperienceStore.lastSpoken` selects the
latest delivered nonempty answer in this conversation that supplies a boundary. All its
delivery obligations must have recorded acceptance. The latest acceptance orders deliveries.
Returning a completed caller result establishes acceptance at birth even if the caller never
collects it. In the mind stream a thought that ended in silence competes by its answer's recording
time, compared with acceptance in whole milliseconds, under the same rule as Elsewhere and with its
own `lifeReading.actsThrough`; it moves only this reading,
never what counts as delivered to anyone. The window starts at `lifeReading.actsThrough`, or at
that acceptance time for older answers without `lifeReading`. With no qualifying delivery the newest retained slice
is used. An unreadable boundary is a read failure. Selection by last change lets an older
act's late settlement enter the window.

`TurnEngine` reads up to 96 changed act, decision or run rows. After excluding
routine no-effect success and acts caused by a turn the request carries of the user's lineage, it checks up to 24 candidates with outcomes and reads up to 192
`tool.dispatch` details for their causes. Up to four lines survive the conversation and disclosure
checks. The heading and lines use the Mac's clock. A steered or unstamped act outside the serving
conversation shows its domain, status and effects. Where the shared recent-life rule permits words,
a line can also show the recorded target, intention and receipt wording. An eligible act with no
closing receipt can still show its authored words, and missing receipt or result wording is named
as a gap when that wording is permitted. A nested dispatch never gets a line of its own. When an
act ended `failed` or `unknown`, its line names the changes that stand: each outermost nested act
that succeeded with an effect and passes the same conversation check, once, with the receipts it
forwarded to beneath it folded into it. Each is named by its action, with its target only where
the rule permits words for that nested act. A failed read of a nested act becomes a gap and leaves
the act's own line in place. The nested acts a line represents count as shown. `AgentScreen` suppresses acts already shown when rendering Elsewhere.

When the request carrying the opening reaches the model, the existing delivery commit records on
that turn's user row, in its sent context metadata, each rendered line's experience id and a digest
of its words; no id enters the prompt or its saved text. The next opening reads only that metadata,
from this conversation's rows within the boundary its history read resolves (Regenerate included).
A line whose id and digest were delivered here is not rendered again and gives its place to the
next candidate; the `context.episodic` trace names it in `unchanged_ids`. A change in what the line
says (its status, effects, wording or the changes that stand) renders it again; an event that leaves
those words as they were does not. A line held back this way does not count as shown for Elsewhere
or the reads between rounds; only lines delivered in this turn do. A turn whose request never
reached the model records nothing, and a turn with no history read holds nothing back.

Home's thought rows name what a thought that had an effect changed (`AgentWorld+Consequence.swift`).
The thought's run leads to its answer and the answer's first cause is its turn. That turn's closing
`tool.dispatch` receipts are grouped by `invocationID`, each nested under its `parentId` within the
same invocation, and their acts are read. Each invocation's standing receipts are its outermost
acts with status `ok` and effects `occurred`, found by the same walk as the changes that stand
inside a failed act, through parents that did not stand. The invocation contributes one
consequence for every distinct handle changed by a folded act that succeeded with effects
`occurred`, read from the
act's own `changed` claim and from its receipt's returned handle; one that changed no handle
contributes its first standing receipt. A Desk item that still
exists is named by its present state in the Desk's words and, where the shared recent-life rule
permits words for the act that returned the handle, by its title, and the row opens it; otherwise
the row carries the state alone, with no title and no destination. Any other consequence is named
only by an existing user-facing name for its action. The first named consequence takes the row's
value ahead of “Mattered”, which then stays in the detail; “Did something” remains where nothing is
named. A thought whose consequences cannot be read keeps its row as it was.

`TurnSettle` keeps late dispatch results as `tool.dispatch.settled` details. Read them with
`app {action:"trace.recent",args:{kind:"tool.dispatch.settled",turn_id:"<turn ID>",fields:["invocationID","callID","result_retention_failed"]}}`.
Match `payload.invocationID` or `payload.callID` to the original dispatch, read the trace row's
`receipt` for the inline answer or recovery pointer, and check `payload.result_retention_failed`
before considering another call. Check `coverage` and follow `next_call`
when present before drawing a conclusion about what the retained window contains.

## What an act keeps

`ChatToolDispatchTracer` makes the after-turn account at successful non-preview
completion using the full redacted answer that goes into paging. The closing
`tool.dispatch` detail stores `actAccount` beside the original bounded payload.
Its id leads to the receipt, original result or recovery pointer for verification.
It has the same retention as the detail. If the complete row exceeds the store's
physical row size, the detail keeps the original payload and records the account
as unavailable with the attempted byte count. An absent or unreadable account
cannot supply proof. Readable siblings remain available.

Beside its bounded argument preview (`args`, 500 characters) and `argKeys`, the closing
`tool.dispatch` detail of one action's landed call keeps `called`: its own arguments
exactly, when no redactor would alter them, its action takes no secret and they fit
16 KiB ([one door](ONE_DOOR.md#scripts)). A row too large keeps it in its summary
only while the row fits. Only `trace.calls` and the matching calls view can read it.
Conversation filters apply before selecting the newest calls. Events, receipts
and record reads leave it out.

The receipt declares what the account keeps. A read-only act with no effects
keeps its id, action, target, status and coverage; its target is the scalar
arguments that say what it was aimed at, never the data it was handed. An omitted effects field on
a declared read means none, as in a script or batch. The material read stays
in the original record. Other acts keep the owner's compact receipt with
verification, world evidence, side effects, errors and the returned value.

A script or batch keeps its own effects and returned value once. Each completed
step follows the same rule. The call digest or batch receipt id identifies
steps already accounted for. A matching inner dispatch keeps its id and
distinct evidence. Unmatched calls keep their compact evidence.
A completed step outside a successful account stands on its own. The reader
uses closing detail order across all levels, including interleaved calls.

An act whose receipt says its effects `occurred` keeps, at birth, what it was about
(`ChatToolDispatchTracer`). A `changed` claim's evidence names every distinct `handle`, `id`, `*_id`
and `*Id` anywhere in its owner's whole result, read after the same redaction the retained result
gets and before the trace compacts it, so a collection of committed changes (a subtree close's
`world_evidence.records`, a grown container) is kept whole. Each is a ref whose source is the
receipt's own name for it; a value over 512 bytes is skipped, the claim holds at most 64, and a
nested dispatch's `dispatch_receipt_id` is a link, not a change. When the call's arguments
stated a `reason`, a `reason: …` claim carries it, redacted and clipped to 500 characters, with the
same evidence; an unstated reason stays unstated. Both outlive the seven-day `tool.dispatch` detail
the act's evidence points at. A repair owed on the act keeps them beside its debt claims.

## Implemented boundaries

Transcripts retain conversation rows, the Desk retains work, and approval and transport owners
retain their own state. Each appends the attempt or outcome it can attest to the experience
record. `ChatToolDispatchTracer` publishes dispatch evidence. `TurnRunner`
publishes heard and answer evidence. `Attention` records thought and happening relationships.
Inspect source evidence through the action, conversation or record pointer the owner supplies.

## Delivery and face

An answer can be produced while delivery is still open.
For [promise capture](INTENTIONS.md#promises-the-agent-makes), the digest can cite the
actual telling in a delivered local reply. On a caller-result route it can rule out a new
report owed to that caller only when the recorded answer matches the run, heard input and
conversation, has an accepted delivery with evidence, and contains the quoted reply words.
That acceptance gives no authority to close a promise to the user. For an act, the digest must
quote the named act's own [outcome](#what-an-act-keeps) exactly, including for a nested step.
A number or boolean answer must be quoted in full. The target alone proves nothing.
For a promised check, quote `complete` from the read's coverage. The judgment
must find the answer for that scope in the reply and can check it against
the script's return. A partial read or empty reply leaves the check open.
When a message receipt includes delivery facts, observed reach or read supplies delivery
evidence. Acceptance alone leaves delivery unproved.

`ForPerson` records addressed matters
and ties completion to the destination's evidence. Answering or putting away a matter closes
unstarted deliveries and existing retry debt in the same write. A delivery recorded as
`dispatch_started` or `outcome_unknown` stays open for its transport verdict or receipt. A rejection after closure
is recorded before the retry debt is cancelled. For a phone alert, CloudKit publication records
`outcome_unknown` while the signed phone receipt is pending. That receipt records `accepted`.
A closed matter cannot reserve another send. `ExperienceStore` owns delivery reservations.
An owed door gets a fresh attempt ID. A retry can also reserve a rejected door with a fresh ID
or reuse a reservation with a saved, nonempty ID. Ordinary held release and Desk notification
ticks reserve only owed doors. A reservation with a missing or empty ID remains readable, and
retrying it reports an error. `iCloudBridge` publishes
owed phone outcomes. `MacSyncEngine` projects checked Mac state for the phone. `ChatStore` renders
phone replies using their recorded status, including partial or stopped responses. The Mac Face
reads typed projections under the [Face contract](../Modules/NativeAgentCore/FACE_LINK.md).

`ForPerson`'s reading is the one the Inbox and the delivery owners share. It holds every open
matter and every Inbox row the user has not put away, unread, read or unfinished, whatever its
age. Beside those it keeps two windows, each of the 500 most recently touched: settled Inbox rows,
and matters that never show as a row (a result notice that opens its conversation, a post). At
launch both windows read only the last 30 days; while running each holds its own 500, so delivery
traffic never pushes an Inbox row out. An exact matter outside the reading is still found by id
from the experience record, so a delivery or its outcome never depends on the window. A matter
keeps the destination it was first committed to: a refresh keeps that
destination and takes the new words.

The owner subscribes to writes before loading. It restores both windows and the
open matters as one reading, replacing the per-record broadcasts at launch.
Readers that subscribe get the current state by default. Desk and Today register
for changes before their own first read, so neither asks for a second read at
registration. Buffered writes still pass through
the same ordering and eviction checks. Live changes and recovery after a failed
load wake the readers. The owner orders matters once per change and derives Inbox
cards on demand. Today takes the card, its status and its answer actions together
from that reading. Inbox counts, the Inbox page and Today's notes follow changes
to Inbox rows, including a matter entering or leaving the Inbox. Delivery traffic
still reaches full subscribers and the Desk notification runner.

An answered request whose continuation failed is unfinished: it keeps its answer and its Try again
and shows under Went wrong in the Inbox only, outside the folded history. It is not a pending
question anywhere else (Home, the work overview and the phone read it as put away). It stays
unfinished while a retry is claimed or replaying and leaves only when the continuation succeeds
or the user puts it away. A continuation the app closed during is shown at the next launch as
went wrong with its Try again, and is never run again by itself. Every active record of one
self-decision rollup key folds into one row when the next decision is filed, and the Inbox
footer counts decisions, not rows. A tap lands on what the row opens: the Mac Inbox detail keeps
the row's link, and a Mac notification for a request lands on that card's row in its transcript.

A Desk question is one occurrence of its item waiting on the user. It keeps its identity while
the wait lasts and takes the item's new wording in place; it closes when the item stops waiting
or leaves the Desk. Only the user's own answer holds: while the item stays in that wait it is not
asked again, and once the body sees the wait end it records that on the answered question, so the
next wait files a new one. A question closed because its wait ended never holds back the next.
The Desk keeps no record of when a wait began, so a wait that ends and begins again between two
readings of the Desk counts as the same wait.

`AgentBridgeCompletionRoute.Kind` recognizes Telegram and Slack as durable destinations.
`TurnCheckpoint` creates an owed `deliver:<surface>` only for routes with that proof.
iOS can redeliver. CloudKit acceptance is transport evidence and supplies no durable phone
receipt or delivery obligation. `TurnRunner` retires the
[delivery-pending checkpoint](TURN_RESILIENCE.md#9-process-continuation) after Experience
confirms the commit of acceptance, failure or abandonment. A confirmed failure notice settles
the delivery as failed. A failed write leaves the checkpoint available for recovery. A verdict
names its route: it settles only that route's `deliver:<surface>` obligation, so a Telegram verdict
never settles a Slack delivery. When no checkpoint still holds the run, the verdict settles the
answer's own open obligation for that route in its conversation; an unreadable checkpoint for that
conversation keeps it owed. An answer with no retained evidence stays owed and is never resent
on its own; `repair.let_go` on it answers `ok` only after the record shows that obligation let go,
and says it was delivered, releasing nothing, when acceptance landed first.

<a id="a-result-notice-is-for-a-result"></a>

`TurnSettle.requestedResultIntent` decides whether a settled answer becomes a result notice. A
turn asked in Mac chat announces nothing when none of its calls recorded effects (every call
that ran says `effects: none` or `read_only`, or it made no call) and, at settlement, the user is
here (`MacPersonInput.presence`) with NativeAgent the front app: the user watched that answer
arrive. A returned delegation or a resumed request is still announced. A turn whose commissioned
work is still out announces nothing; an `agent.job` receipt counts as out by its job's `state`
(inside the door receipt's `result`) until a later call in the same turn shows that same job ended,
as an `await_jobs` read that returned it does. The notice's body is the
answer without its working commentary (`ChatResponse.answerOnly`), redacted, then carried whole
when it fits in 240 characters; otherwise it is the whole sentences that fit followed by an
ellipsis, or the ellipsis alone when no sentence fits (`MemoryTextClip.wholeSentences`). The
phone's direct reply alert follows the same sentence rule at 500 characters. The body is
composed once, when the notice is first created: a retry keeps the stored matter's body and the
conversation it opens, and a phone publication already retained under its event id keeps its retained body.

<a id="repair-is-owed-users-law-10-18"></a>

## Repair is owed

`RepairOwed` files an inspectable obligation for a named operation and owner, with its cause and
lever when known. For an ability, the failed run also distinguishes operations under that name.
Repeated failures of the same operation add evidence to open debt and can refresh its wording within
the saved steering scope. Claims only accumulate. A current, readable view of all open
records can therefore rule out a claim. On a possible match or without that view the
store checks claims on open births before replaying matching records. A later claim
alone cannot establish a match. When a birth's claims cannot be read, the lookup reports the damage and the repeated
failure, with any supplied action receipt, stays owed until the lookup reads. A refusal after
settlement opens new debt. No-effect `agent.verify` probes and no-effect pre-execution
refusals are excluded from owed repair. An action's
`inspect`, `correct_arguments` or person-decision remedy records what happened without
filing a repair of its own. Cancelled ability accounting and rejected Memory judgments
retain their failure evidence without filing repair for the ledger or the digest.

An operation or its named lever settles repair with evidence of its own recovery.
For an ability, only a successful return to the failed operation can earn acceptance.
Saving or enabling a revision and succeeding elsewhere in the ability leave that repair open.
Run accounting and dispatch, including calls inside scripts, use the same comparison.
The birth claim holds the ability, executed version, input digest and a digest of the ordered
call names and source lines. Status and effects tell how those calls went. They can change
on recovery. A run that stopped at a recorded failed call may continue beyond it on success.
Otherwise the whole call sequence must match. The same input and confirmed calls under a
revised implementation show recovery after revision. With unchanged code an outside condition
may have changed. Neither observation establishes the cause.

A changed input may be a correction. A different path may have served another purpose.
The repair keeps the comparison with its evidence and Home shows what remains uncertain.
Absent or incomplete evidence, including a run with no recorded calls, leaves equivalence
for the agent to judge. An older ability debt has no failed-operation claim and reads as
unknown under that same rule. A later failure cannot supply its missing identity.
Use `repair.let_go` with a reason when the work no longer calls for repair.
Never replay an effect for proof.

`DoctorStatusProjection` can settle on the owning check's `ok`, `off` or `not needed` reading.
`DoctorLoopRecovery` checks for a clean completed or legitimate idle tick newer than the debt.
Retries, restarts and unrelated successes add no proof of recovery.
Debt whose work can no longer happen closes at the event that ends it, never by age: retiring a
turn checkpoint settles that turn's `turn.reconcile` debt, and `turn.reconcile` settles a turn
whose checkpoint is gone once its trace holds a settled terminal. A run's saved answer or chosen
silence settles its `session.delivery` debt, since the recorded route owns any outstanding delivery; a run that ends
failed or stopped lets it go. Switching off or dropping an ability lets its `part.<id>` repair go
with the reason. `BodyNerve` settles an organ's repair from a completed pass its record shows
after the fault, so a pass beaten before the nerve attached still counts. `RepairDebt.readout`
provides the obligation state, words and any recorded next call to Home, Doctor and the door's
Desk room. Doctor shows current organ readings in the pulse check and uses measured verdicts and
repair availability for matching debts. `OrganBody.Mark` rounds the felt onset down to a whole
second to match saved marks. Recorded beat times retain fractional seconds, and beat order
determines whether a pass followed a fault. After-turn memory records when it can retry work on
a drain and names the journal repair when saved input is missing or damaged. Older debts retain
their recorded words until the owner updates them.
`Owed` and `Flow` use the same record for obligations and progress. Reconcile uncertain
effects with their owner before repeating the action. [Desk](DESK.md) owns `repair.let_go`.

### Residual repair beats

For a committed [residual repair](SUBCONSCIOUS.md#residual-field-repair), the existing `body`
detail for `organ:residual_repair` of kind `beat` carries `progress.receiptID` and the field's
`progress.generation` at commit. Each receipt distinguishes its beat even when the outcome and
note repeat within an hour. `captured`, `moved` and `remaining` under `progress` use the first
24 hexadecimal digits of each target ID's SHA-256 so successive passes can be compared without
putting target names in the beat. The latest receipt in `cognition/organism_state.json` keeps
the IDs themselves. An older beat without progress leaves those sets unknown.

## Storage

For lived recall, two SQLite expression indexes narrow the births to
inspect. A transcript reference normally leads the evidence, followed by
the door and possibly a speaker. A later transcript reference, more than
three entries, or a message ID outside plain ASCII puts the birth in the
group inspected on every lookup. Requested IDs use canonical composition
for the index. The original source and ID still decide the match. The
second index selects a single answer cause directly and includes every
nonempty cause list of another shape for inspection. The reader checks
membership, attribution, steering and completion against the records
together in one snapshot. Neither index records a permission decision.

History and the current view of open work and the 64 most recently updated experiences
stream through the same ordered fold. Each record keeps its evidence in order. Long
sequences of additions use a temporary set of source and ID pairs to recognize repeats.
The set ends with the record. A clean transaction that changes no rows can retain the
current view under the same database, file and writer checks as a detail-only write.

`ExperienceStore.record` queues each owner's write per experience as a value (`ExperienceStore.Write`):
a birth, appended changes (optionally only what is still open), a precondition, a matter's closing,
a repair move or a flow mark. A write storage refuses is saved, in order, to
`experiences/owed_writes.jsonl` beside the database, and the store lands it before its next write
and when it opens; a write still refused stays, and later writes in its queue wait behind it. A
refusal by the record's law is final and logged. Replay is idempotent: births and changes dedupe
under the law and a repair birth already made is not made again. A data root with no owed file is
unaffected. An owed file that cannot be read leaves the order of earlier writes unknown, and the
store never overwrites it: every write value, in any queue, is appended in order with the same
duplicate suppression to `experiences/owed_writes.held.jsonl`, which lands after the owed file's own
entries once that reads again. If the owed file cannot be written, owed writes stay held for this
process. Either is reported as the store's gap, the same surface as an unreadable store, and a
successful write does not clear that gap while the owed file is unreadable. A few writes that read
other records to decide stay closures and re-derive from their own saved source: conversation rows,
held sends, the person matters' launch reading, stopped body reads and close notes. A checked
closure (`Flow`'s writes and reopening, `RepairOwed`'s checked owe and settle) first requires its queue's earlier
writes to have landed, and fails through its own completion while they have not.

`ExperienceStore` separates experience identity and events from detail rows. The seven-day
`detailHorizon` governs raw detail, saved tool result retention and readers that use that window.
Pruning past the horizon runs at a quiet moment, never inside a write: the turn-idle edge runs it,
while no resident turn is open, at most once every six hours counted from the last attempt; an edge
whose quiet moment has passed leaves it due. Pruning preserves attention membership and compacts the
record when more than one quarter of its pages are free and the volume's free space is at least the
record's size; otherwise the pass is deferred and compaction waits for a later one. A committed write
is reported committed: a failure after its commit (restoring fullfsync, reading `data_version`) is
logged and drops the store's cached projections. A prune or compaction that fails owes
`experiences.maintenance` repair, which only a later completed pass settles.
A detail row is capped at 8 MiB. Indexes keep unreadable detail JSON and each detail's
conversation directly reachable, so a conversation-scoped read does not scan the detail table.
`ProviderToolResultRecoveryStore` keeps the retained, redacted result, while
`ProviderToolResultPage` can project a smaller view. A missing detail or expired result is
unavailable evidence.

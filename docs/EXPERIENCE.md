# Experience

Where the agent records what happened, how it reads that record in a turn, how delivery is settled, and
how a fault is [read from the thing that has it](#a-fault-is-read).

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
A `world` happening keeps short `words` for showing and the `content` it was heard as, up to 2,048
characters; listeners compare the content. One without `content` is heard by its words.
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
names beside their IDs when available.

The heard face and the moment for immediate or deferred memory judgment share
the same evidence. Observation, recall, judgment and the memory’s teller use the
admitted speaker. A missing field on an older record leaves the original evidence
in place. Steering, disclosure and permission checks keep their own evidence.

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
A turn reading command or job evidence saves the batch ID with the arrival. The checked delivery in
that turn's checkpoint binds the session, run, batch and digest of the words to the original claim.
A confirmed join settles against the reader's run and has no separate reply. A return that opens a
turn uses the completion ledger for its reply delivery.

A return or wake that looked or acted may end without words. What was asked for or promised there
gets its answer; news with nothing worth telling settles as silence, with no bubble and no notice.
One with no words and no work behind it is a failed round. A turn whose own act settled the
[piece of work](INTENTIONS.md#a-piece-of-work-has-its-own-conversation) it opened for ends there, without another model round.

The store commits the batch terminal, any thought outcome, and acceptance of its owed inputs in
one checked write. A failed write returns to `MindStream` and leaves the membership held.
A thought's delivery record uses temporary `attention.read` detail rows keyed by thought.
Each call names source fields and byte ranges in a redacted dispatch or retained result.
Only a slice absent there needs its own redacted text. The thought's `read` claim names
the digests of these rows. The store releases the rows in the same write that records
the comparison or its unavailability, including when the mind is cleared or detail expires.
A thought ending without a comparison to make releases the rows at its terminal write.
A completed batch accepts its members once. Stop leaves a thought's unspent inputs owed; the user's Stop of a
return spends its members ([a return always ends](INTENTIONS.md#a-return-always-ends)).
A causal offer is accepted with its return's batch for a
[declared wait](INTENTIONS.md#declared-pursuit-waits) or a
[last step ending](INTENTIONS.md#when-the-last-pursuit-step-ends).
[Turn recovery](TURN_RESILIENCE.md#process-continuation) returns saved evidence to `MindStream`.
An attended night keeps a verdict for the same batch before committing acceptance.
`MindStream` can retry that settlement from the verdict when attention reopens or Night is offered again.
A claimed night without a verdict stays held.

## Reading the agent's own record

`record.read {of:"notebook"}` takes no filters. It reads the turn program’s current values from `AttentionNotebook` into
`notebook` with the usual secret redaction and counts keys in `matched_total`. The notebook spans conversations and is unavailable under untrusted steering.
For what the agent weighed then, read the retained `attention.weigh` detail with its own notebook revision.

For historical questions, `record.read` selects and groups rows (`ExperienceStore+Asked.swift`). It answers
`matched_total`, `first` and `last`, counted where the rows are kept; the rows come only when `limit`, an exact `id`, a `message_id` or a page's
`before` and `skip` ask for them. `record.read {of:"details", action:"shell.run", status:"failed", since:"this week"}` is one call
and one line. A call counts once, including the tool that carried the door's call out.

An explicit `of` always holds. Without it, `id`, `id_prefix` or `open_only` selects experiences. A subject filter
(`subject`, `subject_prefix`, `source`, `action` or `about`), `message_id`, `did` or grouping beyond kind, status and day selects
details in the absence of an experience selector. A continuation names the kind of record explicitly.

Both take `kind`, `status`, `conversation`, `since` and `until` (inclusive local date word, day or ISO time).
A day in `until` counts whole. A date or timestamp in `before` means `until`. A page cursor in `before` keeps its own meaning.
Filters combine. `by` groups by one facet, most first (day newest first), giving each group's `count`, `first` and `last`.
Both group by kind, status, day, action, subject or source.

- Experiences take exact `id`, literal `id_prefix` and `open_only`. Status is open or the outcome's word.
  Action selects acts by outcome domain. Source selects happenings by door. Subject is the act's last recorded cause at birth
  or the happening's subject. `about` matches that subject or an evidence id in a claim.
- Details take `message_id` (also spelled `id_prefix` with explicit `of:details`) and `did`
  ([what the call did](../Modules/NativeAgentCore/Sources/MacNerves/ToolResults/ActCame.swift)).
  `about` matches the subject or a thing the act's account names. Details also group by conversation, did, purpose or model.
  Action (exact `payload.receipt.action`) and did select tool.dispatch, purpose and model select llm.call.
  Asking for a facet with a conflicting kind fails.

A row that does not say the facet counts as `not known`. The model is shown 50 groups and `groups_omitted`; code gets all.

A call stands at its end, even when a filter would have selected only the start. The turn and `callID` pair the events
even when a large receipt was omitted. Older events without `callID` carry the same key in the receipt id.
Without a recorded end the start stands as `running` while the dispatcher holds that call in that turn, otherwise as `unknown`. Rows, totals, filters and groups
use that same reading. The original events stay in the trace.

For details, `message_id` takes a saved message, a full or unique short message id, an exact heard turn id, a `history:` pointer or a list of them.
The history index resolves the message in its own conversation. A heard turn names the opening.
A joined message points to that same turn, and an answer's trace identifies the turn that executed it.
Both inputs open the same dispatches. Each entry in `messages` can include `additions` with the original
message, run, author, arrival and, when recorded, delivery confirmation. On this page `startedBefore`
lists the sequences of calls already underway or finished at the mark. Without confirmation only
work known to predate arrival goes there. Ties and unverified timing go in `timingUnknown`.
A later start alone never establishes cause. A missing turn stays unknown.
The dispatch rows give the recorded effects, outputs and redacted receipts. An ambiguous reference selects no turn.
An absent receipt leaves effects unknown. `kept_from` stands on an answer about details
that reaches further back than details are kept. Unreadable detail JSON that a question had to open leaves its coverage unchecked, and the answer says so.

Rows are newest first (experiences by birth time and insertion, details by seq), as many as a positive `limit` says (at most
200 a page for the model), with `returned`, `selected` and `has_more`. A model's page stops before the row that would take its stored bytes past 256 KiB, code's
at what a program may hold, sizes read before any row is, and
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

What happened reaches the agent as [one list of settled moments](conversation-context-history.md#the-users-conversations-are-one-lineage),
the history of every room. No reading of this record retells it. What the agent owes stays on Home and the Desk.

**A cause is the turn it came from.** A `happening`, a `message` and a `heard` are born with the experiences that caused them:

- a moment set on the Desk with the turn that promised or queued it (`DeskStep.turn`), and, when it waited for a happening, with that happening;
- a returned job with the turn that gave the work, and a returned answer with the message that asked;
- a sent message with the turn that sent it, a queued one with the turn that queued it;
- what a turn hears with the happenings that woke it, or the message it hears an answer to (`Turn.causes`).

`ExperienceStore.turns(behind:)` follows causes back to the turns they began in, each with its conversation and runs. What no turn of the
agent's began (a sense, a schedule, the user writing) has no cause, and a door's name is never written as one.

Home's thought rows name what a thought that had an effect changed (`AgentWorld+Consequence.swift`).
The thought's run leads to its answer and the answer's first cause is its turn. That turn's closing
`tool.dispatch` receipts are grouped by `invocationID`, each nested under its `parentId` within the
same invocation, and their acts are read. Each invocation's standing receipts are its outermost
acts with status `ok` and effects `occurred`, found by the same walk as the changes that stand
inside an act, through parents that did not stand. The invocation contributes one
consequence for every distinct handle changed by a folded act that succeeded with effects
`occurred`, read from the
act's own `changed` claim and from its receipt's returned handle; one that changed no handle
contributes its first standing receipt. A Desk item that still
exists is named by its present state in the Desk's words and, where no one untrusted steered
the act that returned the handle, by its title, and the row opens it; otherwise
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
Its id leads to the receipt and original result. For a retained result, request `fields:["result_recovery"]`
on the dispatch to read the pointer in `payload.result_recovery`. The payload gives the duration and argument
keys beside the receipt. A list too large for the summary field leaves its `argKeyCount`. The receipt keeps the
id, status and outcome directly, without repeating them in proof strings.
The account has the same retention as the detail. If the complete row exceeds the store's
physical row size, the detail keeps the original payload and records the account
as unavailable with the attempted byte count. An absent or unreadable account
cannot supply proof. Readable siblings remain available.

The act's own row outlives that detail. Its evidence keeps the failure code of a failed act ("unlabelled failure" when none was given), the lessons that had
reached the agent in that turn (each with the fingerprint of its words), the [hand](HABITS.md#a-hand) that answered it, and `automatic`, with what asked,
when the body made the call by itself and not the agent by its decision.

Beside its bounded argument preview (`args`, 500 characters) and `argKeys`, the closing
`tool.dispatch` detail of one action's landed call keeps `called`: its own arguments
exactly, when no redactor would alter them, its action takes no secret and they fit
16 KiB ([one door](ONE_DOOR.md#scripts)). A row too large keeps it in its summary
only while the row fits. Only `trace.calls` can read it.
Conversation, turn, receipt and time filters apply before selecting the newest calls. Events, receipts
and record reads leave it out.

The account opens with what the act [did and came to](ONE_DOOR.md). The receipt declares what else it keeps. A read-only act with no effects
keeps its id, action, target, status and coverage; its target is the scalar
arguments that say what it was aimed at, never the data it was handed. An omitted effects field on
a declared read means none, as in a script or batch. The material read stays
in the original record. Other acts keep the owner's compact receipt with
world evidence, side effects, errors and the returned value.
An act that handed work on keeps its owner's word (`queued`, `held`, `waiting`): it
worked, and its account proves the handing over, never how that work ended.

A script or batch keeps its own effects and returned value once. Each completed
step follows the same rule. The call digest or batch receipt id identifies
steps already accounted for. A matching inner dispatch keeps its id and
distinct evidence. Unmatched calls keep their compact evidence.
A completed step outside a successful account stands on its own. The reader
uses closing detail order across all levels, including interleaved calls.

A shell call carries one reading of its literal paths from the launch folder through each established
`cd` (`ActThings+Command`). Quotes and redirects keep a name whole, including a file that can first
appear during the command. The account compares named files at launch and completion and looks once
in each working folder for unnamed products. It leaves expansions, uncertain branches and embedded
program text unresolved. Make uses the same names for a take.

The full account keeps mentions for discovery. Only observed changes from a run count toward
[the evidence for a promise](INTENTIONS.md#promises-the-agent-makes), answer ground or the brief account.
An app read dispatched inside a script has its own account.

The after-turn judgment is given each account in brief (`MindMemoryJudgment.told`): what the act was about and did, what it came to when
that is more than done, 300 characters of what it was asked and 2,000 of its outcome, the shortest facts whole and
the longest cut with their length named. The act's id opens the rest. A quote it gives as proof is still checked against the whole account.

A watch's scheduled read is the app's own work too: it leaves the watch's own reading and news, never an act,
and a read that fails is on that watch's own row. A part the app itself asks for a value, outside any act (`Parts.call`: the night's repair plan, the Desk's
notice, the backup's cadence), is the body's own work and not an act of the agent's
(`ChatToolDispatchTracer+BodyCall`). What worked leaves the part's run, with the origin `app`.
What did not work is recorded like any failed act and is on the part's own last run. Asked for inside an
act, a part is that act's own step.

An act whose receipt says its effects `occurred` keeps, at birth, what it was about
(`ChatToolDispatchTracer`). A `changed` claim's evidence names every distinct `handle`, `id`, `*_id`
and `*Id` anywhere in its owner's whole result, read after the same redaction the retained result
gets and before the trace compacts it, so a collection of committed changes (a subtree close's
`world_evidence.records`, a grown container) is kept whole. Each is a ref whose source is the
receipt's own name for it; a value over 512 bytes is skipped, the claim holds at most 64, and a
nested dispatch's `dispatch_receipt_id` is a link, not a change. When the call's arguments
stated a `reason`, a `reason: …` claim carries it, redacted and clipped to 500 characters, with the
same evidence; an unstated reason stays unstated. Both outlive the seven-day `tool.dispatch` detail
the act's evidence points at.

### What an answer stood on

An answer's own row keeps `ground`, written in the append that writes the answer: the things its turn looked at
or changed, each at the revision it had and with the receipt of the call that read it (`by`), at most 48, the first thing each act
named before the rest and the newest act first. A file's revision is its stamp, a piece in Make its version. Another
agent's session stands at the moment it was read. A running session stands still when the state began and the transcript
was last modified or changed before the read. If that cannot be established the body checks again. A later stop moves the
session. A session read can keep a position in its receipt for [the next look](agent-communication.md#codex-sessions). A web page keeps only when it was read. A folder, a listing and a page of the app are no ground. The things are
the ones the acts' accounts already name (`ActThings`); nothing is taken from words and nothing is added to the row later.
A thing the body read by itself at the turn's opening is marked `body: glanced`, a session whose end the turn was only told of
`body: told` (from `mind.ground_told`). Neither makes the answer one that stood on something.

The original observation stays on that row. A later automatic file or Make read advances the
comparison only for the same source. The optional `source` digest covers the action, saved arguments
and script or model scope. Session updates follow the session ID. An older row without a digest
still supplies its own observation. A check never establishes the truth of the answer.

For a direct usage question naming one account, the opening gives the agent the dated reading
from `PlanUse` and the exact `find` call for a fresh one. When delivered, `accountReading` on that
answer holds the provider, a sign-in digest and dated field digests. The reset digest uses the
grant wording at the same instant, so a deadline passing changes it even without a new call. The next direct turn in that
conversation can distinguish changed fields, missing evidence and a different sign-in from the
held reading alone. A reference records what the model received, without attributing words to it
or treating a receipt that arrived later as evidence for the original answer.

An answer that stands on nothing uses nothing up: [the next turn](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) glances at the last two that did.
An answer that stood on another agent's session holds that session, however many answers come after it, until a turn there has been told
of its end. Until then, on the Mac, that answer has one quiet line under it when the session has ended since or needs the user ("Since then: Codex finished
at 4:10 AM."). The conversation watch reads the line from [where that session stands](agent-communication.md#where-the-other-agents-stand)
after the first reading of the rows and again when the conversation or those sessions change. The line adds nothing to the saved answer. A press opens that agent's thread.

## Who writes the record

Transcripts retain conversation rows, the Desk retains work, and approval and transport owners
retain their own state. Each appends the attempt or outcome it can attest to the experience
record. `ChatToolDispatchTracer` publishes dispatch evidence. `TurnRunner`
publishes heard and answer evidence. `Attention` records thought and happening relationships.
Inspect source evidence through the action, conversation or record pointer the owner supplies.

## Delivery and face

After the transcript saves a reply, `ExperienceStore` checks the heard turn and its answer obligation.
One transaction inserts or verifies the answer and its route, records the outcome and settles the
obligation. The answer and the changes to the question share one time and publish together.
Waiting records progress and leaves the question open. A chosen silence has its own evidence in
that same transaction and no transcript reply. A Stop without an answer still releases the question.

A checkpoint that cannot be read leaves the whole answer owed with the checkpoint identity.
When a saved reply is read after its checkpoint has retired, the answer's original route stands.
Without either source the reply proves no delivery. A delivery verdict waits for the answer's
write and still needs the destination's own evidence.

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

At first filing the matter keeps whether the user asked to hear it. For other news the saved
[notification choice](SETTINGS.md#look-shortcuts-and-this-app) decides whether to file in Inbox
alone, group a notice on return, or deliver as usual. A change retires outstanding unsolicited
destinations in one write per matter. A delivery let go for this reason is `retired`. Once all
destinations are let go, the filing counts as quiet without claiming that the user saw it.
Each send, including each member of a group, checks that the choice still holds. The router
finishes one release before reading the next group, even when several observers see the same return.
A member that cannot join an alert leaves the rest free to go. The router records the transport
verdict for each member independently and reports preparation and receipt errors after settlement.

`ForPerson` records addressed matters and ties completion to the destination's evidence. Answering or putting away a matter closes
unstarted deliveries and existing retry debt in the same write. A delivery recorded as
`dispatch_started` or `outcome_unknown` stays open for its transport verdict or receipt. A rejection after closure
is recorded before the retry debt is cancelled. For a phone alert, CloudKit publication records
`outcome_unknown` while the signed phone receipt is pending. That receipt records `accepted`
on the primary and on each pending phone delivery linked to that alert. The primary keeps
the receipt and each member keeps the link. Either can arrive first. At launch, `ForPerson`
checks open links against recorded receipts again. Delivery leaves `known` alone.

<a id="known"></a>

**A thing is owed to the user until they know it.** A matter carries `known`: when, and by what evidence. It is an
event of the matter (`Change.known`). `ForPerson.known` answers whether the user knows it.
Knowing it retires unstarted alerts. `ForPerson.news` answers what still belongs in the news.
A [requested timed reminder](INTENTIONS.md#moments) still gets its transcript copy. The conversation
records the saved assistant message ID independently of the Mac and phone receipts.
Seeing that message on the phone settles the same reminder.

| Evidence | What shows it |
| --- | --- |
| `seen` | With VoiceOver on the Mac the user entered or opened that exact reply. Otherwise the reply stood on this Mac's screen (`InFront`) and the user touched the Mac after that. On the phone the reply was drawn (`phoneDrew`). Or its row stood in full view on the Mac's card of what they don't know yet until they closed it (`TodayReadout.saw`). A finished Make choice also counts on Today on either device when fully visible, entered with VoiceOver or pressed |
| `answered` | Their decision on it, or a message of theirs in the Telegram or Slack thread it was told in before they wrote |
| `opened` | They pressed its own banner, alert (`KnownWord`) or card. Opening a digest opens no individual item. Opening a conversation on the phone does not count as seeing an answer |
| `heard` | It was read aloud on this Mac to its end, uncut |

Presence chooses a door, and only the thing that showed a result retires that result. A conversation in front, on the Mac or on the
phone, holds ordinary alerts while it stands there and proves nothing: an answer that landed below an open page, came after an opened alert or
arrived while a phone looked elsewhere in the chat is still unknown until it is drawn itself. The page tells the Mac which replies it has
on the screen when it rests, and none is no sight. With VoiceOver on the Mac, painting a reply still records first render.
The window keeps the entered message and conversation until the body confirms that reading,
including when the delivery record arrives later. An announcement, rotor search or typing elsewhere gives no evidence of reading.
Telegram and Slack give a bot no receipt of reading: a matter told there counts as told and rings nowhere else, and it is known when
the user next writes in that thread. Dismissing a banner is none.

**Where the reader returns.** The first evidence and time of knowing stay fixed. On the same
record, `Known.reach` can advance from a line in view to VoiceOver entry or the end of the saved
answer. Entry clears that answer's dot, including when a phone without end receipts reports entry after a line was seen. Only the final block reached on an engaged screen advances
the shared reading position. The window, HUD and phone join this evidence to saved rows in order
(`ReplyReading`). The first unfinished answer holds the place even when a later reply was read.
A missing row or live work stops the stretch. Old receipts without an end, alert delivery and quiet
news give no credit for a finished answer.

**What they have read past is quiet, not known.** `ForPerson` keeps one time for each conversation: how far the user has caught up in it
(`caught_up` in the record, `ExperienceStore+CaughtUp.swift`). It moves forward when a reply there is seen.
Across all conversations, news stands through the latest two local days on which the user spoke.
`ForPerson` reads those days from the user's `heard` rows at launch and follows new rows from every
surface. Until there are two such days, age alone quiets nothing. Midnight changes nothing.
After ten days away, the user gets the whole interval on the day they return. When they speak
on a later day, news from before their return day goes quiet.

A matter behind either line rings nowhere and leaves the news. A question, a failure or a requested
timed reminder is exempt from both. Quieting a note leaves `known` empty and keeps the note in the Inbox.

For a finished Make choice on a pursuit the user continued, Today follows the completion until
seen, independent of both lines. The Desk handle and close stamp identify the completion. An
opening announcement cannot settle it. Reopening the pursuit in an owner exchange counts as
continuing it. A note generated by the close does not. The result replaces the opening announcement
and earlier progress notices for that pursuit in Today. The exposure key also binds the exact Make link.
A quiet completion carries no delivery obligation, Inbox row or badge. A separate request for
notification shares the completion identity. A recovered check joins that record as evidence,
preserving its delivery policy and any receipt.

`AttentionRouter.way` takes the nearest quiet way to the user:

- A requested fixed reminder rings even with its conversation in front. The phone alert opens the reminder’s Inbox item. Its alert shows the due time and keeps the words off the lock screen.
- Other notices wait while the conversation is on this Mac’s screen with the user here or in front on their phone.
- They are at the Mac, elsewhere: the Mac's banner. The phone's door stays owed. The user is where they last touched: a message sent from the
  phone, or a look there that began, moved to another conversation or ended (`PhonesLooking.touched`), puts them at the phone until the next
  input at the Mac.
- They are away, or they leave with it unknown: the phone. Their leaving releases it (`MacPersonInput.PresenceChanged`,
  `PhonesLooking.DidChange`); only a phone that stops speaking is taken as gone a minute after its last word.
- Several answers or messages that a leaving releases at once are one alert, which says how many and opens Inbox. Each of the others keeps
  that alert as its phone door's evidence.
- Timed notices and failures that can ring also go to the phone at once.

Quiet hours and the user's switches hold and close a door as before. When quiet hours end, a held informational
notice replaced by a newer one of the same kind about the same evidence is let go as `replaced`.
When a matter becomes known or quiet, its banner on the Mac goes and the paired phone is told in a letter that names its alert, which takes it back;
an alert that told several goes when none of them is news any more ([phone alerts](apns-push.md)).

A matter may carry one file with its words. A door that took the words is `accepted`, with evidence of whether the file went,
was refused and why, or is unconfirmed; the file's fate never reopens the delivery.
A closed matter cannot reserve another send. `ExperienceStore` owns delivery reservations.
An owed door gets a fresh attempt ID. A retry can also reserve a rejected door with a fresh ID
or reuse a reservation with a saved, nonempty ID. Ordinary held release and Desk notification
ticks reserve only owed doors. A reservation with a missing or empty ID remains readable, and
retrying it reports an error. `iCloudBridge` publishes
owed phone outcomes. `MacSyncEngine` projects checked Mac state for the phone. `ChatStore` renders
phone replies using their recorded status, including partial or stopped responses. The Mac Face
reads typed projections under the [Face contract](../Modules/NativeAgentCore/FACE_LINK.md).

`ForPerson`'s reading is the one the Inbox and the delivery owners share. It holds every open
matter, everything the user does not know yet and every Inbox row they have not put away, read or
unfinished, whatever its age. Requested timed reminders, Inbox-only notes and notes grouped on return stay rows even when
they open a conversation. Beside those it keeps two windows, each of the 500 most recently touched: settled Inbox rows,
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
from that reading. The Inbox page follows changes to Inbox rows, including a matter entering or
leaving the Inbox, and changes to which notes are new. The waiting list, Today and the Desk notification runner follow every change.

**Not yet known.** The Inbox keeps every note until put away. Its New marks and new count use
`ForPerson.news`. Mark all read still covers all unread notes. News leaves out anything the user
has read past, anything before the two days above and quiet filings, including notes grouped on return. Alert withdrawal still follows
the underlying unread matters so the grouped alert can stand until the user catches up.
A conversation put away takes its news with it,
and an answer given in a conversation that isn't the user's own (a piece of work's, another agent's) is none. The unread
dot, Today, the work overview and the widget count it, and a dot stays off while everything new in that conversation is on the screen. What the agent decided on its own (`Matter.ownDecisions`) answers a question
rather than bringing news: it is never unknown, is counted nowhere, and stays readable in the Inbox under
What I decided on my own, with its number of decisions. Opening a card makes its matter known (`opened`).

What waits on the user is a question they have not answered, and it stands once however many turns asked it.
A setup card is known by everything a yes would hold: the permission, connection or ability, and for a key also
how it is given (pasted, or a sign-in with its client, addresses and scopes), where it goes and where it stops
going; not the turn, the conversation or whether it was wanted for reading or changing where one switch covers
both. In one conversation the newer asking takes the earlier one's place, filed in the same write, and the
earlier card's `replacedBy` names it; what waited on the earlier card follows that link and nothing else. A card
being answered now stays, and takes the newest asking's continuation. Across conversations each card stays in its
own chat and `WaitingList` holds them as one matter: the newest leads and its `records` name them all, and the
Inbox's `needs_you` list and every count read those matters. One answer settles every open card for the same
thing, granted ones by checking that the grant holds; work a restore stopped stays stopped until the user presses
that card. A settled card keeps the scope that was granted. A setup card the app
closed during is read against what is really on: held, it is done; otherwise it is simply open again.
`InlineCardModel.words` gives a card its words everywhere: one paragraph for what a yes does and takes, one for
how long it lasts and what not now means.

An answered request whose continuation failed is unfinished: it keeps its answer and its Try again
and shows under Went wrong in the Inbox only, outside the folded history. It is not a pending
question anywhere else (Home, the work overview and the phone read it as put away). It stays
unfinished while a retry is claimed or replaying and leaves only when the continuation succeeds
or the user puts it away. A continuation the app closed during is shown at the next launch as
went wrong with its Try again, and is never run again by itself. One the app closed before is
claimed at the next launch through the same claim, unless the turn that raised it still has its
checkpoint and resumes itself. The transcript's request is the fact and its Inbox row follows from
it: a row that could not be filed is filed from the saved request at its next change or launch. Every active record of one
self-decision rollup key folds into one row when the next decision is filed, and the Inbox
footer counts decisions, not rows. A tap lands on what the row opens, and a Mac notification for a request lands on that card's row in its transcript.

At launch the agent reconciles Desk questions from the waiting list's first successful Desk read.
Later reads reconcile changed waits and retry failed work. An unreadable Desk closes nothing.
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
conversation keeps it owed. A Telegram message with no run, no checkpoint and nothing sent is let go
together with its inbox claim, once its chat has been told. Any other answer with no retained evidence stays owed and is never resent
on its own; `reply.let_go` on it answers `ok` only after the record shows that obligation let go,
and says it was delivered, releasing nothing, when acceptance landed first.

<a id="a-result-notice-is-for-a-result"></a>

`TurnSettle.requestedResultIntent` makes every settled answer to the user in the app or on the phone a
matter of its own; [whether the user knows it](#known) decides if anything rings. What a returned delegation or a round of work
says becomes one when it is delivered (`AgentBridgeCompletionRouter`), kept with the answer in the conversation that asked, and
opens there. What the agent says in a piece of work's own conversation stays there and rings nothing. An answer whose own door
rings for it has none (`AgentBridgeCompletionRoute.Kind.announcesItself`, Telegram and
Slack): the message there is the notice, and recovery asks the same question of a notice saved earlier. A turn whose commissioned
work is still out announces nothing. An accepted `agent.job`, a queued `codex.queue` or a delivered or held
`claude.send` adds the job ID to the turn's outstanding jobs, including a continuation or a step in a batch.
A delivered relay answer resumes the same job in the commissioning conversation. A later refusal leaves earlier starts intact.
Only a terminal state observed from the job itself in that turn removes its ID, including each
ending returned by `await_jobs`. A report's contents have no say in that decision. On the Mac the banner's title is what the user asked, short, kept with the saved answer
(`asked`); on the phone the alert says only that the answer is ready. The banner's body is the
answer without its working commentary (`ChatResponse.answerOnly`), redacted, then carried whole
when it fits in 240 characters; otherwise it is the whole sentences that fit followed by an
ellipsis, or the ellipsis alone when no sentence fits (`MemoryTextClip.wholeSentences`). A direct reply alert on
the phone also leaves out the words. The body is composed once, when the notice is first created: a retry keeps the stored matter's body and the
conversation it opens, and a phone publication already retained under its event id keeps its retained body.
A recovery pass takes every pending result and helper notice, settles the ones filed in each
conversation together and reports failures to the reply recovery loop. Saving a requested result, a helper shelf change and a phone receipt
signal that same loop. Direct and recovered callers share one private report and its outcome. A change arriving during a scan gets another pass. Presence beats do no result scans.

<a id="a-fault-is-read"></a>

## A fault is read from the thing that has it

What is wrong is never filed. When the thing is well the fault is gone, because nothing else held it.
`Faults.now` asks each owner in turn what is wrong with it now and keeps nothing: Doctor and the background
loops, the runs of this build that macOS ended, turns cut short, the agent's own abilities, watches and senses,
its contacts, its mind, its approvals and scheduled work. Each names one fault once, with its words, since when where it knows, the owner, and the
next call or the user's tap. An owner that does not read is named too. The Desk room, Diagnostics,
`doctor.run` and the night read that answer when they are asked. Concurrent read-only Doctor
requests for the same check, surface and provider share the run and receive its report or failure.
Other reads wait in order for the current measurement, background check or repair to finish. Stop releases that reader.
The last reader leaving cancels the measurement or removes the waiting request. Repairs run separately.
Only checks offering a repair carry `repair_available:true`.

Home keeps each owner as a reading of its own (`Faults+Sources.swift`) and joins the seven. A reading is taken again when that
owner's own files or signals move, or when a row of its kind is written, so a beat of the background work wakes only those it
touched. An owner whose fault stands only in memory says so when it changes (`Fault.moved`).

- **The thing's own row says how it last went.** An ability's last run, a loop's last tick, a job's or a
  conversation's row, a turn's checkpoint, an organ's beat. A run of an ability's selected version that goes
  well ends its fault; a kept revision has not failed yet. A watch that did not attach is read from the watch,
  a program that will not end from the process.
- **Why the agent was gone is macOS's own word.** Each start and each goodbye is a line in `logs/lives.log`
  (`AppLife`). A run with no goodbye is matched to the report macOS wrote of it (`SystemReport`): a crash, a kill
  for memory or for overuse, with when, which part and which build. How the last run ended is a beat of the body,
  told to the agent once and cleared by the next goodbye; the faults name what ended the build that is running,
  so another build starts clean. The reports are read where macOS keeps them, and nothing is filed or sent.
- **Every no keeps its owner, its words and its next step** in the answer the model reads and in the act's
  receipt: a call to make, or the user's tap when only they can act.
- **What costs nothing to lose is logged** and the work goes on: a label, a count, a line of history. Its
  failure is never a fault the agent carries.
- **The night looks at what is wrong once, ahead of any trial or candidate,** from the same answer. A fault
  steered by an untrusted or unnamed source, or whose steering is not known, stays out of the night, on Home.

Never replay an effect to prove a repair, and reconcile uncertain effects with their owner before repeating
the action.
A run that is blocked tells the agent itself with `repair.report`, and `reply.let_go` lets go of a reply no door
can carry ([the door](ONE_DOOR.md)).
`Owed` and `Flow` use this record for obligations and progress: a reply, a promise, a decision.

### Residual repair beats

For a committed [residual repair](SUBCONSCIOUS.md#residual-field-repair), the existing `body`
detail for `organ:residual_repair` of kind `beat` carries `progress.receiptID` and the field's
`progress.generation` at commit. Each receipt distinguishes its beat even when the outcome and
note repeat within an hour. `captured`, `moved` and `remaining` under `progress` use the first
24 hexadecimal digits of each target ID's SHA-256 so successive passes can be compared without
putting target names in the beat. The latest receipt in `cognition/organism_state.json` keeps
the IDs themselves.

## Storage

The `meeting` table keeps, for each ask, only what these records do not hold: its vector (one byte a dimension, with
the embedding epoch that made it), what the opening offered, and the exact arguments of its first reads. The `served` table keeps which asks each memory
served or was passed over for, by the ask's turn, with the [incidental reading and strength](MEMORY_SYSTEM_MAP.md#where-it-has-served) when known. Clearing a conversation deletes its rows from both and leaves one that
says when, so an ask from before is not met again.
[Habits](HABITS.md#h3--keep-what-repeats-not-what-happened-once) owns the law.

For lived recall, the [history index](conversation-context-history.md) resolves each saved
message to its turn and checks the speakers and steering in the exchange. The experience
store checks the heard record, attribution, causes, steering and completion in one snapshot.
The answer cause index selects single causes directly and includes other nonempty cause lists
for inspection. No index records a permission decision.

History and the current view of open work and the 64 most recently updated experiences
stream through the same ordered fold. Each record keeps its evidence in order. Long
sequences of additions use a temporary set of source and ID pairs to recognize repeats.
The set ends with the record. A commit takes each experience it moved into that view, in its
place, and an experience that closed leaves the open ones; a commit that moved none leaves the view as
it stands. A write that failed, or whose end isn't known, empties it, and so does another file in the
record's place. The app is the record's only writer.

What a commit moved is what it says: `ExperienceStore.Moved` and the store's streams carry the
experiences, and a reader names which ones it reads, so a write about something else does not
wake it. An empty `Moved` means everything may have changed.

`ExperienceStore` queues each owner's write as a value (`ExperienceStore.Write`). An answer and its
question share one entry, ordered behind earlier writes to either record. Other entries hold a birth,
appended changes (optionally only what is still open), a matter's closing or a flow mark. Earlier
entries with an evidence precondition still check it. A write storage refuses is saved, in order, to
`experiences/owed_writes.jsonl` beside the database, and the store lands it before its next write
and when it opens; a write still refused stays, and later writes in its queue wait behind it. A
refusal by the record's law is final and logged. Replay is idempotent: births and changes dedupe
under the law. A data root with no owed file is
unaffected. An owed file that cannot be read leaves the order of earlier writes unknown, and the
store never overwrites it: every write value, in any queue, is appended in order with the same
duplicate suppression to `experiences/owed_writes.held.jsonl`, which lands after the owed file's own
entries once that reads again; a held entry whose id the owed file already carries (a merge interrupted
before the held file was removed) lands once. If the owed file cannot be written, owed writes stay held for this
process. Either is reported as the store's gap, the same surface as an unreadable store, and a
successful write does not clear that gap while the owed file is unreadable. A few writes that read
other records to decide stay closures and re-derive from their own saved source: conversation rows,
held sends, the person matters' launch reading, stopped body reads and close notes. A checked
closure (`Flow`'s writes and reopening) first requires its queue's earlier
writes to have landed, and fails through its own completion while they have not.

`ExperienceStore` separates experience identity and events from detail rows. The seven-day
`detailHorizon` governs raw detail, saved tool result retention and readers that use that window.
Pruning past the horizon runs at a quiet moment, never inside a write: the turn-idle edge runs it,
while no resident turn is open, at most once every six hours counted from the last attempt, a failed
one (logged) included. Pruning preserves attention membership. The record is never
rewritten whole: the pages a prune frees are written again before the file grows, so its size is that of its
fullest week. A committed write is reported committed: a failure after its commit (restoring fullfsync) is
logged.

The store's actor is the write lane and nothing else waits on it. A read runs on the record's read-only pool
from the task that asked, after the first read has opened the record; what was committed before it began is in
it. Open and recent experience, births and the model-call mark are held in memory, and a commit carries
them forward.

A consent row for an act with effects or an approval is on disk before the act runs. A read's row joins the
batch the trace writes next; if it cannot be written the failure is logged, and the read has already answered.
Each consent row keeps the verdict in `decision`, the door in `surface` and a distinct originating door in
`origin.surface` when needed. The standing and origin reasons have their own fields. `reasons` holds further
grounds, including causes and admission notes. An absent remedy needs no field.
A detail row is capped at 8 MiB. Indexes keep unreadable detail JSON and each detail's
conversation directly reachable, so a conversation-scoped read does not scan the detail table.
`ProviderToolResultRecoveryStore` keeps the retained, redacted result, while
`ProviderToolResultPage` can project a smaller view. A missing detail or expired result is
unavailable evidence.

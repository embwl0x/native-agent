# Experience

To reconstruct an outcome, start with [who spoke](#who-spoke), [record.read](#reading-the-agents-own-record),
[the act](#what-an-act-keeps) and [answer evidence](#what-an-answer-stood-on).
Before repeating work, check [attention settlement](#attention-settlement)
and [storage gaps](#storage). For a missing alert distinguish [delivery](#delivery-and-face),
[known](#known), [read past](#read-past), [new](#new), [routes](#routes)
and [result eligibility](#a-result-notice-is-for-a-result). [Faults](#a-fault-is-read)
come from the owner.

## One record

`ExperienceStore` owns `experiences/experiences.sqlite` per data root.
Each `Experience` binds identity, cause, evidence, audience, obligations and
one outcome. Producers attest to facts and route. The store checks identity
reuse and transitions. [Storage](#storage) distinguishes debt from refusal.

`Attention` commits before [admission](SUBCONSCIOUS.md#attention). `returned`,
`moment` and `body` are owed unless marked `settled` by their producer.
Settled happenings can enter weighing like `world` and `self` and still
release [declared waits](INTENTIONS.md#declared-pursuit-waits) with the
contact-receipt exception there. Compare `world.content` (up to 2,048
characters), using display words only if absent.

### Who spoke

`MessageAttribution` separates the author from the relay and records evidence
per message. Only direct verification establishes the user. A contact quoting
the user remains the speaker. Names, roles and grants establish nothing.
`relay.reportedCodexThread` remains an unverified [report](agent-communication.md)
without routing or authority.

Scoped `record.read` and [`chat.message`](ONE_DOOR.md) show the same speaker,
relay and evidence used by observation, recall and deferred judgment. Preserve
older evidence without attribution. Check steering and disclosure separately.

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

[Work returns](INTENTIONS.md#a-piece-of-work-has-its-own-conversation) can
settle silently. A mind-stream thought has its own rule.

The store commits the batch terminal, any thought outcome, and acceptance of its owed inputs in
one checked write. A failed write returns to `MindStream` and leaves the membership held.
A thought's delivery record uses temporary `attention.read` detail rows keyed by thought.
Each call names source fields and byte ranges in a redacted dispatch or retained result.
Only a slice absent there needs its own redacted text. The thought's `read` claim names
the digests of these rows. The store releases the rows in the same write that records
the comparison or its unavailability, including when the mind is cleared or detail expires.
A thought ending without a comparison to make releases the rows at its terminal write.

| Thought turn | Recorded outcome | Owed inputs |
|---|---|---|
| Completed with confirmed `effects: occurred` | `hit` | Accept |
| Completed without confirmed effect | `withheld` for learned silent completion, otherwise `empty` | Accept |
| Waiting | `failed` | Accept |
| Stopped or failed with confirmed effect | `failed` | Accept |
| Stopped or failed without confirmed effect | `failed` | Leave owed |

`MindStream` checks the reader before accepting. A failed live thought
returns unspent payload with zero drive. Stop or declined admission returns
unspent payload with held drive. Never infer permission to repeat an act
from `failed`. A missing outcome stays absent. An unfamiliar one makes the
row unreadable. The user's Stop of a [return](INTENTIONS.md#a-return-always-ends)
spends its members.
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
Read `attention.weigh` with its own notebook revision. The bounded `ability.replay` and `attention.chooseHour`
inputs stay private to [comparison on save](skill_manifest_spec.md#live-trials), the newest 24 for each ability within seven days.
`record.read` shows only their presence.

For historical questions, `record.read` selects and groups rows (`ExperienceStore+Asked.swift`). It answers
`matched_total`, `first` and `last`. Rows come with `limit`, `id`, `message_id`, `before`, `skip` or an ungrouped Desk item.
Details count each call once. A nonzero `shell.run` or `shell.bash` exit counts as `failed`.
The row keeps `dispatch_status:ok` and `command_exit`.
A `conversation` that names no conversation and matches no row is refused, not counted as zero.

An exact `id` opens its experience even with `of:details`, or a detail by `seq`, `once`, receipt or call ID.
Without `of`, `id_prefix` or `open_only` selects experiences. Otherwise subject filters, `message_id`, `did`
or grouping beyond kind, status and day select details.

Both take `kind`, `status`, `conversation`, `since` and `until` (inclusive local date word, day or ISO time).
A day in `until` counts whole. A date or timestamp in `before` means `until`. A page cursor in `before` keeps its own meaning.
Filters combine. `about` and `subject` accept addresses or addressed records. For a Desk item both
match its number, handle and page links through the same evidence as `about`. `subject_prefix` also includes the other addresses of matching Desk items.
`by` gives `count`, `first`, `last` per group, most first (day newest).
Both group by kind, status, day, action, subject or source.

- Experiences take exact `id`, literal `id_prefix` and `open_only`. Status is open or the outcome's word.
  Action selects acts by outcome domain. Source selects happenings by door. Subject is the act's last recorded cause at birth
  or the happening's subject. `about` matches that subject or an evidence id in a claim.
- Details take `message_id` (also spelled `id_prefix` with explicit `of:details`) and `did`
  ([what the call did](../Modules/NativeAgentCore/Sources/MacNerves/ToolResults/ActCame.swift)).
  `about` matches the subject or a thing the act names. Sheet originals count only when shown to the model.
  Desk pages show changes first. `looks` counts reads separately and opens them with `read_with`.
  `next` continues into those reads. Details also group by conversation, did, purpose or model.
  Action (exact `payload.receipt.action`) and did select tool.dispatch, purpose and model select llm.call.
  Asking for a facet with a conflicting kind fails.

A row that does not say the facet counts as `not known`. The model is shown 50 groups and `groups_omitted`; code gets all.

### Calls and coverage

Pair by turn and `callID` (older receipts carry the key in their ID) before
filtering or counting. Use the end, otherwise `running` only while held by
the dispatcher, else `unknown`.

Resolve `message_id` in its conversation by full or unique short ID, heard
turn, `history:` pointer or list. Opening and joined messages share dispatches.
An ambiguous reference selects nothing. `additions` distinguishes arrival
and confirmed delivery. `startedBefore` requires known earlier work. Ties
and unverified timing stay in `timingUnknown`. Later starts prove no cause.
Missing receipts leave effects unknown.

Page newest first by birth and insertion or detail sequence. Model pages
allow 200 rows and 256 KiB of stored data, with room for at least one row.
Use `next` intact. In a detail list the model sees a refused call and its reason once.
Open the receipt with its `seq` as `id`.
`before` and `skip` preserve scoped omissions without
identifying hidden rows. `matched_total` counts from that position.
Oversized details can return `row_clipped` with full size. Scoped reads and
consent receipts report gaps instead. Check `kept_from`, `unreadable` and
`gaps` before assuming absence.

Under untrusted steering show only the serving conversation, nothing without
one. An unreadable row gets an anonymous diagnostic. Uncheckable conversation
membership warns across all scoped detail filters, even with no matches.
Validate consent as in the Security log. Missing storage stays missing and
reports `record_unreadable`.

An install or restart receipt stays open while its launch obligation is owed.
The replacement process accepts that obligation on the original act and links
the recorded build happening. An exact `record.read` projects the launch verdict
and the PID and build identity from that evidence.

Exact `id` adds scoped `history` from checked replay, with ordered phases,
times, attempts and `outcome_at`. Letting go names no attempt. Evidence
references stay out.

### Causes and consequences

What happened reaches the agent as [one list of settled moments](conversation-context-history.md#the-users-conversations-are-one-lineage),
the history of every room. No reading of this record retells it. What the agent owes stays on Home and the Desk.

**A cause is the turn it came from.** A `happening`, a `message` and a `heard` are born with the experiences that caused them:

- a moment set on the Desk with the turn that promised or queued it (`DeskStep.turn`), and, when it waited for a happening, with that happening;
- a returned job with the turn that gave the work, and a returned answer with the message that asked;
- a sent message with the turn that sent it, a queued one with the turn that queued it;
- what a turn hears with the happenings that woke it, or the message it hears an answer to (`Turn.causes`).

`ExperienceStore.turns(behind:)` follows causes back to the turns they began in, each with its conversation and runs. What no turn of the
agent's began (a sense, a schedule, the user writing) has no cause, and a door's name is never written as one.

`AgentWorld+Consequence.swift` follows a thought's run through its answer to
the originating turn. Group closing dispatches by invocation. Count each
distinct changed handle from successful effects, otherwise use the first
standing receipt. Look through failed wrappers. A live Desk item gets current
state and, only with trusted steering, title and link. Other consequences use
existing user-facing action names. Named changes precede “Mattered” on Home.
Unreadable evidence leaves the row unchanged.

`TurnSettle` keeps late dispatch results as `tool.dispatch.settled` details. Read them with
`app {action:"trace.recent",args:{kind:"tool.dispatch.settled",turn_id:"<turn ID>",fields:["invocationID","callID","result_retention_failed"]}}`.
Match `payload.invocationID` or `payload.callID` to the original dispatch, read the trace row's
`receipt` for the inline answer or recovery pointer, and check `payload.result_retention_failed`
before considering another call. Check `coverage` and follow `next_call`
when present before drawing a conclusion about what the retained window contains.

## What an act keeps

`ChatToolDispatchTracer` makes `actAccount` on successful non-preview
completion from the full redacted paging result. Find it on the closing
`tool.dispatch`. Request `fields:["result_recovery"]` for the retained
pointer. An oversized account leaves the original payload and attempted
size. Missing or damaged accounts prove nothing. Keep readable siblings.

The act's own row outlives that detail. Its evidence keeps the failure code of a failed act ("unlabelled failure" when none was given), the lessons that had
reached the agent in that turn (each with the fingerprint of its words), the [hand](HABITS.md#a-hand) that answered it, and `automatic`, with what asked,
when the body made the call by itself and not the agent by its decision.

A sense that recognizes the exact change an act made adds `consequence:<source>` to that act's evidence, even after it closed.
Across restarts, senses match `made:<source>` by object and version digest since the last read. Mail includes its overlapping arrival window.
The reading advances without Live news or weighing. Steering and authorship alone prove no match.

Beside its bounded argument preview (`args`, 500 characters) and `argKeys`, the closing
`tool.dispatch` detail of one action's landed call keeps `called`: its own arguments
exactly, when no redactor would alter them, its action takes no secret and they fit
16 KiB ([one door](ONE_DOOR.md#scripts)). A row too large keeps it in its summary
only while the row fits. The agent reads it through `trace.calls`.
[Repeated reads](INTENTIONS.md#repeating-reads) use it internally.
Conversation, turn, receipt and time filters apply before selecting the newest calls. Events, receipts
and record reads leave it out.

### What counts as evidence

- [Outcome](ONE_DOOR.md) comes from the owner. An effect-free read keeps
  target, status and coverage, leaving content at source. Omitted effects
  on declared reads mean none. `queued`, `held` and `waiting` prove handoff only.
- Scripts and batches keep wrapper effects and return once. Match inner
  steps by digest or receipt ID, retaining distinct evidence in closing
  order even across interleaved calls. A completed step can stand alone.
  In judgment show arguments on inner acts when expanded.
- `ActThings+Command` follows literal paths through known working directories.
  Compare named files at launch and completion and inspect folders for new
  products. Leave expansions, uncertain branches and embedded code unresolved.
  Mentions support discovery. Only observed changes support [proof](INTENTIONS.md#promises-the-agent-makes).
- `MindMemoryJudgment.told` shows brief accounts with cut lengths. Validate
  quoted evidence against the whole account.
- Scheduled reads belong to the watch. A successful app-initiated `Parts.call`
  outside an act leaves a run with origin `app`. Failure also leaves a failed
  act. A part inside an act belongs to that step.

An act whose receipt says its effects `occurred` keeps, at birth, what it was about
(`ChatToolDispatchTracer`). A `changed` claim's evidence names every distinct `handle`, `id`, `*_id`
and `*Id` anywhere in its owner's whole result, read after the same redaction the retained result
gets and before the trace compacts it, so a collection of committed changes (a subtree close's
`world_evidence.records`, a grown container) is kept whole. Each is a ref whose source is the
receipt's own name for it; a value over 512 bytes is skipped, the claim holds at most 64, and a
nested dispatch's `dispatch_receipt_id` is a link, not a change. When the call's arguments
stated a `reason`, a `reason: …` claim carries it, redacted and clipped to 500 characters, with the
same evidence. Both outlive [raw details](#storage).

### What an answer stood on

An answer's own row keeps `ground`, written in the append that writes the answer: the things its turn looked at
or changed, each at the revision it had and with the receipt of the call that read it (`by`), at most 48, the first thing each act
named before the rest and the newest act first. A file's revision is its stamp, a piece in Make its version. Another
agent's session stands at the moment it was read. A running session stands still when the state began and the transcript
was last modified or changed before the read. If that cannot be established the body checks again. A later stop moves the
session. A head read keeps the peer, session, ask and position together for [the next look](agent-communication.md#codex-sessions). A web page keeps only when it was read. A folder, a listing and a page of the app are no ground. The things are
the ones the acts' accounts already name (`ActThings`); nothing is taken from words and nothing is added to the row later.
A thing the body read by itself at the turn's opening is marked `body: glanced`. That does not make the answer one that stood
on something. Rows saved earlier can carry `body: told`, a session whose end the turn was only told of, and read the same way.

A picture keeps its original read and optional `pictureVersion` from the opened file.
For other files and Make, automatic reads advance the comparison only for the same
`source` digest of action, saved arguments and script or model scope. Automatic reads advance only their own ask. Repeated reads in one turn
keep the newest position and the comparison naming the earlier ask. Rows without an ask show
only session changes. A check never establishes the truth of the answer.

For a direct usage question naming one account, the opening gives the agent the dated reading
from `PlanUse` and the exact `find` call for a fresh one. When delivered, `accountReading` on that
answer holds the provider, a sign-in digest and dated field digests. The reset digest uses the
grant wording at the same instant, so a deadline passing changes it even without a new call. The next direct turn in that
conversation can distinguish changed fields, missing evidence and a different sign-in from the
held reading alone. A reference records what the model received, without attributing words to it
or treating a receipt that arrived later as evidence for the original answer.

An answer that stands on nothing uses nothing up: [the next turn](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) glances at the last two that did.
A session an answer looked at is not read again at the opening. Its look survives intervening answers for the next read of that session. On the Mac each peer has its own quiet line under the answer that holds the ask.
The conversation watch reads [where the session stands](agent-communication.md#where-the-other-agents-stand) as it changes.
An ending or question belongs to the matching ask. A newer ask says only that another request began.
A press opens that peer’s thread. The lines add nothing to the saved answer.

## Who writes the record

Transcripts retain conversation rows, the Desk retains work, and approval and transport owners
retain their own state. Each appends the attempt or outcome it can attest to the experience
record. `ChatToolDispatchTracer` publishes dispatch evidence. `TurnRunner`
publishes heard and answer evidence. `Attention` records thought and happening relationships.
Inspect source evidence through the action, conversation or record pointer the owner supplies.

## Delivery and face

Save the transcript first. Then `ExperienceStore` verifies the heard turn,
inserts or checks the answer and route, and records outcome and obligation
together. Waiting leaves the question open. Chosen silence has evidence
without a transcript reply. Stop without an answer releases the question.

An unreadable checkpoint leaves the answer owed by identity. After retirement
use the saved answer route. Delivery requires the answer commit and destination
evidence. Neither production nor transport acceptance proves reading.

### Proof of delivery

For [promises](INTENTIONS.md#promises-the-agent-makes), cite a delivered local
reply. Caller-result acceptance can remove a report owed to that caller only
with matching run, input, conversation, delivery evidence and quoted words.
It cannot close the user's promise. Quote each named act's own outcome exactly,
including nested acts and whole numeric or boolean values. For a promised
check require `complete` coverage and a reply answering that scope. A message
receipt must establish reach or reading.

Keep whether the user requested notice at filing. Recheck the [choice](SETTINGS.md#look-shortcuts-and-this-app)
for unsolicited news before each send. Retire affected destinations per
matter. Retirement can quiet a filing without proving sight. Serialize group
releases and settle each member independently before reporting errors.

`ForPerson` closes unstarted deliveries and retry debt with the answer or
dismissal. Keep `dispatch_started` and `outcome_unknown` open for a verdict.
Record rejection before cancelling retry debt. CloudKit publication leaves
phone alert delivery unknown until signed receipt. Keep the receipt on the
primary and links on members. Either may arrive first. Reconcile at launch.

<a id="known"></a>

### Known

`ForPerson.known` uses the matter's `Change.known` evidence or a recorded
answer. Retire unstarted alerts while preserving a [requested reminder's](INTENTIONS.md#fixed-speech)
transcript copy. Its saved message ID connects phone sight to the same matter.

| Evidence | What shows it |
| --- | --- |
| `seen` | With VoiceOver on Mac the user entered or opened that reply. Otherwise they touched the Mac with it in view (`InFront`). A covered HUD chat withdraws sight. On the phone the reply was drawn (`phoneDrew`). Leaving the Mac preview or What changed on either device counts the newest item in each fully visible or VoiceOver-focused row still matching (`TodayReadout.saw`). A piece also counts on press |
| `answered` | Their decision on it, or a message of theirs in the Telegram or Slack thread it was told in before they wrote |
| `opened` | They pressed its own banner, alert (`KnownWord`) or card. Opening a digest opens no individual item. Opening a conversation on the phone does not count as seeing an answer |
| `heard` | It was read aloud on this Mac to its end, uncut |

An open conversation can hold an alert without establishing sight.
Report the exact visible replies. With VoiceOver preserve entry by message
and conversation until confirmed, even if the matter arrives later.
With VoiceOver on the Mac, rendering, announcements, search and dismissals give no credit.
Telegram and Slack ring through their own message. Only a later user reply
there establishes knowledge through that thread.

**Where the reader returns.** The first evidence and time of knowing stay fixed. On the same
record, `Known.reach` can advance from a line in view to VoiceOver entry or the end of the saved
answer. Entry clears that answer's dot, including when a phone without end receipts reports entry after a line was seen. Only the final block reached on an engaged screen advances
the shared reading position. The window, HUD and phone join this evidence to saved rows in order
(`ReplyReading`). The first unfinished answer holds the place even when a later reply was read.
A missing row or live work stops the stretch. Old receipts without an end, alert delivery and quiet
news give no credit for a finished answer.

### Read past

`ForPerson` advances each conversation's `caught_up` when a reply there is seen.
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
A quiet completion has no delivery obligation or badge. Seen changes stay in Inbox (`known.onToday`).
A notification shares the completion identity. A recovered check joins that record as evidence,
preserving its delivery policy and any receipt.

### Alert routing

`AttentionRouter.way` respects switches and quiet hours.

- Requested fixed reminders can ring even in front. Phone alerts open Inbox
  and omit private words. Eligible timed notices and failures go to phone immediately.
- Hold ordinary alerts while the conversation is in front on the active device.
  Elsewhere at the Mac use a banner, leaving phone delivery owed. Phone sends
  and changes of view establish phone use until the next Mac input.
- Departure releases unknown results to the phone. A silent phone counts as
  gone after a minute. Group simultaneous releases in one counted Inbox alert
  with evidence for every member.

After quiet hours retire superseded information on the same evidence as
`replaced`. Withdraw Mac and [phone alerts](apns-push.md) on knowledge or quiet,
grouped alerts only when no member remains news.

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

### The shared reading

`ForPerson` retains open matters, those still unknown to the user and Inbox matters
the user has not put away, regardless of age. Keep separate windows for settled Inbox and non-row delivery traffic,
500 most recently touched each, limited to 30 days at launch. Look up exact
IDs beyond the windows. Refresh words without changing destination.

Subscribe before loading. Restore open matters and both windows together.
Order buffered and live writes alike. Recovery wakes readers. Today takes card,
status and actions from the same reading. Inbox follows row and news changes.

### New

`ForPerson.news` excludes [read-past](#read-past) and quietly filed notes,
put-away conversations and ordinary result answers outside user conversations.
Inbox keeps notes until put away. Mark all read covers all unread notes.
Today, overview and widget share the news. Today uses each item's title even when it
opens a chat. Hide the conversation dot when all its news is visible. `Matter.ownDecisions` stays readable and counts
decisions, never news.

### Questions and replacements

Group setup requests by the actual grant, including sign-in method, client,
addresses, scopes and destinations. Within one chat replace atomically.
Only `replacedBy` redirects a wait. An in-flight answer keeps its card and
takes the newest continuation. Across chats `WaitingList` groups cards newest
first without moving them. One decision covers equivalent open cards. Verify
grants before settlement. After restart check actual setup state. Restore-stopped
work needs the user's press.

The transcript owns the request. Repair missing Inbox rows on change or launch.
An answered request with failed continuation stays under Went wrong with
**Try again**, outside pending counts, until success or dismissal. Interrupted
continuations need explicit retry. Launch claims unstarted continuations
unless the originating checkpoint resumes them.

Reconcile Desk questions on first read, changed waits, changed approval exclusions
and failed work. Keep the question through wording changes until the wait ends.
Only the user's answer holds. Withdrawals, replacements and automatic decisions
under Full Mac cannot answer for the user.
A wait ending and restarting between reads is indistinguishable. An unreadable
Desk closes nothing.

### Routes

`AgentBridgeCompletionRoute.Kind` recognizes Telegram and Slack as durable destinations.
`TurnCheckpoint` creates an owed `deliver:<surface>` only for routes with that proof.
iOS can redeliver. CloudKit acceptance is transport evidence and supplies no durable phone
receipt or delivery obligation. `TurnRunner` retires the
[delivery-pending checkpoint](TURN_RESILIENCE.md#9-process-continuation) after Experience
confirms the commit of acceptance, failure or abandonment. A confirmed failure notice settles
the delivery as failed. A failed write leaves the checkpoint available for recovery. A verdict
names its route: it settles only that route's `deliver:<surface>` obligation, so a Telegram verdict
never settles a Slack delivery. Without a checkpoint the verdict settles the answer's own obligation
in that conversation. An unreadable checkpoint keeps it owed. Asked reconciles old Telegram replies
against saved receipts for the same run, conversation, chat and topic without sending. A Telegram message with no run, no checkpoint and nothing sent is let go
together with its inbox claim, once its chat has been told. Any other answer with no retained evidence stays owed and is never resent
on its own; `reply.let_go` on it answers `ok` only after the record shows that obligation let go,
and says it was delivered, releasing nothing, when acceptance landed first.

<a id="a-result-notice-is-for-a-result"></a>

### Result notices

`TurnSettle.requestedResultIntent` considers completed local and phone answers
to the user. Exclude interaction waits, special transcript rows, Codex completions,
agent-authored turns, held or caller-result routes and outstanding work.
Telegram and Slack announce themselves. `AgentBridgeCompletionRouter` files
delivered delegation and work answers where asked. Internal work chat stays quiet.

An accepted `agent.job`, queued `codex.queue` or delivered or held `claude.send`
keeps its ID outstanding even inside a continuation or batch. A later refusal
cannot erase a start. Require a terminal observation from that job, including
through `await_jobs`. A relay answer resumes the same job. A turn with a helper
or report outstanding leaves it open.

[Knowledge](#known) governs ringing. Mac banners use the saved short ask and
redacted `ChatResponse.answerOnly` within 240 characters, clipping at whole
sentences with an ellipsis. Phone alerts omit the words. Preserve body and
destination on retry. Reply recovery settles pending notices by conversation
and reports failures. Arrivals during a scan trigger another pass.

<a id="a-fault-is-read"></a>

## A fault is read from the thing that has it

`Faults.now` reads each owner, including unavailable owners, for the current
cause and next call or user action. Home refreshes only affected sources
(`Fault.moved` for in-memory changes). A successful run of the selected
version clears its fault. The night reads the same answer before trials,
omitting unknown or untrusted steering. Incidental losses such as labels
stay in logs.

Read-only Doctor requests share measurements by check, surface and provider.
Other reads wait in order. Stop releases one reader, the last departure
cancels measurement or removes the wait. Repairs run separately and require
`repair_available`.

`AppLife` matches a PID until reuse, names incomplete reads and watches user and system
reports independently. Report the last ending once until goodbye. Attribute faults
only to this build. Nothing is sent.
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

`meeting` binds heard ID, time, conversation, audience, embedding epoch,
packed vector and opening offer. [Methods](HABITS.md#h3--keep-what-repeats-not-what-happened-once)
come from acts. [Repeat reads](INTENTIONS.md#a-piece-opens-already-looked-at)
use closing dispatch details. [`served`](MEMORY_SYSTEM_MAP.md#where-it-has-served)
tracks use by ask. Clearing a conversation deletes both sets and marks the
cut so old asks cannot return.

For [lived recall](SUBCONSCIOUS.md#source), resolve the message through history
and check input, causes, steering and completion in one experience snapshot.
An index never grants permission.

History, open work and recent experiences use the same ordered fold. Invalidate
the live view on write failure, unknown commit or file replacement.
`ExperienceStore.Moved` wakes relevant readers. An empty change set signals
that everything may have changed.

### Write recovery

Queue `ExperienceStore.Write` values in order. An answer and question share
one entry behind earlier writes to either. Recheck saved preconditions.
A law refusal is final and logged. Storage refusal leaves ordered debt in
`experiences/owed_writes.jsonl` for opening and before later writes.
Replay births and changes idempotently.

Append each new batch durably. Behind unreadable debt use `experiences/owed_writes.held.jsonl`.
Preserve a torn final append before reopening the complete lines. Merge original first by ID
and compact after replay. A failed save keeps its writes in memory, its warning and checkpoints
until saved. A later commit retries the debt. Copies require exact replay files.
Closures rederive from saved sources. Checked Flow writes require prior writes to land.

### Retention

Readers use committed snapshots outside the writer. The seven-day `detailHorizon`
governs raw details and retained tool results. Prune on turn idle at most
once per six hours including failed attempts. Preserve attention membership and per-message promise decisions (`attention.promises`).
A failure restoring fullfsync after commit is logged without changing the verdict.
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

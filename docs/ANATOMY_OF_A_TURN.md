# Anatomy of a NativeAgent turn

This follows a resident turn from arrival to its durable answer. It identifies the owners of
admission, context, provider rounds, dispatch and settlement.

## 1. A surface admits the turn

A surface constructs a `Turn` with the run, session, origin, steering and evidence it can
establish. The same identity is carried through execution. Owner-specific per-turn state lives on
`NativeAgentCore.TurnPart` values. BodyRuntime's `TurnProgram` is the turn program runner.

`TurnAdmission` holds execution by data root and session and orders restored runs before newer
work. Mac chat enters through `MacChatTurnRuntime`, iPhone through `ICloudIncomingTurnForwarder`,
Slack through `SlackSocketModeLoop` (`SlackSocketModeLoop+Ingress.swift`, which also owns Slack's
transport) and Telegram through `ChatSurfaceBackgroundWork`.
`ClaudeBridgeMessageRuntime` admits contact and bridge requests. `MindStream` uses the same
admission for thoughts. `TurnAdmission.runAlone` gives non-joining work, including restored runs
and helper loops, its own place. Helpers use `StandingBotContinuity` with their own execution and
transcripts. The ingress `Turn` holds one Stop registration from `ChatCancelFlag`. Structured
chat reads the held registration, and the producer releases it after settlement.

`TurnAdmission` reserves a live arrival's place before `ChatTurnSteering` prepares its attachments.
Restored runs keep their own place. A join requires the same data root, conversation and original
principal. The reading turn must hold the arrival's file-access ceiling and all its carried
steering sources. Neither turn may carry a task elevation. Reserving a join seals the reading
turn's elevations. Mac `intent:chat` takes its own place. A failed attachment preparation
leaves the arrival with its door.

`ChatTurnSteering` offers eligible arrivals to the generating turn. The
optional CPU-only `hear` can cut generation. The bundled source requests a cut for a trusted user
offer. Missing or failed hearing leaves the boundary read in place. A hearing error owes repair. A
cut retains prose, drops every proposed call, records `provider.roundCut`, and lets the turn take
the next boundary reading before asking again. If the offer disappears, the next request gets that
fact.

A readable, untainted user arrival can withdraw unstarted proposals, dispatch slots and batch
steps. An unstarted paired slot records `skipped` / `not_run`, `effects: none` and
`reason: person_arrival`. Running calls finish and keep their receipts. The Mac step control can
withdraw remaining slots through a checkpointed `owner_withdrawal`. [Stop](STOP.md) owns
cancellation of running work.

`TurnEngine` saves and reads back a joined arrival's identity, words and attachments
before asking the provider to answer it. Ordinary arrivals transfer their checkpoint to the
reader at that boundary. A thought first retains its own opening checkpoint. The reader claims
the saved attention batch, then records and checks delivery before `MindStream` commits the
thought's owed inputs, retires the arrival checkpoint and wakes the sender. The reading turn
answers for joined arrivals, and their original doors suppress a second reply. A terminal reader
releases a claim with no delivery receipt so the retained arrival can take its own admission.

## 2. The user message becomes durable

`TurnRunner` owns resident turn acceptance and transcript writes. The
typed arrival distinguishes visible transcript input from hidden control or work input.
`TurnCheckpointWriter` retains the accepted run, its admitted model route and the
[evidence needed to continue it](TURN_RESILIENCE.md#process-continuation). The transcript owns
conversation rows, and the [experience record](EXPERIENCE.md) owns `heard`,
`answer` and their outcomes. A durable input, a generated answer and acceptance by the delivery
destination are distinct observations.

## 3. NativeAgent prepares the working set in parallel

`TurnEngine` reads the admitted model and route, persona, context, attachments, queue
and available actions. `NativeContextFlowRuntime` supplies the active context packet and its
generation. `context.expand` reads offered pointers from the generation held for the turn.
A thought woken by one carried Desk item opens with that step and its item first, and the
item's resident-work atom is suppressed before selection ([Intentions](INTENTIONS.md#the-agents-words-for-it)).
With Remember across conversations on, the Home glance summarizes today's indexed
conversation activity (`AgentScreen.daySoFar`). Over the whole day, not only the
conversations Home or the Today item lists, it gives the number of conversations
that moved, the counts for active doors (Mac chat, Telegram, iPhone, Slack and agent
bridges), the lines to the agent and from it, and the span from first to last
movement, and names `app {page:"home", item:"today"}` for the listed conversations. Helper
conversations and the mind stream are excluded. The agent's own parts come to mind
the way memories do. The packet carries up to four read actions from the first six
matched actions and up to two distinct pages the ask touches. A matching item gives
the specific page read, as in `{"page":"trust","item":"backups"}`, while a general
page suggestion can include `page.show` for a window page and its bounded `Acts here`
list described in [One Door](ONE_DOOR.md#one-door-every-action).
The packet can also carry a source read (`ability.read`) of one of the agent's own
abilities that ranks among them (`AppActions.comesToMind`). Pages rank by meaning in
the same index as actions, using the same page ranking as `find`. The nearest matching
pages come before pages reached through the top actions. The section says how to call
what it names and when a read is due: live state is read, not remembered, and a fact
the context already gives (the local time, the user, recent life) needs no read. An
action it names is not named again in the authored ability listing of the same opening,
unless its listing row carries a last run that did not succeed.
What came to mind is traced as `context.parts`. A ranking failure is traced as
`context.parts.unavailable` and the turn continues.

`TurnRunner` starts the shared `LazyContextBox` while the program opens
for user-origin turns or turns verified by `isUsersTurn`. Other turns prepare on demand. A
fresh recall or app effect can read that same prepared context before any model call.

`ChatSessionScratch` holds the serving conversation's private working choice.
`chat.working_memory` accepts up to `ChatSessionScratch.workingMemoryLimit` characters and
clears on empty text. On a read failure
the turn names the unavailable choice and its owner. The
[recent record](EXPERIENCE.md#reading-the-agents-own-record) has its own conversation and steering
checks. The delivery commit records each recent-life line it delivered as an experience id and a
digest of its words on the user row's sent context metadata; a line delivered here unchanged is not
rendered again and gives its place to the next act.

### Recall unavailability

`TurnEngine` applies the cross-conversation recall policy before gathering. Active
context preparation errors fail the turn as context-load errors. If optional recall cannot be
read, the turn names each unavailable source with its cause and continues with the rest of the
working set. The recall trace distinguishes an unavailable semantic query, user core, direct
recall or REM pins from a successful empty selection.

`TurnEngine` withholds the optional intentions projection if the Desk
or the profile name needed for a waiting step cannot be read. It reports
`desk.intentions.unavailable` or `desk.intentions.person_name.unavailable` in the trace, owes
repair to the named source and continues unrelated conversation. A checked missing name uses
“the user.”

## 4. The provider request is assembled

`TurnStem` opens the selected program. `TurnEngine` runs the program's effects. The
shipped `step` builds its first model request from the stable persona and pins and the dynamic
context, recall and current moment. An attended thought whose no-op record stands can end on CPU.
Session history replay and recall strip protocol debris from saved assistant prose. Conversation
previews strip it when read for context. Stored transcripts keep their original words.
`AgentScreen` renders the
[shared recent-life reading](EXPERIENCE.md#reading-the-agents-own-record), and
`TurnEngine` adds its current-turn facts and the reasons that reached the turn. The
door catalog travels with the live request.

`TurnEngine` prepares context and the pending delivery writes before the model
request. Provider output or an accepted silent round earns delivery credit. A turn that
finishes on gathered context alone earns no provider delivery credit.

### How prompt caching reduces token cost

The shipped turn keeps stable persona and pins apart from the changing turn context.
`TurnEngine` carries those sections to the selected adapter. Cache handling belongs to
the adapter and depends on what the selected provider and codec accept, except on a route
whose cache reuses only an earlier request's whole input (the ChatGPT sign-in route): there
`ConversationPrefixSeeding` sets the request shape, ending the instructions with the turn's
fresh context and sending the user's words in their replay form, with the exceptions listed in
[Conversation context history](conversation-context-history.md#a-moments-context-is-sent-once).

`SentConversation` holds the last request sent for each Gemini API conversation. A new turn can start
with that request and reply, byte for byte, when the current history through the previous user
message accounts for every cached request row and the entire encoded assistant reply matches.
Where history differs, only a verified prefix can be reused. Agreement is judged on the history's
own rows before provider signatures are added. If replay adds bytes, the resulting history byte
count must fit within both twice the fresh history byte count and the full context-window value
from the model catalog. The ledger reads each prefix from its saved file under that data root's
`providers/sent/`. A missing file starts a fresh prefix. An unreadable or corrupt file reports a
replay error and stays on disk. Records written with the earlier agreement check still load.
Settlement saves the new prefix atomically and then trims that root to its eight most recently
modified entries. A failed save is logged and leaves the previous file in place. If trimming
fails, the ledger logs the failure and any remaining entries stay available.

### Measuring the work before the model

`SessionHistoryReader` selects replay from the current transcript read. Its shared decode memo
keys pure rows by exact UTF-8 input, with a 48 MiB key budget and least-recently-read eviction.
`HistoryRenderingMemo` holds the reusable render on its read result.

`ModelRoundKernel` measures the encoded request and remeasures after fitting.
`SessionRequestFit` (`SessionContextRequestBuilder.swift`) fits retained conversation turns through the
[conversation budget](conversation-context-history.md). `TurnToolResultPointers` fits retained
result pointers against the physical input limit.
[Turn resilience](TURN_RESILIENCE.md#8-conversation-tail-and-result-pointers) names the owners of
those limits and refusal.

`ContextStageTrace` distinguishes route dispatch (`provider.requestStarted`) from the HTTP
send attempt (`provider.httpRequestStarted`) emitted by `ProviderWire`. Join HTTP
headers and first body bytes by request ID. Parsed text (`provider.firstDelta`) is a separate
turn observation. Missing transport evidence leaves that interval unknown.

## 5. The model answers or requests a tool

`ModelRoundKernel` streams the selected provider through its `ToolCallCodec`.
`TurnEngine` feeds the round's words and calls to the selected program and runs its
returned effects. `ToolDispatcher` exposes `app` as the only always-on resident tool. The
[one-door contract](ONE_DOOR.md) owns input binding, Trust, batch behavior and results.
`ChatToolDispatchTracer` retains completion evidence and projects the provider view. A later
result can carry a [practice note](HABITS.md#h3--keep-what-repeats-not-what-happened-once).

`ChatTurnExecution` keeps the latest `LocalToolImage.roundImages` images delivered
through `LocalToolImage`, dropping the oldest as new ones arrive. This holds until
the turn ends, even if their pixels leave the provider's context.
`reply.attach` can materialize an image from that set and choose its path
for [reply delivery](ONE_DOOR.md#the-agents-calls-land).

An attached Desk continuation commits admission before dispatch. A refused
proposal leaves the prior pending effects intact, including any earlier
pending call whose identity the proposal would have reused. A parked refusal
keeps remaining work ready to return when Desk admits it, including after an
item or ancestor defer expires.

Words for the user stream as the provider writes them, including words
before a tool call. Mac chat, phone chat, Telegram and Slack keep those words in the
settled reply; successful settlement neither strips them nor folds them away.
A tool round whose only text is placeholder tokens (each beginning with `_`, as
`_fe1f`) or has no letter or digit at all (a lone `.`) said nothing, and the settled reply leaves it out. A round that wrote only a
`_…_placeholder`, other `_`-led tokens or bare tags (`<invoke_webhook>`) where its call belongs (no call, no words, not cut off at the output limit) is a malformed call: one format
correction, then the turn's honest failure, never an empty-reply error on the first.
Protocol markers and incomplete citations remain held only until they can be read
safely as prose. Once held text starts with a recognized protocol marker or
placeholder, new deltas accumulate without re-scanning the held suffix for
prose. A pure tool round has no words to display. Each valid parsed
round records `provider.roundOutput` with `round`, `proseCharacters` and
`toolCallCount`; these counts describe provider output, not transport delivery.
An unstarted round withdrawn by the arrival gate records `turn.proposalSkipped`
with its call ids and names, `reason: person_arrival` and `effects: none`.
Its completed prose stays before the arrival in context and once in the reply;
no tool-use blocks from that proposal enter the provider conversation.
Mac Chat uses digests of the proposal IDs to correlate step rows. Proposals
and paired never-run withdrawal receipts both read “Withdrawn before start · no effect.”

Claude subscription and Codex CLI end marker delivery at the parsed call
boundary. The reader drains to the provider's terminal event while trailing
text stays within its bound, preserving usage when the provider reports it.
A transport failure after the boundary ends the drain. The complete call
block settles as written. Cancellation still releases the stream.
On Anthropic `message_stop` with `max_tokens`, the adapter records the incomplete
request and passes an output-limit boundary to the stem. The stem keeps visible
prose and can dispatch complete proposals. The `reply_output_limit` observation
carries the cutoff into the next round. A spent run budget ends the turn with
the output kept.
On Anthropic `message_stop` with `refusal`, the trace records a failed call
even when there is visible refusal text. Its usage does not calibrate future requests.
The Claude subscription request omits empty text blocks. Messages with no
remaining content are omitted on the wire, retaining their source indices
for conversation-cache boundaries; saved transcript rows are unchanged.

A turn is alive exactly while its stream moves, and the user sees that
movement as it happens. Every provider byte is movement, words or not: a
thinking delta, held protocol text, and a call's input as it streams. Adapters
report a named call's input as `LLMMessageStreamEvent.callInput`; the stem's
stream loop (`moved` in `TurnEngine+StemModelRound.swift`) traces it as
`stream.tick` and publishes what is not already words on screen as
`TurnStreamEvent.writing`. The turn's presentation takes it as movement without
adding a step: a call being written is one `Writing <action> · <size>` line on every
face that shows the turn, ending with the next lifecycle step. A phone-originated
turn relays it as its `notice` progress; a Mac turn whose run the
[phone relay](mobile_companion.md#transport-architecture) admitted sends it as
`kind: writing`, and only an explicit terminal kind settles the phone's bubble.
The same evidence reaches a quiet line above another conversation's composer on
Mac, full Shotgun and phone, for every open turn: one that has made no call yet
(a line that only thinks) shows as `Thinking` or `Writing the reply`. Only the
turn's phase and call names cross rooms, never call arguments, conversation
words, notices, approval text or previews (`TurnCardReadout.movement`). This adds no turn owner, store or outcome clock.
Nothing here stops a stream: the provider's
[liveness boundary](TURN_RESILIENCE.md#4-provider-liveness) owns task completion
and network loss, and Stop owns the user's choice. A running step is movement.
While one runs, every place that shows the agent's state says what that step
is and how long it has run, and nothing presents the turn as stalled or quiet.
Between steps, after `TurnFace.movementNoticeAfter` without movement the card's
meta line describes that duration. A clock never changes its phase or decides a
turn's outcome. Mac turn status is projected off main into the shared `TurnFace`
at `FaceKey.turn(session:)`; every Mac turn reader draws that slot, and elapsed time
advances on the face without engine ticks. `TurnFace.answering` reads the held
turn's provider and model labels when the transport dispatches a request for a
visible reply. The model label uses the composer's catalog name for resident
chat and its model ID for helper chat. The attempt clears the label at
settlement, before a reconnect waits, and the next attempt reports its resolved
route. The label is transient and stays out of the persisted lifecycle. The
[face-feed contract](../Modules/NativeAgentCore/FACE_LINK.md) owns this boundary.

`TurnFace.plan` reads the calling turn's plan from its own `TurnPart` on the
live registration. [`turn.plan`](ONE_DOOR.md) publishes an edit through the
face refresh path and keeps at most one step doing. Settlement clears the
plan, including any unfinished steps, and adds no transcript entry for it.

A step is one thing with one identity from the moment it starts to the moment
it ends, and its row is that step. A call's use starts its step; its result ends
that same step by invocation or dispatch receipt ID. The reducer retains every
running step and the twelve most recent finished steps in start order. Only the
agent's acts are steps. A wait is a state of the turn, never a step: a notice, a retry, a provider
or network wait, thinking, stream progress, settled reply text and a working
transition change the turn's words, phase and line, never its steps. The reducer
is `TurnPresentationReducer` (`TurnPresentation.swift`); `TurnFace.Step` is the
row.

While a step runs, it is what the agent is doing: `TurnCardReadout` keeps the card
on it whatever the turn's phase, a stall included, and its clock reads the step's
own start and never says "no movement". Only Stop, a pending approval and a block
on the user speak over it. A turn that ended waiting on the user is an ending of
its own (`waiting_on_person`): never interrupted, never unknown; once its approval
is decided or ends, it reads as done. The card's states and words are owned by
`TurnCardReadout.swift`; the Mac draws them in the chat's turn line
(`Sources/NativeAgentFace/Transcript/TranscriptTurnLine.swift`), the same in Simple,
Advanced and the HUD; finished steps are fixed single marks in a capped trail, so the
line's cost never grows with the agent's work.

The session owns live delivery through `SessionTurnDelivery`, attached at the
shared structured turn boundary before preparation or work. A mounted recipient
(a Mac or phone stream, Telegram turn card or draft, Slack preview) registers for
the exact data root, session and run; its lease can retire only that mount.
Without one, the resident engine resolves the bound reply route through its
surface owner, or through `HumanConversationReader.readForSessionDelivery`, a
bounded backward read of the conversation's recorded human route. A missing row,
malformed newer row or exhausted window never supplies a destination.
A saved turn envelope keeps a differing delivery surface alongside its
provenance surface.
`SessionConversation.checkedKind` exempts a declared `builder`, `agent` or
`ephemeral` conversation, which has no human destination and creates no delivery
debt; unknown ownership or an unreadable index does not prove that exemption.
Explicit human replies keep the stricter latest-user-row rule in `read`. This
selection leaves the caller's completion route and authorization unchanged.
Telegram and Slack continuations reuse their delivery journals; no saved answer
means no inferred completion or invented reply. Fresh messages, untaken arrivals,
restart resumes, Desk continuations and approval follow-ups all enter this
boundary; an optional `progress` observer cannot substitute for or disable the
session's recipient. If a recipient or recorded route is unavailable, the turn keeps its
normal transcript settlement; absence is neither delivery nor a delivery failure.
`turn.deliveryAttached` records the outcome. Unavailable delivery retains an
exact-session/run `RepairOwed` claim; finding a recipient on a later run does not
settle it. A saved answer or verified silence settles that run's live-delivery
repair, including one saved by recovery, a failed or stopped run without an answer releases it, and the recorded
route owns any outstanding delivery. Telegram's
`surface.previewAccepted` records API acceptance, not a visible client render.

The user's retry at a Telegram or Slack door is three distinct things, each bound to
the conversation bound at that door, the original message and its requester (in a
Telegram private chat the chat is the requester; in Slack, the discussion's own key).
`/retry` continues only work proven interrupted: it ended stopped, failed or uncertain
with no answer kept, no run still in flight and no resumable checkpoint (in Slack, a
generation interrupted before its answer was saved). Work that is still active, waiting
on speech permission or resumable stays with its owner, and a kept or finished answer is
refused with the command that fits. `/retry resend` delivers a kept answer and may repeat
an unconfirmed part; Telegram rechecks its run, requester, destination and binding inside
the delivery lock. Telegram's `/retry again` (or `/again`) deliberately repeats work that
is not still active or held by its owner. Quarantined claims and claims stopped by a restore are never
candidates, and finding a kept answer writes nothing. In Telegram, sending the command as
a reply to a message names that message; otherwise the target comes from this
requester's durable claims in the bound conversation, and when several qualify they are
listed by time and kind (text, photo, voice, file), never by their words, for the user to
choose by replying. A Slack answer whose send was rejected waits on the user's
`/retry resend`: it holds no place in the inbound journal's admission limit, automatic
recovery leaves it alone, and that command is admitted even when the journal is full.

The context is prepared once at turn entry. Subsequent calls reuse the seeded
prefix and append results; only a changed turn-part system/tool offering or
an actual change to the fitted history window rebuilds it. Checkpoints, Trust,
tool execution, receipt persistence and result-triggered recall still precede the
next call. There is no extra delay to accumulate user-facing text; unsent
snapshots coalesce while a send is in flight. Telegram private chats use native
drafts; Telegram groups and Slack grow editable reply messages and settle those
same messages with the complete reply (`TelegramAssistantDeliveryDriver`,
`SlackReplyPreview`). Slack redacts preview text before clipping and masks
Slack tokens across saved reply parts while preserving delivery progress and
part identities. Slack checks current workspace and allowlist policy at dispatch
for previews, turn notices and final replies. A stopped or failed turn keeps its
spoken words: its saved row is an incomplete reply carrying that `terminalState`,
and a door that recovers it sends those words once, closed by its stop or failure
words. The turn never runs again. Durable delivery owners record possible creation
before touching the wire; missing acceptance never authorizes another post. A group preview alone is
not a completed answer, and final delivery joins any admitted preview send so an
older edit cannot overwrite the answer. Network delivery and a visible render
remain separate observations from model output.

On phone turns, the joined producer supplies the words and terminal state used
by live delivery and recovery (`ICloudIncomingTurnForwarder+Delivery.swift`).
For a terminal error without a saved reply, `iCloudBridge` must send or durably
retain a signed, publishable error envelope for the request, session, and phone
route before ingress finishes the request.
`surface.replyDeliveryStarted` precedes the send; it is not evidence that the
phone received it. Error and Stop envelopes with accumulated words mark their body
`partialReply`; a settled phone turn cannot be reopened by a later snapshot.

A direct answer can finish after one provider call. An action request enters
the tool loop:

1. Resolve the `app` action and its underlying dispatch identity.
2. Check current Trust policy, origin, file scope and domain requirements.
3. Execute, refuse or wait for an exact approval.
4. Return the result and available outcome evidence to the model.

Action arguments reach their action as written; each action reads an instant with
its explicit offset. The `app` result shown to the model renders whole UTC
instant values with the Mac's current offset, keeping fractional seconds. Traces,
dispatch records and repeat comparisons use the original result timestamps.

What Full Mac lets the agent do, and what still asks or stays the user's, is
stated in the [authority contract](ONE_DOOR.md#authority-and-receipts); peer
turns follow it too.

A call runs beside another only when its declared class is read and it is either
in the core or file-ops catalog bucket, `calendar.upcoming`, `reminders.due_today`
with its bundled `due-reminders` part, or a single `app` call to a certified
bundled read (`mail.recent`, `mail.search`, `messages.recent`, `notes.search`);
browser, other Mac integration, Mac control, system, shell, other `app` calls
(pages, `find`, batches, scripts, deeds, edited parts) and unplaced tools run
one at a time. Bundled reads can run in parallel only in a read-only round.
`git_diff` runs alone. Its Git subprocess disables optional locks and runs in a
sandbox that denies repository writes.

Provider-facing results are bounded only after their redacted body is retained,
up to `ProviderToolResultRecoveryStore.maxBodyUTF8Bytes`; a longer body's stored
text and reference both name the cut and omitted byte count. The steps of one
`actions` call share one answer's room, so a batch of `result.page` reads stays
within one answer and a read that does not fit keeps its place in `next_call`.
The initial provider reply for a retained batch joins section pages only when
the serialized reply fits within 48,000 bytes, including the step overview,
text previews, continuation and retention metadata.
`ProviderToolResultPage` and `ProviderToolResultRecoveryStore`
own this boundary for every tool, dispatch preview and context-overflow
pointer in the engine root's `tool_results/`. Program returns cross the helper transport whole; a script's or
part's journal keeps every step's answer privately for replay, and its receipt's
`calls` show each step's identity and outcome, never its raw result (the
[receipts law](ONE_DOOR.md#authority-and-receipts)). No helper prefix
bypasses retention.
`shell.run` and `shell.bash` carry captured stdout and stderr whole up to 256 KiB
per stream. A larger stream keeps its first 64 KiB and last 192 KiB at UTF-8
boundaries around an elision marker. The receipt sets `_truncated: true` when
either stream was cut.

A bounded view names `result_handle`, `full_result_retained` and `next_call`.
New handles bind the full redacted reply digest and original verdict, even when
retention cuts the reply. The paging call carries its page and read mode across
turns and relaunches.
When more search pages remain, the literal query is in `next_call.input.args`.
`result.page` reads that handle without running the action again. Producing
conversations are metadata, never body scope; an untrusted-steered turn can read
only handles produced by its conversation or, when it has no conversation, by
that turn itself. Other turns read any handle.
The handle holds the answer, not its source: when the answer said its source has
more, paging carries `source_continues` and never reads the source on. Page,
raw, query and section reading are owned by
`ProviderToolResultRecoveryStore+Paging.swift`. Dispatch traces keep the bounded
view's pointer in `receipt.result_recovery`; larger results keep this reference,
never a clipped body. Results stay for `ExperienceStore.detailHorizon`, pruned on
store. Reading on follows the answer's own `next_call`; no read position is kept
between calls ([one door](ONE_DOOR.md)).
Every store write structurally redacts parsed values and then redacts text,
in a 0700 folder with 0600 files.
Pruning deletes the saved file too; an aged-out remedy directs inspection of
affected state, never promises that file. Failed retention, an unavailable body or
an incomplete page reports its own failure, never an unretained prefix or a
verdict about the original action's effects. A retention failure keeps the
complete result in its caller's dispatch record.

The loop handles cancellation, each call's watch and malformed-call feedback.
A call whose wait is found dead, or that passes its own declared time, is
ended as Stop ends it and the agent reads why; the original tool owns its
actual receipt and checkpoint settlement. Native routes execute structured calls.
A completed native Anthropic round with no structured calls reads calls written
as markup with the same reader as the text-marker wire.
Text-marker routes admit their offered markers, and text-only routes execute
no calls. Malformed call batches are refused, and helpers share the
offered-descriptor admission before the gate chain. No schema-loading round is
needed between iterations.
[Turn resilience](TURN_RESILIENCE.md#3-tool-dispatch-deadline) owns this contract.
Claude subscriptions and Codex CLI carry `app` through text markers. The stable
marker floor includes the full JSON input schema; the changing catalog rides
with the current user block. An authored `app` effect enters the next request
as call markers paired with its result, using the same encoding as replay.
Codex's child tools remain disabled. Invalid or unsupported image input fails
the request explicitly. OpenRouter requires
endpoint support for the parameters on tool-bearing requests; if no endpoint can
carry them, NativeAgent reports the provider's error detail.

On the text-marker wire a call is read from what was written, not from how it
was tagged: tags only supply a name, and the JSON object after one is a call under
that name (an offered tool, a registered action ID, or `app` when no name
resolves and the object carries `action`, `actions`, `page` or `find`). Stream
framing and call extraction ignore quoted examples, including those inside a call block.
Arguments to admitted calls retain their original content, including literal
backticks. Code examples within an explanation remain answer text, and stray
call debris is removed from reply prose. A region that yields no call or holds
an unquoted object that is not JSON gets one format correction. A format
violation in the round right after a correction ends the turn with a provider
failure. Helpers get the same one correction. The CLI adapters run the first
closed call block and withhold later output.
The model's own result markup is never a call. A call written under an action's
own name is that action through `app`, run through the same gates; only a name
`app` has no action for is refused as not offered. Text markers use the same
object-argument validation as native calls: a malformed argument body stays
invalid and never becomes an empty app call. `ToolCallParser.swift` and
`TextMarkerCodec.swift` own the reading.

Explicit refusal and Stop receipts keep their typed outcomes even when an error
field explains them. The result's failure bit (`tool_result_is_error`) never
invents a status or replaces an owner status or remedy, and an empty error string
alone does not establish failure. An identical call claimed by a decided approval
returns the inbox-owned execution classification. Approval alone does
not turn a failed, timed-out or unknown execution receipt into success; the
result retains the card decision and says the action did not run again.
A returned tool result records what that owner observed; it does not establish
an unverified external effect.
Mac delegation activity takes its name from the originating agent-message
argument. Unknown contact handles and legacy calls use a generic agent label;
notice prose never supplies an identity.

Commitments enter My Queue through typed `queue.add` calls. The turn does not
infer durable work or timing from reply prose. Typed stopped-part receipts
retain their own-turn continuation, origin and reply route.

Source: `Resources/abilities/turn.js` (`step`, `stable`, `dynamic`),
`BodyRuntime/Turns/Execution/TurnProgram.swift` (event delivery and effect queue),
`TurnEngine+StemEffects.swift` and `TurnEngine+StemModelRound.swift` (effect execution),
`TurnEngine+ToolLoop.swift` (tool-loop support), `TurnSettle.swift` (late dispatch settlement),
`TurnEngine+DispatchSettlement.swift`,
`BodyRuntime/AppDoor/Dispatch/ProviderToolResultRecoveryStore.swift`,
`BodyRuntime/AppDoor/Dispatch/ProviderToolResultPage.swift` and
`DeskCore/TrustCenter/PeerTurnEffectPolicy.swift`.
The shipped program speaks a round's one standing deed result directly when it carries `say`. It
can also end on a clean, quiet closing result. Otherwise it can request the next round, or end
after the provider's words. [Turn resilience](TURN_RESILIENCE.md) covers failed or interrupted
streams.

## 6. The answer settles once

`TurnRunner` settles the produced answer or terminal failure and
records the terminal trace. For a recorded Stop, launch and manual recovery save the checkpoint's
prose before writing a missing terminal or retiring the checkpoint. The route owner handles delivery and its
acknowledgment through the [experience record](EXPERIENCE.md#delivery-and-face). The caller waits
for the [Stop settlement](STOP.md) even if the work was cancelled. Mac admission uses the same
terminal writer when a saved send stops before execution.
Mac checkpoint resume discards provisional intake when admission fails to persist.
Once the presentation lifecycle is open, transcript preparation failure settles
it from saved proof before releasing the session. Without that proof the outcome
stays unknown and recovery keeps the checkpoint owed.

When the program requests `after`, `TurnEngine` offers the exchange to the
[lived-moment owner](SUBCONSCIOUS.md#lived-moments). The structured settlement can also submit an
accepted input whose reply failed, stopped or could not be saved. It marks the absence of a
delivered reply. The after-turn decision can affect memory, cares and
[promises](INTENTIONS.md#promises-the-agent-makes) using the recorded evidence.

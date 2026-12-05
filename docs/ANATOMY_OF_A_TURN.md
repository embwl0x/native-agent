# Anatomy of a NativeAgent turn

This follows a resident turn from arrival to its durable answer. It identifies the owners of
admission, context, provider rounds, dispatch and settlement.

## 1. A surface admits the turn

A surface constructs a `Turn` with the run, session, origin, steering and evidence it can
establish. The same identity is carried through execution. Owner-specific per-turn state lives on
`NativeAgentCore.TurnPart` values. BodyRuntime's `TurnProgram` is the turn program runner.

`TurnAdmission` holds execution by data root and session and orders restored runs before newer
work. Mac chat enters through `MacChatTurnRuntime`, iPhone through `ICloudIncomingTurnForwarder`,
Slack through `SlackTurnIngress` and Telegram through `ChatSurfaceBackgroundWork`.
`SlackSocketModeLoop` owns Slack's transport.
`ClaudeBridgeMessageRuntime` admits contact and bridge requests. `MindStream` uses the same
admission for thoughts. `TurnAdmission.runAlone` gives non-joining work, including restored runs
and helper loops, its own place. Helpers use `StandingBotContinuity` with their own execution and
transcripts.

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

`SwiftNativeTurnEngine` saves and reads back the joined reading's identity, words and
attachments before retiring the arrival's checkpoint and asking the provider to answer it.
The reading turn answers for the joined arrivals, and their original doors suppress a second
reply. An unread arrival keeps its own admission.

## 2. The user message becomes durable

`SwiftNativeChatOrchestrationClient` owns resident turn acceptance and transcript writes. The
typed arrival distinguishes visible transcript input from hidden control or work input.
`TurnCheckpointWriter` retains the accepted run and the evidence needed to continue it. The
transcript owns conversation rows, and the [experience record](EXPERIENCE.md) owns `heard`,
`answer` and their outcomes. A durable input, a generated answer and acceptance by the delivery
destination are distinct observations.

## 3. NativeAgent prepares the working set in parallel

`SwiftNativeTurnEngine` reads the admitted model and route, persona, context, attachments, queue
and available actions. `NativeContextFlowRuntime` supplies the active context packet and its
generation. `context.expand` reads offered pointers from the generation held for the turn.
With Remember across conversations on, the Home glance summarizes today's indexed
conversation activity (`AgentScreen.daySoFar`). It gives the number of conversations
that moved, the counts for active doors (Mac chat, Telegram and agent bridges), the
lines to the agent and from it, and the span from first to last movement, and
names `app {page:"home", item:"today"}` for each conversation. Helper
conversations and the mind stream are excluded. The agent's own parts come to mind
the way memories do. The packet carries up to four read actions and two pages the ask touches (each page with
the page.show call that puts it on the user's screen when the window has that page, and the ids of up to eight of its acts, nearest the ask first), and the source read (`ability.read`) of one of its own
abilities that ranks among them (`AppActions.comesToMind`). Pages rank by meaning in
the same index as actions, using the same page ranking as `find`. The nearest matching
pages come before pages reached through the top actions. A matching item can make the
page read more specific, as in `{"page":"trust","item":"backups"}`. What came to mind is
traced as `context.parts`. A ranking failure is traced as `context.parts.unavailable`
and the turn continues.

`SwiftNativeChatOrchestrationClient` starts the shared `LazyContextBox` while the program opens
for user-origin turns or turns verified by `isUsersTurn`. Other turns prepare on demand. A
fresh recall or app effect can read that same prepared context before any model call.

`ChatSessionScratch` holds the serving conversation's private working choice.
`chat.working_memory` accepts up to 1,200 characters and clears on empty text. On a read failure
the turn names the unavailable choice and its owner. The
[recent record](EXPERIENCE.md#reading-the-agents-own-record) has its own conversation and steering
checks.

### Recall unavailability

`SwiftNativeTurnEngine` applies the cross-conversation recall policy before gathering. Active
context preparation errors fail the turn as context-load errors. If optional recall cannot be
read, the turn names each unavailable source with its cause and continues with the rest of the
working set. The recall trace distinguishes an unavailable semantic query, user core, direct
recall or REM pins from a successful empty selection.

`SwiftNativeTurnEngine` withholds the optional intentions projection if the Desk
or the profile name needed for a waiting step cannot be read. It reports
`desk.intentions.unavailable` or `desk.intentions.person_name.unavailable` in the trace, owes
repair to the named source and continues unrelated conversation. A checked missing name uses
“the user.”

## 4. The provider request is assembled

`TurnStem` opens the selected program. `SwiftNativeTurnEngine` runs the program's effects. The
shipped `step` builds its first model request from the stable persona and pins and the dynamic
context, recall and current moment. An attended thought whose no-op record stands can end on CPU.
Session history replay and recall strip protocol debris from saved assistant prose. Conversation
previews strip it when read for context. Stored transcripts keep their original words.
`AgentScreen` renders the
[shared recent-life reading](EXPERIENCE.md#reading-the-agents-own-record), and
`SwiftNativeTurnEngine` adds its current-turn facts and the reasons that reached the turn. The
door catalog travels with the live request.

`SwiftNativeTurnEngine` prepares context and the pending delivery writes before the model
request. Provider output or an accepted silent round earns delivery credit. A turn that
finishes on gathered context alone earns no provider delivery credit.

### How prompt caching reduces token cost

The shipped turn keeps stable persona and pins apart from the changing turn context.
`SwiftNativeTurnEngine` carries those sections to the selected adapter. Cache handling belongs to
the adapter and depends on what the selected provider and codec accept.

A provider whose cache extends only a whole earlier request (Google's Gemini API) is sent that
request back as the start of the next one. `SentConversation` holds, per conversation, the last
request as sent; a turn that follows a finished one begins with it and the reply, byte for byte,
then adds the new message. What is kept counts toward the measured request, never passes twice
the freshly built request or a third of the model's window, and is dropped for the fresh form
when the conversation's history no longer agrees with it. The last eight are kept under
`providers/sent/` in the data root, so a restart keeps the cache; agreement is judged on the
history's own rows, before any provider signature is added.

### Measuring the work before the model

`SessionHistoryReader` selects replay from the current transcript read. Its shared decode memo
keys pure rows by exact UTF-8 input, with a 48 MiB key budget and least-recently-read eviction.
`HistoryRenderingMemo` holds the reusable render on its read result.

`ModelRoundKernel` measures the encoded request and remeasures after fitting.
`SessionContextRequestBuilder` fits retained conversation turns through the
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
`SwiftNativeTurnEngine` feeds the round's words and calls to the selected program and runs its
returned effects. `SwiftToolDispatcher` exposes `app` as the only always-on resident tool. The
[one-door contract](ONE_DOOR.md) owns input binding, Trust, batch behavior and results.
`ChatToolDispatchTracer` retains completion evidence and projects the provider view. A later
result can carry a [practice note](HABITS.md#h3--keep-what-repeats-not-what-happened-once).

`ChatTurnExecution` keeps the latest eight images delivered through
`LocalToolImage`, dropping the oldest as new ones arrive. This holds until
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
The Claude subscription request omits empty text blocks. Messages with no
remaining content are omitted on the wire, retaining their source indices
for conversation-cache boundaries; saved transcript rows are unchanged.

A turn is alive exactly while its stream moves, and the user sees that
movement as it happens. Every provider byte is movement, words or not: a
thinking delta, held protocol text, and a call's input as it streams
(`input_json_delta`, Responses argument deltas, Chat Completions tool
fragments, and an open `<tool_use name=…>` block on either marker route). Adapters
report a named call's input as `LLMMessageStreamEvent.callInput` (its name,
its first 256 bytes, its size so far). The stem's stream loop ticks every
movement, words included, at most once a second per turn as a `stream.tick`
trace (`call` and `bytes` when a call is being written), and publishes what is
not already words on screen as `TurnStreamEvent.writing`, in order with the
turn's other progress. The turn's presentation takes it as movement (`lastMovementAt`)
without adding a step; a call being written is one line, `Writing <action> · <size>`,
on the Mac working card and the Work pane, and the Telegram progress face's action,
with an `app` call named by its action once the input names it. The line ends
with the next lifecycle step (the call's dispatch, reply words, a retry). A
phone-originated turn relays the line as its existing `notice` progress; the
Mac card of another door's turn reads the same `stream.tick`. A resident turn
begun on the Mac uses its engine's DeviceSync to send that line through the
[phone relay](mobile_companion.md#transport-architecture) as `kind: writing`
under the turn's run id if the relay admitted the run. The phone draws the
working line on that run's bubble. Only an explicit terminal kind settles the
bubble. The relay coalesces unsent movement and an ending replaces it.
The same presentation evidence also reaches a quiet line above another
conversation's composer on Mac, full Shotgun and phone. The first call-writing
or tool-start event makes it eligible; a thought with no calls stays silent
outside its room. It opens the working session, retains Stop and disappears on
the owner's terminal event. Only call-name movement crosses rooms, never call
arguments, conversation words, notices, approval text or previews. The Mac
publishes the turn face in `work_activity.json`. The phone accepts the
snapshot for its current pairing. If `turnSessions` is absent, the phone
keeps the last turn face it accepted for that pairing. This adds no turn owner,
store or outcome clock.
Nothing here stops a stream: the provider's
[liveness boundary](TURN_RESILIENCE.md#4-provider-liveness) owns task completion
and network loss, and Stop owns the user's choice. A running step is movement.
While one runs, every place that shows the agent's state says what that step
is and how long it has run, and nothing presents the turn as stalled or quiet.
Between steps, after 20 seconds
without movement the card's meta line describes that duration. A clock never changes
its phase or decides a turn's outcome. Mac turn status is projected off main
into the shared `TurnFace` at `FaceKey.turn(session:)`; the card, Work pane,
presence and other Mac turn readers draw that slot. Elapsed time advances on
the face from the start date (a running step's own start), without engine ticks. The
[face-feed contract](../Modules/NativeAgentCore/FACE_LINK.md) owns this boundary.

A step is one thing with one identity from the moment it starts to the moment
it ends, and its row is that step. The presentation reducer numbers each step in
its turn as it starts. A call's use starts its step; its result ends that same
step, updating it with the finished words and outcome rather than adding
another. A result meets its use by the call's shown name in arrival order, the
pairing `ShownToolNames` already gives results, so parallel calls keep their
own steps; another door's turn pairs its `tool.dispatch` begin and end, and the
Telegram card its tool use and result, the same way. A result whose start has left the kept steps stands as one finished step.
Only the agent's acts are steps. A wait is a state of the turn, never a step: a notice, a
retry, a provider or network wait, thinking, stream progress, settled reply text
and a working transition change the turn's words, phase and line, never its
steps. Mac turn activity notices use this lifecycle presentation, without toasts.
A call with no words of its own takes its shown name read as an act
(`Running a command`). Up to twelve steps are kept, evicting the oldest finished
step first. `TurnFace.Step` carries
the step's id (its turn and number), its words, its outcome, its start time and
whether it is running: started, not ended, in a turn not yet terminal. The
running step is a row like the others; the Work pane's Steps page keys each row
by that id, marks a running row `running` (a small spinner, no clock of its own),
and reads the steps apart from its line, so a clock or `Writing …` tick redraws
the line and never a row.

While a step runs (the newest step still running), it is what the agent is doing.
`TurnCardReadout` keeps the card on it whatever the turn's phase, a stall
included: title `<name> is working`, the step's words, the working tone and
live dot, and a clock that reads the step's own start (`Clock.stepStartedAt`)
and never says "no movement". Only Stop, a pending approval and a block on the
user speak over it. The turn's line, the Work pane's pill, Simple's presence
line and the cross-room movement line say the same step. The turn card has five
states, the same in Simple and Advanced:

- **Working**: the dot, `<name> is working`, the step's words, and its elapsed
  time on the right.
- **Long step**: once the step has run 30 seconds (`TurnFace.longStepAfter`),
  the title is `<name> is still on it`, a thin indeterminate accent line runs
  under the step (it holds still under Reduce Motion), and the card says "This step is
  taking a while. Stop ends it." The title turns by one redraw at that moment;
  nothing is posted for it.
- **Steps**: above the current line, this turn's last finished steps, newest at
  the bottom, at most three, each a tick (a cross for a failed or refused one, a
  dash for an unconfirmed one) and its finished words, set off from the current
  step by a hairline. Older steps are not shown; rows are fixed single lines, so
  the card's cost never grows with the agent's work.
- **Waiting on you**: a pending approval or a block keeps its own words. A turn
  that ended waiting on the user (its reply's `terminalState` is `waiting`)
  is an ending of its own, phase `waiting_on_person`: never interrupted, never
  unknown. Its card reads `<name> is waiting on you` with the ask's words (after
  a restart, "The next move is yours."), in the quiet tone with no dot; an
  undecided approval owns the card's words. A turn can wait without an approval.
  Once its approval is decided or ends, the turn reads as done.
- **Done**: the card goes away unless an approval still owns it and its words.
  The transcript folds the reply's tools into one row.

The session owns live delivery through `SessionTurnDelivery`, attached at the
shared structured turn boundary before preparation or work. A mounted Mac or
phone stream, Telegram turn card/draft, or Slack preview registers its recipient
for the exact data root, session and run; its lease can retire only that mount.
Without a mounted recipient, the resident engine resolves the bound reply route
through its surface owner. An absent route or a bridge's `caller-result` completion
route resolves the conversation through `HumanConversationReader.readForSessionDelivery`: its recorded
Mac source identifies local transcript presentation even after a bridge row has
arrived; remote delivery uses the latest recorded human reply route, looking past
explicitly peer/mechanical user rows such as a bridge input already saved by enqueue.
An unmarked user row without a valid route still makes remote delivery unavailable;
the index supplies local presentation without reading history. Remote provenance
uses one backward read of at most 2,048 physical rows and 1 MiB, regardless of
total transcript size. A missing row, malformed newer row, or exhausted window
never supplies a destination.
Before that destination read, `SessionConversation.checkedKind` identifies a declared `builder`, `agent` or `ephemeral` conversation as
having no human destination. Without a mount or explicit reply route it creates no delivery debt. Unknown ownership or an unreadable index
does not prove that exemption; unavailable human delivery retains its repair obligation.
Explicit human replies retain the stricter latest-user-row rule in `read`.
This selection leaves the caller's completion route and authorization unchanged.
Telegram and Slack continuations reserve/reuse their existing
delivery journals and hold their processing claims until preview publication joins.
Recipient retirement asks the same journal's recovery path to settle the canonical
saved answer; a caller need not remember a separate final send. Existing outer
approval/restart settlement reads that journal's idempotent verdict. No saved
answer means no inferred completion or invented reply.
Phone continuation snapshots and terminal delivery use the same live run correlation.
Unmounted Mac replies draw in the canonical transcript facade's streaming state.
Main and detached transcripts and Shotgun subscribe to the session owner's
streaming row by identity; a Mac send's busy reservation or a previous turn's
settled lifecycle cannot suppress that row's live text.
Fresh messages, untaken arrivals, restart resumes, Desk continuations and approval
follow-ups all enter this boundary. The optional `progress` argument is an additional
observer; it cannot substitute for or disable the session's recipient. The old
Telegram/Slack handler-to-chat sink parameters and Mac restart sink forwarding
are removed. If a recipient or recorded route is unavailable, the turn keeps its
normal transcript settlement; absence is neither delivery nor a delivery failure.
`turn.deliveryAttached` records the selected recipient or its unavailability, or `recipient: not-needed` with `required: false` for a conversation
without a human destination.
Unavailable delivery retains an exact-session/run `RepairOwed` claim with
operation `session.delivery:<session>:<run>`; saving the transcript or finding
a recipient on a later run does not settle that debt. Recovery must deliver
that run's saved answer to its proven destination without repeating its work.
Telegram's `surface.previewAccepted` records successful draft/message API acceptance
with `characters` and `previewKind`; it is not evidence of a visible client render.

The context is prepared once at turn entry. Subsequent calls reuse the seeded
prefix and append results; only a changed turn-part system/tool offering or
an actual change to the fitted history window rebuilds it. An unchanged fit
keeps the existing seed and its bookkeeping on the first call and later rounds.
Checkpoints, Trust, tool execution, receipt
persistence and result-triggered recall still precede the next call. There is
no extra delay to accumulate user-facing text: the phone hands each nonempty
delta to a retained transport mailbox as a full snapshot, replacing unsent
snapshots while an admitted send finishes. The Mac publishes the first changed
snapshot immediately and coalesces later frames. Telegram private chats use
native drafts; Telegram groups and Slack publish editable reply messages while
tools run, then settle those same messages with the complete successful reply.
A failed/stopped turn keeps its spoken group/channel words beside its failure
notice or stopped card. A private chat's draft expires, so the saved row keeps
them: a stopped or failed turn's row is an incomplete reply carrying that
`terminalState`. When a door recovers it (a resident turn's settlement, a
Telegram claim after Stop, a live failure's notice, restart), Telegram and Slack
send its words once, closed by that door's stop or failure words, over any
preview; the phone marks them `partialReply`. The turn never runs again, and an
engine restart hands them to the door's journal, not the generic reply
lifecycle. First words have no accumulation delay. Unsent snapshots coalesce
while a preview send is in flight. Durable delivery owners retain created message
IDs and possible creation before touching the wire. Missing acceptance never
authorizes another post. A group preview alone is not a completed answer: restart recovery needs
the canonical saved reply before settling it. Final delivery joins any admitted
preview send so an older edit cannot overwrite the answer. Network delivery and
a visible render remain separate observations from model output.

On phone turns, the joined producer supplies the words and terminal state used
by live delivery and recovery. `surface.replyDeliveryStarted.characters` counts
the words handed to terminal transport. Its timestamp precedes that send; it is
not evidence that the phone received it. An admitted optional snapshot settles
alongside terminal delivery, with both joined before the forwarder exits;
the final send does not wait for that optional network round trip.
Error/Stop envelopes with accumulated words mark their body `partialReply=true`.
The phone applies that text before recording failed/incomplete lifecycle evidence
and resolving the correlation, even when no placeholder or snapshot arrived.
An empty/unmarked terminal body preserves any local partial text; later snapshots
cannot reopen the settled turn. This requires the updated phone companion as well
as the Mac app.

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

Full Mac gives the agent autonomy, including app actions otherwise marked as the user's.
Explicit blocks and actual platform access still apply. macOS privacy
permission resets ask the user first. Peer turns follow the
[authority contract](ONE_DOOR.md#authority-and-receipts).

A call runs beside another only when its declared class is read and it is either
in the core or file-ops catalog bucket, `calendar.upcoming`, `reminders.due_today`
with its bundled `due-reminders` part, or a single `app` call to a certified
bundled read (`mail.recent`, `mail.search`, `messages.recent`, `notes.search`);
browser, other Mac integration, Mac control, system, shell, other `app` calls
(pages, `find`, batches, scripts, deeds, edited parts) and unplaced tools run
one at a time. Bundled reads can run in parallel only in a read-only round.
`git diff` of the working tree runs alone because it can rewrite `.git/index`.
Provider-facing results are bounded only after their redacted body is retained,
up to a 4 MiB head; a longer body's stored text and reference both name the cut and omitted byte count.
The steps of one `actions` call share one answer's room: a `result.page` read
inside a batch reads its first page whenever that fits, joins further pages only
within an even share of what is left, and when nothing fits is not read and keeps
its place in `next_call`; and each such continuation names its own page,
so a batch of reads stays within one answer (long step names aside: they are added after the room is counted).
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

A bounded view names `result_handle`, `full_result_retained` (false when a tail was cut) and
`next_call`. The model's first view can show oversized text fields' paths and
their head and tail in `text_previews`. The handle retains the text between
those excerpts. `result.page` reads that handle across turns, including after
relaunch. Producing conversations are metadata, never body scope; only an
untrusted-steered turn is restricted to handles its own conversation produced,
using the automatic-recall predicate. Other turns read any handle. `page`
is the zero-based page offset, `raw:true` reads exact UTF-8 bytes, `pages`
joins that many pages in one answer up to what one inline result holds (omitted,
a read joins as many as that holds and an explicit raw read takes one; a long
line takes a page of its own, a longer string is read as ordered pieces that
join back to it exactly, and `page` in the answer is where it started), and
`next_page` or `continue:true` advances without running the action again.
A `query` returns where it is, not everything around it. It is first the
phrase as written (trimmed, case aside); only when that phrase is nowhere in
the result is a query of several words read again as its separate words, and
`query_read_as` (`phrase` or `words`) and the detail say which it did. From
each section that holds the phrase, or every word (a term cut by the seam
between two pieces still counts), one row per line holding a term (its first match),
with its `path`, its `line` (where the value has no lines, an `offset`), the
line itself or a bounded window of a long line around the match, the
adjacent line on each side, and `section_page`, the page of a reading without
query that shows the whole section. Rows fit a page by their serialized
size, separators included. A search reads only as far as the page asked for
and goes on from there on the next read, so its work follows the bytes it
reads. Without a query, sections come whole and join back to the result
exactly.
The handle holds the answer, not its source: when the answer said its source
has more (`has_more` with `next`), every page and the end of reading carry
`source_continues`, whose `next_call` reads the source on; paging never does.
In sections, a value's small fields come before its bulk, so a source's own
state never trails its content. Dispatch traces keep the bounded view's
pointer in `receipt.result_recovery` even when their result preview is
bounded. In-turn and standalone traces share one writer. Traces inline up to 8,000 bytes using
the trace envelope's same constant; larger results keep this reference, never a clipped body.
The result survives whole-row summarization, whose row allowance includes JSON escaping.
The life packet claims a whole result only after opening its body; missing old handles keep gap words.
Handles distinguish tool and exact content. Results stay for `ExperienceStore.detailHorizon` (7 days), pruned on store;
only read positions belong to a turn. Every store write structurally redacts parsed values and then
redacts text, in a 0700 folder with 0600 files. Pruning deletes the saved file too; an aged-out remedy
directs inspection of affected state, never promises that file. Failed retention, an unavailable body or an incomplete page reports
its own failure, never an unretained prefix or a verdict about the original
action's effects. A retention failure keeps the complete result
in its caller's dispatch record; model delivery marks the projection error.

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
marker floor includes the full JSON input schema. The changing catalog rides
with the current user block. Codex's child tools remain disabled. The
adapter passes admitted image blocks to each fresh CLI invocation with
`--image` and labels their positions in the flattened prompt. Invalid or
unsupported image input fails the request explicitly.
OpenRouter requires endpoint support for the parameters on tool-bearing requests.
If no endpoint can carry them, NativeAgent reports the provider's error detail.
OpenRouter does not confirm individual schema keywords after endpoint translation.
The current user block carries the canonical input schema for `app` alongside
the native tool declaration.
Code examples within an explanation remain answer text. Bare call-attribute
lines, dangling call openings, a line that is only a bare tag (`<invoke`, `<window>`),
a line that is only a closing call tag that lost its `<` (`/function_calls>`), and a line that is only a snake_case tag,
with or without an attribute and its closing tag (`<invoke_from_user_check>`,
`<parameter_name="action">browser.status</parameter_name>`), are removed from reply prose. A resident
reply that consists solely of `app` or a registered action ID with an argument
object in an unrecognized call format gets one format correction. This includes
tuple, function, fenced and XML-style text. A format violation in the round
right after a correction ends the turn with a provider failure; a round that
reads cleanly in between clears it. On the text-marker wire a call is read from what was written, not from how it was tagged: the
tags are read only for a name. The call region begins at the first line, outside quoted code, that opens with a tag
naming `invoke`, `parameter`, `tool_` or `function_call`, or at a complete `<tool_use …>`, `<invoke name=…>` or
`<function_calls>` opening; everything before it is the reply's words. Inside the region each JSON object that follows
a tag is a call under the name written nearest before it: an offered tool or a registered action ID, or `app` when no
name resolves and the object carries `action`, `actions`, `page` or `find`. `<parameter>` values, and an object named
`args`, `input` or `arguments`, are fields: fields that carry `action`, or follow a name, make one call per `<invoke`
opening. An object is read as JSON, so nothing inside a string can end it. Nothing after the model's own result markup is a call. A region that yields no call,
or holds an object that is not JSON, is refused with one format correction. Both the
Claude subscription and Codex CLI adapters recognize the first closed call
block locally and withhold later output. A standalone call on its own line is
a round of one. The model's own result markup outside a call is refused.
Legacy invoke parameters declared as strings retain their literal text.
A native Anthropic call written as markup is read the same way. On both wires the
object of a registered action marker becomes `app.args`. A broken call opening
after prose gets the same format correction. Helpers also get one correction
for malformed call markup before a repeat in the next round ends the run.
A call written under an action's own name
(`desk.read` instead of `app` with that action) is that action through `app`,
run through the same gates; only a name `app` has no action for is refused as
not offered. Explicit refusal and Stop receipts keep
their typed outcomes even when an error field explains them.
The result's failure bit is carried in JSON as `tool_result_is_error`, without
inventing a status or replacing an owner status or remedy. Messages also
carries native `is_error`. Request sizing counts the encoded receipt. The
text-marker carrier names the call ID and uses JSON string escaping to keep
literal result text recoverable without admitting it as protocol markup.
Text markers use the same object-argument validation as native and bare-JSON
calls. A malformed argument body remains invalid for resident and helper
dispatch; it never becomes an empty app call.
Waiting and failure projections read the same exact outcome classifier,
including the adapter's single result wrapper; an empty error string alone
does not establish failure.
An identical call claimed by a decided approval returns the inbox-owned
execution classification and corresponding error bit. Approval alone does
not turn a failed, timed-out or unknown execution receipt into success; the
result retains the card decision and says the action did not run again.
A returned tool result records what that owner observed; it does not establish
an unverified external effect.
Mac delegation activity takes its name from the originating agent-message
argument. Unknown contact handles and legacy calls use a generic agent label;
notice prose never supplies an identity.
Retained tool-response paging represents empty content as one empty raw page,
with both byte boundaries present and no read past the end of the page table.

Commitments enter My Queue through typed `queue.add` calls. The turn no longer
infers durable work or timing from reply prose. Typed stopped-part receipts
still retain their own-turn continuation, origin and reply route; existing
queue records are untouched.

Source: `Resources/abilities/turn.js` (`step`, `stable`, `dynamic`),
`BodyRuntime/ChatTurnRuntime/TurnProgram.swift` (event delivery and effect queue),
`SwiftNativeTurnEngine+StemEffects.swift` and `SwiftNativeTurnEngine+StemModelRound.swift` (effect execution),
`ChatOrchestration+ToolLoop.swift` (support and settlement),
`SwiftNativeTurnEngine+DispatchSettlement.swift`,
`BodyRuntime/ChatToolRuntime/ProviderToolResultRecovery.swift` and
`DeskCore/TrustCenter/PeerTurnEffectPolicy.swift`.
The shipped program speaks a round's one standing deed result directly when it carries `say`. It
can also end on a clean, quiet closing result. Otherwise it can request the next round, or end
after the provider's words. [Turn resilience](TURN_RESILIENCE.md) covers failed or interrupted
streams.

## 6. The answer settles once

`SwiftNativeChatOrchestrationClient` settles the produced answer or terminal failure, keeps
partial output and records the terminal trace. The route owner handles delivery and its
acknowledgment through the [experience record](EXPERIENCE.md#delivery-and-face). The caller waits
for the [Stop settlement](STOP.md) even if the work was cancelled.

When the program requests `after`, `SwiftNativeTurnEngine` offers the exchange to the
[lived-moment owner](SUBCONSCIOUS.md#lived-moments). The structured settlement can also submit an
accepted input whose reply failed, stopped or could not be saved. It marks the absence of a
delivered reply. The after-turn decision can affect memory, cares and
[promises](INTENTIONS.md#promises-the-agent-makes) using the recorded evidence.

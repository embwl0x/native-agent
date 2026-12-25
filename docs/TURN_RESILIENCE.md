# Turn resilience

Who acts when a turn fails, falls quiet or stops partway through: the program, the watched call, the
provider, the fitted request and the checkpoint.

## Turn-program failure

`TurnProgram` tells program faults, helper faults, Stop and storage failures apart. Program and helper
faults enter the [North Star recovery exception](NORTHSTAR.md#clause-2--no-theater-alive-means-real):
recovery checks the selected source under the store lock, commits any replacement before use and rebuilds
the turn from its log. A usable source selected meanwhile can win. Before stepping, a resume checks the
saved log's opening message, row shapes and the event fields replay needs. Invalid replay rows, missing or
unreadable required storage, failed recovery writes and exhausted sources stay failures. Optional hearing
keeps its [boundary read](ANATOMY_OF_A_TURN.md#an-arrival-joins-a-running-turn).

<a id="3-tool-dispatch-deadline"></a>

## Tool dispatch deadline

`CallBound` watches a dispatch through `TurnDeadline` and `OperationDeadlines`. Progress renews the watch,
and a declared human wait pauses it. After 60 seconds of silence it asks the dependencies whether they
live. A human wait or a live dependency keeps the call open; confirmed death ends it when nothing reports
life; no answer leaves it open with a notice and Stop.

A declared time is a separate wall-clock bound: the admitted `timeout_seconds`, `timeout` or `wait_seconds`
plus 30 seconds to settle. Its expiry, or confirmed death, cancels work under the [Stop law](STOP.md) and
returns `execution: attempted`, `effects: unknown`. `TurnEngine` keeps the separate settlement task, and
`TurnSettle` records a late result under the original dispatch identity: read it from the
[record](EXPERIENCE.md#reading-the-agents-own-record) and reconcile an uncertain effect with its owner.

<a id="4-provider-liveness"></a>

## Provider liveness

`ModelRoundKernel` reads the stream through the selected adapter, whose events carry evidence of progress.
`CallLife` can show a running request while it produces no text. The Codex adapter records
`codex.reply.produced` at stdout settlement and `codex.process.exited` at process exit; one can stand while
the other is pending.

**A request that is not answered is asked again until it is answered.** That is one rule for every request
the agent makes (`ProviderRecovery`): the main conversation, a helper, a thought, a part's `model.call`, a
memory judgment, a dream. A dropped connection, a network that is down and an overloaded provider are all a
request without an answer, however far the provider had got with it. The next ask waits one second, doubling
with each unanswered ask up to a minute, or the time the provider asked for when that is longer, and never
goes out before this Mac has a network. Before each remote attempt, including the first,
`ProviderRecovery` waits for a path before the adapter prepares credentials or the request body.
After a connection or retry wait, the request passes the current account’s holds again.
That account receives the answer or refusal.
Loopback servers work offline. A one-shot check reports a missing path immediately.
A network or proxy sign-in response (511 or 407) or a web page in place of a successful remote
model response or token renewal gets connection advice and the same pacing. A page proves
neither a working account nor a rejected one. A secure connection failure keeps its cause.
An answer starts the pace over. Only the caller's stop or a spent
token budget ends it. Going to sleep ends open requests as offline (`MacSleep`, `NetworkSense.sleeps`), and
they are asked again at wake. After a minute of lost connectivity the resumed conversation
gets one `HeldNote` with the elapsed wait and the Mac’s current date, time, offset and zone.
Each attempt takes the current line after the wait. Settlement keeps it once.

**An account that says not now holds everything asked of it.** A usage limit, a sign-in that ran out, missing
billing, a model no longer offered and no account at all are one thing, a `ProviderHold`, and `ProviderHolds` is its
one owner, saved in `llm/provider_holds.json`. Every request passes it first. Behind a hold it waits without calling,
inside the same turn, so the turn is neither failed nor over: Stop ends it, a restart resumes it from its checkpoint
behind the same hold, and the turn that goes on has the id it began with.

- The first no with a time stands for the whole account until that time. Without a time, one ask knocks for all, at
  the pace above. A sign-in or a model waits for the new sign-in or the new choice, and a new ask of the user's
  knocks once. A spent plan window, balance, key limit or billing can lift before its time, by a reset, a top-up
  or a larger plan, so what waits on it knocks once an hour and a new ask of the user's knocks at once.
  A spent ChatGPT plan window belongs to the sign-in across direct and Codex requests.
  Another refusal of that window without a time leaves the first time in place.
  Other refusals stay with the route that received them.
- The time lets one request through. An answer clears the hold for that model. A different sign-in or key releases
  the old account's hold. A token renewed for the same account keeps a usage hold. The user's asks go first.
  When the choice changes, the turn goes on from its last step with the new one. Nothing changes the choice by itself.
- An ask on another account runs freely, and once a model answers on a held account the hold covers only the models
  that were refused. If a model is missing from the catalog, its return releases only that model’s wait.
- The waiting line opens Providers on the Mac. Both name what the provider reported, such as insufficient balance,
  the key's limit, budget in use by other requests, traffic or a spent plan window. Missing evidence leaves the
  reason unknown. A reported reset, a requested pause and the agent's next try each say which time they give.
  A stream event’s numeric HTTP error code carries the same meaning as a response status.
  A plan refusal carries its reset in an HTTP error or a stream event. When a spent window also names a pause,
  the agent waits for both and shows the reset separately if the next try is later. None promises an answer.
  The trace keeps `account.waiting` with `account`, `cause`, `since` and, when known,
  `reason`, `reset` or `retryAfter`, the hold boundary `until` and the next attempt `next`. After a minute the
  resumed request carries duration and reason in the one `HeldNote`.

A refusal or a rejected request is an answer and goes to the turn at once. Testing a connection asks once, since
whether it answers now is the question.

Every independent stem (the main conversation, a helper's, a part thought, an ephemeral tool turn) takes one
recovery when it begins and carries it on its call (`LLMCall.providerRecovery`) through all its rounds. A call
outside any stem gets its own (`LLMCall.answered`). `ProviderStreamGuard` asks again itself while nothing of a
reply has arrived. Once words or calls have, their owner decides what stands and asks again: `TurnEngine` and a
helper's run keep the prose, a stem also runs its complete proposals, and a caller that wants one whole reply
starts it over.

Each ask writes its own `llm.call` receipt before the next one, a pre-decode failure and a cancellation included.
A request that never left this Mac (the host could not be found or connected to, or this Mac was not connected)
writes none and counts as no attempt against a token budget; one the provider answered with a redirect was sent.
Each wait is in the trace as `provider.reconnecting` with the cause and the number of the ask that follows, and the
turn shows it as a retry until the next ask, which is thinking again. When the
token budget refuses the next ask, the unanswered one's failure surfaces and the budget keeps its charge. Only the
caller's stop or task cancellation ends as cancelled. Recovery that cannot continue reaches the program as
`provider_failure` or settles as failure. The user sees the plain description ("The model returned an unreadable
response; try again."); the diagnostic, its code and its remedy ride the event as `detail`, `code` and `remedy`.

**An empty reply.** `TurnEngine` accepts a clean terminal without text or calls only when the call admits silence: an
attended thought or an eligible closing round. After tool rounds, the first empty terminal is asked once what came of
the work (`.unanswered`). Any other is an empty completion (`emptyCompletion`, code `provider_empty_completion`), from
every adapter, counted in `emptyReplyRoundCount` from the turn's recorded events, so a resumed turn and a recovered
terminal read the same count. Emptiness is judged on the provider's raw text: only whitespace is empty.

**A malformed reply.** Non-empty text with no answer or call in it, a placeholder or tool-call markup alone, is
malformed whatever silence the call admits: the first such round is a format correction, a repeat fails as a malformed
response, and it teaches no closing outcome.

**A draft too large.** An unfinished structured tool input or open text call past the
[draft budget](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool) ends that round before dispatch. The first
gives the agent a `tool_draft_limit` observation, which copies no unfinished arguments: it can finish from what it has
or propose a smaller action. Words already released and earlier receipts stay. `draft_bytes` in the checkpoint log keeps
a restart from resetting the correction. A second breach ends the turn with an explicit failure. Helpers have the same
single correction.

A missing terminal, a refusal and an incomplete boundary keep their own outcomes. A whole-reply call (`complete`) that
ends on a refusal fails as a typed refusal whose record holds that outcome and the byte count, never the words.
DeepSeek's `insufficient_system_resource` and `aborted` stream terminals are an overloaded provider and release no tool
calls from that attempt.

<a id="8-conversation-tail-and-result-pointers"></a>

## Conversation tail and result pointers

Two limits hold a request. The input budget is the smaller of 200,000 tokens and the physical allowance (model window
minus response allowance). [History fitting](conversation-context-history.md#the-conversation-is-held) measures used
result replacements first. If history must move, each checkpoint gets the whole results first.
A warm append keeps both when reading the prefix costs less than rebuilding what would survive.
The physical allowance decides refusal. When the exact
[prepared request](ANATOMY_OF_A_TURN.md#measuring-the-work-before-the-model) would pass it, `TurnToolResultPointers` lets
the model's kept thoughts go, then puts handles in place of kept results (`ProviderToolResultPage`), oldest first, then
releases the oldest pictures. A request that still does not fit fails visibly.

<a id="9-process-continuation"></a>

## Process continuation

`TurnCheckpointWriter` saves accepted work, the admitted model route, current conversation state, started effect
identities, the [job IDs still outstanding](EXPERIENCE.md#a-result-notice-is-for-a-result) and the turn-program journal.
A thought of the agent's own that had no delivery route resumes with none;
every other turn resumes as saved.

**Which turns resume.** `AbandonedTurnReconciler` looks at every kept checkpoint and every accepted turn without a terminal:

- A checkpoint with a recorded Stop, or a stop reason from an earlier data-root life, is settled as stopped
  ([Stop](STOP.md#keep-the-landed-evidence)).
- A settled terminal permits only settlement: its owed records, delivery of a saved reply, retiring the checkpoint.
- A checkpoint with neither resumes. A Mac message still marked waiting, with its matching input
  and no reader or execution, has no acceptance trace to expire. Recovery checks the saved input
  again inside admission and binds it there. An execution whose trace has aged out ends as stopped
  (`trace_expired`) at launch or on `turn.reconcile`.
- A checkpoint that does not decode or holds another turn's identity is set aside and its turn ends as cut off
  (`turn.failed`, `unreadable_checkpoint`); an accepted turn with neither checkpoint nor terminal ends the same way
  (`no_checkpoint`).
- Evidence that cannot be read leaves the checkpoint owed.

A cut-off turn whose checkpoint is still held is [a fault](EXPERIENCE.md#a-fault-is-read), `turn.checkpoint:<turn>`, with
`turn.reconcile` as its remedy. Orphaned session state expires only after a checked scan finds no remaining checkpoints.

**How one resumes.** `TurnContinuationRuntime` enters `TurnAdmission` and hands replay to `TurnRunner`; a helper's turn
enters through `BotRunner`. A saved reply can satisfy recovery without another provider call. The checkpoint's provider,
model, Think level and service tier are used, through the same routing check a live turn passes, and an inadmissible route
fails with the routing reason. Google and DeepSeek also check the request's API key at dispatch. Replaying the program's
events rebuilds its state; a regeneration keeps its saved question and answer row IDs, and a thought its recorded care wakes.
`TurnEngine` requires the execution-time `ranCall` identity on a saved tool receipt.
The receipt keeps the tool name even if the redacted arguments exceed 4,000 characters or their encoded form still
contains sensitive text. It marks those arguments as truncated or redacted, respectively.

A saved reply selection is restored in its place when its kept copy still matches its digest, or, for a picture the turn
made, when the file is still among the generated images. Any other goes through the attachment fence again and carries no
turn-image provenance.

**What the agent is told.** The resumed conversation shows saved calls and their results in order, in the serving
provider's live format. The program gets a `resumed` event and can decide about work that never started. The restart
observation names landed actions from the catalog, those inside a batch or script included (an unverifiable name reads
"an unlisted action"), then up to three unresolved calls since the last resume, newest first, each with the tool and up to
400 characters of redacted input. Start times come from the `tool.dispatch` begin, or from the checkpoint and are then
labeled as logged; elapsed time names its endpoint. An interruption receipt can leave a step's effect unknown, and a
missing receipt proves neither continued execution nor a cause: inspect the affected state before repeating the call.

An action and the tool it stands for are one dispatch, with one begin, one end, one receipt and one act: the `app` row's
`ran` names the tool, and its risk and consent are the tool's. A call made to prepare it, such as connecting an agent
before the message to it, is an act of its own nested under it. An ability and a launch follow the same rule. Inside a
script, `parentId` names the enclosing dispatch and `callID` pairs each begin with its end.

**A thought's evidence.** For a thought, recovery returns the saved reply or typed terminal evidence to `MindStream`. A
failed reply save leaves the checkpoint for prose repair; its terminal can still settle a thought with a confirmed act and
any joined thought with a checked delivery receipt, which the reader's checkpoint carries. An unresolved write or
unreadable receipt keeps the batch held for its owner. A care reply saved before interruption records any owed moment
before its checkpoint retires.

**A joined message.** The reader's journal keeps the offered run and turn. Only confirmed delivery
sets `pendingMessageRuns`. An interruption there leaves the reader responsible for finishing the
transcript binding and retiring the offered checkpoint before resuming or settling. Recovery orders
readers ahead of their offers. A journal entry alone still needs delivery. An older entry with no
visibility field binds by run when the conversation holds the input.

**When a checkpoint goes.** Structured settlement retires it after the reply is settled and the terminal is durable; one
with prose goes only when that reply is confirmed saved. `TurnRunner` saves `deliveryPending` before writing a completed or
waiting terminal whose reply Telegram, Slack or iOS can deliver again; that delivery owner retires it at a settled route
verdict, an unconfirmed send it has given up included, and iOS on CloudKit transport acceptance. When the verdict settles an
[Experience obligation](EXPERIENCE.md#delivery-and-face), retirement waits for that commit. `turn.checkpoint_retired` is
recorded before a delivery-pending checkpoint without a redelivery owner is removed. A contact task never retires its turn's
checkpoint.

A graceful Quit, relaunch and installation included, saves produced prose and receipts through the same owners; a
`turn.interrupted` trace with reason `restart` leaves the turn open for launch recovery.

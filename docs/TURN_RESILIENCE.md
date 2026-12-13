# Turn resilience

This identifies the request, provider, tool and checkpoint owners to read when a turn fails, falls
quiet or stops partway through.

## Turn-program failure

BodyRuntime's `TurnProgram` distinguishes program faults, helper faults, Stop and storage failures.
Program and helper faults enter the
[North Star recovery exception](NORTHSTAR.md#clause-2--no-theater-alive-means-real). Recovery
checks the selected source under the store lock, commits any replacement before use and rebuilds
the turn from its log. A concurrently selected usable source can win. Before stepping, resume checks
the saved log's opening message, row shapes and event fields required for replay. Invalid replay rows,
missing or unreadable required storage, failed recovery writes and exhausted sources remain failures.
Optional hearing has its own repair and boundary read as described in
[turn anatomy](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn).

<a id="3-tool-dispatch-deadline"></a>

## Tool dispatch deadline

`CallBound` watches a dispatch through `TurnDeadline` and `OperationDeadlines`. Progress renews
the watch, and a declared human wait pauses the applicable deadlines. After 60 seconds of silence,
the watch asks the dependencies for liveness. A human wait or a live dependency keeps the call
open. Confirmed death can end the call when nothing reports life. Missing liveness leaves the work
open with a notice and Stop.

An explicit dispatch time is a separate wall-clock bound. `CallBound` adds 30 seconds of
settlement allowance to the admitted `timeout_seconds`, `timeout` or `wait_seconds`. A bound
expiry or confirmed death cancels work under the [Stop law](STOP.md). `CallBound` returns
`execution: attempted` and `effects: unknown` in either case. For the mounted destination
proof and its deadline receipt, see [`page.show`](ONE_DOOR.md#authority-and-receipts).
`TurnEngine` retains
the separate settlement task. `TurnSettle` records a late result under the original dispatch
identity. Use the [record's late dispatch read](EXPERIENCE.md#reading-the-agents-own-record)
and reconcile any uncertain effect with its owner.

<a id="4-provider-liveness"></a>

## Provider liveness

`ModelRoundKernel` reads the stream through the selected adapter. Stream events carry evidence of
progress. Completion, EOF, exit, failure and cancellation carry different outcomes according to
the adapter. `CallLife` can show a running request while it produces no text. The Codex adapter
records `codex.reply.produced` at stdout settlement and `codex.process.exited` at process exit.
One can be available while the other is still pending.

`ProviderRecovery` belongs to the stem. Every independent stem, the main conversation, a
helper's conversation, a part thought or an ephemeral tool turn, takes one recovery when it
begins and carries it on its call (`LLMCall.providerRecovery`) through all of its rounds, so a
pending reconnect and exhaustion carry from one round to the next and the stem reads only its own
state. A standalone model call outside any stem, such as a supporting judgment, gets a fresh one per
call, so it never takes or spends a stem's allowance. The recovery owns one reconnect per
interrupted sequence across rounds. A clean completion of the reconnect clears the allowance for a
later sequence.
`ProviderStreamGuard` reconnects before output on the same binding. After output,
`TurnEngine` can retain prose and complete proposals and carry the pending reconnect
into the next request. The typed cause and any captured `Retry-After` travel with the failure.
Each upstream attempt writes its own `llm.call` receipt through the trace store before reconnect
or return, including pre-decode failure and cancellation. Storage errors are logged.
Releasing a failed attempt's own work is not cancellation: only the caller's stop or task
cancellation ends as cancelled, and a provider error keeps its typed cause and recovery. When the
turn's token budget refuses the reconnect, the provider failure surfaces and the budget keeps its charge.
`ProviderRecoveryPolicy` classifies network loss and overload for reconnect.
`ProviderRecovery` waits for network return or reconnects immediately on overload. Rate limits
stop recovery with the server's timing if supplied. An exhausted sequence closes later model
admission with its typed cause. Authentication, malformed responses and context overflow
receive their own failure handling without reconnect. A deliberate
[hearing cut](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) discards proposals. Recovery
that cannot continue reaches the turn program as `provider_failure` or settles as failure. The words the
user sees are the failure's plain description ("The model returned an unreadable response; try again.");
the full diagnostic and its remedy ride the event as `detail` and `remedy` for the record and the agent.

`TurnEngine` accepts a clean terminal without text or calls only when the call
admits silence, including an attended thought or an eligible closing round. Otherwise an
empty terminal is malformed output. A missing terminal, refusal or incomplete boundary keeps
its own outcome; a whole-reply call (`complete`) that ends on a refusal fails as a typed refusal.
Its partial-reply record keeps only that outcome and the byte count, never the refusal's words. The [model round](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool)
owns output-limit settlement.

<a id="8-conversation-tail-and-result-pointers"></a>

## Conversation tail and result pointers

`ContextBudgetPolicy` gives history fitting the smaller of the model's physical input allowance
and 200,000 tokens. Physical allowance is model window minus the response allowance.
`SessionContextRequestBuilder` uses the
[conversation fitting contract](conversation-context-history.md), removing oldest whole turns at
half-budget checkpoints. `ModelRoundKernel` measures the provider-facing encoding again. If
results threaten the physical limit, `TurnToolResultPointers` and `ProviderToolResultPage` project
retained bodies as handles and bound the wire view. An oversized request that still cannot fit
fails visibly. The [result paging contract](ONE_DOOR.md) owns reading the retained bytes.

<a id="9-process-continuation"></a>

## Process continuation

`TurnCheckpointWriter` saves accepted work, the admitted model route, current conversation state,
started effect identities and the turn-program journal. Replay uses Mac Regenerate's saved question
and answer row IDs and restores a thought's recorded care wakes for after-turn interpretation.
A resumed reply restores turn-image provenance only when the selection passes the current attachment
fence and the saved path still names bytes matching its content digest. Older path-only selections
carry no turn-image provenance.
A care reply saved before interruption records any owed moment before recovery retires the checkpoint.
For a thought, recovery returns the saved reply or typed terminal evidence to `MindStream`.
A failed reply save leaves the checkpoint available for prose repair. Its terminal can still
settle a thought with a confirmed act and any joined thought with a checked delivery receipt.
The reader's checkpoint carries that receipt. The arrival keeps its own checkpoint until the
receipt settles its batch or the terminal reader releases the unconfirmed claim.
Recovered model work reads the same saved membership. An unresolved write or unreadable receipt
keeps the batch held for that owner.
A graceful Quit, including during relaunch or installation, saves produced prose and receipts
through their existing checkpoint and settlement owners. A `turn.interrupted` trace with reason
`restart` leaves the turn open for launch recovery.
`AbandonedTurnReconciler` selects retained checkpoints for recovery and reads `ChatCancelFlag`
to settle named Stops. The transcript owner saves retained prose from a stopped checkpoint before
recovery writes its missing terminal or retires it.
`TurnTracePersistLane` uses the same checked terminal verdict for launch recovery, manual recovery
and guarded durable terminal writes. A kind mismatch between the SQLite detail and its JSON row
or an unreadable verdict leaves the checkpoint owed and the guarded write reports the damage.
Recovery can execute a retained checkpoint with no stop reason when
the turn has readable retained events, its `acceptedAt` is within the retention window, and no settled terminal exists.
A settled terminal permits settlement of its owed records, delivery of a saved reply and checkpoint retirement.
When transcript preparation fails after Mac resume opens a presentation lifecycle,
settlement reads canonical terminal proof and closes intake. Absent or unreadable proof
leaves the outcome unknown, and the preparation error returns to checkpoint recovery.
`TurnContinuationRuntime` enters `TurnAdmission` and delegates replay to
`TurnRunner`. A saved reply can satisfy recovery without another provider
call. Structured chat, including chat in a helper-owned conversation, uses the checkpoint's provider,
model, Think level and service tier. Standing-helper replay enters through `BotRunner` and uses the same
saved route when present. Live and resumed structured chat use the same routing check for the exact
route. Google also checks the request's API key at dispatch. An inadmissible route fails with the
routing reason. Checkpoints without a route use ordinary admission. Replaying selected program
events rebuilds state.
`TurnEngine` requires the execution-time `ranCall` identity on a saved tool receipt. The resumed conversation presents
saved calls and their matching results in order, using the serving provider's live round
format. The restart observation names the actions with landed evidence in the agent's own
voice, a batch by the actions inside it. A transcript receipt beyond the logged results can prove a started call landed.
Each uncertain call consumes the first remaining match by name and input. Unmatched calls
stay uncertain. The program sees `resumed` and can decide about work that never started.

`AbandonedTurnReconciler` applies the guarded terminal settlement and checkpoint retention
described in [Stop](STOP.md#keep-the-landed-evidence). If an accepted
turn has neither a checkpoint nor a confirmed terminal, it records `turn-recovery:<turnId>`.
Restore that exact run's checkpoint from retained evidence before resuming and reconcile any
uncertain effects before repeating them. Retiring a checkpoint settles its turn's recovery
repair, whichever owner retires it. A contact task never retires its turn's checkpoint; the turn's
own settlement does.
Orphaned session state expires only after a checked scan finds no remaining
checkpoints. An unreadable directory or a remaining checkpoint stays protected.

`TurnRunner` saves `deliveryPending` before writing a completed or
waiting non-silent terminal with a Telegram, Slack or iOS redelivery owner. Stops and helper
runs have no such owner. Structured settlement retires other checkpoints after successful reply
settlement and a durable terminal. Recovery requires terminal evidence of a saved reply before
retiring a checkpoint with prose. The delivery
owner retires a pending checkpoint at a settled route verdict, including an unconfirmed send
the delivery owner has given up. When the verdict settles an Experience obligation, checkpoint
retirement waits for the confirmed commit. iOS retires on CloudKit transport acceptance.
`AbandonedTurnReconciler` records `turn.checkpoint_retired` before removing a terminal
delivery-pending checkpoint with no redelivery owner. See [Experience](EXPERIENCE.md#delivery-and-face)
for delivery evidence.

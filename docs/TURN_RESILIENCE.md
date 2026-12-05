# Turn resilience

This identifies the request, provider, tool and checkpoint owners to read when a turn fails, falls
quiet or stops partway through.

## Turn-program failure

BodyRuntime's `TurnProgram` distinguishes program faults, helper faults, Stop and storage failures.
Program and helper faults enter the
[North Star recovery exception](NORTHSTAR.md#clause-2--no-theater-alive-means-real). Recovery
checks the selected source under the store lock, commits any replacement before use and rebuilds
the turn from its log. A concurrently selected usable source can win. Missing or unreadable
required storage, failed recovery writes and exhausted sources remain failures. Optional hearing
has its own repair and boundary read as described in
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
`SwiftNativeTurnEngine` retains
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

`ProviderRecovery` owns one reconnect per interrupted sequence across rounds on the selected
provider. A clean completion of the reconnect clears the allowance for a later sequence.
`ProviderStreamGuard` reconnects before output on the same binding. After output,
`SwiftNativeTurnEngine` can retain prose and complete proposals and carry the pending reconnect
into the next request. The typed cause and any captured `Retry-After` travel with the failure.
`ProviderRecoveryPolicy` classifies network loss and overload for reconnect.
`ProviderRecovery` waits for network return or reconnects immediately on overload. Rate limits
stop recovery with the server's timing if supplied. An exhausted sequence closes later model
admission with its typed cause. Authentication, malformed responses and context overflow
receive their own failure handling without reconnect. A deliberate
[hearing cut](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) discards proposals. Recovery
that cannot continue reaches the turn program as `provider_failure` or settles as failure. The words the
user sees are the failure's plain description ("The model returned an unreadable response; try again.");
the full diagnostic and its remedy ride the event as `detail` and `remedy` for the record and the agent.

`SwiftNativeTurnEngine` accepts a clean terminal without text or calls only when the call
admits silence, including an attended thought or an eligible closing round. Otherwise an
empty terminal is malformed output. A missing terminal, refusal or incomplete boundary keeps
its own outcome. The [model round](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool)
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

`TurnCheckpointWriter` saves accepted work, current conversation state, started effect identities
and the turn-program journal. A graceful Quit, including during relaunch or installation, saves
produced prose and receipts through their existing checkpoint and settlement owners. A
`turn.interrupted` trace with reason `restart` leaves the turn open for launch recovery.
`AbandonedTurnReconciler` selects the retained checkpoint when the turn has no terminal.
`TurnContinuationRuntime` enters `TurnAdmission` and delegates replay to
`SwiftNativeChatOrchestrationClient`. A saved reply can satisfy recovery without another provider
call. Replaying selected program events rebuilds state. `SwiftNativeTurnEngine` requires the
execution-time `ranCall` identity on a saved tool receipt. The resumed conversation presents
saved calls and their matching results in order, using the serving provider's live round
format. The restart observation names the actions with landed evidence in the agent's own
voice, a batch by the actions inside it. A transcript receipt beyond the logged results can prove a started call landed.
Each uncertain call consumes the first remaining match by name and input. Unmatched calls
stay uncertain. The program sees `resumed` and can decide about work that never started.

`AbandonedTurnReconciler` gives a checkpoint with a saved Stop reason only the guarded terminal
settlement and retirement described in [Stop](STOP.md#keep-the-landed-evidence). If an accepted
turn has neither a checkpoint nor a confirmed terminal, it records `turn-recovery:<turnId>`.
Restore that exact run's checkpoint from retained evidence before resuming and reconcile any
uncertain effects before repeating them.

`SwiftNativeChatOrchestrationClient` saves `deliveryPending` before writing a completed or
waiting non-silent terminal with a Telegram, Slack or iOS redelivery owner. Stops and helper
runs have no such owner. Other checkpoints retire after the durable terminal. The delivery
owner retires a pending checkpoint at a settled route verdict, including an unconfirmed send
it has given up. iOS retires on CloudKit transport acceptance. `AbandonedTurnReconciler` records
`turn.checkpoint_retired` before removing a terminal delivery-pending checkpoint with no
redelivery owner. See [Experience](EXPERIENCE.md#delivery-and-face) for delivery evidence.

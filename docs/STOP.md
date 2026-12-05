# Stop

This explains what stops, what settles, and which owners retain evidence when a turn or effect is
cancelled.

**Stop cancels the work, never its settlement.**

`settle { … }` runs settlement in a detached task and awaits it even if the caller is cancelled.
`SettlementTicket` makes a scoped obligation consumable once. Settlement keeps produced output and
completed receipts, publishes the terminal evidence and releases what the work held. Work owners
stop admitting new effects once cancellation is observed.

## Stop the identified run

`MacChatTurnRuntime` merges named stop requests under the marker lock. `ChatCancelFlag` accepts
and identifies runs and reads the marker. A checked missing file means there is no marker. An
empty marker stops all matching session work. A named marker stops the matching run. Decode and
other read failures stop the affected run and preserve the bytes. `ChatCancelFlag` latches the
first failure on the accepted run until settlement, so repairing the marker cannot revive it.
Named writes retain unrelated run IDs and preserve a stop-all marker. In-process
cancellation reaches the registered work.

`BodyChatCommands` checks the displayed turn and run for a Mac Stop. `ChatStore` sends identified
run stops from iPhone and reads the Mac's terminal response. Remote requests and the user's
display follow their route's own acknowledgment. The response can keep partial text.

## Keep the landed evidence

`SwiftNativeChatOrchestrationClient` retains a partial reply and writes the terminal trace,
including `stopMarkerError` when that is the observed cause. A failed terminal write retains the
checkpoint and reports the save failure. `ChatToolDispatchTracer` settles dispatch evidence even
if work is cancelled. `OwnedProgramRunner` cancels the helper and active host wait, then joins the
in-flight host operation's terminal result.

`AgentContactTasks` keeps accepted contact work independent of a requester's wait. Explicit
task cancellation joins the retained worker and checks the retained result. Failed persistence
keeps reply recovery owed.

`SwiftNativeMacControl` waits for its retained operation and checks a durable terminal row with
`terminalAt`. With no retained execution, a pending cancellation remains unacknowledged.
Cancelling the wait releases only that requester. A terminal write failure wakes the requester
with its cause and keeps the produced body result in `settlement_failed`. Settlement confirmation
comes from the record alone.

Quit interrupts in-flight turns for restart. The quit path leaves their checkpoints and answer
obligations open. A matching Stop marker still takes precedence. `NativeAgentEngine` closes
admissions and joins turns, producers, scheduled deliveries, cognition and other retained work
before retiring owners. `EnginePartWake` and `NativeCognitionRuntime` settle their own retained work.

An interrupted effect stays unknown when its owner lacks an outcome. [Experience](EXPERIENCE.md)
owns the durable distinction between outcome and delivery.
`AbandonedTurnReconciler` checks a saved Stop reason through guarded terminal settlement,
appending a stopped terminal only if one is absent and retiring the checkpoint after the
guarded write succeeds. The stopped run cannot reopen for execution.
On restart, the agent reads its saved calls and matching results in order. The restart
observation names its landed actions. See [Turn resilience](TURN_RESILIENCE.md#9-process-continuation).

The [arrival boundary](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) owns proposal withdrawal
and generation cuts. Both preserve running-call evidence. A
[provider output cutoff](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool) settles
the round with its produced prose and complete proposals. The
[deadline boundary](TURN_RESILIENCE.md#3-tool-dispatch-deadline) owns observation of quiet or
failed dependencies.

# Stop

What stops, what settles, and who keeps the evidence when a turn or an effect is cancelled.

**Stop cancels the work, never its settlement.**

`settle { … }` awaits detached settlement even if the caller is cancelled, then returns its value or throws its
error. `SettlementTicket` makes a scoped obligation consumable once. Settlement keeps produced output and completed
receipts, publishes the terminal evidence and releases what the work held. Work owners stop admitting new effects once
they observe cancellation.

## Stop the identified run

`ChatCancelFlag` owns every Stop. `TurnAdmission` places one registration on the ingress `Turn`; it covers the
admission wait as well as execution, and the producer releases it after settlement, any pending Stop write included. The
owner records intent before a surface cancels its task, signals the registered work, and durably binds the named run to
its session. A named Stop can arrive before the run.

For a named run, `ChatCancelFlag` checks [saved Stop intent](canonical_data_paths.md#saved-stop-intent)
in the session marker first, then the run record for that session. With neither match,
a delivered live Stop still counts. An unreadable record stops the affected work,
preserves its bytes and reports the failure through settlement. The Turn Steps
page then shows the request as unconfirmed.

**Stop always stops what the user was shown.** Every Mac Stop control (the composer in the main and detached windows and
in Shotgun, the other-conversations line and the Turn Steps page) names the session and turn it showed when
it was drawn, and `BodyChatCommands` stops only that turn's run. A named turn that already finished answers that it
finished, and nothing newer is stopped. A control that showed work with no turn of its own stops that conversation's runs.
The iPhone names its runs through `ChatStore`. On the Mac, `MacSyncEngine` holds each phone task by conversation and run
until the producer settles. A follow-up leaves the earlier task running. A named Stop cancels only the matching tasks.
For a session Stop one snapshot of run IDs serves both the durable write and the local cancellation. The agent's
conversation commands (`stop` and stopping the other conversations), a control handoff and archiving a conversation
stop a session whole.

A command handed back as `running` still listens for the starting run's Stop. That Stop ends the owned process group and
keeps its ending as evidence without waking a turn. The run it came from may have settled long before: a session Stop
reaches every run that still has a command out, beside the ones in flight. The agent can also ask the same shell action to stop one live command
by `run_id` and `stop:true` in the starting conversation. That request leaves the actual outcome due to the conversation.
The identifier never selects a process by PID.

Each surface publishes its own acknowledgment, which can keep partial text. The phone reads the Mac's terminal response; a
message the Mac took while the iPhone was taking it back gets its own. For updates it settles directly, the Telegram poll
loop attempts the durable transition even after cancellation and reports any write failure before releasing live ownership;
a `/retry` that starts a tracked turn hands settlement to that turn. iCloud admission and reply delivery check the owner's
Stop binding.

<a id="stop-a-piece-of-work"></a>

## Stop a piece of work

Stop on a piece's row, in the conversation that asked for it, ends the piece's work and leaves the piece: its round ends as stopped
and any wait it had is cleared, its running turn is stopped by its run, the commands it left running are stopped, and the jobs it
gave are asked to stop. None of their endings opens another round, and none writes over the stop. One part that could not be asked does not keep the others running.
The row then says what stopped, what is still ending and not confirmed, and what had already left, each read from its owner
(`WorkRound.whatStopped`): the jobs, the commands the body holds, the running round, the sends still out and the last round's messages. A
stopped command stays held until it has ended, and its end reaches the row without waking a turn. A Stop calls back nothing that was sent.

The piece has no next move, whatever it was set to wait for, until the user says to go on. A hand-back is decided on the piece as it was
seen and written only if it still stands so, and it lifts a Stop only by a word or tap of the user's that came after it; an older one leaves
the Stop and answers `stopped_by_user`.

## Keep the landed evidence

`TurnRunner` saves partial replies and writes the terminal trace,
including `stopMarkerError` when that is the observed cause. It keeps the checkpoint when
the reply or terminal write fails and reports the failure. A Stop before replay can save the
prose from the checkpoint. A saved Mac send stopped before execution uses the same
terminal writer before its lifecycle closes. `ChatToolDispatchTracer` settles dispatch evidence even
if work is cancelled. `OwnedProgramRunner` cancels the helper and active host wait, then joins the
in-flight host operation's terminal result.

`AgentContactTasks` keeps accepted contact work independent of a requester's wait. Explicit
task cancellation joins the retained worker and checks the retained result. A worker that Quit
interrupts for restart leaves its task open and its turn's checkpoint in place, so the next life
resumes that turn under the same task. Failed persistence keeps reply recovery owed.

Stopping a commissioned job saves one stop on its open attempt before anything is asked, so work not
yet sent never goes. The other side is asked once, and the answer is what it said: stopped, already
finished, or not confirmed. The stop names the attempt it was shown, so it never lands on a later one, and
one that comes after the ending does nothing: letting a result go is its own act. For a live session the act
is to stop watching, and the work there goes on. While a job's own check runs, Stop stops the check and
keeps the answer. A saved ending is never replaced by a stop. An unconfirmed stop says why
and gives the read that shows it. [Jobs](agent-communication.md#jobs)

`MacControl` waits for its retained operation and checks a durable terminal row with
`terminalAt`. With no retained execution, a pending cancellation remains unacknowledged.
Cancelling the wait releases only that requester. A terminal write failure wakes the requester
with its cause and keeps the produced body result in `settlement_failed`. Settlement confirmation
comes from the record alone.
An application open already handed to Launch Services may still happen after Stop or the deadline ends the wait: a
deadline reports its effects as unknown, and a later callback changes nothing. Once the callback has come, Stop ends only
the watch for the app coming to the front.
Mac operation replay uses a retained result only when it belongs to the admission recorded on
disk; a reused operation ID starts a distinct admission.
The retained Mac execution records whether a deadline or cancellation ended the response wait
before asking its worker to stop. Thrown cancellation and returned input-stop receipts settle from
that cause. A deadline receipt keeps the input and recovery evidence the handler produced, and a
body that completes still settles as completed.

## Quit

Quit interrupts in-flight turns for restart. The quit path leaves their checkpoints and answer
obligations open. `ChatCancelFlag` gives explicit Stop precedence over Quit. Telegram uses that
verdict for its card and update settlement, and an own-line job whose turn Quit interrupts stays open
and resumes at launch. Quit asks every live job attempt to end and joins each settlement that has
begun, from the attempts running here, whatever the saved list says. It says `resident work retired`
only when that work really retired. `script/install_app.sh` checks that the app took the request and
waits for that same process (its number and start time) to go: it never kills it, prints what is still
owed and can be interrupted, leaving the running app and the verified replacement alone. A replacement
it kept goes only when the next one has been verified. `NativeAgentEngine` closes
admissions and joins turns, producers, scheduled deliveries, cognition and other retained work
before retiring owners. `PartWakeCoordinator` and `NativeCognitionRuntime` settle their own retained work.
Browser IPC closes admission when Quit begins, cancels its work and joins admitted operations
through settlement even when their connections have already closed.
During startup, `ApplicationLifetime` closes preparation admission and cancels
pending preparation. Going back to a copy, once taken up at launch, settles before
preparation ends. Quit cancels the initial window request, tells the window
through the Face process owner whether the user quit or the app is being replaced
([When the body goes](../Modules/NativeAgentCore/FACE_LINK.md#when-the-body-goes)), closes the link and joins the initial window task. It joins pending
preparation before acknowledging termination.

## After the stop

An interrupted effect stays unknown when its owner lacks an outcome. [Experience](EXPERIENCE.md) owns the durable
distinction between outcome and delivery.

Launch and manual recovery use `AbandonedTurnReconciler` to append a stopped terminal (`turn.cancelled`) for a checkpoint
with a recorded Stop or a stop reason from an earlier data-root life, unless a settled one stands. It publishes no live
`turn.ended`. The transcript owner first saves any prose the checkpoint holds, and the checkpoint retires only when that
prose is confirmed saved. Evidence that cannot be read keeps the checkpoint owed. `MindStream` settles a stopped reader's
confirmed thought deliveries and accepts its own carried inputs when a confirmed act already used them; unread joined
thoughts keep their own admission. The stopped run cannot reopen for execution.
[Process continuation](TURN_RESILIENCE.md#9-process-continuation) covers the other cases.

An arriving message withdraws [unstarted proposals](ANATOMY_OF_A_TURN.md#an-arrival-joins-a-running-turn), which is not a
Stop: running calls finish and keep their evidence.

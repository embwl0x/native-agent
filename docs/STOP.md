# Stop

This explains what stops, what settles, and which owners retain evidence when a turn or effect is
cancelled.

**Stop cancels the work, never its settlement.**

`settle { … }` awaits detached settlement even if the caller is cancelled, then returns its value or throws its error.
`SettlementTicket` makes a scoped obligation consumable once. Settlement keeps produced output and
completed receipts, publishes the terminal evidence and releases what the work held. Work owners
stop admitting new effects once cancellation is observed.

## Stop the identified run

`TurnAdmission` places one `ChatCancelFlag` registration on the ingress `Turn`. Structured chat
uses that registration. The producer releases it after settlement, including any pending Stop
write. A registration covers the admission wait as well as execution.

Mac, iPhone and Telegram controls submit Stop to `ChatCancelFlag`. Mac can address a Slack run
through the same owner. The owner records intent before a surface cancels its task, signals the
registered work, and durably binds the named run to its session. A named Stop can arrive before
the run. Saved session markers still load. An empty marker covers every run in the session, and
a tagged marker covers its named runs. A checked missing record leaves the run eligible. An
unreadable record stops the affected work and preserves the bytes. The owner retains the first
read failure through settlement.

The Turn Steps page checks the same marker rule for a displayed Stop. A readable empty marker
confirms coverage for the named run. An unreadable marker leaves the request unconfirmed.

Every Mac Stop control the user presses (the composer in the main and detached windows and in
Shotgun, the turn line, the other-conversations line and the Turn Steps page) names the session
and turn it showed when it was drawn, and `BodyChatCommands` stops only that turn's run. A named
turn that already finished answers that it finished, and nothing newer is stopped. A control that
showed work with no turn of its own (a run another surface started) stops that conversation's
runs: Stop always stops what the user was shown. A retry's Stop is
registered before its lifecycle is published, so a live retry is never answered as finished.
Session-wide Stop belongs only to the agent's own conversation commands (its `stop` verb and
stopping the other conversations) and to a control handoff. `ChatStore` sends identified
run stops from iPhone and reads the Mac's terminal response. Remote requests and the user's
display follow their route's own acknowledgment. The response can keep partial text.
For updates it settles directly, the Telegram poll loop attempts the durable
transition even after cancellation and reports any write failure before
releasing live ownership. A `/retry` that starts a tracked turn transfers
settlement to that turn.
iCloud admission and reply delivery check the owner's Stop binding. Session-wide phone Stop uses the same snapshot of run IDs for
the durable write and local task cancellation. Older phone Stop records import into the same owner.
Each surface publishes its own acknowledgment and can retain partial text.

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

`MacControl` waits for its retained operation and checks a durable terminal row with
`terminalAt`. With no retained execution, a pending cancellation remains unacknowledged.
Cancelling the wait releases only that requester. A terminal write failure wakes the requester
with its cause and keeps the produced body result in `settlement_failed`. Settlement confirmation
comes from the record alone.
An application open already handed to Launch Services stays with the operation until the
completion callback. Stop can end the foreground observation while the recorded outcome still
reflects the callback and any confirmed activation.
Mac operation replay uses a retained result only when it belongs to the admission recorded on
disk. A reused operation ID starts a distinct admission, and older records can still replay their
durable status.
The retained Mac execution records whether a deadline or cancellation ended the response wait
before asking its worker to stop. Thrown cancellation and returned input-stop receipts settle from
that cause. A deadline receipt keeps the input and recovery evidence the handler produced, and a
body that completes still settles as completed.

Quit interrupts in-flight turns for restart. The quit path leaves their checkpoints and answer
obligations open. `ChatCancelFlag` gives explicit Stop precedence over Quit. Telegram uses that
verdict for its card and update settlement, and an own-line job whose turn Quit interrupts stays open
and resumes at launch. `NativeAgentEngine` closes
admissions and joins turns, producers, scheduled deliveries, cognition and other retained work
before retiring owners. `PartWakeCoordinator` and `NativeCognitionRuntime` settle their own retained work.
Browser IPC closes admission when Quit begins, cancels its work and joins admitted operations
through settlement even when their connections have already closed.
During startup, `ApplicationLifetime` closes preparation admission and cancels
pending preparation. A backup restore admitted before cancellation settles before
preparation ends. Quit cancels the initial window request, closes the renderer
through the Face process owner and joins the initial window task. It joins pending
preparation before acknowledging termination.

An interrupted effect stays unknown when its owner lacks an outcome. [Experience](EXPERIENCE.md)
owns the durable distinction between outcome and delivery.
Launch and manual recovery use `AbandonedTurnReconciler` to append a stopped terminal for a
checkpoint with a recorded Stop or a stop reason from an earlier data-root life. The write requires
readable retained events for the turn, an `acceptedAt` within the retention window, and no settled
terminal. Any retained event for the turn can meet the presence requirement. The recorded terminal
does not publish a live `turn.ended` signal. A checkpoint with retained prose can retire when its
reply is confirmed or the saved reply begins with that prose. For a recorded Stop, the transcript
owner saves any retained prose before the reconciler writes a missing terminal or retires the
checkpoint. Unavailable trace coverage or an unreadable Stop record also keeps the checkpoint
owed. `MindStream` settles a stopped reader's confirmed thought deliveries and accepts its own carried inputs when a
confirmed act already used them. Unread joined thoughts keep their own admission. The stopped
run cannot reopen for execution.
On restart, the agent reads its saved calls and matching results in order. The restart
observation names landed actions and shows the newest interrupted calls first. It distinguishes
missing receipts from recorded outcomes and settlement, including inside a script.
See [Turn resilience](TURN_RESILIENCE.md#9-process-continuation).

The [arrival boundary](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) owns proposal withdrawal
and generation cuts. Both preserve running-call evidence. A
[provider output cutoff](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool) settles
the round with its produced prose and complete proposals. The
[deadline boundary](TURN_RESILIENCE.md#3-tool-dispatch-deadline) owns observation of quiet or
failed dependencies.

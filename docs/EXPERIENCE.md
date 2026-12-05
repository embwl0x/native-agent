# Experience

This explains where the agent records what happened, how it reads that record in a turn, and how
delivery and repair are settled.

## One record

`ExperienceStore` owns `experiences/experiences.sqlite` for each data root. `Experience`
identifies a heard input, answer, act, decision, run, message, happening or thought. It records
its cause, the evidence attached by its owner, whom it addresses, any obligations and their
phases, and one outcome. The store checks identity reuse and permitted transitions. Producers
record through that owner. A recording failure is named as a gap and leaves the producing result
intact.

`Attention` commits a typed `Happening` once before handing it to `NativeCognitionRuntime`.
`returned`, `moment` and `body` are owed. `world` and `self` are eligible for the attention
weighing described in [Subconscious](SUBCONSCIOUS.md#attention). The producer owns the facts and
route on a happening. The attention consumer owns its examination and thought.

## Reading the agent's own record

`AppToolExecutor` implements `record.read` using the store's checked recording readers. It accepts
`of: experiences` with exact `id`, literal `id_prefix`, `kind` and `open_only`, or `of: details`
with `subject`, `subject_prefix`, `kind`, `source` and inclusive ISO `since`. Results are newest
first with a positive `limit` (default 20), `matched_total`, `returned` and `has_more`.
Experiences report `unreadable` and details report `gaps`. An untrusted-steered read exposes only
matching conversation rows. It skips readable rows that fail the conversation check and reports
selected unreadable rows with an anonymous diagnostic. With no serving conversation it returns
an empty scoped result. A read that reaches missing storage returns `record_unreadable` and
preserves absence.

An install or restart receipt stays open while its launch obligation is owed.
The replacement process accepts that obligation on the original act and links
the recorded build happening. An exact `record.read` projects the launch verdict
and the PID and build identity from that evidence.

`AgentScreen` uses one checked reading and renderer for Elsewhere and the turn's recent-life
words. `ExperienceStore.conversationLife` reads from the requested step or last recorded nonempty
answer indexed to that conversation or with a null address. It uses the last hour only when
neither a step nor a qualifying answer supplies the boundary. It joins causal heard rows and
thought answers, and can include the latest completed unsteered thought. The
selection excludes `world` and `self`. The renderer withholds words from steered or unstamped rows
and uses shapes on untrusted-steered turns. Where a line would say “in another conversation,” it
can say “in conversation 7AA7B549” when it discloses words from clean rows on a non-peer turn; a line
that names its door (“on Mac chat”) adds the same “in conversation 7AA7B549”.
Remember across conversations gates this reading.

`SwiftNativeTurnEngine` reads Elsewhere at context opening and reads subsequent changes between
model rounds. Both readings clip quoted words to 280 characters and keep the newest whole lines
within 4,000 characters, including any shortening notice. When words or lines are cut, the notice
points to `app {page:"home", item:"elsewhere"}` and gives the `chat.search` call for a single
conversation using its short ID. It counts any omitted lines. The Elsewhere room keeps the wider
limits of 2,000 characters per quote and 12,000 characters total.

`ExperienceStore.lastSpoken` bounds recent acts by the last established delivery of a
nonempty answer in the serving conversation. All of that answer's delivery obligations must
have recorded acceptance. The latest of their acceptance times sets the boundary.
If no delivery is established, the newest retained slice is used. An unreadable boundary is
a read failure. Acts are selected by their last change, so an older act's late settlement can
still enter the window.

`SwiftNativeTurnEngine` reads up to 96 changed act, decision or run rows. After excluding
routine no-effect success, it checks up to 24 candidates with outcomes and reads up to 192
`tool.dispatch` details for their causes. Up to four lines survive the conversation and disclosure
checks. The heading and lines use the Mac's clock. A line names the action, the recorded target
when available, and the outcome and effects. An eligible act with no closing receipt still shows
its domain, any authored words, status and effects. Missing receipt or result wording is named
as a gap. `AgentScreen` suppresses acts already shown when rendering Elsewhere.

`TurnSettle` keeps late dispatch results as `tool.dispatch.settled` details. Read them with
`app {action:"trace.recent",args:{kind:"tool.dispatch.settled",turn_id:"<turn ID>",fields:["invocationID","callID","result_recovery","result_retention_failed"]}}`.
In each result's `payload`, match `invocationID` or `callID` to the original dispatch and check
`result_recovery` and `result_retention_failed`. Check `coverage` and follow `next_call`
when present before drawing a conclusion about what the retained window contains.

## Implemented boundaries

Transcripts retain conversation rows, the Desk retains work, and approval and transport owners
retain their own state. Each appends the attempt or outcome it can attest to the experience
record. `ChatToolDispatchTracer` publishes dispatch evidence. `SwiftNativeChatOrchestrationClient`
publishes heard and answer evidence. `Attention` records thought and happening relationships.
Inspect source evidence through the action, conversation or record pointer the owner supplies.

## Delivery and face

An answer can be produced while delivery is still open. `ForPerson` records addressed matters and
delivery attempts, and ties completion to the destination's evidence. `iCloudBridge` publishes
owed phone outcomes. `MacSyncEngine` projects checked Mac state for the phone. `ChatStore` renders
phone replies using their recorded status, including partial or stopped responses. The Mac Face
reads typed projections under the [Face contract](../Modules/NativeAgentCore/FACE_LINK.md).

`AgentBridgeCompletionRoute.Kind` recognizes Telegram and Slack as durable destinations.
`TurnCheckpoint` creates an owed `deliver:<surface>` only for routes with that proof.
iOS can redeliver. CloudKit acceptance is transport evidence and supplies no durable phone
receipt or delivery obligation. `SwiftNativeChatOrchestrationClient` waits for the attempt to
record acceptance or let go of an abandoned send, then retires the
[delivery-pending checkpoint](TURN_RESILIENCE.md#9-process-continuation). A failed record write
is logged and retirement can still proceed.

<a id="repair-is-owed-users-law-10-18"></a>

## Repair is owed

`RepairOwed` files one inspectable obligation for a named operation and owner, with its cause and
lever when known. Repeated failures add evidence to open debt and can refresh its wording within
the saved steering scope. A refusal after settlement opens new debt. No-effect `agent.verify`
probes and no-effect pre-execution refusals are excluded from owed repair. An action's
`inspect`, `correct_arguments` or person-decision remedy records what happened without
filing a repair of its own. Cancelled ability accounting and rejected Memory judgments
retain their failure evidence without filing repair for the ledger or the digest.

An operation or its named lever settles repair with evidence of its own recovery.
`DoctorStatusProjection` can settle on the owning check's `ok`, `off` or `not needed` reading.
`DoctorLoopRecovery` checks for a clean completed or legitimate idle tick newer than the debt.
Retries, restarts and unrelated successes add no proof of recovery.
`Owed` and `Flow` use the same record for obligations and progress. Reconcile uncertain
effects with their owner before repeating the action. [Desk](DESK.md) owns `repair.let_go`.

## Storage

`ExperienceStore` separates experience identity and events from detail rows. The seven-day
`detailHorizon` governs raw detail, saved tool result retention and readers that use that window.
After a successful prune, writes wait at least six hours before pruning again. Pruning preserves
attention membership and compacts the record when more than one quarter of its pages are free.
A detail row is capped at 8 MiB.
`ProviderToolResultRecoveryStore` keeps the retained, redacted result, while
`ProviderToolResultPage` can project a smaller view. A missing detail or expired result is
unavailable evidence.

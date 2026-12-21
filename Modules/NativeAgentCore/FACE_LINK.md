# Body face boundary

`NativeAgentEngine.faceActs` is the root's `FaceActHandler`. `FaceActRouter`
dispatches Core commands to their owners. `BodyChatCommands` supplies the Mac
turn port without a window model. Decisions and readbacks use owner results;
the dispatcher never reads a `FaceSlot`.

The body app supplies its platform adapter with `installPlatform`. That adapter
implements `FaceActHandler` and executes app-owned services, including transcript
reader assembly, protected entry, OAuth, permissions, speech and process lifetime.
An absent adapter throws `body_adapter_unavailable`; there is no in-process
window route behind that failure.

`AppModel.loadChatState` shares one startup selection between the coordinator
and `restoreConversation`, including when one arrives after the other finishes.
`BodyChatCommands` admits the selection from the checked session index. The
restore reply returns the current identity directly. A failed selection can
be retried. The window commits the reply only while its initial selection is
still current and never observes an empty conversation id. Composer demands hold
`ProvidersFacade.observeSession` independently for each mounted composer;
unobserve and disconnect cancel and join that reader. Generic settings reads
do not substitute for the per-session routing/context presentation.

Once the body publishes the selection, it schedules the session list refresh
with retention, turn lifecycle repair and stale-state pruning at utility
priority. This work starts even if the window never opens a conversation.
The selected reader opens its bounded transcript independently. Opening
does not request a complete history on behalf of another consumer.

Conversation selection reuses the transcript owner's current rows unless an
import changed them. The platform holds one store watcher per conversation
while a reader shows it or it is active (the anchor conversation or one with a
running turn). A reader's release, a turn's settling, the anchor's move and
disconnect re-run that rule: the watchers and press caches of every
conversation that is neither read nor active end, and the next reader of an
unwatched conversation reads its rows before opening. Each opening checks
the saved file revision, including when a watcher already exists. The opening
viewport reaches the press before Inbox and attachment projection. An open
normally returns `acknowledged`. When the complete, current history confirms the
requested saved message is absent, the same reply carries a `result` with
`missingOpeningMessageID`. Only the matching reader, conversation and pending
place can consume that confirmation. The Mac HUD keeps its reader as the
conversation becomes ready. The paint receipt releases the remaining opening
rows. Restoring a place reads back through the saved message and one
preceding page when available. The HUD holds reading positions for
the lifetime of the chat pane. Switching conversations preserves the visible
line and its offset while the composer changes with the conversation. Leaving
at the end clears the position so the next visit follows new messages.

Face Link version 6 replaces the Mac `complete` receipt with `earlier`.
Each applied `pageRows` limit can request one extension. Scrolling asks for
one opening-sized page. An explicit command can double the extent at each
step until its message arrives or the script says `complete`. Each reader
holds its own extent and leading message at the transcript owner until
release, disconnect or the end of an offscreen capture. Disconnect cancels
and joins the store watchers independently of mounted readers.
A busy change in another conversation leaves an idle reader's groups intact.
Full readers share groups for the current session version. The body checks
the reader lifetime and inputs again after off-main preparation.

The connection owner creates a sink with `engine.face.attachSink()`, then passes
its epoch and correlated call closure to `attachRenderer(sink:call:)`.
`frameApplied` must name that sink. Close cancels and joins pending registration
before releasing the renderer for that epoch. `detachRenderer(sink:)` detaches the
matching feed first, cancels and joins presentation subscriptions, and reports
release failures. It does not stop a turn. The connection owns cancellation of
pending `FaceCall` requests; the engine holds only the typed call closure.

Failed acts on an attached connection, including applied-frame validation, return
their correlated failure. Act cancellation stops execution and its terminal reply
runs through `settle` with unknown effects preserved. An initial attachment
rejection returns its correlated failure and closes the link with that cause.
EOF, malformed framing or envelope correlation, pipe failure and owner shutdown
also end the connection.
The body and face share `diagnostics/FaceLink.log`, with PID and role on each
line. Past 32 MiB the writer takes an exclusive lock, tries to clone the record to
`diagnostics/FaceLink.previous.log` and truncates the open file. If the clone fails,
the new record names the cause. A failed truncate fails the write. Body
failures retain code, message and cause. Disconnect records precede cleanup.
Within a display frame the face checks every epoch and sequence. It applies
the latest counts between changes to queued notices, approvals, Inbox rows
or the open question. Removals, full replacements and barriers end each run.
The Inbox publishes settled changes and errors. It no longer sends the entire
list to mark a read in progress. Panel freshness supplies visible progress.
Frame receipts name epoch, sequence and barriers, and cancellation records name
their target request. Observations name their demand with `slot=`. Failure
details are credential-redacted.
The face draws failed automatic receipts in its inline window status without tearing
down its feed. Refresh and observation cancellation caused by a departing view
settles without status or toast feedback. Active observation failures appear in
that view. Refresh toasts belong only to explicit person requests held by a
mounted view task; arrival refreshes draw active failures in inline window
status, cleared by navigation or the person's dismissal.
Browser, update, Settings navigation and shared preference edits run in arrival
order in the main scene task. Each active failure has its own dismissible inline
explanation; closing that scene cancels the held command and releases queued
requests silently. The command owner and its feedback sit outside preference
availability, so an invalid root setting cannot prevent its Use default command
or hide its failure. Preference writes require the committed reply, including
any independent publication failure. Other receipt consumers retain committed
effects separately from publication.
Connector credential and Anthropic setup-token acts return a committed reply
with a redacted publication failure if their post-save refresh fails. Protected
entry uses the commit to clear the submitted fields whose revisions still match.
Window commands open the main window, including from a remaining detached
conversation. Preference edits open it only when its navigation is unmounted;
an existing scene handles them without taking focus. Each scene task captures
its own request before scheduling and consumes only that id.
The tour uses Advanced locally while its overlay exists; it neither writes nor
restores the person's saved view mode on teardown. Settings… (⌘,) and Settings
links request navigation with any explicit tab carried through delivery. Simple
opens Control's Settings tab. A checked Agent mode at delivery queues a separate
Advanced preference write with its own committed reply and failure feedback.

Native composer model, thinking, Fast, Trust and hand-back requests run in arrival
order in their visible conversation's view task. Leaving the conversation or its
page, or closing the view, clears queued controls and confirmation, cancels held
work and suppresses departed-view feedback. Active failures keep individual
dismissible explanations. Model choices use a freshly checked baseline, skip an
unchanged choice and hold Send from local admission through settlement. Full Mac
confirmation retains its opening conversation. Hand-back checks the driver's
acknowledgement rather than expecting a stored mutation receipt.

Panel refresh acts use the sidebar's canonical panel names. Providers and
Connectors call their checked owners directly; failures retain that operation's
cause. Other panel receipts name their own failed endpoints, never another
operation's mutable window status. A successful receipt is acknowledged.

Chat settings still check Mac permissions. An unchanged local access reading
can keep the current watch definitions. The Mac integration owner observes
the catalog file and recomposes watch readiness when it changes, replacing a
page-only redraw. An explicit Trust refresh reads the watches and current
access together.

Each Core presentation key has one producer task shared by its observation ids.
The last `unobserve` cancels and joins that producer. New subscribers cannot join
a producer still releasing its final reader. Platform observation setup is held
as a task before suspension, so disconnect joins setup before releasing it.
There is no timeout, polling or automatic replay.

`EngineFaceProjection` supplies layout, graph, dream diary/entry, mood,
individual run detail, contacts and helpers. `DiagnosticsPacket.swift` assembles
the Diagnostics page's recent-runs list. The projection copies owner state on
the owner's actor and assembles Shared values off main. A failed cognition restore
publishes mood as unavailable with no warmth value. Graph neighborhoods have
entity-keyed slots derived from the canonical graph snapshot; whole-graph updates
cannot replace a detail slot. Missing entities and failed storage stay explicit.
Inspector Live and Replay observations hold readers on the engine's existing
`TurnInspectorFeed`. The last observation releases its reader without stopping
the shared trace owner. Replay readers do not publish Live slots. Cards carry
the owner's actual vnode-observation health, independently of act admission.
The Mac renderer draws the controls and cards through `FaceView`. Each card
retains its selected feed value; its event collection reads at most 256 rows
per continuation, and expanding an event holds its shared document demand.
Provider call rows show logical input and reported output. Turn cards show a
subtotal for measured attempts in the current view and count attempts with
missing, invalid, or unrepresentable usage. A subtotal outside the integer
range is unavailable. Expanded call receipts retain the raw counters and
cache-write breakdowns.
Long evidence uses the shared TextKit reader rather than a row's text label.
These demands read the held Inspector value and start no trace subscription.
The renderer serializes selection, reverse rearm and closure through one held
view lifetime, joining release before admitting a new reader. Reverse
health/rearm calls describe the held view, mounted subscription and supplied
source health. A failed subscription remains a mounted, failed view. Offscreen
Inspector drawing starts no reader. `BodyFaceDoctor` measures the attached
renderer's Inspector through `AppDoctorPort`, including Doctor page-row actions.
It checks the canonical trace observer independently of the renderer report.
A disconnected renderer reports a closed Inspector. Other read failures report
failed health. Repair makes one attempt to re-arm the shared engine file
observer, then checks the renderer's replacement subscription. An inactive
observer stops that repair before subscription replacement. A later
subscription-call failure retains the source observation receipt. Repair names
the exact renderer connection, view and subscription. Changed selections refuse.
A replacement subscription without confirmed source health remains unverified.
Disconnect removes that connection's Doctor target.
Agent-view room observations use `TurnsFacade.readAgentScreen` with room/session
keys. Workspace, ability and source-file events refresh redacted read-only text;
watch failure stays unavailable. Home keeps its existing page face.
In Mac Chat, `TurnFaceProjection` uses the existing redacted turn steps to
publish a transient `PartFaceSnapshot` through `PartFaces` and its `LatestRead`
gate. The slot is keyed by conversation and each value names the exact turn.
Its native levers carry the turn and run IDs and the revision the Mac drew.
`PartFaces.actOutcome` checks the revision and drawn call before the owner
admits **Withdraw unstarted steps** or **Stop**. The resident dispatch owner
checkpoints withdrawal and leaves running calls to finish. Stop uses the
shared `ChatCancelFlag` owner for that run, including helper runs.
When the turn ends, settlement removes its feed value. A held Mac renderer
(Shotgun's step face) can still read the same turn's final steps from `TurnFace`,
including steps that arrive for the first time in its ending; the chat's turn
line keeps a submitted request whose reply is pending or unresolved, with its
**Check**, until it settles or is dismissed. A withdrawn proposal or never-run
withdrawal receipt reads “Withdrawn before start · no effect.” Proposal IDs
enter row identities as fixed-size digests. An ended call closes its displayed
start, and a stopped call with a confirmed effect reads “Effect recorded.”
In a reading that follows updates, a live row whose terminal evidence is
unavailable becomes unconfirmed. **Check** reads the exact withdrawal
checkpoint or the shared owner's durable Stop record for that run. A legacy marker
that names the run or is empty for the entire session also confirms coverage. The reader can dismiss an unresolved
reply after the turn ends. Transient slots use the existing FaceLink page key
and value types, outside the paired-phone snapshot inventory.
Waiting and unavailable states are explicit. `EngineFaceMindProjection` holds
independent cognition and context-health producers and supplies memory
diagnostics. Cognition events refresh frozen detail. `NativeContextFlowRuntime`
owns one payload-free health event source shared with its coordinator, source
registry and arena; it survives coordinator replacement. Lifecycle, source count,
reconciliation, feedback, generation, pressure and lease edges refresh health
through `CognitionViewFacade`'s existing `LatestRead`. Arena signals follow lock
release. Subscription precedes the initial read, and final release cancels and
joins the producer. Explicit refresh and context-mode readbacks use the same
health owner. Context events do not read cognition. The memory upkeep page refreshes status and diagnostics and reads the body's memory presentation, including embedding failures.
`EngineFaceContextProjection` supplies the composer's Context receipt through
the existing trace and provider readers. Turn-completion, provider-usage,
disclosure-file and routing events refresh the mounted session; the last reader cancels and
joins observation. Receipt rows retain measured shares, provenance and unknown
coverage. The saved disclosure is credential-redacted; its missing or unreadable
source has its own visible row and cannot become disclosed context.
The disclosure control also opens that source's missing/unavailable explanation.
Streaming trace writes do not reread the receipt. Source-watch failure publishes
Inspector health immediately, independently of a pending evidence read.
Onboarding's `start` act supplies its finished overview alongside the typed
disposition. The wizard needs no presentation subscription or observation-triggered
setup reconciliation. The identity editor reads the disposition's profile state;
opening its sheet starts no onboarding observation or setup reconciliation.
The Inspector uses the existing cutoff/day keys; there is
no separate query demand or query control.
`EngineFaceWorkProjection` reads Desk diagnostics and work detail from the retained
Desk revision, preserving each source's read failure. Make membership and version
selection use the engine's existing shelf; version previews use checked metadata,
read-only resource grants, file events and the shelf's canonical title projection.
The Sense presentation follows its existing registry/news owner and carries an
identity for the exact current view. Events recheck that identity and enabled
version before reaching the Sense runner. Registry failure withholds the view.
Desk search uses the canonical parser and fuzzy ranking against active items in
the retained revision. Its query and retained result end with the view's
observation. Close carries the shown update stamp through the gated
compare-and-set tool; note and park commands use the face's own presentation.
Failed tool outcomes keep note drafts open and cannot become committed changes.
Click and Return carry the rendered row's command snapshot, so a feed update
cannot retarget an already displayed Close.
Plain-text copy on the Mac checks whether the clipboard accepted the write.
Rejected writes surface in the command result or the view that offered Copy.
Run detail reads the complete canonical ledger; the history
list's 200-row limit cannot prove a requested run absent. Run contents pass
through the credential redactor before entering `RunFace`. The face derives
its run status from that record and carries the read state separately.

Checked command results retain their scope:

- Layout folding returns the writer's result. An identical fold makes no disk
  write. An invalid block or write failure returns its cause. Attach, capture, fold and
  observation read the layout owner's snapshot through the same ordered feed read.
  Publication settles a committed fold even if the request is cancelled.
- Stop submits the displayed run to `ChatCancelFlag` and replies after the durable
  Stop write succeeds or fails. The receipt confirms the request. Turn settlement
  supplies the terminal evidence.
- Retry returns refusal or its exact admitted identity and observed phase;
  missing terminal evidence remains unknown.
- Send carries the bubble presentation option and the message id the window
  drew the user's bubble under at Enter; the body pins a well-formed UUID as the
  turn's user row id and mints one otherwise. Provider choice goes through the
  checked chat-choice write, and continuation through the reply's retry action.
- Memory search returns its own `LatestRead` result, independently of later
  searches. A short query returns no performed search, not an empty result set.
- Shared conversation-anchor failure accompanies the accepted conversation in
  `CommittedResult.publicationFailure`.
- Session selection keeps the existing `activeChatSessionId` key; an empty
  selection removes that key.

`NativeAgentApp.prepare` installs `BodySettingsActHandler` before it opens the
face process's window. `BodyFaceTranscripts`, `BodyFaceVoice` and `BodyFaceServices`
supply transcript readers, speech/capture, resource grants, contacts, graph
sweeps, image regeneration through Desk's gated tool router and selected Desk operations.
Attachment intake carries the attachment in `payload`. Older intake requests
still require a valid transfer UUID and a string or absent session.
The shared-folder picker captures write consent in the resource it returns under
`grant`. Older replies still require their top-level consent to match the
resource grant.
Search and Agent-room projections use their canonical owners. The Chat note
sheet sends the Inbox row's drawn call and `expectedPageRevision` in `pageAct`.
The Inbox transaction uses reverse calls for its navigation and draft effects.
`prepareChatDraft` awaits creation when
there is no selected conversation and returns an applied composer edit; existing
text refuses the edit and all attachments are retained. Desk reply drafts use
that same renderer operation. Each mounted Desk editor registers with the
presentation owner and releases only its own registration. Refusal, conflict
and cancellation leave the Inbox read marker to its transaction, which writes
it only after presentation succeeds.
The duplicate body-window presenter is absent. Generic quiet commands bind scene, detached conversations,
composer reads and edit receipts to the originating connection. Their shared
session fences consume that window's selection without changing the body's
selection. Model and session writes keep their existing canonical owners.
At send, before the body answers, the session composer clears text matching the
submitted revision and edit time and removes the submitted attachments by ID; a
refused send puts both back. Receipts without an edit time leave draft text in place.
Work pane closure checks carry the caller's turn rather than the selected
conversation's turn. Copied pane visibility lives in that window's UI defaults;
show/hide receipts read it without changing the body's visibility preference.
Connector folder grants are checked before the workspace transaction; setup
cards retain the copied conversation. Sparkle's body updater sends its user-driver
events to the requesting face, whose native driver returns operation-bound
actions. The face checks connection and presentation ownership after suspended
bundle lookup or payload decoding. Disconnect invalidates pending presentation.
Each saved attachment gets a fresh bookmark on every successful read.
Identical bookmark bytes and a matching file stamp give the same read-only
grant ID. Mac readers resolve bookmarks through `ResourceGrant`. Attachment Open and Drag
surface the same grant or recorded attachment-read failure. A failed drag returns
the error to a drop destination that requests `public.file-url`.
The Settings data-limits action opens the reference at the renderer bundle's
resource root. A missing reference or refused macOS open returns its own failure.

Cross-process pointer input holds acknowledged preparation, routing and release
through the connection-bound motor owner; installed proof remains owed.

`EngineFaceMacControlProjection` observes the canonical driver and Trust owners.
Every physical takeover advances and publishes the driver generation, including
input while the person already holds control, so the drawn hand-back remains current.
Mac-control read failures stay unavailable in the value. Composer and Shotgun
hand-back controls require a person-origin activation using the same Shared event
classifier as body input. They capture the delivered driver generation at that tap;
`handBackMacControl` acknowledges only a matching generation actually granted by
`MacAttentionSessionStore`. Changed authority and unavailable observation refuse.
These controls do not emit pointer input or change Trust.
The visible Shotgun panel holds its own Mac-control observation independently of
the main Chat page; hiding it releases that reader. Step-aside calls wait for
any in-flight fade and protection acknowledgement, including calls without a
driver identity. A known turn reuses its settled outcome while the turn is held.
An attachment-only draft enables Shotgun Send while idle. During a running reply
the same primary button still stops the reply, and Return can submit the draft.

A width change never reaches the body: the press renders at the room column
and the window fits each user bubble to its own width. `resizeTranscriptReader`
is sent only when the text scale changes and the viewport height is finite and
positive; its geometry carries the laid-out viewport ids the press restyles
first. It stays on the reader's ordered command chain.
Link records name reader, script and base identities, and the settings frame's
mounted composer identities, without words or provider credentials.

Offscreen native captures prepare page, graph, dream, cognition and Inspector
values through their canonical readers before flushing the connection's frame.
A named Desk item or `board` uses a capture-owned reading from Desk's packet owner.
Capture does not depend on a mounted view starting observations. Diagnostic run
navigation validates and redacts the canonical ledger record before exposing its
native detail destination. Work pane capture carries the selected pane and
version-bound Make/Sense values. Native preview completion supplies the bitmap;
changed selections refuse, waiting stays waiting and Sense events perform no
action during a capture. Scoped resources and native readers settle on every
exit. Installed comparison remains required.

`BodyFacePalette` holds connection-owned search observations. The canonical
inventory, conversation ranks, transcript index and saved-result readers supply
finished rows with typed navigation targets and individual source failures.
A message hit's conversation target names its message, kept when a title or
preview match ranks the same conversation; opening it selects the conversation
and lands on the passage of that message holding the search words.
Unreadable transcripts keep their causes instead of becoming empty documents.
Settings navigation reads helper and connected-agent identities off main, then
uses the same row factories as the settings registry. The copied renderer holds
no search index, settings loader or matching cache. Query replacement joins
release before admission; Return waits for its typed query and a click retains
the target drawn with its row. Generic copied observation lifetimes also join
release, including when admission fails or the view closes during setup.
Chat, detached conversations, Shotgun, context receipts and dictation use that
same mounted lifetime. Cancelling a dictation finish wait leaves the capture and
other finish callers active. Both composers keep Discard available during recognition.
Changing session joins release before another admission. Offscreen drawing starts
no observation. The composer waits for a chosen
conversation before observing its provider presentation. Failed startup selection
draws its cause and an explicit reopen control. Active admission or release
failures draw in their mounted view; a departing view's cancellation stays silent.
Once dictation has a final transcript, the body joins its reader and settles
the finish reply with the transcript and any captured audio. The window keeps
waiting for that terminal reply if the caller cancels after dispatch.
A superseded dictation start that succeeds is discarded by its own operation ID.
The body registers conversation observation before starting its transcript read.
The held reader publishes a failed initial read through the conversation slot
and keeps observing the canonical source for an explicit reread.
Personality's own Name/document and Dream diary links select the copied native
editor or diary destination. They do not request a page-item document body.
The conversation column uses the canonical view-keyed session search instead
of global palette results. Its title/preview matching, section membership and
navigation failures keep their existing owners. Cancellation joins reader removal
and removes the view's retained search result.

Make export checks the originating conversation and selected shelf version.
It uses the canonical project destination/name policy before asking the face
for SavePanel selection. An existing work/prompt file requires confirmation.
A chosen export supplies a writable parent-directory grant and one filename;
the body preserves separate work/prompt outcomes. No export runs after a failed
index or metadata read.

Contact and helper thread slots read the canonical contact owner's published
history and live flights. Finished rows retain source failures, partial replies,
delivery receipts, restrictions and record-bound Stop/resend commands. Contact
documents use transient system messages through the existing press; copy, Find,
speech and message data do not read a synthetic chat file. These rows never
claim a first-visible resident reply. Contact states publish through the shared
per-session `LatestRead` and outbox; message actions preserve source failures.
Helper history reads the contact owner's checked result snapshot, excluding
results already represented in the thread. A plain helper navigation read
returns `entry_id`, `bot_id`, and `session_id` in the act reply for
acknowledged conversation selection. Last-reader release cancels and joins the
connection's observations and press work; sends remain with their real owners.

Observatory commands reach the resident cognition runtime. Manual work returns
its completed, skipped or failed outcome; a partial Clear or continuity save
failure retains its known effects. Configuration controls avoid identical
writes. Body rows preserve off, stale, invalid and absent evidence and project
the live provider belief explicitly. The persistence encoder does not define
the presentation. Rejected memory documents read rejected proposals by id;
active memories and proposal documents use their canonical readers. Document
presentation reads return credential-redacted text in the act reply.

Transcript geometry carries the laid-out viewport ids through subsequent press
updates. The body checks each applied script receipt; a first-visible reply
additionally names its reader, conversation, message and turn. Only an actual
draw in a visible active face reports it, and the body correlates its current
reply with the single-claim turn-render registry. Reader release follows any
captured first-visible receipt and the reader admission and script
acknowledgement it needs. Reader admission is reserved before store reads and
cannot outlive cancelled setup. Inbox publications update attachment cards
independently of streamed text; secure entry mounts only after the
window-protection receipt.
Protected card answers remain held by the mounted entry view through their checked
reply or caller cancellation. Active failures draw dismissible feedback there, with
submitted secrets and credentials redacted. Explicit Cancel retains the admission
hold until the client request settles. Entry closure or card/session replacement
cancels work and suppresses departed-view feedback. A revision published for the
same card does not cancel its answer. Setup return verification is held by the
mounted main, detached or Shotgun host and checks only that conversation's pending
controls. Page return, that host becoming key, setup dismissal and Simple setup
settings changes enqueue checked requests in arrival order. Active failures draw
credential-redacted, dismissible feedback in that host. Cancel, departure or a
different conversation cancels held work and clears queued verification; the next
request joins the previous operation before admission. Departed-host feedback is
discarded. A reverse control close does not hide the verification's correlated
failure or admit a replacement control. The body retains answer admission,
verification and verified-control settlement.
Per-session `LatestRead` and an ordered outbox serialize conversation
publications, including failures, across concurrent readers and resource reads.

The immutable slash registry and recognition live in NativeAgentShared, with
body-window execution in Dispatcher. The copied window presents locally and
sends typed conversation, provider, memory, note and scratch acts. Its persona
preference adapter notifies ContextFlow. `openBrowser` reaches the body's
existing browser window and WebKit owner.
Think and Fast carry an explicit field edit; their routing transactions do not
pin an inherited model or account or write the other control.

The renderer process mounts its views and reverse-call hosts from
`Sources/NativeAgentFace`. Attachment installs the call closure before admission. Disconnect joins
renderer-owned readers and captures while leaving turns alone. Capture and
keyboard protection aggregate local windows with per-epoch renderer groups;
credential entry awaits the body's exclusion receipt before drawing secrets.
The body owns the tool browser's WebKit window and the services the renderer reaches through the link.

Copied page taps carry their renderer connection on `FacePresentationPart` of
the admitted turn. Copied chat sends carry the same part into their tool calls.
`AppToolExecutor` binds an invocation's quiet host and presentation port without
replacing catalog, authority or receipt owners. `BodyFacePresentation` checks
that exact connection for reverse calls. Page images await its applied-frame
barrier, draw in the face and save through the body's artifact owner off main.
Scene reports supply the copied selection and mounted composer; Inspector
reports feed Doctor's connection-bound health owner. Native notification
responses retain the originating renderer and use the canonical engine action
owner. When a banner's page route is selected, the attached and unattached
paths resolve it through `FaceDestination`, including Memory suggestions.

Quiet composer/session presentation and connector hosts use the originating
connection. The face links
Sparkle for its native user driver, while the body alone owns the updater,
download, verification and installation. Native callbacks name their exact
operation and cannot answer a replacement interaction. Installed checks remain
required for presentation acceptance.

Offscreen transcripts consume the capture caller's prepared reader. They open
no live reader and send no applied, painted or interaction receipts; the body
capture owner releases that reader through settlement. A changed conversation
without the prepared reader refuses capture before drawing. A turn's renderer
binding does not require a live window for domain-only tools; connection checks
belong to the requested presentation.

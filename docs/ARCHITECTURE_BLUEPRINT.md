# NativeAgent Architecture Blueprint

Find the type that owns a behavior and follow the call from a surface through
the resident runtime to its result, record and presentation.

## Runtime Shape

`NativeAgentAppMain` installs the Mac ports and starts `NativeAgentApp`.
`NativeAgentEngine` composes the resident engine and supplies its chat
clients. `BodyFaceProcess` starts `NativeAgentFaceApp`, which draws the Mac
window.

`script/sync_build_declarations.rb` copies app package dependencies and
resources from `project.yml` into the root SwiftPM manifest. Embedded targets
stay in Xcode. Keep dependencies in the Core `Package.swift` that are
required for extension visibility even without a direct import.

All four Mac entitlement templates enable
`com.apple.security.personal-information.calendars` for hardened-runtime
Calendar consent. `script/verify_release_artifact.sh` requires the grant in
the signed app. See [Release setup](release_setup.md) for bundle and package
assembly.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/ProcessIO/ProcessPipeDrain.swift -->
| Location | Responsibility |
|---|---|
| `Sources/NativeAgentApp/` | SwiftUI app, Mac platform adapters and live engine assembly |
| `Sources/NativeAgentFace/` | Independent window process, Shared feed client and window-call routing |
| `Sources/NativeAgentSenseHost/` | Shared isolated JavaScriptCore executor for senses, tools, skills and ad hoc scripts; app supplies source/material and owns supervision |
| `Modules/NativeAgentCore/Sources/` | Engine, turn execution, domain stores, tools and policy |
| `Modules/NativeAgentCore/Sources/NativeAgentCore/ProcessIO/ProcessPipeDrain.swift` | Nonblocking pipe reads and EOF settlement |
| `Modules/NativeAgentShared/Sources/NativeAgentShared/` | Shared Mac/iPhone declarations |
| `iOS/NativeAgentMobile/Sources/` | iPhone UI and sync adapters |
<!-- END GENERATED BLUEPRINT -->

## High-Level Flow

| Behavior | Follow the owners |
|---|---|
| A message arrives | `MacChatTurnRuntime` on Mac, `ICloudIncomingTurnForwarder` for the phone, `TelegramPollLoop`, `SlackSocketModeLoop` and `ClaudeBridgeMessageRuntime` connect their surfaces to the resident chat path. `TurnAdmission` holds admission and arrivals. `TurnRunner` carries the admitted `Turn` through request assembly, tool rounds and settlement. See [Anatomy of a Turn](ANATOMY_OF_A_TURN.md) for state keyed by `NativeAgentCore.TurnPart` and [Stop](STOP.md) for settlement. |
| The agent acts | `ToolDispatcher` exposes `app` to the model. `AppToolExecutor` routes Home, page and item reads and uses `AppActions` for discovery and action binding. `AppActionEnvironment` carries admission to execution through the Trust and domain owners. See [One Door](ONE_DOOR.md) for discovery, authority, cards and receipts. |
| A part runs | `AbilityStore` owns part files and run state. `Parts` owns authored publication and execution, `AppScriptRunner` binds ad hoc scripts to the door, and BodyRuntime's `TurnProgram` runs the selected turn program. They reach `OwnedProgramRunner` for JavaScript execution. See [the part contract](skill_manifest_spec.md#the-one-form). |
| Something happens | Sources post a `Happening` through `Attention`. The intake commits it in `ExperienceStore` before handing it to `NativeCognitionRuntime`. The selected turn program supplies `weigh` for attention. `OrganismKernel` folds the body's share of lived moments. See [Experience](EXPERIENCE.md), [Attention](SUBCONSCIOUS.md#attention) and [Organism](ORGANISM.md). |
| Time or a watched source is due | `OneClock` holds declared deliveries for each data root, including Calendar's next window entry. `NativeAgentEngine.registerClockOwners` connects scheduled work, `ConnectorReadiness` coalesces EventKit changes for the Calendar and Reminders catalog watches, and `PartWakeCoordinator` routes matching signals to parts. See [Intentions](INTENTIONS.md#what-stays-a-rhythm). |
| The user reads or answers | `FaceFeedSource` carries typed slots and `FaceActRouter` returns commands to body owners. `BodyFaceConnection` serves the Mac Face. `MacSyncEngine` publishes phone snapshots that `iCloudSyncEngine` reads. `ForPerson` holds experience-backed matters and `AttentionRouter` owns delivery. See [Face Link](../Modules/NativeAgentCore/FACE_LINK.md), [Mobile companion](mobile_companion.md#transport-architecture) and [Experience](EXPERIENCE.md#delivery-and-face). |

`BotRunnerScheduler` admits helper jobs to `BotRunner`. The engine supplies the
helper's chat driver through `NativeAgentEngine.standingBotSession`. Each helper
uses its own transcript. See [Session conversations](session-conversations.md).

### Sense Helper Boundary

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentSenseHost/*.swift Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseHostLocator.swift Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseSandboxProfile.swift -->
| File | Responsibility |
|---|---|
| `Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseHostLocator.swift` | Installed helper address |
| `Modules/NativeAgentCore/Sources/SenseCore/Senses/SenseSandboxProfile.swift` | Deny-default helper reach and exact-IP network fences |
| `JavaScriptProgramRuntime+Bindings.swift` | Host namespace resolution and native call dispatch |
| `JavaScriptProgramRuntime+Bytes.swift` | JavaScript text, typed bytes and compression operations |
| `JavaScriptProgramRuntime.swift` | JavaScriptCore context lifetime, source leases and bounded execution |
| `Sources/NativeAgentSenseHost/PlugIO.swift` | Bounded binary plug frames |
| `Sources/NativeAgentSenseHost/main.swift` | Framed entry loop for the shared JavaScript executor |
<!-- END GENERATED BLUEPRINT -->

`HelperSenseRunner` handles registered sense requests and starts
`SenseHelperProcess`. `OwnedProgramRunner` runs authored programs through
`OwnedProgramProcess`. `JavaScriptProgramRuntime` executes JavaScript in the
helper and `PlugIO` handles its wire frames. The body supplies source, material
and access through the [Senses contract](SENSES.md#the-plug-protocol-helper--app).

## Source Map Convention

Directory labels are repository-relative. Unqualified table filenames are
relative to that directory. The Swift naming convention is one owner or facet
per file, named `Owner.swift` or `Owner+Facet.swift`. The generator validates
each row against its actual source filename. Search by type declaration.
`TurnAdmission` lives in `TurnAdmission.swift`, `JavaScriptProgramRuntime` in
`JavaScriptProgramRuntime.swift`, `ApprovalExecution` in
`ApprovalExecution.swift`, `WebSearchRoutes` in `WebSearchRoutes.swift` and
`SettingsPresentation` in `SettingsFaceCalls.swift`.
Place one `// Blueprint: <table row>` after the imports (or at the top of a
file without imports). Name the owner and its responsibility. The generator
reads each bundled JavaScript part's row from its header and description.

Generate tables from source with `script/generate_architecture_blueprint.swift`.
See [Executable Architecture Policy](#executable-architecture-policy) for
what its check covers. Read the named declaration for the behavior.

## App Source Map

### App

Directory: `Sources/NativeAgentApp/`

At launch the coordinator and Face share `AppModel.loadChatState`. The body
reads session identities, pins and the anchor, then `BodyChatCommands` commits
the selection. The remembered conversation gets no speculative transcript
read. Publishing the selection schedules the ordinary session list read
with retention and sidebar titles, turn lifecycle repair and stale-state
pruning against the still-current index at utility priority. This work
runs independently of whether [Face](../Modules/NativeAgentCore/FACE_LINK.md)
opens a reader for the returned identity.

`BodyFaceTranscripts` feeds the window from `TranscriptsFacade` through
Shared's `TranscriptPress`, which owns per-reader scripts. For a cold
transcript, `TranscriptsFacade` requests the last 64 message rows, or the
opening viewport's paragraph count if larger. The HUD, detached windows and
main conversation all start with this extent. Application and paint release
the rest of the opening rows. Each reader holds its row count and first
message across store refreshes. A saved place also requests one page before
its message. The facade combines those demands for the source read, and
each reader receives its own rows including the live reply. Release,
disconnect and the end of an offscreen capture drop the corresponding hold.

`ChatTranscriptCache` reads backward to JSONL boundaries and keeps the byte
offset before its decoded suffix. An extension reuses those rows only at
the same file revision. A changed revision starts from the new end, and
the facade checks the revision again after preparing the display. Pages
and complete reads use `SessionHistoryReader`'s exact-byte row memo and
keep queued rows and duplicates. A partial cache entry can only serve a
display extent it covers. Turn preparation, export and explicit full
refresh still read complete history independently of reader demand.
`isComplete` records whether the projection includes the beginning.

A reader compares its own session's busy state, live identity, row version,
row limit, receipt title and other-room inputs before regrouping. Full
readers share the facade's groups for that version. Selection, grouping and
conversation assembly run off the main actor. Sidebar title preparation
runs outside the cache actor. The selected extent applies even on a cache
hit, before message decoding, card preparation and attachment previews.
`TranscriptsFacade` memoizes decoded rows by path, selected row count
and file stamp. When a reader first loads the selected conversation without
a store watcher, the watcher's initial refresh resolves cards mirrored from
other conversations so their source histories do not delay the opening rows.
`TranscriptsFacade` accepts a missing message file only for a session indexed
with zero messages.

`TranscriptDocumentController` asks for one earlier page within a viewport
of the loaded beginning or when the page leaves space on screen. The
applied script's `pageRows` identifies the assembled extent even if no
visible paragraph changed. Find, Select All and beginning commands grow
the extent geometrically until AppKit has the entire document. A message
reveal stops when its target arrives. Copy, Copy as Markdown, Remember and
Revise wait only for the opening rows when the viewport cut a message.
A reveal lands on the paragraph containing the search words, or the first
paragraph of the message, and shows the text view's find indicator. A
complete document without that message, including an empty one, settles
the reveal as missing. A reveal for another conversation never lands here.

Each window's `TranscriptDocumentHandle` remembers the top visible block,
its message and line offset in memory when the reader leaves a conversation
away from its end. Leaving at the end clears the saved place. The body
searches backward for a saved message and prepares the selected extent
once it has the preceding context or reaches the start of the file.
Only a complete, current source can confirm that the saved message is gone.
The opening reply names the missing ID so the window can clear that exact
pending and saved place. Partial updates preserve the place until it arrives.
The window aligns the saved block to the top when it arrives, without a find
indicator or opening a fold. A reader move or explicit reveal cancels a
pending restoration. When older paragraphs arrive above the viewport, the
reader keeps the visible line at its offset through layout and yields to
the user's next scroll.
A transcript command's error clears when that same operation next succeeds, and
an opening-read error when the reader next receives a valid transcript.
The user's own message shows at Enter: the window mints its id, draws it in the
body's own Mac look (`TranscriptLook.mac`, in Shared) after the document's last
block and follows the end; it gives way in the same edit that brings the
document's block of that message, or when the body refuses the send.
A width change never reaches the body: the press renders at the room column and
the window fits each user bubble to its own width, in the viewport at once and
elsewhere in the short layout passes or when a live resize ends, keeping the line
under the user's eye (or the end, when following); while the user drags the scroller nothing
moves the clip or resizes the document under it.
The user's own message says what became of it from what is saved, on a line
under its bubble, apart from the tag above that says where it came from:
**Waiting** only while that conversation has a turn working and the row is
saved awaiting its turn (`awaitingConsumption`), so with no turn working it never
shows, even for a row a Stop left unconsumed. Only a message sent while a turn
holds the conversation is saved awaiting; one that starts its own turn is saved
without the flag, so its turn takes it without rewriting the transcript; **Stopped partway** when its turn's
reply row (same `runId`) was saved cancelled. A live user bubble that stands in
for the saved row carries the saved row's `awaitingConsumption` and `runId`.
`BodyFaceTranscripts` reads both from the conversation it projects; nothing
else is claimed.
`BodyFaceTranscripts` sets `waitingForPerson` to `true` for a visible pending
approval or inline card needing attention. With neither visible, a partial
read yields `nil` and a complete read yields `false`. See
[Face Link](../Modules/NativeAgentCore/FACE_LINK.md) for the reader lifecycle.

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/FaceConnection/ -->
| File | Owns |
|---|---|
| `BodyCardActions.swift` | Body-owned inline interaction answers and verified-control settlement |
| `BodyFaceConnection.swift` | Body pipe endpoint: attach, feed receipts, act dispatch and correlated window calls |
| `BodyFaceDoctor.swift` | Doctor reads the only Inspector and binds subscription repair to its connection and view |
| `BodyFaceMotor.swift` | Connection-held motor acknowledgments and driving feedback for the separate face; pointer notes cross at most one per 16 ms |
| `BodyFaceNotifications.swift` | Native notification effects retain their originating renderer and canonical body action owner; a card's notification lands on that card's transcript row |
| `BodyFacePalette.swift` | Connection-owned global search using the canonical inventory, ranking and saved-result owners |
| `BodyFacePresentation.swift` | Connection-bound tool presentations and applied-frame page screenshots |
| `BodyFaceProcess.swift` | Body-owned child process, inherited pipes and explicit window reopening; process exit owns retirement; orphans end |
| `BodyFaceServices.swift` | Body-owned contact, Desk, graph and resource acts for the separate window |
| `BodyFaceTranscripts.swift` | Connection-owned press readers, live conversation projections and checked transcript resource grants |
| `BodyFaceVoice.swift` | Body microphone, speech and attachment reads publish operation-bound values to the window |
| `BodyFollowHistory.swift` | Attach the connected Face to presentation memory and submit journal receipts |
| `BodyInboxCardActions.swift` | Copied Inbox effects return through its pipe; draft receipts confirm the applied renderer edit |
| `BodyOAuthPlatform.swift` | Body OAuth protocol adapter; only authentication-session presentation crosses the pipe |
| `BodyQuietChatCommands.swift` | Connection-held quiet composer snapshots, CAS edits and canonical session commands |
| `BodySettingsActHandler.swift` | Body platform acts, chat settings and grant refreshes, mounted presentation demands and pipe-owned reverse calls |
| `BodySettingsPreferences.swift` | Body dispatcher preference projection and declaration reads |
| `CommandPaletteInventory.swift` | Saved palette destinations, shared inventory and deterministic ranking |
| `QuietSelfAdminRender.swift` | Read Chat text from one independent transcript and render page-owner text, card facts, catalog and screenshots |
| `SettingsNavigation.swift` | Body navigation requests opening the renderer's canonical Settings pages |
| `TodayView.swift` | Activity section names for body navigation requests |
<!-- END GENERATED BLUEPRINT -->

### Face

Directory: `Sources/NativeAgentFace/Chat/`

`NativeAgentFaceApp` mounts the window from `FaceSession`.
`TranscriptDocumentController` applies the mounted reader's paragraph
scripts. See [Face Link](../Modules/NativeAgentCore/FACE_LINK.md).

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Chat/ -->
| File | Owns |
|---|---|
| `ChatFaceCalls.swift` | Mounted conversation, detached-window, composer and acknowledged chat-draft reverse calls |
| `ChatFocusedCommands.swift` | `ChatFocusedCommands`: Visible-window commands |
| `ChatInboxStrip.swift` | `InboxStripContainer`: Inbox projection; reads do not resolve |
| `ChatShellPresentation.swift` | `ChatShellStatus`, `ChatShellCopy`; waiting/failure status and composer/greeting copy |
| `ChatShellViews.swift` | Shared header and the room column it and its notes sit in, conversation slot rows (a running one says so in place of its age, beside its origin; one whose pin could not be read marks it at rest), title selections, row-local relative age, the empty room's greeting and its chips, the conversation's waiting line, `chatNotice`, and the surface a transcript notice sits on (HUD glass inside the HUD) |
| `ChatView+Attachments.swift` | `ChatView`: `toggleVoice`, `captureScreen` |
| `ChatView+Conversation.swift` | Conversation, read availability, composer and cross-surface observation |
| `ChatView+DetachedSessionMenu.swift` | `DetachedSessionMenu`: conversation window commands |
| `ChatView+PinnedSessions.swift` | `ChatView`: feed pin presentation, body pin acts and local drop intake |
| `ChatView+SessionActions.swift` | Session rename and export acts; saved transcript and speech remain body-owned |
| `ChatView+ShellColumn.swift` | `ChatView`: identity-only conversation sections, archive and row commands |
| `ChatView+SlashCommands.swift` | Draft-preserving sends and slash command dispatch |
| `ChatView.swift` | `ChatView`: local composer state, feed demands and mounted lifecycle; stale-panel notice leaves |
| `ChatViewStateCoordinators.swift` | Composer clearance, one-shot clear, occurrence-preserving toasts and Shotgun's turn-steps face |
| `DetachedChatPanel.swift` | `DetachedChatWindowController`: session windows, pins, frames, focus and teardown |
| `DetachedChatPanelView.swift` | `DetachedChatPanelView`: the session's composer, its window's transcript handle and its Latest |
| `MacChatOtherSessionsBanner.swift` | Shared cross-conversation movement with existing navigation; its Stop names the turn it shows |
| `SessionDragSourceView.swift` | `SessionDragSource`: AppKit desktop-detach bridge; one shared mouse monitor, installed while a row exists, routes a press to the row under the pointer |
| `SessionRow.swift` | `SessionRenameRow`, `ChatRenameStateMachine`: exactly-once rename settlement |
| `TurnFace+View.swift` | Session-keyed turn slot reads and rendering of encoded preview images |
<!-- END GENERATED BLUEPRINT -->

#### Accounts

Directory: `Sources/NativeAgentFace/Accounts/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Accounts/ -->
| File | Owns |
|---|---|
| `AnthropicSetupTokenInput.swift` | A protected shared form sends transient setup-token bytes to the Anthropic owner; its Save and close are drawn by the setup sheet through a `FaceProtectedFormHandle`, and a save hands back to the sheet to read the account again |
| `AppConnectorPlatform.swift` | Protected account windows requested by the body; an account's window is titled with its name and hugs its sheet |
| `CodexCLIOfferView.swift` | `CodexCLIOfferView`: the Codex CLI sign-in found on this Mac, offered as another way into ChatGPT (use it or ignore it), and the repair of its unreadable saved consent |
| `ConnectorWizardView.swift` | Protected shared Slack setup retains public edits and sends token bytes only to its native owner |
| `GrokSecureSetupCard.swift` | Shared protected routine entry sends transient credentials to the native Grok owner |
| `NativeOAuthPlatform+SessionRunner.swift` | Authentication callbacks, explicit cancellation and one session settlement |
| `NativeOAuthPlatform.swift` | Authentication-session presentation scoped to the body's operation |
| `OAuthSignInButton.swift` | `OAuthSignInButton`: the inline browser sign-in (first run, the empty chat) on an `OAuthSignInFlow`, its words in `OAuthSignInPresentation`, and the `OAuthProvider` accounts that sign in that way |
| `OAuthSignInFlow.swift` | `OAuthSignInFlow`: one provider's browser sign-in run and its credential acts (sign out, Codex CLI consent), held by whichever view draws the Sign in button |
| `ProtectedFaceEntry.swift` | Credential-sheet content appears only after its actual window is excluded by the body |
| `ProviderConfigSheet.swift` | One setup sheet for every account, filled by its `ProviderSetupWords`: one sentence, the one field or Sign in button, an optional Chat model, other ways in and the account's care folded away, and one primary action at the bottom trailing edge that becomes Done once connected; the sheet hugs what it shows; protected drafts and committed account readbacks |
| `ProviderPrimaryButtonStyle.swift` | `ProviderPrimaryButtonStyle`: the setup sheet's primary on the house `.shellProminent` fill, which, while it cannot act yet, keeps its fill at half strength so it still reads as the button that will act |
| `ProviderSetupWords.swift` | `ProviderSetupWords`: the only thing a provider supplies to its setup sheet — how it connects (browser sign-in, an API key, a token a command prints, or a sign-in its own file holds), the one short sentence saying where that comes from and a quiet second line, the field's words, any other way in, and which browser sign-in belongs to it; an account the app does not name gets the key shape |
<!-- END GENERATED BLUEPRINT -->

#### AppModel

Directory: `Sources/NativeAgentFace/AppModel/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/AppModel/ -->
| File | Owns |
|---|---|
| `AppModel+ChatActions.swift` | Chat acts, slash-command mutations (the draft clears at once and comes back with the reason if refused) and typed admission receipts naming the accepted turn; a send holding a preparing attachment is refused; the body owns execution and settlement |
| `AppModel+ChatSessions.swift` | Local drafts with attachments held from the moment they arrive, one submission per session, each sent message shown from Enter until its conversation carries it or the body refuses it, a conversation spoken in from here never the empty room until the body refuses every send in it before accepting one or counts its messages, and a cleared conversation's marks and unsent bubbles from before the clear forgotten, body-confirmed selection and composer compare-and-set calls |
| `AppModel+ChatState.swift` | Drawing selections and explicit body refreshes; mounted views hold observations |
| `AppModel+CountsFace.swift` | Per-control selections of the agent's finished counts and panel freshness |
| `AppModel+GraphCapabilityActions.swift` | Research commands consume typed body replies |
| `AppModel+MacChatTurnPort.swift` | Renderer Stop requests naming the displayed turn; execution, continuations and turn settlement belong to the body |
| `AppModel+Onboarding.swift` | Onboarding commands and durable disposition readback through the body |
| `AppModel+PanelRefresh.swift` | Scoped body refresh acts and selected panel freshness presentation |
| `AppModel+PersonalitySelfImprovement.swift` | Persona forms and document refresh through checked body acts |
| `AppModel+ProviderCommands.swift` | Provider presentation and commands over FaceClient; save replies carry the committed choice |
| `AppModel+Refresh.swift` | Checked refresh replies and user-request feedback |
| `AppModel+SchedulerActions.swift` | Desk creation through the body act owner |
| `AppModel+SettingsFeed.swift` | Finished settings readers and scene-held preference write admission |
| `AppModel+ShellLayout.swift` | Checked shell layout selection from the layout face |
| `AppModel+SkillsIntegrations.swift` | Doctor and Inbox acts; the body owns their effects |
| `AppModel+TrustActions.swift` | Trust, backup and Mac control requests through the body dispatcher |
| `AppModel.swift` | Renderer selections, shared edit drafts, each page's ask bar record, each live pane's one session (`PaneSessions`) and the pipe client's finished face values |
<!-- END GENERATED BLUEPRINT -->

#### Cards

Directory: `Sources/NativeAgentFace/Cards/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Cards/ -->
| File | Owns |
|---|---|
| `CardChrome.swift` | Shared protected card forms retain nonsecret edits and route secret bytes to the card's own control |
| `CardControls.swift` | Native card presentations and checked verification; mounted hosts own return work and feedback |
| `SimpleSetupPanel.swift` | Setup hosts hold conversation-bound return verification, cancellation and dismissible feedback |
<!-- END GENERATED BLUEPRINT -->

#### Chat/Composer

Directory: `Sources/NativeAgentFace/Chat/Composer/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Chat/Composer/ -->
| File | Owns |
|---|---|
| `ChatClipboardAndAttachmentSupport.swift` | Picker, paste and drop transfers held in the draft while the body validates them; capture acts |
| `ChatComposerChrome.swift` | `ComposerKeys`: editor-scoped Tab, slash, Shift-Return and attachment paste interception; shared composer chrome |
| `ChatComposerDraft.swift` | `ChatComposerDraft`: Session-owned text, edits and one dictation shared by Chat, HUD and detached composers |
| `ChatComposerInput.swift` | `ChatComposerInput`: draft-local text entry, slash menu, recipient chip and command-key handling |
| `ChatComposerSettings.swift` | Native composer menus, context receipt and view-held control requests with checked feedback; its Mac-control and conversation observations and settings refresh run only while its window is seen (ordered in and not occluded), its menu anchors and its registration as the composer `QuietSelfAdmin` serves only while its window is ordered in, and an admitted control request keeps its lifetime |
| `ChatContextFillBar.swift` | `ContextFillPresentation` window and percent words over the Shared usage; missing measurements remain unavailable |
| `ChatPlatformAdapters.swift` | Chat platform adapters: attachment drops with mounted-page visibility |
| `ComposerContextReceipt.swift` | Shared receipt rows and demand-read context disclosure from the body |
| `ComposerControlCommand.swift` | Checked native composer requests retain their conversation and real body result |
| `ComposerShellState.swift` | Mounted menus, context receipt, Trust confirmation and ordered composer control requests |
| `FaceComposerFocus.swift` | Accessibility identifiers for mounted native composers |
| `FaceDictationObservation.swift` | Mounted dictation feed and delivery to the active input |
| `FaceVoiceInput.swift` | Operation-scoped renderer dictation actions and readback |
| `HeldControlSize.swift` | A native control sized once per text size: its ideal size is measured the first time it is asked and answered from then on, and it is placed at that size, so a question from above never reaches the platform control |
| `QuietComposerCommands+Presentation.swift` | Feed-only composer labels and body-owned routing transactions; window card call endpoints |
| `SlashCommandMenu.swift` | Filtered selection from the shared slash command registry |
<!-- END GENERATED BLUEPRINT -->

#### Connection

Directory: `Sources/NativeAgentFace/Connection/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Connection/ -->
| File | Owns |
|---|---|
| `ApplicationLifetime.swift` | Scene mounting and navigation, window following and learned moves between pages |
| `FaceCallRouter.swift` | Renderer reverse-call dispatch and the applied-frame page capture callback |
| `FaceHitches.swift` | The window's record of each main run-loop pass busy past two frames while it is seen: how long, its page, key state, launch phase, whether a sheet's own motion ran inside it (`sheet`) and the work it was doing, written to the link record off main |
| `FaceReports.swift` | Ordered scene and Inspector reports from renderer lifecycle events |
| `NativeAgentFaceApp.swift` | Copied window bootstrap; its only agent owner is the inherited pipe client; it ends with its body's process |
| `PipeFaceClient.swift` | Renderer act correlation, frame application and body-call dispatch over the inherited pipes |
| `PresentationOccurrence.swift` | Connection-bound optional presentation, answered once by the initiating control and journaled until acknowledged |
| `RendererProtection.swift` | Whole-renderer protected windows, lifecycle notifications, ordered acknowledged publication and the HUD panels yielding to the agent's pointer until it is done or the panel folds or closes |
<!-- END GENERATED BLUEPRINT -->

#### Design

Directory: `Sources/NativeAgentFace/Design/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Design/ -->
| File | Owns |
|---|---|
| `AgentActivity.swift` | `AgentActivity`: the one reading of what the agent is doing, from the turn's face, the Desk's waiting flag and the turn clock, that the mark, the turn line, the Presence card and the glow each express; it turns still at one scheduled instant, the same everywhere |
| `AgentMarkAlive.swift` | `AgentMarkAlive`: the agent's one living mark, the same everywhere it appears; eases between states and draws only while it moves and its window shows; `AgentMarkWindowWatch` reports a view's `WindowPresence` (window ordered in, and seen: ordered in and not occluded) |
| `AgentMarkField.swift` | `AgentMarkField`: the living mark's drawing, one light field (halo, core, orbiting motes) shaped by `AgentMarkUniforms`, a plain pulse below the field's floor, and every tunable |
| `AgentMarkUniforms.swift` | `AgentMarkUniforms`: the living mark's field values for each kind of the agent's activity, and how they ease toward one another |
| `AlivePageKit.swift` | Shared page styles (the window's `.mac`, the HUD page's `.hud`, whose section headings step in to their content's edge, the agent's HUD pane window's `.hudPane`, its face's rows on the pane's own edge and its sections one sheet, as far apart across and down as the pane's own inset, and `.hudLevers`, its strip's levers in the bar's quiet worded control with no hover band, each handing faces the house figure and caption type (the window's its page title and line too), the shell's calm, trouble and needsYou inks on the window and the glass inks on the HUD, the motion glide and the HUD status well), native header and accessibility-aware card surface; `macFaceStyle()` also hands a face the shell's three word inks |
| `MoodTint.swift` | Feed warmth drives local display damping; window visibility owns the animation timer |
| `NativeAgentDesign.swift` | Shell layout values and shared surfaces: the house inset, glass surface and sheet ground, the `shellCard`, `shellPlate`, `shellControlSurface` and `quietCard` recipes, the page column, the waiting dot (its breathing halo a layer animation, never a main-thread frame), and the room's sheet and lamp |
| `NativeAgentDesignTokens.swift` | Mac values: `NativeAgentShell` inks, fills and scrim, the card palette with its sheet ground one rung below, `QuietCard` for SwiftUI and AppKit, the `ShellRadius` ladder, `ShellSheetSize`, page metrics, the `hair` spacing step and brand; the rest of spacing lives in Shared |
| `NativeAgentMotion.swift` | `NativeAgentMotion`: shared transitions and named durations, loop periods, curves and springs (the thinking glow reads its own here); Reduce Motion stops layout, retains fades |
| `NativeSearchField.swift` | `NativeSearchField`: NSSearchField bridge at the label role, following the Mac's text size, that publishes text edits and is turned off while its view is disabled |
| `SheetCloser.swift` | A sheet's frame and way out: `ShellSheetHeader` (title and a Done word with Esc, no drawn rule under it; in place, its title and Done handed to the stage's bar), `shellSheetFrame(_:)` at a `ShellSheetSize` (in place, the stage's room with no minimum; a system sheet opened inside a stage, no wider than its room), and `closable(_:)` for a headerless sheet: the one close glyph, Esc, and a click anywhere outside it |
| `ShellControls.swift` | The Mac's control treatments: `ShellInk`, the three inks (text, quiet, faint) and the two status inks (trouble, calm) as one style that takes the HUD's own white levels and the glass's status inks wherever it is drawn on HUD glass and the shell's inks everywhere else, `.shellFocusRing(_:focused:)`, `.shellPlain` words and `.shellGlyph` glyphs (quiet ink that lifts on hover, a fill on press, eased unless Reduce Motion is on; inside the HUD a wash of the HUD's ink for both), `.shellProminent` fills, and `ShellCloseGlyph`, the one close glyph for bars too tight for a word |
| `ShellStates.swift` | The Mac's two waiting faces: `NativeEmptyState` (a title, a line and at most one `ShellStateAction`, which may carry the own-control name the agent rings it by, at an inset its column chooses) and `ShellLoadingState` (a small spinner, still while its page is hidden, and what is being read), both in the word inks the HUD turns to its own |
| `ShellType.swift` | `ShellType`: the Mac's type scale from caption to page title (and the agent's name in the page title's serif) with its AppKit twin, scaling together with the Mac's text size and an optional reader zoom, plus the page-row and older system-style roles at their exact recipes; `NativeAgentFont` names those older roles (the widget's type) |
| `ShellWords.swift` | `ShellWords`: the window's small shared phrases, said one way everywhere (a step's place in a sequence) |
| `ThinkingGlow.swift` | `ThinkingGlow`: leaf-layer working shimmer and composer rim lit while the agent's activity thinks or acts (and, for the whole turn, writes), giving way when reply text begins, when it needs the user, stops or turns still |
| `WindowHaze.swift` | Mac window haze palette, controls and shared `HazeView` presentation |
<!-- END GENERATED BLUEPRINT -->

#### Desk

Directory: `Sources/NativeAgentFace/Desk/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Desk/ -->
| File | Owns |
|---|---|
| `DeskDebugPanels.swift` | Finished body Desk diagnostics |
| `DeskFaceEditors.swift` | A shown Desk page's editors await chat draft receipts (a Desk page kept hidden holds no editor, answers no palette request and closes its Find item when left); notes commit through the body owner; a selection is a passing notice, and any other Desk command outcome or failure stays over the page in full words, announced to VoiceOver, until the user dismisses it |
| `NewDeskTaskSheet.swift` | Shared task form with retained drafts, field validation and owner settlement |
<!-- END GENERATED BLUEPRINT -->

#### HUD

Directory: `Sources/NativeAgentFace/HUD/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/HUD/ -->
| File | Owns |
|---|---|
| `ConversationPaneView.swift` | One of the agent's panes: the shared FaceView over its page slot and door, its leaves drawn as a page's are, its line a caption directly under the bar's or tab's title and above its sections, which scroll above its levers held as a fixed strip at its foot that no filter hides (under a bar that carries its title and Close, the strip draws neither, its levers in the bar's own quiet words, and every part of the face starts on the pane's one inset, the first a row-gap under the bar, its drawn structure changing (a section, its block's kind, its rows or the columns) crossfading in place in a HUD pane unless Reduce Motion is on, while it tells its host its natural height for the presentation it draws: the face's full height, at least one row, with the strip and insets, once the body and the strip of that revision have each measured), each act through its door told to its host as the user's touch, its session the pane's one (`PaneSessions`, so drafts, selection, folds and scroll go with the pane between its hosts; made only while its slot holds the pane, and a private one when drawn offscreen or once the pane is gone), its scroll position held there as a page's is, the presentation it draws handed to that session while it is the host that took the pane last (so Send, Keep and asks set the pane's pending edits first) and, when it is on screen, named to `PaneLook` as mounted, a link on it followed as a page follows one (an approval opening its detail sheet) and one that fails said in place, and what keeps it from drawing (its reader refused, or its face not ready) told to its host, its end told to its host with the page it was kept as, if it was, its last face held while its host lets it go; a HUD pane window and the Work pane's Pane tab host it |
| `HUDController+Clear.swift` | Where a new pane given no place opens: the spot nearest the one it would take, inside the visible frame, its glass one margin clear of every rectangle it avoids (the other panes' glass, the chat's composer with it, the pointer's resting spot, the frontmost app's windows), or none when the screen holds no such spot; the frontmost app's windows, read from the window list, are another live app's with usable bounds: the frontmost app's, or when this app is in front the app's whose window stands frontmost behind it, so a pane opened while the user types in the HUD clears the window the user works in; never this app's own, and none when no such window shows |
| `HUDController+Palette.swift` | The command palette in HUD view: while the HUD is up it alone answers the palette request (the Desk shown in its page pane answers with its own instead, as the window's Desk does), opening the shell's one `CommandPaletteView` as a pane on the HUD's glass, centred on the display of the pane the user types in (else the pointer's) a fifth of the way down and growing downward, the places closed first so a choice opens as the page, not a peek, and taking keyboard focus; Escape or a finished choice (its `isPresented`), a press anywhere outside its glass, or its window resigning key closes it through the HUD's leaving motion, and keyboard focus goes back to the pane that had it when the palette still held focus, or to Chat when the choice opened Chat |
| `HUDController+Places.swift` | The places' hold: the card, its places and their peek are one held thing, judged from live state each time something that can change it happens (a pointer move, any press or release, a panel resigning key, the app resigning active, a Space change, a popover, sheet or window closing, a field ending editing, the card or the peek moving, resizing or closing, a display change, the unfold finishing): held while the pointer is on them or on a window, popover or sheet of theirs, and judged afresh at once; otherwise one 0.3 s grace deadline is armed, which on firing closes the places unless the pointer came back, a press is in flight, a field in the peek is being edited, a popover or sheet of theirs or a destination in place on one of them is up, or the pointer is still moving on its way from one toward the other (then it is armed again); places opened with the pointer off the card (an accessibility press) are kept (`placesKept`): no judgment or grace closes them, a place chosen from them becomes the page and folds them; a press outside closes them at once, as does Escape sent to the peek or to a HUD pane with no text in focus and no sheet, never marked text; the controller keeps one stage per pane (`sheets(_:)`): while one holds a destination in place a hover cannot replace the page under it, Escape from any HUD pane but the command palette, which closes itself (never marked text), closes the most recently drawn destination before anything else, and a pane departing closes its destinations first (`departing`); they unfold out of the card and fold back into it on the glide, the peek leaving from the same frame; while Agents or Helpers glide open or shut inside them, the card's window is held at one height owned here (`holdPlaces`): never lower than the surface now plus every moving fold's remaining growth, released only when no fold is moving, so the surface grows and shrinks from the card's edge and the window settles once; inside means inside the surface as drawn (`placesGlass`: the reported frame cut to the card and the unfold), never the room a held window keeps, and any change to that surface clears the Presence pane's cached hit area (`placesReshaped`) |
| `HUDController.swift` | `HUDController`: HUD mode entry (telling the body it is up, so the panes kept until closed come back, each opened quietly where the user last left it, its hand-made size kept) and exit (the Work pane turned to its Pane tab when the pane it holds for the open conversation, the one the agent showed last, showed in its own window, so the pane continues there), the panes' panels, each placed before it arrives and let go through `HUDMotion` (a leaving page or Work pane keeps drawing what it showed), chat fold, page pane with its peek and its kept frame, the Work pane beside it (Look, Make, Sense), the command palette's pane (`HUDController+Palette.swift`), the agent's pane windows (opened, placed, sized and tossed by `framePane`, which answers a show once the presentation revision it asked for has measured at the pane's own width and been hugged, or with the plain reason it cannot (`settledRoom`: replaced by a newer show, every wait of a presentation the pane's published one displaced settled once, drawn or not, unable to hug, unable to draw, closed or cancelled; what keeps it from drawing named in the room, `undrawn`), and answers every room with the HUD's glass as this window resolved it and whether Reduce Transparency draws it solid, each as tall as its drawing until a height the agent gives or the user's resize makes it exact (`hug`: its natural height, between one row and the lesser of 70% of the display and the room between its resting edge and the display's far edge, held on the visible frame, its resting edge held as it was placed or dropped, snapped while it arrives, else eased on the glide unless another kind of move is under way, a glide in flight retargeted on the stage it was given over its whole reach, its speed carried, the clicks then routed afresh), whether the user has hold of one whose presentation is leaving, the room it answers with, each pane's own glass look in it, a kept one's window, which keeps the glass look the pane had at Keep beside its frame), the HUD's glass look (the standing `nativeagent.hudGlass` preference), the peek a place shows (a link, page or tab followed once the user has acted in the peek moves the peek instead of keeping it; hovering never replaces a page whose field is being edited or that holds a destination in place), the card's and the peek's moves, resizes and closing handed to the places' hold (`HUDController+Places.swift`), and `HUDLayout` memory (an unreadable record, bytes that do not decode or a value of another type, left untouched: entry locked with the chat folded to the orb, said on the places, nothing written by the HUD or by a pane closing while it is off until a clean reopen); a pane window's drawing, touch and end speak only for the window that is that pane's now (a show of a pane whose window is leaving opens a fresh window), an end closing and forgetting the pane only while its slot is still empty; a Chat jump from the command palette hands Chat the keyboard |
| `HUDGlass.swift` | `HUDGlass`: the one material every HUD pane and every surface inside one is drawn in (a ground, resting sheen, a 1 pt rim; painted, or system Liquid Glass tinted by the look and dimmed by its clearness behind one switch), coated by the look in force (`Coat`: today's black at 0.67 with a white sheen and rim when no look is set, else the legible ground `GlassLook` draws, its rim, sheen, lifted outline, shadow and status well taking their colour from it, crossfading to a new look unless Reduce Motion is on), with depth by state (flat at rest; the surface under the pointer in the pane that owns the click risen a hair; deepest while lifted, its outline concentric with the glass; set down from raised to rest over the glide), each surface's rim lit at its point nearest the pointer (`HUDGlassFeel`, the pointer in the pane's own coordinates), animating only while its window is shown and Reduce Motion is off, the look's solid ground under Reduce Transparency and in offscreen reads, one plain white 1 pt line under Increase Contrast, the resting rim under Reduce Motion; the words' dark edge (`hudInk`, today's faint halo, deepening and widening with a clearer look as `GlassLook.edge` says, the edge the legibility law counts on), their white ink at three levels, the third no fainter than the second so every word on the glass keeps the legibility law's 4.5:1 (`hudWords`, for a live pane, its drawn capture and a view the transcript hosts on the glass alike, a no-op when off so a hosted view keeps its identity and state as the HUD comes and goes, naming the secondary level as the drawings' quiet ink so a chart's or canvas's captions and a pane's title wear it exactly; `plateWords`, the shell's own inks again on an opaque plate the glass carries, such as a card or an attachment chip) and a dark well that keeps status words legible over any desktop (`hudStatusWell`, at least as deep as the words' edge, nothing outside the HUD); a surface carried by the glass around it (`hudCarried`, the presence card inside its places) draws none of its own |
| `HUDMotion.swift` | `HUDMotion`: the one motion every HUD pane shares: arriving and leaving in place (fade and a 0.97 scale on the glide spring, a plain fade under Reduce Motion, ordered out only after, a leaving pane's destinations in place closed before it goes; a quiet arrival ordered in behind its level, raising nothing; the same animator unfolding the places out of the presence card and folding them back, a cross-fade under Reduce Motion), the places' 0.3 s hold grace, hold, lift, magnet, ghost, haptic, a drop telling the pane the edge it now rests on, spring settle on the shared settle values, a size change eased on a still stage (staged once over its whole reach; a glide retargeted mid-flight keeps its animator and stage and carries its speed into the new target, its drawn frame kept inside the stage, so a pane following its growing drawing flows rather than steps), chat and page resize |
| `HUDPanel.swift` | `HUDPanel`: one clear-glass panel per HUD pane, the agent's own panes each one by its key; the panes typed in (chat, page, Work, the agent's panes, the command palette) are app windows a click activates, Presence, Views and the orb are non-activating; drawn at the presence (opacity and scale of glass and content) and on the still stage `HUDMotion` steps it through; keeps its pane's real bounds on screen (`paneBounds`, read once per real change of its frame or stage, the same frame reported again by a move, a resize and the frame set ignored) and `HUDTouch`'s cached hit area for it (`touchRect`, cleared with them); tells `HUDTouch` when it is ordered or made key; tells its glass (`HUDGlassFeel`) the pointer in the pane's own coordinates once per display frame while the pointer is within reach or its glass is still lit, except while an edge is held, whether it is shown, and when it is set down (arriving, settling toward a destination, or let go after a lift); a press or key in the page tells the controller the user acted in its peek; it marks itself handled once the user's hand has moved or resized it or acted in its pane, and sized once the user's hand has changed its size (an agent's pane then keeps its height); it holds the drawing its pane last reported (`Drawing`: its natural glass height, the presentation revision it measured and the width it measured at), what keeps its pane from drawing (`issue`, until it reports a height), and whoever awaits a show's settled height (`drawn`, keyed by the revision shown and let go by `drew`: settled once that revision's drawing at the pane's own width has been hugged, or with the plain reason it cannot be: replaced by a newer show: the presentation the pane's slot publishes is the one identity that retires the waits on every other revision, each settled once, drawn or not, and a late ask for a displaced revision answers at once without touching a newer wait, unable to hug, unable to draw, closed or cancelled) and whether it rests on the bottom (`low`, set where it was placed or dropped, never by an automatic resize); its glass wears the HUD's look (`hudCoat`); its hosting root, each time it lays out or a subview is added to it, puts the knob (`HUDScroller`) on every scroll view under it, and lays out again when asked to (`holdScrollers`); the edge resize yields where a showing knob is under the pointer, so the knob is grabbable at the glass's edge and the rest of the edge still resizes |
| `HUDPanes.swift` | The HUD pane views: presence card with its places unfolding out of it as one surface (the card's own carried by it; the card's tap, named Places to accessibility with whether they are open, its accessibility escape folding them and accessibility focus returned to it when kept places fold; Lock layout a row on the shared row button, with a line under it while the saved layout cannot be read; the place marked the one the page pane shows, a peek's before the kept page; Agents and Helpers unfolding and folding inside it, `HUDPlacesFold`: their rows measured, the card's window held while the fold's height and words are driven from their live values on the animator and glide the places' unfold uses, a change mid-glide retargeting from where it is, a cross-fade under Reduce Motion; the surface's frame and card reported for the places' hold and click routing) and, as Simple's card does, the newest question waiting on the user on its line, which opens that question's own detail, view switch, chat with a reading position per conversation (the one reader of a message reveal while unfolded, its composer seen as hidden while folded), the app's notices over it, the restore failure with its retry when no conversation is open, its conversation menu and fold (an approval waiting on the user takes the menu's place), the orb with its waiting dot, the page (its bar naming the place, or the agent's or helper's thread), the Work pane (a thing looked at, shown only for the open conversation and closed when the conversation changes, Make or Sense), the command palette (the shell's one `CommandPaletteView` on one pane glass, its letting itself go closing the pane), and each of the agent's pane windows (a live pane, whose Close is its own Close lever's tap and the control `pane close` names, its strip below leaving title and Close to the bar, or the page it was kept as, whose Close hides it; a live pane whose shown presentation turns leaving is closed through that same Close unless the user has hold of it, each try bound to the presentation revision that turned leaving, so a replacement ends it; a live pane tells the controller, as the window it draws in, the presentation its slot publishes, the one identity that settles the waits of every presentation it displaced, and its drawing: its natural glass height, its bar and its body's, measured for the presentation revision it shows, and the width it measured at, so the window can be as tall as its drawing and a show can answer once that revision has settled), a live pane's glass its own look over the HUD's when its presentation carries one (held through its leaving and handed on at Keep), a kept page's the look it was kept with, under one title bar with the grip and a worded Close (`HUDPaneBar`, on the 4-point grid: 12 above, 8 below and between, its title a header in the glass's named secondary ink on the pane's one 20-point inset and Close's word on the same inset from the right, which the pane's drawn capture wears too); the page, the chat and each of the agent's panes stage a destination they open in place on the stage the controller keeps for that pane (`PageSheetStage.hud()`: the destination takes the pane under that same bar, worded Done, its title wrapping whole) |
| `HUDScroller.swift` | `HUDScroller`: a scroller on the HUD's glass is a knob, never a track: no slot drawn, a slim capsule of white ink edged in black at the deepest the words' edge reaches (`GlassLook.haloMost`, so it reads at every clearness; it does not follow a pane's own look), opaque white on an opaque edge under Increase Contrast or Reduce Transparency, along the knob AppKit places, centred in a lane of its own width; `hold(in:)` puts it on every scroll view under a pane's hosting root, has the scroll view hide it while its content fits and, under the user's Always setting, holds the scroll view to the legacy style even where its maker asked for overlay, so the knob stays while the content overflows, its lane taken beside the content (overlay, the system's choice otherwise, shows and fades it over the content); the root holds when it lays out and when a subview is added to it, and `HUDScrollerWatch` asks it to lay out again whenever a view in a HUD window changes frame inside a scroll view still owed its knob (a scroll view sized in place, a document growing to overflow); a scroll view a descendant inserts already at its final frame, whose content never changes frame, keeps the system's scroller until the root next lays out; `grabbed(at:in:)` says the pointer is on a showing knob, so the pane's edge resize yields there |
| `HUDTouch.swift` | `HUDTouch`: wherever the pointer is, a pane is solid to clicks over its glass and passes them through over its margin (Presence over its surface as drawn, `placesGlass`, so the room its window keeps while the places or a fold in them unfold or fold passes clicks through and counts as outside the places' hold); a pane the agent sets down under the resting pointer passes clicks through until the pointer leaves it; a leaving pane is no longer followed; each move, each press or release of any button (a press with the window it landed in) and an unmodified Escape with its window reach the places' hold, and each press reaches the command palette, which a press outside its glass closes; on each move, each press and each real change of a pane's frame or stage, one pass settles which windows take clicks and which pane owns the click (`owner`: the frontmost pane under the pointer that is not passing clicks through, what a leaving pane's retirement reads), against each pane's cached hit area (`HUDPanel.touchRect`, cleared when its frame, stage or the places' surface changes) and the panes' window order cached until a pane is ordered or made key or a press lands; once per display frame, one pending update at most, it publishes the owner to each pane's glass and the latest pointer to each pane within reach of it (by `HUDPanel.paneBounds`, never a staging window) or still lit; distant panes are not touched |
| `PaneSessions.swift` | `PaneSessions`: each live pane's one `FacePageSession` by its page (drafts, selection, folds and scroll), held by `AppModel` so the pane continues from its HUD window to the Work pane's Pane tab and back; made only while the pane's slot holds it, so a host still drawing on its way out never makes it again; the host that mounted it last presents it (only that host hands the session the presentation it draws, so a leaving window still drawing never writes over the host that took the pane; a host presenting a face takes a pane no host presents), and its leaving clears the presentation; retired when the face feed removes the pane's slot, mounted or not: its presentation cleared first, so a waiting edit settlement wakes, then the session and its presenter dropped |
<!-- END GENERATED BLUEPRINT -->

#### Inbox

Directory: `Sources/NativeAgentFace/Inbox/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Inbox/ -->
| File | Owns |
|---|---|
| `InboxItemDetailSheet.swift` | Shared capsule-note rows/documents and retained actions, the heading keeping and following the row's link; the typed Inbox owner settles every outcome |
| `InboxNotesCapsule.swift` | Shared unread-note capsule/list, bounded continuations and checked batch read outcomes |
<!-- END GENERATED BLUEPRINT -->

#### Inspector

Directory: `Sources/NativeAgentFace/Inspector/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Inspector/ -->
| File | Owns |
|---|---|
| `CognitionObservatoryView.swift` | Shared cognition page, context and Desk evidence with retained user commands |
| `CognitionProposalsView.swift` | Canonical proposal lineage uses the shared page rows and its held cognition read |
| `ContextFlowObservatoryPanel.swift` | Shared context rows retain the separately held context health owner |
| `InspectorView.swift` | Selected Inspector faces, held view/subscription identities (held only while its page is shown) and checked source-health replies |
| `MindFaceCalls.swift` | Inspector reverse calls read and rearm the mounted renderer subscription |
<!-- END GENERATED BLUEPRINT -->

#### Make

Directory: `Sources/NativeAgentFace/Make/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Make/ -->
| File | Owns |
|---|---|
| `BoardGeometry.swift` | The Mac board editor's system font at the current camera scale |
| `BoardPainter.swift` | `BoardPalette`: the Mac board's native appearance colours |
| `MakeBoardView.swift` | Mac board host: inline editor and wheel navigation, element-scoped Table writes, versioned Make saves; one text-edit contract on both boards: a card's words are laid only over the text the editor opened on, and when another writer changed it first the user's wording is kept per card, shown beside the wording that won (Use yours, Keep theirs), until a save of it is confirmed or the user discards it |
| `MakeSheetView.swift` | A Make table version drawn as a native table; a changed cell is laid as the next version by the user's tap; each piece's words to the user and, per board and card, the wording a text edit could not lay because another writer changed that text first, kept until a save of it is confirmed or the user discards it |
| `TableBoardTools.swift` | The standing table's named tools, element actions and live card picker |
<!-- END GENERATED BLUEPRINT -->

#### Memory

Directory: `Sources/NativeAgentFace/Memory/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Memory/ -->
| File | Owns |
|---|---|
| `EmbeddingModelDownloadRow.swift` | Embedding-model download progress and checked pause and resume |
| `KGGraphCanvas.swift` | Graph drawing (quiet edges, the selected entity's edges in full ink), selection, hit testing, each node's kind in its accessible value and a visual legend of the kinds drawn |
| `KGGraphCanvasLayout.swift` | Checked graph admission, labels past 18 characters cut at the last word break 8 or more characters in, else at 18, the kinds drawn in catalog order, label placement and geometry |
| `KnowledgeGraphPresentation.swift` | Local graph view and recency choices; canvas edge drawing identity |
| `KnowledgeGraphRows.swift` | Graph canvas colors for the shared entity-kind vocabulary: one muted family, clear of the teal, green and amber that carry status |
| `KnowledgeGraphView.swift` | Shared graph collection and selected item demands; the native canvas is a page leaf; the graph's list draws in the house look (`facePageKit`, its view filters local plain calls, so they are the house segments, switches and field) while an entity's own detail and the upkeep sheet draw as before |
| `MemoriesFaceNavigation.swift` | Memory and helper document demands; existing correction/Forget controls and local graph/upkeep destinations |
| `MemoryView.swift` | Memory upkeep acts, full text, feed read status and scoped face observations |
<!-- END GENERATED BLUEPRINT -->

#### Onboarding

Directory: `Sources/NativeAgentFace/Onboarding/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Onboarding/ -->
| File | Owns |
|---|---|
| `OnboardingProfileRepair.swift` | Profile-only repair and completion; preserves persona and skips fresh-install work |
| `OnboardingRecovery.swift` | Recovery uses the durable disposition returned by an act, never the drawing feed |
| `OnboardingTourOverlay.swift` | Stable rail-stop identity from the layout face; local overlay progress |
| `OnboardingWizard.swift` | Shared onboarding pages with native identity commands, recovery and OAuth leaves |
| `OnboardingWizardState.swift` | Local name/progress drafts; the Providers face supplies Chat readiness |
<!-- END GENERATED BLUEPRINT -->

#### PageCapture

Directory: `Sources/NativeAgentFace/PageCapture/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/PageCapture/ -->
| File | Owns |
|---|---|
| `PaneLook.swift` | `PaneLook`: the agent's pane (or kept page) drawn for the agent alone, by the shared FaceView with its Send/Keep/Close strip held at its foot as the live pane holds it (on the HUD look the bar carries the title and Close, so the strip draws neither, and a live pane's face and strip take its window's insets and lever look, a kept page's the page window's), a drawing taller than the cap keeping the strip whole and cutting the face above it, in an offscreen borderless window never ordered in, on the HUD page pane's look (its own bar, ink and glass, the glass in the solid ground its look, the pane's own over the HUD's, takes under Reduce Transparency) or the Work pane's, at its window's own width and height when it shows in the HUD (its width in the Work pane), at 2x, its view blocks drawn in their frames by the page's own view renderer and their admitted pictures loaded before it draws; never a capture of the screen; and the agent's pane shown where it goes (its HUD window, placed and sized as asked, or the Work pane's Pane tab) with the room it answers with, once a new hugging pane's first drawn height has settled; the one presentation of a pane, read from what the window shows and the presentation a live host has mounted, with the asking turn (in its own HUD window, still drawing, on the Work pane's Pane tab, held there behind another pane, tab, closed Work pane or hidden window, held for another conversation, waiting for Advanced, closed by the user this turn, closed, or unable to draw), answered to a show, a room and a look alike; and the live pages a pane holds, read for pane.read |
| `QuietCaptureSession.swift` | Read-only capture assets, native preview completion receipts and scoped resource settlement |
| `QuietSelfAdminRender.swift` | Offscreen bitmap drawing, local page routing and composer presentation |
<!-- END GENERATED BLUEPRINT -->

#### Pages

Directory: `Sources/NativeAgentFace/Pages/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Pages/ -->
| File | Owns |
|---|---|
| `AdvancedPageComponents.swift` | checked display words for item status |
| `AgentScreenView.swift` | Read-only Home and room slots with live navigation; the rooms column in the rail's words and bar, one focus stop whose up and down arrows choose the room and scroll it into view |
| `FacePageView.swift` | Page slots, answering doors and document demands, a leaf or view block handed to what draws it; a page `FaceFence.keepsMain` does not keep (not Trust, the Inbox, a single item's sheet or the approvals list) drawn in the house look (`facePageKit`) with its name handed to the fence (`facePageName`), its summary on its sections' heading edge and its scrolling rows dissolving at both edges, a fenced page as before; a scrolling page builds only the rows on screen and hands its rows the scroll that reveals one by its item (`faceScroll`), and a page shown again starts from the drawing its sessions hold (`FaceDrawing`); `FaceObservation` holds its body reader only while its page is shown or reached for (`facePageStage`) and a page's waiting spinner is still while it is hidden; MacFaceLinks owns destinations |
| `FaceSourceView+Movie.swift` | A view's movie: one player for its admitted file (through its grant) or address (no cookies), muted unless the user turns its sound up, looping on loop, its controls quiet until the pointer is over it (none on controls:false), playing by itself only while muted, its window shows it and Reduce Motion is off, paused whenever it is not seen (its window covered, the block scrolled away, or it leaves) and playing on when it shows again if it was, and a play it started itself paused when Reduce Motion turns on; its poster over it until it first plays; a movie with no length, a load that fails or an item that fails while playing said in place and noted for the agent's pane.read; its looper stopped before its queue is emptied |
| `FaceSourceView+Web.swift` | A view's live page: one web view per view block the user scrolls and clicks, JavaScript on, its own non-persistent store (no cookies of the user's or the app's, not the built-in browser's session), only http(s) followed (new windows, downloads, file: and every other scheme refused, no camera, microphone, file picker or dialogs), media only on the user's gesture and suspended (once, and released once) while it is not seen; a first load that answers with a picture or a movie shown as one, a first load the page refuses or that fails said in place, a superseded navigation's answer ignored; and `FaceSourcePages`, the failure each view of a pane noted as it loads or plays and what each held page shows now (from one snapshot of its address, title and the text in its viewport, or why not: not seen, failed) with the address it was admitted for, for the agent's pane.read |
| `FaceSourceView.swift` | `FaceSourceView`: a view block drawn in the face's content layer at its section's width, its frame from aspect or height before any pixel arrives, continuous corners (by default the pane's own less its inset, never under the inline radius) and no border (a hairline under Increase Contrast), what its source was admitted as (a picture fading in, a movie, a live page, a document through Quick Look, a Make piece) or a quiet named state saying what and why (a failure to load noted for the agent's pane.read), its caption beneath, one VoiceOver label; each source owned by its own view, released when the source changes; a movie, page or animated picture is told whether it is seen (its window shown and uncovered, its page shown, and the block scrolled into view), and an offscreen drawing shows an admitted picture and names the rest |
| `MacWorkOverviewDetail.swift` | Shared work facts and document body; approvals and Inbox draw the Inbox page |
| `PageSheetHost.swift` | Shared page sheet framing and the focused Desk research sheet |
| `PageSheetStage.swift` | How a page opens a destination: `pageSheet(isPresented:)` and `pageSheet(item:)` present the system sheet, except under a `PageSheetStage` (`stagesSheets`, each HUD pane's own), where the destination takes the pane in place on the pane's own glass: its `ShellSheetHeader`'s title and Done become the stage's bar (`sheetBarInPlace`; a destination with no header gets the bar with Done alone), above it the rest of the pane given to the destination as the pane gives a page, its own size and never inside a scroll (`shellSheetFrame` filling it with no minimum, `PageSheetFrame`), so a list, scroll or editor in it is its one scroll at the pane's full height, and a destination with none scrolls itself there (`scrollsInPlace`), a destination it opens staged over it in turn, the swap crossfading; a presentation offers itself to the nearest stage host's own room (`PageSheetRoom`), its view refreshed each time its presenter draws and withdrawn as it ends, the newest offered on top, so a host learns of its destinations without reading the page beneath; the content beneath stays mounted, hidden, disabled, out of accessibility and out of chat's commands (its own `chatStage`, not shown), given back as it was; a page that is hidden (its `facePageStage` not shown) presents nothing, and one shown when its page is left closes with the leave, its binding cleared; each presentation is its own `SheetInPlace`, closed through its one `close` however it ends (its Done, `SheetDismiss`, Escape sent by the HUD to the most recently drawn one, `top`, a pane leaving, `closeAll`, its presenter going), which clears its own binding only while it is still the one shown and runs `onDismiss` once; a replacement ends it the way the system sheet does (a new item ends the old one with its `onDismiss`, a Boolean sheet whose content changes ends nothing); `sheetRoom` caps the width and height of a system sheet opened inside a stage at the stage's own, its minimum and ideal both yielding to that room; `sheetFaceStyle` keeps the pane's face style where a sheet draws the Mac's |
| `ResearchView.swift` | Shared research form and result rows over the existing search owner |
| `RunDetailSheet.swift` | Saved run detail uses the shared document demand and TextKit renderer |
| `ShellPageContent.swift` | Page drawing for shell destinations |
| `ThingOpening.swift` | Every thing the window shows opens: click to look (the Look tab in Advanced, the Work pane in the HUD, in place of the conversation in Simple, with Close), bound to the conversation whose transcript drew it, as that renderer says, and opened in its own app instead when no window shows that conversation's look (a detached conversation that is not the open one), double-click to its own app, right-click, drag out |
| `TodayView.swift` | Today's posted face and Activity destinations; opening the page starts no source reads |
<!-- END GENERATED BLUEPRINT -->

#### Personality

Directory: `Sources/NativeAgentFace/Personality/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Personality/ -->
| File | Owns |
|---|---|
| `DreamsView.swift` | Shared diary selection, owner-held entry demands and the diary's checked cycle levers |
| `PersonalityEditor.swift` | Shared starter and identity forms, field settlement and document conflicts; memory owns USER |
| `PersonalityFaceDestinations.swift` | Personality face links open its existing identity editor and Dreams |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `Sources/NativeAgentFace/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Settings/ -->
| File | Owns |
|---|---|
| `FacePreference.swift` | Preference leaf selections and explicit read availability; user edits reach the settings owner |
| `SettingsDock.swift` | Permission guidance from body slots, with the grant-holding body bundle as its drag source |
| `SettingsFaceCalls.swift` | Mounted settings presentations, bundle-root references, native pickers and disconnect cancellation |
| `UpdateController.swift` | Sparkle's native user driver; the body owns checking, download and installation |
<!-- END GENERATED BLUEPRINT -->

#### Shell

Directory: `Sources/NativeAgentFace/Shell/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Shell/ -->
| File | Owns |
|---|---|
| `AppShellMenuPresentation.swift` | Renderer rail shortcuts and profile selection |
| `AppearanceController.swift` | `AppearanceController`: one explicit light/dark answer applied consistently to SwiftUI and AppKit |
| `CommandPalette.swift` | Finished global and Desk search results; mounted keyboard navigation; one view for both homes, a window's sheet or the HUD's palette pane, its selected row the quiet fill of the ground it sits on |
| `CommandPaletteInventory.swift` | Local saved navigation and mounted Desk palette callbacks |
| `ContentView.swift` | `ContentView`: shell, scene navigation, first-run and window navigation |
| `FaceWindowAction.swift` | Window commands and shared preference edits retain ordered, checked requests through their mounted scene |
| `MainWindowContent.swift` | Renderer main-window content and opening |
| `SettingsNavigation.swift` | SettingsLink routes to canonical pages; ShellPageFrame supplies shared page layout |
| `ShellAskBar.swift` | `ShellAskBar`: the line under every page but Chat that sends the user's words about it, then follows the turn that received them |
| `ShellFaceCalls.swift` | Scene, Desk, Work pane (in the HUD, Make and Sense on its own glass; refused where nothing would show it) and clipboard reverse presentations |
| `ShellFocusKeeper.swift` | `ShellFocusKeeper`: keyboard focus never rests on a stage that is not shown; it reads the stages of whatever holds focus (`faceStages`) and puts focus down the moment one of them is hidden |
| `ShellPlacePage.swift` | `ShellPlacePage`, the one host every shell draws a place's page in (Advanced, Simple, each HUD pane): its notice, tabs and ask bar, and the last four pages it has shown, most recent first, kept mounted in its room so coming back to one is a change of opacity; only the shown one is visible, hit-testable and exposed to accessibility, each holding the one stage that says whether it is shown (`facePageStage`, set once, so a switch changes no environment value and no enabled state over a page) and a hidden one hidden as Chat is, the focus it held let go when it is left; Chat shows none and keeps them, and the last place's tabs and ask bar stay laid out and hidden under it, so the room keeps its size and a kept page is not measured again by coming back; the page the pointer reaches for (`ShellReach`) is mounted hidden beside them with its stage `reached`, so it reads while the pointer stays and the click is a change of opacity even on a first visit, and it joins the four only when shown; an offscreen drawing draws only the shown page |
| `ShellRailPages.swift` | Checked layout display, tab matching and saved selection, Diagnostics page |
| `ShellReach.swift` | `ShellReach`, where the pointer is reaching and where each place opens: a rail row or page tab under the pointer names the page it would open, the place host mounts that page out of sight and lets it read ahead while that control holds the pointer (the control that reached lets go on leaving or disappearing), so the click only shows it; a reached page that comes to be shown is no longer reached |
| `ShellRoom.swift` | A region that takes the room it is given: a size offered from above is answered here without measuring what is inside; only a question with no size offered asks the content, and it has no alignment of its own, so none is found by measuring what is inside |
| `ShellSidebarRail.swift` | The rail, a plate floating one step in from the window on every side; place rows shared with Simple and the HUD (in the word inks the HUD turns to its own), the Desk row's waiting mark, the selection bar that travels on a spring, and the focus ring; `.shellRow`, the one row button for place rows, Simple's and the HUD's fold lines and rows and the HUD's Lock layout: `.shellPlain`'s inks and fills for hover and press, the wash drawn 4 pt in from the row's sides while the whole row rectangle takes the click and the label keeps the row's width, its words on the place words' edge (`shellRowLabel`) |
| `ShellSurface.swift` | Mac place layout and last tab; `ShellSurfaceTabs` draws a place's tabs |
| `ShellTabs.swift` | Shell page/tab components: `ShellTabs`, words with a "here" bar under the chosen one that travels on a spring, one keyboard stop whose arrows move the choice, a tab group to VoiceOver, scrolling sideways (keeping the choice in view) when the words outgrow their column; shared scroll gutter (none inside a HUD pane, whose knob keeps its own lane, `HUDScroller`), tabbed page layout and the dissolve a page's scrolling content fades by (its top under the page's header, and on a page that scrolls its rows its bottom too, the gap held as the scroll content's own margin so a list and a stack both keep it; a hard edge under Reduce Transparency) |
| `ShellWindowChrome.swift` | `ShellWindowChrome`, `ShellFrame`, `WindowFrame`: chrome, kept frames, split layout, keyboard order |
| `SimpleViewMode.swift` | `ViewModeSwitch`: Simple/Advanced/Agent/HUD as words with the "here" bar in the title band, and shared top chrome placement |
| `SystemToastBar.swift` | Platform notice rendering; values, queue and timers belong to NativeAgentShared |
<!-- END GENERATED BLUEPRINT -->

#### Shotgun

Directory: `Sources/NativeAgentFace/Shotgun/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Shotgun/ -->
| File | Owns |
|---|---|
| `AgentMark.swift` | `AgentMark`: the ring the agent points with; click-through, out of the agent's captures, gone at the user's next click, scroll or app switch |
| `AgentOverlayReport.swift` | `AgentOverlayReport`: every visible agent overlay (pointer, mark) reported as one set, so the body excludes them from captures and obstruction |
| `Shotgun.swift` | `ShotgunController`: user-only driving chat; scoped Stop/Resume, placement and fade settlement |
| `ShotgunController+FaceCalls.swift` | Reverse calls for step-aside, driving feedback, pointer passage and the agent's ring |
| `ShotgunPointer.swift` | `AgentPointerOverlay`: noninteractive pointer placed where the hand's events are, and fades; excluded from agent captures |
| `ShotgunView.swift` | `ShotgunView`: driving-session transcript/composer, live step and Stop/Resume/Watch controls through existing owners |
<!-- END GENERATED BLUEPRINT -->

#### Simple

Directory: `Sources/NativeAgentFace/Simple/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Simple/ -->
| File | Owns |
|---|---|
| `AgentPresence.swift` | Agent presence card: the agent's name, its living mark and what it is doing, in words of the agent's one activity reading, turning still when it does; where the live sidebar asks for it, the quiet card's line is the newest question waiting on the user, a sibling control that opens that matter's Inbox row in its own detail sheet (in the HUD too, where the card's own tap is Places and says so to accessibility, with whether they are open and a hint that matches); the card's tap wears `.shellPlain`'s hover and press in the card's own shape |
| `ContactPortraits.swift` | Finished portrait bytes decoded off main, the initial tint until then; Clawd and helper tile drawing |
| `SimpleContactThread.swift` | Finished contact-thread lines, links, pending rows and body-owned action receipts |
| `SimpleHelperThread.swift` | Helper run rows, full documents and helper-contact messages use body DTOs and acts |
| `SimpleShellView.swift` | Simple's local selection draws contact and helper slots beside chat, and a thing the user clicked to look at in their place, for the conversation or contact thread whose transcript drew it, until Close or the conversation or slot changes (an offscreen drawing never reads or changes it); every other page shows in place, the covered chat held at the size it last showed at |
| `SimpleSidebar.swift` | The agent's card, the places, and the folded Agents and Helpers lists in the layout's order, all on the place words' one left edge, the fold lines (and in the HUD their rows) on the shared row button (`.shellRow`); `SimplePlaces` is shared with the HUD presence dropdown, which peeks a place's page on hover and unfolds and folds Agents and Helpers on the glide (`HUDPlacesFold`) |
| `SimpleThreadComposer.swift` | Thread-bound drafts clear at send and come back if the send is refused; shared send and accessibility |
| `SimpleThreadPresentation.swift` | Thread typography, line formatting and local geometry |
<!-- END GENERATED BLUEPRINT -->

#### Transcript

Directory: `Sources/NativeAgentFace/Transcript/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Transcript/ -->
| File | Owns |
|---|---|
| `ChatMarkdownTable.swift` | `ChatMarkdownTableView`: a parsed transcript table (`ChatMarkdownTable`, NativeAgentShared) as a Grid |
| `MessageAttachments.swift` | Granted transcript resources: image previews, file chips, off-main bookmark resolution, and image bytes decoded off main once and held by their bytes |
| `MessageBubbleActions.swift` | Bubble hover controls and canonical message JSON sheet |
| `TranscriptAttachmentViews.swift` | Resolved conversation attachments, Inbox acts and contact-thread feed presentation |
| `TranscriptAttachments.swift` | The Mac's hosted attachment views on the Shared hosts: conversation data, box, host and model, and a sent message's chips until the conversation carries them |
| `TranscriptDocumentController+Interactions.swift` | Reading line and offset across conversation switches, hit testing, hover, reveal, find and message actions |
| `TranscriptDocumentController+Sent.swift` | The user's sent messages drawn at Enter in the body's own look, after the document's end, until the conversation carries them |
| `TranscriptDocumentController+TurnLine.swift` | The turn line's place in the document: hosted below the last paragraph for the whole running turn, its height part of the document's end, its running row riding the visible bottom edge while the user reads above it, clear of hover controls, ticking only while its window is on screen or yielding to the agent's pointer |
| `TranscriptDocumentController.swift` | Mac transcript geometry, layout, painting, reader receipts and each conversation's reading place |
| `TranscriptDocumentView.swift` | `TranscriptDocumentView`: any run of a conversation as one document, telling the things it shows which conversation they belong to; hover bar, sheets, host handle |
| `TranscriptFragments.swift` | The Mac's user bubble (with its provenance line above and what became of it below) and code fragments; the shared delegate picks them |
| `TranscriptStyle.swift` | Layout tokens, the transcript's text zoom and its one scale and font, and `transcriptFont`, the same font for composers and transcript-hosted views; `TranscriptInk`, its AppKit inks, its cards' fill and rim `QuietCard`'s |
| `TranscriptTextView.swift` | The one NSTextView (TextKit 2) and its scroll view: menu, pasteboard, keys, hover, folds and the soft edges |
| `TranscriptTurnLine+Plan.swift` | Under the turn line: the agent's plan as a quiet checklist, the steps taken this turn opened in place with the turn's own Withdraw unstarted steps lever, and that request kept readable with its Check after the turn ends until it settles or is dismissed |
| `TranscriptTurnLine+Row.swift` | The turn line's one row at the transcript's type: the agent's living mark, words that slide in place and say "No movement" once the turn stalls, when the elapsed time leaves, the trail of finished steps, the running step's glimpse, the opener and Stop; words and Stop keep their room as the row narrows |
| `TranscriptTurnLine.swift` | `TranscriptTurnLine`: for the whole running turn the conversation ends in one line of what the agent is doing (mark, words, elapsed, trail, glimpse, the steps it opens, Stop), its plan beneath; a withdrawal still unsettled when the turn ends stays readable with its Check |
<!-- END GENERATED BLUEPRINT -->

#### Trust

Directory: `Sources/NativeAgentFace/Trust/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/Trust/ -->
| File | Owns |
|---|---|
| `AppTrustFaceActions.swift` | Native Trust workbench and confirmed app-exclusion picker |
| `MacControlWorkbenchView.swift` | Shared Mac control forms, policy availability and retained owner outcomes |
<!-- END GENERATED BLUEPRINT -->

#### WorkPane

Directory: `Sources/NativeAgentFace/WorkPane/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/WorkPane/ -->
| File | Owns |
|---|---|
| `WorkPane.swift` | Pane state and native Make/Sense hosts; shared Steps, Screen facts and read documents; the Pane tab while the conversation holds a pane, showing the one the agent showed last; the thing the user looks at, held with the conversation whose transcript drew it and shown only in that one (on the Look tab, or in place in Simple), let go with the Look tab falling back to Steps once that conversation is no longer the open one, and never read or changed by an offscreen drawing |
| `WorkPaneMakeView.swift` | Shared Make page, retained version-bound actions, granted native leaves, checked exports and the Make read status |
| `WorkPaneSenseView.swift` | Shared Sense page and sealed revision-bound WebKit event leaf |
<!-- END GENERATED BLUEPRINT -->

### Models

See [App](#app) for the body-side `AppModel`.

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Models/ -->
| File | Owns |
|---|---|
<!-- END GENERATED BLUEPRINT -->

#### AppModel

Directory: `Sources/NativeAgentApp/AppModel/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/AppModel/ -->
| File | Owns |
|---|---|
| `AppModel+ChatActions.swift` | Chat mutations, regeneration and turn admission through `MacChatTurnRuntime`. |
| `AppModel+ChatSessions.swift` | `AppModel`: Checked chat session transactions |
| `AppModel+ChatState.swift` | `AppModel`: Checked profile and transcript reads, pinning and pruning |
| `AppModel+GraphCapabilityActions.swift` | Production export creation through the Doctor owner |
| `AppModel+MacChatTurnPort.swift` | `AppModel`: `resumeMacChatTurn` mounts checkpoint presentation through the core session delivery owner and lifecycle without forwarding a turn sink; `captureMacWorkContinuation`, `chatHasConversationRows`, `cancelICloudChatTurnForControlHandoff` |
| `AppModel+Onboarding.swift` | `AppModel`: first-run greeting port and onboarding commands |
| `AppModel+PanelRefresh.swift` | Panel commands and selected freshness reads; `PanelFreshnessOwner` admits receipts off main |
| `AppModel+PersonalitySelfImprovement.swift` | `engine.persona`: Profile/document writes through the persona owner; support and proposals |
| `AppModel+ProviderCommands.swift` | `AppModel`: checked provider reads, chat-brain saves and disconnect outcomes |
| `AppModel+Refresh.swift` | `AppModel`, `setIfChanged`, `refreshAll`: Shared refresh reads |
| `AppModel+SettingsFeed.swift` | Native settings readers select only their finished settings group |
| `AppModel+SkillsIntegrations.swift` | `AppModel`: connector updates, Telegram status/test/clear through the Telegram owner, Doctor runs |
| `AppModel+TrustActions.swift` | `AppModel`: Trust policy, backups, approval resolution and Mac control commands |
| `AppModel.swift` | `AppModel`: Composition and owner-derived UI state |
| `QuietComposerCommands+Presentation.swift` | Quiet composer command port, checked routing projection and mounted-page effects |
<!-- END GENERATED BLUEPRINT -->

#### Launch

Directory: `Sources/NativeAgentApp/Launch/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Launch/ -->
| File | Owns |
|---|---|
| `AppDelegate+BackgroundTasks.swift` | `AppDoctorPort`: Doctor platform, the renderer's Inspector and discovery-admitted browser health |
| `AppDelegate+Launch.swift` | `AppDelegate`: Launch, turn-safe quit, ingress retirement and shared sleep settlement |
| `AppDelegate+ProcessLifecycle.swift` | `AppDelegate`: Single-instance checks, launch alerts and login registration |
| `AppShellMenuPresentation.swift` | `MenuBarStatusPresentation`: Body reachability words and checked rail selection |
| `MenuBarOpenButton.swift` | Body menu-bar action that opens the main window |
| `NativeAgentApp.swift` | App lifecycle, runtime composition and clean system delivery-repair births |
| `NativeAgentAppCoordinator.swift` | `ApplicationLifetime`: bootstrap and scene navigation; delivery proves acceptance only |
| `SensesAssembly.swift` | `SensesAssembly`: gated hub bindings; scoped readiness and repair; quiet reads borrow no authority |
| `SystemPermissionPreflight.swift` | Shared consent; scoped failures, activation and Bluetooth event waits, checked cleanup |
<!-- END GENERATED BLUEPRINT -->

#### Platform

Directory: `Sources/NativeAgentApp/Platform/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Platform/ -->
| File | Owns |
|---|---|
| `ActivityWatchController.swift` | `ActivityWatchController`: Capture watch binding and privacy-safe issue notifications |
| `AppApprovalTransactionEffects.swift` | Approval factory and live effect bindings; canonical browser outcomes |
| `AppConnectorPlatform.swift` | Voice, notification, Mac control, EventKit and device-sync platform bindings |
| `AppInlineInteractionControlPort.swift` | Control resolution and checked credential and capability requests |
| `AppInlineInteractionPlatformPort.swift` | Mac permission and native service port for inline interactions |
| `AppToolExecutor+MacPlatform.swift` | Native browser, notification, away and Doctor bindings |
| `BrowserWindow.swift` | MainActor WebKit event waits; interruptions retire exact views, preserving unknown outcomes |
| `ChromeExtensionFolder.swift` | App-bound `ChromeExtensionFolder.setUp`, `setupMessage` |
| `InboxCardActions.swift` | `AppInboxCardActionEffects`: native navigation for core inbox transactions |
| `InlinePreviewCards.swift` | Notification approval resolution, approval refresh and durable-decision toasts |
| `MemoryView.swift` | Canonical Spotlight reindex operation and checked outcome words |
| `NativeAgentNotificationActions.swift` | Native response mapping and mounted dispatch; EngineNotificationActions owns effects |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `Sources/NativeAgentApp/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Settings/ -->
| File | Owns |
|---|---|
| `AppQuietLowerOnly.swift` | `AppQuietSettingsHost`, `AppQuietToolHost`: Connector commands; Full Mac ownership |
| `AppQuietSettingsHost.swift` | Owner-declared settings; phone rows use signed requests, with no Mac copies |
| `AppQuietToolHost+Mind.swift` | `AppQuietToolHost`: Separate real and inert dream calls; part management |
| `AppQuietToolHost.swift` | `AppQuietToolHost`: `inboxFence`, `inbox`, `provider` |
| `AppSettingsFace.swift` | Settings face platform rows and their Mac verbs: the updater, data reference, clipboard and live app status |
| `AppTrustFaceActions.swift` | Mac hosts for Trust, Settings, contact and capability face actions |
| `AppearanceController.swift` | Body-owned appearance preference name; appearance is applied by the window |
| `SettingsDock.swift` | Body-owned permission guidance readings; the window draws and closes the native card |
| `TrustActions.swift` | Shared Trust preset commands and action outcomes; Trust draws its core face |
| `WorkPane.swift` | Preference names for body-owned Work pane settings; window owns visibility and selection |
<!-- END GENERATED BLUEPRINT -->

#### Shortcuts

Directory: `Sources/NativeAgentApp/Shortcuts/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Shortcuts/ -->
| File | Owns |
|---|---|
| `MemoryAppIntents.swift` | `QueryMemoryIntent` struct; `perform`; pending proposals use the engine's review-eligible reader |
| `MenuBarController.swift` | `GlobalHotkey`: Carbon summon registration and tap/hold push-to-talk state with cancellable voice lifecycle |
| `NativeAgentIntents.swift` | Named resident-agent Shortcuts; NativeAgentDoctorIntent admits and settles runs through the live DoctorFacade |
| `PointerAsk.swift` | `PointerAsk`: the user's global "What is this?" shortcut; asks the agent about what is under the pointer, with a picture of that spot |
| `Shotgun.swift` | Body-owned global Shotgun shortcut and actual motor-event forwarding to the only window |
| `VoiceInputCapture+Chat.swift` | Mac chat voice capture and consent |
<!-- END GENERATED BLUEPRINT -->

#### Updates

Directory: `Sources/NativeAgentApp/Updates/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Updates/ -->
| File | Owns |
|---|---|
| `BodyUpdateUserDriver.swift` | Sparkle user-driver events and user replies held by their originating renderer; progress coalesced between transitions |
| `UpdateController.swift` | Body Sparkle lifecycle, probes and update requests |
<!-- END GENERATED BLUEPRINT -->

### Chrome Relay

Directory: `Sources/NativeAgentChromeRelay/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentChromeRelay/ -->
| File | Owns |
|---|---|
| `main.swift` | Authenticated Chrome relay; bounded native-message forwarding over the private socket |
<!-- END GENERATED BLUEPRINT -->

### Agent Link

Directory: `Sources/NativeAgentLink/`

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentLink/ -->
| File | Owns |
|---|---|
| `NativeAgentLink.swift` | `NativeAgentLink`: authenticated bridge framing; credentials stay out of arguments, output and saved state |
<!-- END GENERATED BLUEPRINT -->

## Core Runtime Map

### Package

Directory: `Modules/NativeAgentCore/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/ -->
| File | Owns |
|---|---|
| `Package.swift` | Core products and direct owner dependencies, including recent-life turn provenance |
<!-- END GENERATED BLUEPRINT -->

### NativeAgentCore

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/ModelContracts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/ModelContracts/ -->
| File | Owns |
|---|---|
| `ContextSecretContentPolicy.swift` | Shared credential redaction and nested URL decoding |
| `LLMCall.swift` | `LLMCall` carries call identity, request shape and session usage eligibility through `LLMClient` methods |
| `LLMClient.swift` | Provider completion, streaming and measured routing contract |
| `LLMCompatibilityPrompt.swift` | `llmCompatibilityPrompt` |
| `LLMMessage.swift` | Structured messages and content blocks |
| `LLMMessageStreamEvent.swift` | Provider stream events and tool boundary reasons |
| `LLMStreamCallInput.swift` | Input for a structured model stream |
| `LLMStreamToolCall.swift` | Streamed tool call shape |
| `LLMToolSchema.swift` | Tool schema and declared local effects |
| `LLMUsageAccounting.swift` | Logical input counts and provider conventions shared by live and persisted usage |
| `ProviderCallEvidence.swift` | Payload-free provider lifecycle evidence |
| `ProviderFamilyIdentity.swift` | `ProviderFamilyIdentity` enum; `normalize` |
| `ProviderRequestLifetime.swift` | Provider request activity receipts |
| `ProviderStreamContext.swift` | Trace-only provider stream capture |
| `SSEEvent.swift` | Framed server-sent event |
| `SSEEventParser.swift` | Decode server-sent event bytes into frames |
| `SSEEventStream.swift` | Iterate async server-sent event frames |
| `SystemPromptSegments.swift` | Stable and volatile system prompt segments |
<!-- END GENERATED BLUEPRINT -->

#### ActionContracts

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/ActionContracts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/ActionContracts/ -->
| File | Owns |
|---|---|
| `CapabilityLifecycle.swift` | `CapabilityLifecycle`: shared lifecycle and keep authority |
| `CausalTransitionEvidence.swift` | `CausalTransitionEvidence.opaqueIdentity`: SHA-256 identities for outcome evidence |
| `ChatToolInvocation.swift` | `ChatToolInvocation`: explicit tool-operation state with owner-declared parts |
| `Expectation.swift` | `Expectation`: confidence and measured-cost admission |
| `MacIntegrationAccess.swift` | `MacIntegrationAccess`, `MacIntegrationPermissionMode`: a tool's declared integration and axis |
| `MotorActionReadModel.swift` | `MotorActionReadModel`: progress projection; domain authority stays native |
| `NativeActionRecord.swift` | Native action identity, kind, risk and dry-run support |
| `ToolFailureAndEffects.swift` | Owner-supplied failures, remedies and declared effects |
<!-- END GENERATED BLUEPRINT -->

#### BodySenses

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/BodySenses/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/BodySenses/ -->
| File | Owns |
|---|---|
| `MemoryPressureSense.swift` | One OS pressure source; ContextFlow and retained ACP conversations subscribe to observed levels |
| `NetworkSense.swift` | One path monitor; network-return waits, body wakes and attention follow dated path edges |
| `OrganBody.swift` | `OrganBody`: the one body projection (each organ's line, deviation and last completed pass), the felt-memory rule, told faults a pass cleared, and the body read hook |
| `OrganPulse.swift` | `OrganPulse` beats and recording hook; `OrganRecord` derives deviation from the record's newest beats |
| `PersonOnlyWindows.swift` | `PersonOnlyWindows`: capture exclusion and input coordination |
<!-- END GENERATED BLUEPRINT -->

#### ContactContracts

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/ContactContracts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/ContactContracts/ -->
| File | Owns |
|---|---|
| `AgentBridgeCompletionRoute.swift` | Persist completion routes, map surfaces to route kinds and distinguish redelivery from durable acceptance |
| `AgentHostACP.swift` | `AgentHostACP`: stdio contracts and version admission |
| `AgentHostCommandLines.swift` | `AgentHostCommandLines`: CLI contracts and scrubbed launches |
| `AgentPeerTransport.swift` | Canonical contact transport vocabulary shared by contact storage and checked security effect profiling |
| `ContactCaller.swift` | `ContactCaller`: who calls through a contact's door, its own conversation id, its name and whether it still runs |
| `WorkshopWireVocabulary.swift` | The `workshop` surface spelling and trimmed event-kind matching |
<!-- END GENERATED BLUEPRINT -->

#### MemoryPrimitives

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/MemoryPrimitives/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/MemoryPrimitives/ -->
| File | Owns |
|---|---|
| `DerivedStateInvalidation.swift` | `DerivedStateInvalidationCenter`: writes wake derived readers |
| `MemoryDisplayText.swift` | `MemoryDisplayText`: prompt rendering and coverage keys |
| `MemoryStrength.swift` | Five-minute feedback buckets and checked ACT-R use reachability |
| `REMReplacement.swift` | Source-bound displaced REM content and shared review wording; missing history is not recorded |
| `RecallLexicalNormalization.swift` | `characterEditDistance`, `RecallLexicalNormalization`, and Core forwarding to Shared's `fnv1a64` |
| `UserMDAutogenMarkers.swift` | `UserMDAutogenMarkers`, `promptByteCap`: markers and picture bound |
| `VectorMath.swift` | Vector gates and attention thresholds. `CosineQuery` prepares one query for comparisons across a set of candidates |
| `VectorMatrix.swift` | `VectorMatrix`: snapshot vectors, batched cosines and eligible population pull |
<!-- END GENERATED BLUEPRINT -->

#### ProcessIO

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/ProcessIO/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/ProcessIO/ -->
| File | Owns |
|---|---|
| `BridgeCore.swift` | Shared HTTP framing, bearer comparison, loopback/authentication admission and response transport |
| `BridgeRoutingPrefix.swift` | `BridgeRoutingPrefix`: bounded stored-prefix parsing/stripping; caller retains provenance admission |
| `HeldHandle.swift` | `HeldHandle`: a Core Foundation or AppKit handle held under a Mutex by the thread that owns it |
| `ManagedProcess.swift` | Launch, observe and settle a managed process |
| `NativeAgentBuildIdentity.swift` | checked process-cached current app stamps; incomplete identity unavailable; `writeLaunchStamp` refuses it |
| `NativeLoopbackListener.swift` | Bind, cancel, drain and diagnose the fixed loopback listener |
| `NativeLoopbackListenerParameters.swift` | Fixed IPv4 loopback parameters and address-in-use classification |
| `NetworkAddress.swift` | Shared loopback and private-network address classification |
| `OwnedFD.swift` | Own and close a file descriptor |
| `OwnedProcessGroup.swift` | Hold, terminate and reap an owned process group |
| `ProcessTreeReaper.swift` | `ProcessTreeReaper`, `OwnedProcessGroup`: identity-bound process evidence |
<!-- END GENERATED BLUEPRINT -->

#### Turn

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/Turn/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/Turn/ -->
| File | Owns |
|---|---|
| `CallLife.swift` | Describe call liveness and assess URLSession task state |
| `LifecyclePrimitives.swift` | `ScopedWaiter`, `BoundedWait`: parking and bounded waits |
| `NativeAgentChatSessionID.swift` | `NativeAgentChatSessionID`: colon IDs without traversal |
| `NativeTimestampFormat.swift` | Core alias to Shared's wire timestamp owner |
| `OperationDeadlines.swift` | Hold enclosing deadlines and pause them for user waits |
| `Settle.swift` | `settle`, `WorkDrain`: the Stop law's settlement primitive and lock-held joinable task drain (docs/STOP.md) |
| `Turn+CallLife.swift` | Attach the enclosing call watch to a turn |
| `Turn.swift` | `Turn`: one identity handed to everything serving it; `TurnPart` keys each owner's state |
| `TurnBodyLifetime.swift` | Retain an admitted body through shutdown and settlement |
| `TurnDeadline.swift` | Watch call silence, renewal and settlement |
| `TurnPresentation.swift` | `TurnPresentationReducer`: bounded lifecycle evidence without payloads; only the agent's acts are steps, each one identity from start to end |
| `TurnPresentationPlan.swift` | Hold and edit the running turn's declared plan until settlement |
| `TurnTokenBudget.swift` | Per-turn output allowance, attempt charges and next-request admission |
| `URLSession+CallLife.swift` | Attach request tasks and byte progress to a call watch |
| `WaitingArrival.swift` | `WaitingArrival`: what waits at the next boundary of a session's open turn, published by turn steering for synchronous readers in any module (the dispatch round, the door batch, the Mac hands) |
<!-- END GENERATED BLUEPRINT -->

### NativeAgentChromeRelayCore

Directory: `Modules/NativeAgentCore/Sources/NativeAgentChromeRelayCore/NativeAgentChromeRelayCore/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentChromeRelayCore/NativeAgentChromeRelayCore/ -->
| File | Owns |
|---|---|
| `ChromeHostIdentity.swift` | Read browser and relay identity and allowed origins |
| `ChromeRelayRefusal.swift` | Read and match recorded relay refusals to a browser PID and identity |
| `ChromeSocketIdentity.swift` | `ChromeSocketIdentity`; Kernel peer and signer proof with exact failures. |
| `NativeMessagingFramer.swift` | Read and write bounded little-endian native-message frames |
| `NativeMessagingFramingError.swift` | Report native-message framing failures |
<!-- END GENERATED BLUEPRINT -->

### PersistenceCore

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/PersistenceCore/`

`FileChangeWatcher` opens only directories for ancestor observation. It
attempts to re-arm on vnode replacement before delivering the change. The
callback can still run if re-arming fails. Readiness waits for arming or stop with
subscription and registry locks free. `FileChangeEvents.waitUntilArmed()`
returns readiness, and failed arming finishes the stream.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/Storage/ -->
| File | Owns |
|---|---|
| `CapabilityLifecycle+FileAdmission.swift` | CapabilityLifecycle file-write admission, peer-content protection, user off-switch reconciliation |
| `CodexHandoff.swift` | `CodexHandoff.path`; One explicit handoff identity. |
| `DataRootLife+Stamp.swift` | Resolve data root life from its stored stamp |
| `DataRootLife.swift` | `DataRootLife`, `first`, `life(of:)`; Stamp work at birth; restore stops cross-life work. |
| `DataRootPaths.swift` | Build canonical chat and memory paths beneath a data root |
| `DiskStorageOwner.swift` | `DiskStorageOwner`; Contained retention moves preserve history in Trash. |
| `DurableFiles+FileLock.swift` | Acquire and release asynchronous sidecar locks with cancellation |
| `DurableFiles+JSONL.swift` | Append and read checked JSONL, keeping decoded rows current across confirmed appends and single-row edits |
| `DurableFiles.swift` | Read and write checked JSON and settle durable byte writes |
| `FeedPolicy.swift` | `JSONLLineCaps`, `JSONLPathOwnedCapPolicy`; Path-owned retention budgets. |
| `FileChangeEvents.swift` | `FileChangeEvents`: bounded cancellable async vnode event bridge with one initial edge only after successful arming |
| `FileChangeWatcher.swift` | `FileChangeWatcher`, `Entry`; Shared vnode, independent cancellation. |
| `FileLockError.swift` | Report checked file lock sidecar failures |
| `FileLockScope.swift` | Track exact held file locks along a call stack |
| `InstallPaths.swift` | Install-owned ports, bridge paths and Chrome relay identity. |
| `JSONLReadReport.swift` | Report physical-line damage and JSONL selection coverage |
| `JSONLRetention.swift` | Path-owned envelope, capped append and retention cadence. |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for PersistenceCore diagnostics |
| `NativeAgentWorkspaceRoot.swift` | Byte-exact containment and entry identity; callers own admission. |
| `NativePrivateFile.swift` | `NativePrivateFile.write`: atomic private-file replacement with 0600 at creation, without a chmod exposure window |
| `OncePerPeriodReservation.swift` | `OncePerPeriodReservation`; Locked durable periodic admission. |
| `PersistenceCoreError.swift` | Checked persistence failures and error wording |
| `PersistenceDataRoot.swift` | Resolve process data roots, checkout stamps, the checkout persona destination and required conversation folders |
| `PhysiologySelfWriteRegistry.swift` | `PhysiologySelfWriteRegistry`: loop snapshots and bounded, descriptor-verified file mutation generations |
| `RegistryTimestampSortKey.swift` | Absent dates stay undated; malformed dates throw. |
| `Repair.swift` | Owner-issued remedies, reconciliation and honest terminal outcomes. |
| `SnapshotTailOpLog.swift` | `SnapshotTailOpLog`: shared base-plus-tail replay, feed integrity and bounded compaction bookkeeping |
| `StoreChangeBus.swift` | `StoreChangeBus`: process-local multicast store invalidations; files remain authoritative |
| `VerifiedPath.swift` | VerifiedPath owns symlink-refusing descriptor-relative path walks, opens and file transfers |
<!-- END GENERATED BLUEPRINT -->

#### DeviceSyncState

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/DeviceSyncState/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/DeviceSyncState/ -->
| File | Owns |
|---|---|
| `ICloudSyncStatePaths.swift` | `ICloudSyncStatePaths`; Local bookkeeping and read-only bridge health. |
| `PhonePlaceHistory.swift` | Read and retain bounded phone place history |
| `PhoneSenseHistory.swift` | Bounded phone evidence preserves each source and the first movement after known Mac input. |
<!-- END GENERATED BLUEPRINT -->

#### Privacy

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/Privacy/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/Privacy/ -->
| File | Owns |
|---|---|
| `NativeAgentSecretRedactor.swift` | Canonical credential recognition and redaction. |
| `NativeAppSecretRedactor.swift` | App privacy extends canonical credential redaction. |
| `PrivacyMap.swift` | Owner-aligned inventory and export scopes; phone projections stay distinct. |
<!-- END GENERATED BLUEPRINT -->

#### CallEvidence

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/CallEvidence/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/CallEvidence/ -->
| File | Owns |
|---|---|
| `CallBound.swift` | Call liveness, enclosing and default door deadlines, and interruption receipts |
| `CallLedger.swift` | `CallLedger`: the metadata a receipt's nested call keeps, its result's measured identity and bounded shape (types, counts and identifier-shaped key names, never content), and its artifacts |
<!-- END GENERATED BLUEPRINT -->

#### ConnectorRecords

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/ConnectorRecords/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/ConnectorRecords/ -->
| File | Owns |
|---|---|
| `ConnectorActionReceipt.swift` | Sole capped receipt writer; health projects outcomes. |
| `ConnectorInputValue.swift` | Checked transport scalars and allowlists; damaged authority throws. |
| `ConnectorOAuthRegistry.swift` | `writeRegistry`, `connectionDecision`; Only user actions record consent. |
| `NativeActionWire+RouteSupport.swift` | `NativeActionWire` enum; `jsonValueBody`, `notImplemented` |
<!-- END GENERATED BLUEPRINT -->

#### Credentials

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/Credentials/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/Credentials/ -->
| File | Owns |
|---|---|
| `CheckedFixedSizeSecretFile.swift` | `CheckedFixedSizeSecretFile`; Missing-only creation; invalid bytes preserved. |
| `CredentialFileLock.swift` | Own synchronous credential locking and shared sidecar acquisition |
| `DeviceSecretKeychain.swift` | Device-only writes retain unverified outcomes for exact-item repair. |
| `GrokLinkCredential.swift` | `GrokLinkCredential`, `GrokReplyInput` |
| `Keyring.swift` | `Keyring`, `kept`, `{{secret:<name>}}`; Secret storage and grant identity only. |
<!-- END GENERATED BLUEPRINT -->

#### InlineInteraction

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/InlineInteraction/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/InlineInteraction/ -->
| File | Owns |
|---|---|
| `InlineInteraction.swift` | Check durable card and continuation state and decoding |
| `InlineInteractionDescriptor.swift` | A card's control binding and `InlineCardField` vocabulary, beside the record its owners keep; no executable descriptors |
| `InlineInteractionWire.swift` | Encode and decode the inline-card transcript vocabulary |
<!-- END GENERATED BLUEPRINT -->

#### JSON

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/JSON/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/JSON/ -->
| File | Owns |
|---|---|
| `JSONRow.swift` | `JSONRow` checked stored-object reads; required/optional typed fields and named malformed-row errors |
| `JSONValue+Accessors.swift` | Typed JSON extraction, explicit defaults and coercion, and unknown-field handling. |
| `JSONValue+Document.swift` | Decode exact stored documents and describe differences |
| `JSONValue+Schema.swift` | Validate JSON schemas and values |
| `JSONValue+Serialization.swift` | Encode canonical JSON bytes, escaping and serialized digests |
| `JSONValue.swift` | Parse exact JSON bytes and project JSON values and Codable shapes |
| `ToolSchema.swift` | Check tool schema requirements |
<!-- END GENERATED BLUEPRINT -->

#### Memory

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/Memory/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/Memory/ -->
| File | Owns |
|---|---|
| `MemoryRoot.swift` | `MemoryRoot`: a telling, its attested teller and steering principals; codec, union, lines and short lead form |
<!-- END GENERATED BLUEPRINT -->

#### PersonDelivery

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/PersonDelivery/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/PersonDelivery/ -->
| File | Owns |
|---|---|
| `NotificationChannelPreference.swift` | Shared delivery-admission preferences. |
| `NotificationDeliveryOutcome.swift` | One door's delivery or quiet-hours deferral; recorded intent is not transport acceptance |
<!-- END GENERATED BLUEPRINT -->

### SenseCore

#### AuthoredCapabilities

Directory: `Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/ -->
| File | Owns |
|---|---|
| `AbilityRounds.swift` | Turn-local tracking of in-flight and completed ability rounds |
| `AbilityStore+Accounting.swift` | Ability accounting, durable run evidence shared with repair, scheduled wake claims and learned input projection |
| `AbilityStore+Catalog.swift` | Checked inventory shared by part calls and redacted accounting projections |
| `AbilityStore+File.swift` | Sealed ability file reads, hashing and filesystem validation |
| `AbilityStore+Notebook.swift` | Keyed notebook state, default part entry, TTL, revision and change notices |
| `AbilityStore+Seed.swift` | `AbilityStore.seedFunction`: one function of a shipped seed, as its source shows it |
| `AbilityStore+StateRepair.swift` | Check, preserve and restore ability accounting without changing ability authority |
| `AbilityStore+Storage.swift` | Checked identity-matched file/state encoding and recovery validation |
| `AbilityStore.swift` | Sealed ability files, lifecycle, selection and state publication |
| `CardCause.swift` | Identity of the approval card that authorized execution |
| `JSONValue+ExactInteger.swift` | Exact JSON integer extraction without number coercion |
| `JSONValue+PartCall.swift` | JSON normalization for authored part calls |
| `OpenURLClassification.swift` | Exact app URL request, declared scheme reach and shared shell-level classification |
| `OwnedProgram+Calls.swift` | Static prelude call and argument inspection; unknown expressions retain runtime validation |
| `OwnedProgram.swift` | Sealed authored program identity, owner and material |
| `OwnedProgramAction.swift` | Authored program action call, effects and limits |
| `OwnedProgramExecution.swift` | Execution result, progress and receipt evidence for an authored program |
| `OwnedProgramFixtures.swift` | Intercepts rehearsal calls by exact tape match and records fixture completion |
| `OwnedProgramHostProfile.swift` | Host vocabulary, admission and execution profile for authored programs |
| `OwnedProgramProcess.swift` | JavaScript host process lifecycle, request framing and response settlement |
| `OwnedProgramReceiptEvidence.swift` | Evidence returned by authored program tool calls |
| `OwnedProgramRunOptions.swift` | Options controlling authored program run behavior |
| `OwnedProgramRunner+Journal.swift` | Ordered replay with unknown notebook effects, retained evidence, bounded receipt (an uncaught call that ran unconfirmed keeps its answer) and one-time journal retrieval |
| `OwnedProgramRunner+JournalDispatch.swift` | Fresh call admission, execution and notebook effects |
| `OwnedProgramRunner+Prelude.swift` | Host primitive namespaces, file primitives, named host door actions and the action `app.past` reads |
| `OwnedProgramRunner+ReadContent.swift` | Owner-declared read projections and replay dependency digests |
| `OwnedProgramRunner+Residents.swift` | Warm helper pool, selected resident lifetimes and held process leases |
| `OwnedProgramRunner.swift` | Authored program analysis, execution and resident lease use |
| `OwnedProgramRunning.swift` | Authored program execution port |
| `OwnedProgramStore.swift` | Sealed program candidates, selection proofs and rehearsal lifecycle |
| `OwnedProgramThought.swift` | Authored program thought output and retained notebook effects |
| `OwnedProgramToolHost.swift` | Tool host admission, execution and nested thought port |
| `PartFace+AskValidation.swift` | An ask's validation: a row's {label, tell?} that holds no control, a canvas item's {tell?, label?} named by its id, label or text, tell at most 2 KB, at most 40 asking items a canvas, its unknown keys, label and tell each a fault of its own at its path |
| `PartFace+Call.swift` | Face call input projection |
| `PartFace+CanvasCraftValidation.swift` | Canvas craft validation: paints and gradients, glow, shadow, blur, blend, dash, text design, width, fit, lines (and the line breaks they allow) and leading, a smooth path's points, group placement and clip (and its fade), motions, unique ids (never echoed) and the moving and asking tally, each cross-field problem of an item its own |
| `PartFace+CanvasValidation.swift` | Canvas block validation: its space and stretch line, and each item's kind, fields, numbers, colours, words and a path's points (a line, quadratic or cubic per point; an image's src and fit among them), groups nested within, its asking and image items counted, every fault collected by index path and field, an item that is no object or of no kind skipped alone |
| `PartFace+ChartValidation.swift` | Chart block validation: its mark, axis words and series (points given, or a bind into one list of its reads on a line, bar, area or point chart; a series' palette ink 1 to 12, refused on a sector or cell chart; a band of low and high, both or neither, low at most high, only on a line, point or unstacked area chart), a sector's one series of parts, its stack, its grid, legend and tick hints, its highlight (one of its series, on a chart of several with an x axis), link (one short line, on a chart with an x axis) and multiples (true only on a line or point chart of several series, never with ticks, legend true or a callout; false always accepted), and its reference lines and bands, x ranges (span) and callouts (at, with its words), each fault collected at its path with the shape it takes, a series or reference that is not an object skipped alone, an invalid series list skipping none of the checks beside it, and a bound series' name and bind (a field that takes another list than the first named with both), each tick axis, and a reference's label and tone each judged on its own |
| `PartFace+CompositionValidation.swift` | Composition block validation (stat, gauge, status table, timeline; a new face's block of those kinds refused at admission without its payload, a saved packet's still decoded as before): each field's kind and bounds, a value or a bind for what it must show, a stat's trace a list of numbers or a bind into one list, a stat's tone (good, warn or bad) and better (up or down), a gauge's form (dial, ring or bar), its warn, critical and target within each end it gives (a min left out being 0) with critical past warn (judged only when low_is_bad is a Boolean or left out) and its zones' words (normal, and warn and critical only beside their lines), a timeline event's end (an ISO 8601 instant or clock time of the same kind as its time, not before it, every span in one timeline of one kind) and tone (good, warn or bad), its bind taking time and words with end and tone optional, each bind's field and path, a table's or timeline's rows given or taken from one list (never both, never two lists), every fault collected at its path, naming what is wrong (never a supplied value or path) and then the composition's whole shape with one example |
| `PartFace+Faults.swift` | The faults one walk of a proposed face finds: each at its structured path in the face (keys and indexes, formatted only to be said, a key never read as navigation and quoted JSON-escaped), saying only what kind of thing was given there (never its content) and what that part takes, each teaching said once; one per path, a decode fault dropped where a walk fault already covers its place, the first 12 by location kept with a count of all up to 64, past which no more paths are held and the count reads more than 64; refused as one `bad_face` whose `path` is the first fault's |
| `PartFace+PacketValidation.swift` | Face packet validation (a view's among it) and argument checks as one walk of the whole proposed face that collects every fault (`PartFace.Faults`) rather than stopping at the first: a part refused for its shape (an unknown key, a missing required field, a value of the wrong kind, the kinds decoding would stop on among them) named at its path with the keys that part takes, a part that is not an object or list skipped alone and no invalid sibling skipping an independent check, then each section the walk found clean decoded apart for a fault only decoding finds (a refused subtree never decoded); `admitted` also gives the first fault's path; `admitting` also refuses a new face's composition block without its payload, so a show, its dry run and a page's admission refuse in one pass |
| `PartFace+SecretStatus.swift` | Projects protected field status from the keyring |
| `PartFace+Value.swift` | Face value projection from authored content |
| `PartFace+ViewValidation.swift` | View block validation: its one src (or the read it binds src from), fit, aspect or height, radius, caption, alt and a movie's controls, loop, muted and poster, each fault collected at its path with what is wrong and then the view's whole shape; and the views a face holds, and the live pages and movies among them, counted against their limits at the first view past each |
| `PartFaces+Acts.swift` | Drawn-call admission (an ask's `page.ask` matched to the face as shown), protected entry, inverse receipts and effect reconciliation |
| `PartFaces+Demands.swift` | Held item and body demands, request-scoped reads and document projection |
| `PartFaces+Marks.swift` | The one mark a page's calls carry to a renderer: every call a snapshot holds (its face's, levers' and key levers' row actions, controls, cells, children, form submits, reads and asks) loses any `plain` it arrived with, and a row action's, control's or submit's call is marked `plain` again only when the body's catalog answer (`Authority`) says it carries no authority; with no answer installed nothing is marked |
| `PartFaces+Sight.swift` | Which pages a window reader holds on screen now (a reader reading a page ahead of the pointer's click is fed but never counted as seeing it), told to the one owner that asks when a page comes into or leaves sight, and the feeder an agent's own page's notebook passes through before its face reads it |
| `PartFaces.swift` | Face page registration, catalog and snapshot publication, with actor-held sources and demands; every snapshot it keeps and sends is marked (`PartFaces+Marks`) by the body's catalog answer once installed (`marks`, which marks what it already holds under new revisions); a reader leaving stops delivery and leaves the slot the Face holds, and only a page its owner removes leaves the feed |
| `PartReachGrant.swift` | Sealed part file reach grants and their path checks |
| `PartTrial.swift` | `PartTrial`: the trial judge over two version tallies, decidability and the candidate test; pure, no I/O |
| `Parts.swift` | `storedRows`, `rows`; One part reader; display projections never write back; row-local name damage |
| `PersonAct.swift` | User act evidence held for tool dispatch and delivery |
| `PlugFrame.swift` | Length-prefixed framing codec and payload bounds for the program host |
| `ProgramProgressWindow.swift` | Progress window for an authored program invocation |
| `SkillRunContext.swift` | Hand-back refusal for authored program runs |
| `Turn+AbilityAccounting.swift` | Turn-held ability run source used by accounting |
| `Turn+PersonAct.swift` | Turn-held user act and approval card cause |
| `Turn+Skills.swift` | Turn-held part identity, requester, host call, file reach and ability rounds |
<!-- END GENERATED BLUEPRINT -->

#### BackgroundLoops

Directory: `Modules/NativeAgentCore/Sources/SenseCore/BackgroundLoops/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/BackgroundLoops/ -->
| File | Owns |
|---|---|
| `BackgroundLoopLifetimes+Wakes.swift` | BackgroundLoopLifetimes listeners, wake coalescing, clock invalidation, deadlines and settlement |
| `BackgroundLoopLifetimes.swift` | BackgroundLoopLifetimes registration, execution, status, resident observation and lifecycle settlement |
| `EventDeadlineLoopRunner.swift` | Deadline-driven loop port and duration conversion |
| `LoopExecutionGate.swift` | Single-flight admission and settlement for loop execution |
| `LoopFailureBackoffPolicy.swift` | Bounds failure delay and derives the next available tick |
| `LoopFailureReceipts.swift` | Loop failure occurrence details, read-time incident folding, classification and result accounting |
| `LoopRegistration.swift` | Interval, wake-driven and deadline registration shapes |
| `LoopRunner.swift` | Loop runner execution and stop port |
| `LoopScheduler+History.swift` | LoopScheduler durable run/completion history, first-seen stamps, organ pulses and ordered checkpoints |
| `LoopScheduler.swift` | Loop registration, timer lifecycle and tick scheduling |
| `LoopStatusEvidence.swift` | WatchdogStatus wire encoding, scheduler LoopState, LoopStatus and event-listener health evidence |
| `LoopTickAccounting.swift` | Per-tick accounting for progress, beats and failure |
| `LoopTickOutcome.swift` | Loop results, pending work and failure receipts |
| `ManagedLoopExecution.swift` | Held managed loop execution and accounting |
| `ManagedLoopRunner.swift` | Runs admitted managed-loop ticks and reports their outcome |
| `OrganWake.swift` | Wake inputs and their observed reason |
<!-- END GENERATED BLUEPRINT -->

#### Experiences

Directory: `Modules/NativeAgentCore/Sources/SenseCore/Experiences/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/Experiences/ -->
| File | Owns |
|---|---|
| `Attention.swift` | Intake, posting and settlement of happenings, batches and thoughts |
| `AttentionIntake.swift` | Port that receives written happenings and arrivals |
| `Door.swift` | Conversation delivery destination and route identity |
| `ExperienceStore+Attention.swift` | Committed happenings and causal moment writes |
| `ExperienceStore+AttentionSettlement.swift` | Checked attention membership, reading claims and atomic terminal settlement. |
| `ExperienceStore+Circulation.swift` | Publishes the checked open and recent experience view from the shared fold |
| `ExperienceStore+ConversationLife.swift` | Conversation life and candidate act effects in one snapshot, indexed exchange checks, spoken evidence, silent thought boundaries and delivery acceptance through the shared fold |
| `ExperienceStore+Detail.swift` | Checked commits and unchanged reads, detail storage, exchange lookup keys, quiet maintenance, retained attention provenance and off-disk snapshots |
| `ExperienceStore+Fold.swift` | One streaming fold for recorded experience, dated obligation history and current open work |
| `ExperienceStore+Obligations.swift` | Open obligations, checked absence of claims, birth claim matches and unweighed happenings |
| `ExperienceStore+Owed.swift` | Queued writes as values; one storage refuses stays owed in `owed_writes.jsonl` and lands first; an unreadable journal holds every newer write durably behind it |
| `ExperienceStore.swift` | Experience actor, committed writes through the shared fold, delivery, observation and database setup |
| `Flow.swift` | Records and reopens unfinished work by scope, preserves landed positions and settles completion or abandonment |
| `ForPerson+Reading.swift` | What ForPerson's reading holds: open matters and Inbox rows not put away whatever their age, then the 500 most recently touched settled rows and 500 of delivery traffic, chosen in one read at launch and kept incrementally; every matter born from one source, read whole |
| `ForPerson.swift` | Delivery and settlement at the original destination; restore once, share ordered matters, refresh Inbox cards and readers only on row changes and resolve exact matters durably by id |
| `Matter.swift` | Inbox matter projection and its available delivery routes |
| `Owed.swift` | Nonperson obligation births preserve supplied steering; existing debt settles independently |
| `RepairDebt+Ability.swift` | Match a failed ability's input and reached calls to the run witnessed by its own dispatch |
| `RepairDebt.swift` | Repair debt claim codec, shared readout and next-call decoding |
| `RepairOwed.swift` | Repair births preserve steering and failed operations, settle on matching evidence and allow deliberate release |
<!-- END GENERATED BLUEPRINT -->

#### Senses

Directory: `Modules/NativeAgentCore/Sources/SenseCore/Senses/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/Senses/ -->
| File | Owns |
|---|---|
| `BuiltInSenses.swift` | Locked bundle manifests; file overrides win; AbilityStore owns accounting |
| `DoorSource.swift` | Binds admitted material and file identity to a sense request and checks source freshness |
| `ExistingCornersSourceProvider.swift` | Reads and watches existing corner sources |
| `FileSenseRegistry+Sharing.swift` | Portable code/record export to the chosen destination |
| `FileSenseRegistry+Storage.swift` | Sealed source validation, bounded manifests, timestamp validation and path/symlink fences |
| `FileSenseRegistry.swift` | AbilityStore projections and publication; locked helper lifetimes exclude read bookkeeping |
| `HelperSenseRunner.swift` | Progress supervision, selected-lifetime retirement, source wakes and cancellation-safe receipts |
| `NativePage.swift` | Native sense page and its bounded things |
| `SenseAppReadCapture.swift` | Call-owned capture of sense reads and their provenance |
| `SenseCorner.swift` | Corner address, ownership and source identity |
| `SenseDoor.swift` | Routes admitted sense reads and retains views for follow-up reads |
| `SenseDoorViews.swift` | Retains scoped served views for follow-up reads, verification and invalidation |
| `SenseEntryProgress.swift` | First-entry progress state and observation |
| `SenseFailure.swift` | Coded sense failure and readable error projection |
| `SenseHelperProcess+Material.swift` | Bounded file and package material conversion for the existing sense helper |
| `SenseHelperProcess+Watch.swift` | Source observation lifecycle, change delivery and watch draining |
| `SenseHelperProcess.swift` | Sense helper request framing, admission, reply service and settlement |
| `SenseInteractiveView.swift` | Retained interactive view and bounded text |
| `SenseLiveWatch.swift` | Live watch identity and report port |
| `SenseMaterial.swift` | Admitted native page or bounded source material |
| `SenseMemoryProvenanceSink.swift` | Port for carrying sense provenance into memory |
| `SenseNativePageSource.swift` | Native sense pages source port |
| `SenseNativePages.swift` | Bounded projection over native sense pages and rows |
| `SenseNews.swift` | Sense source change and generation notice |
| `SenseNewsBoard.swift` | Bounded deduplicated news; checked persistence precedes publication, and each new item is a world happening |
| `SenseOutcome.swift` | Sense read result or failure |
| `SenseProvenance.swift` | Sense source provenance and verification identity |
| `SenseReadOperation.swift` | Sense request, action context, read options and operation lifetime |
| `SenseRecord.swift` | Installed sense records, lifecycle, origin and reach |
| `SenseScreenThings.swift` | Exact window selections, related-action bindings and in-turn mac.act verbs |
| `SenseSourceProvider.swift` | Sense source read, change watch and file-read reporting ports |
| `SenseTurnReads.swift` | `SenseTurnReads`: bounded turn-local served-version evidence |
| `SenseWire.swift` | Sense wire bounds and request limit validation |
| `SensesHub.swift` | Owned installation readiness, watch inventory and exact-version provenance |
<!-- END GENERATED BLUEPRINT -->

#### Studio

Directory: `Modules/NativeAgentCore/Sources/SenseCore/Studio/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/Studio/ -->
| File | Owns |
|---|---|
| `MakeRegistration.swift` | Artifact registration input and origin |
| `MakeStudio.swift` | Artifact revisions, edit and dismissal settlement, and studio projection |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for Studio diagnostics |
| `StudioCanonLaw.swift` | Studio canon vocabulary, evidence rules and turn provenance |
| `StudioConsult.swift` | Immutable consults and checked errors |
| `StudioJournalEntry.swift` | Strict encounter rows and projected amendments |
| `StudioRecall.swift` | Read-only recall and encounter-intake values |
| `StudioStore+Canon.swift` | Studio canon store, proposal transactions and recall counts |
| `StudioStore.swift` | `encounterIntakePage`, `namedEncounterIntake`, `Resources/abilities/studio-intake.js`: Append-only checked intake |
| `StudioWorkingShelf.swift` | Shelf quotes preserve corrections and read gaps |
| `Turn+Make.swift` | Turn-held count of user edits |
<!-- END GENERATED BLUEPRINT -->

#### RunLedger

Directory: `Modules/NativeAgentCore/Sources/SenseCore/RunLedger/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/RunLedger/ -->
| File | Owns |
|---|---|
| `RunLedger.swift` | Cross-surface run evidence and retained completion ledger |
<!-- END GENERATED BLUEPRINT -->

#### Transcripts

Directory: `Modules/NativeAgentCore/Sources/SenseCore/Transcripts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/Transcripts/ -->
| File | Owns |
|---|---|
| `ChatCancelFlag.swift` | `ChatCancelFlag`: Owns live Stop registration, durable named intent and the Quit verdict |
| `ChatExportError.swift` | Transcript export failures |
| `ChatExportResult.swift` | Transcript export location and counts |
| `ChatSessionIndexFile.swift` | `recordContinuityParticipant`, `recordConversationChange`: Durable index and continuity transactions |
| `ChatSessionRetention+ArchiveHistory.swift` | Checked archive restoration under index → transcript locks |
| `ChatSessionRetention+PinnedChats.swift` | Durable pins protect navigation and retention |
| `ChatSessionRetention+StateExpiry.swift` | Bounded orphan state expiry preserves history |
| `ChatSessionRetention.swift` | Locked archival preserves acknowledged transcript bytes; every reason archives through one checked transcript read |
| `ChatSessionScratch.swift` | Locked conversation scratch and one private working-memory slot; off-disk backup only |
| `ContactThread.swift` | Locked transcript storage, exact single-row edits for context and queued input, and shared physical row boundaries for validation, replay and search |
| `ConversationAnchor.swift` | `ConversationAnchor`, `mayAnchor`: Direct-user anchor; unknown protection holds retention |
| `ConversationHistory.swift` | Exchange pairing and transcript provenance; a row is unsteered only when it records no untrusted source and answers no one, the one rule for what may feed the agent's self (its history's lineage and its dreams) |
| `DelegatedReplyEnvelope.swift` | Delegated reply marking, parsing and transcript projection |
| `SessionConversation.swift` | `SessionConversation`: Row-backed kind and stamped index reads |
| `TranscriptRowStamp.swift` | Verified speaker and steering stamps; imports attest none |
<!-- END GENERATED BLUEPRINT -->

#### TurnTrace

Directory: `Modules/NativeAgentCore/Sources/SenseCore/TurnTrace/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/TurnTrace/ -->
| File | Owns |
|---|---|
| `AbandonedTurnReconciler.swift` | Discovers earlier or stopped turns, verifies terminals, retires checkpoints and advances the cursor |
| `AbandonedTurnReconciliation.swift` | Engine-owned checkpoint recovery and cancellation-aware trace flush |
| `BodyReport.swift` | Process-life report log and bounded tail read |
| `EncodedPrefix.swift` | Fits the largest encodable prefix under a byte budget |
| `InspectorThinkingLane.swift` | Inspector thinking display preference and surface eligibility |
| `LLMCall+InspectorThinking.swift` | Call-owned opt-in for Inspector thinking tokens |
| `SessionIdentityLedger.swift` | Retained session identity evidence and source diagnostics from checked transcript rows shared by exact revision |
| `SessionIdentityTrace.swift` | Session identity events, mint sites and trace attribution |
| `Turn+Trace.swift` | `Turn` parts TurnTrace owns: the reply row the surface already draws and a reader of the envelope's trace route |
| `TurnCheckpoint.swift` | Persisted checkpoint and turn identity for interrupted work |
| `TurnFirstRenderRegistry.swift` | Bounded single-claim first-render correlation and publication |
| `TurnInspectorFeed.swift` | Actor-owned checked evidence, grouping, selection-keyed faces and phone summaries through LatestRead |
| `TurnInspectorGrouping.swift` | Mac Inspector usage coverage and bounded redacted rows from persisted evidence |
| `TurnSummaryComputer.swift` | Content-free phone summary metrics, projection and transport budgets |
| `TurnSummarySource.swift` | Reads the retained turn summary source and proof availability |
| `TurnTraceBus.swift` | Bounded live/disk queues; durable terminals and scoped flush; dispatch ordinals sealed at closure |
| `TurnTraceContext.swift` | Trace-only correlation; reply-row identity is held on `Turn.replyRow` |
| `TurnTraceEvent.swift` | Bound canonical events using UTF-8 limits and JSON escape bounds, retaining receipt evidence and a dispatch's kept call (`called`) whole |
| `TurnTraceGrouping.swift` | Stable turn grouping and checked trace measurements |
| `TurnTracePersistLane+Calls.swift` | Select top-level and nested kept calls with conversation and cutoff applied before the newest-first limit |
| `TurnTracePersistLane.swift` | The one trace writer and reader of the record's details; terminal and dispatch notices, checked dispatch coverage; the agent's done verbs and how often each was done (`Deed`) |
| `TurnTraceRecentReader.swift` | Recent trace queries, turn and timestamp bounds before selection, and bounded session summaries |
| `TurnTraceRedactor.swift` | Redacts trace text and structured fields for retained evidence |
| `TurnTraceReplayReader.swift` | Record queries for trace summaries |
| `TurnTraceThinkingReader.swift` | `TurnTraceThinkingReader`: Recorded model/turn counts in local day buckets |
<!-- END GENERATED BLUEPRINT -->

### DeskCore

#### Desk

Directory: `Modules/NativeAgentCore/Sources/DeskCore/Desk/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/Desk/ -->
| File | Owns |
|---|---|
| `Cadence.swift` | Decode and encode checked recurrence |
| `DeskBoardLayout.swift` | `DeskBoardLayout`: active work and the pursuit lane; `DeskPage` reads a stored timestamp |
| `DeskClock.swift` | `DeskClock` enum; `nowISO`, `commitStamp` |
| `DeskCompactionBase.swift` | Check the persisted Desk fold base and round trip |
| `DeskContinuation.swift` | `DeskContinuation`; life-stamped resumable work, stopped/restored projection; receiptIsUnresolved and toJSON |
| `DeskError.swift` | Describe checked Desk failures |
| `DeskFeed.swift` | Load Desk feed integrity and availability |
| `DeskHolds.swift` | Stopped-run reservations backed by retained checkpoints under the Desk feed lock |
| `DeskItem.swift` | Derived work and explicit progress; statusDescription shares persisted wait truth |
| `DeskJournal+Compaction.swift` | Publish and replay one checked previous Desk compaction generation |
| `DeskJournal+Repair.swift` | Preserve and repair the Desk under its journal lock |
| `DeskJournal.swift` | Locked multi-op `commitUnlocked`, ordered stamps, feed integrity and compaction |
| `DeskLiveStateMemo.swift` | Replay memo keyed by the canonical feed stamp |
| `DeskModels.swift` | Shared Desk enum vocabulary and JSON scalar interpretation |
| `DeskNagConfig.swift` | `DeskNagLane`, `DeskNagPanelModel`; canonical nag scope interpretation |
| `DeskNextMove.swift` | Resolve a Desk item's next party or event for attention, pickup and readback |
| `DeskNonTerminalRecord.swift` | Decode and retain persisted live Desk rows |
| `DeskNotify.swift` | Desk notification facts from indexed items and direct blockers, native consent and locked settlement against the current feed |
| `DeskOperations.swift` | `DeskOpBody`: complete ops and explicit clears; `updateTitle` commits refs atomically |
| `DeskPage+Text.swift` | `DeskPage`: compact board and exact-record text, sequencing segments and duration presentation |
| `DeskPalette.swift` | `DeskPaletteRow`, `DeskFuzzy`, `DeskPaletteQuery`, `DeskPaletteCommandApplication`: revision-bound matching |
| `DeskParking.swift` | `DeskDeferPreset`; deferred-work interpretation |
| `DeskPursuitChoice.swift` | `PursuitChoiceScore`, `DeskPursuitChoice`: pure pursuit scoring and the Desk-day window key |
| `DeskQuickAction.swift` | `DeskQuickAction`: Desk tool names and dispatch arguments |
| `DeskRef.swift` | Stable Desk references and their persisted tagged-union identity |
| `DeskRefActions.swift` | `DeskRefAction`, `DeskRefAffordance`: reference open destinations and copy text |
| `DeskReview.swift` | Acknowledged evidence boundary on a Desk note, scoped to the work and build that examined it |
| `DeskSequencing.swift` | Direct blockers for current work and full dependency plans for readiness |
| `DeskState.swift` | Append-only archive records and materialized Desk state formats; `matching`: the one reading of an item's name |
| `DeskStep.swift` | Keep a promise's quoted evidence, origin, watch reporting, occurrence and stored identity distinct |
| `DeskStore+ArchiveQueries.swift` | Locked hierarchy queries and archive reads; carried settlement can update an existing archive receipt. |
| `DeskStore+DependencyTransitions.swift` | Dependencies, hierarchy settlement and locked revalidation |
| `DeskStore+Reduction.swift` | `DeskStore`: `compact`, `aliasSeq`, `orderByAlias` |
| `DeskStore+WorkTransitions.swift` | Locked work creation, bounded reservations, idempotent receipts and `updateTitle` |
| `DeskStore.swift` | `DeskStore`, `currentRevision`, `continuation`, `setContinuation` |
| `MyQueue+Changes.swift` | Commit queue capture, release, updates and closure |
| `MyQueue+Waiting.swift` | Interpret queue conditions, read card and release evidence, and note the release a moment carried |
| `MyQueue.swift` | Read the queue and retain causal and Desk result identity |
| `MyQueueCarried.swift` | MY QUEUE's per-moment run reservations and owed Desk settlements. |
| `NotifyPolicy.swift` | Decode and encode checked notification policy |
| `OwnerAttentionPolicy.swift` | One owner-attention policy from approvals, Desk waits and inbox choices |
| `PartRunStore.swift` | Sealed bounded checkpoints; rename claims bytes until explicit settlement |
| `PromotionDossier.swift` | Desk notes and typed evidence dossiers for self-authored pursuits |
| `Pursuit.swift` | Durable work attempts and pursuit accounting values |
<!-- END GENERATED BLUEPRINT -->

#### NotificationInbox

Directory: `Modules/NativeAgentCore/Sources/DeskCore/NotificationInbox/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/NotificationInbox/ -->
| File | Owns |
|---|---|
| `InboxItemRecord.swift` | Inbox wire meaning: presentation, reading status, owner attention and system lanes |
<!-- END GENERATED BLUEPRINT -->

#### PersonaEngine

Directory: `Modules/NativeAgentCore/Sources/DeskCore/PersonaEngine/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/PersonaEngine/ -->
| File | Owns |
|---|---|
| `CompiledPersonalityProfile.swift` | Checked personality profile and Shared projection |
| `NativeAgentPublicSafety.swift` | Resolve public-safe mode, completed onboarding and neutral-organism admission |
| `PersonaCompiler+Normalization.swift` | `PersonaCompiler.decodeProfile`. |
| `PersonaCompiler+ProfileRepair.swift` | Preserve and recheck profile bytes when the saved identity is unavailable |
| `PersonaCompiler.swift` | Compile the held persona documents and profile, and render them in one layout per occasion |
| `PersonaContextDocumentSource.swift` | Persona document identity, the persona that holds it, and its text |
| `PersonaContextSourceSnapshot.swift` | Checked persona source snapshot: the compiled packet and the held documents it came from |
| `PersonaEngine+DocumentKinds.swift` | The kinds of the self's documents the door reads and writes, the append's trim and the derived persona change |
| `PersonaEngine+Writes.swift` | Genesis text for the self's documents, checked profile writes under their locks, and a saved document's activity |
| `PersonaEngine.swift` | `PersonaEngine`, `PersonaSelection`. |
| `PersonaTemplates.swift` | One genesis template owner shared by onboarding and `PersonaEngine.genesisDocument` |
| `PersonaWriteError.swift` | Checked persona write refusals |
| `PersonalityPacket.swift` | Compiled persona packet and effective identity words |
<!-- END GENERATED BLUEPRINT -->

#### Exports

Directory: `Modules/NativeAgentCore/Sources/DeskCore/Exports/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/Exports/ -->
| File | Owns |
|---|---|
| `ProductionExport.swift` | `ProductionExport`: Checked newest-first export registry and archives |
<!-- END GENERATED BLUEPRINT -->

#### ToolRegistry

Directory: `Modules/NativeAgentCore/Sources/DeskCore/ToolRegistry/`
| File | Owns |
|---|---|

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/ToolRegistry/ -->
| `ChatToolCatalog.swift` | `ChatToolCatalogSnapshot`: typed schema and execution policy |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for ToolRegistry diagnostics |
| `ToolDescriptor.swift` | `ToolDescriptor`, `AppActionBinding`: one call/effect declaration |
| `ToolNameAliases.swift` | `ToolNameAliases`: one public argument/schema projection |
| `ToolRegistry.swift` | `ToolRecord`, `keepReview`, `reviewedKeepDigest`: checked records; version-bound review |
<!-- END GENERATED BLUEPRINT -->

#### OneClock

Directory: `Modules/NativeAgentCore/Sources/DeskCore/OneClock/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/OneClock/ -->
| File | Owns |
|---|---|
| `ClockRestoreFence.swift` | Restore preserves timed consumption and its owed instants and keeps source bindings out of occurrence comparisons |
| `MorningBriefSources.swift` | Checked brief sources; unread notes read ForPerson's in-memory inbox |
| `OneClock+ZoneMove.swift` | Remember the zone the Mac's clock was last read in, and where and when it moved from, for half a day |
| `OneClock.swift` | Held deadlines, occurrences consumed and owed to their own declaration in one save and offered (a marked declaration's one at a time) until their owner accepts |
| `ScheduledReads.swift` | Durable watch and scan declarations, source delivery, cancellation and saved baselines |
| `SchedulerJobNormalizer+Recurrence.swift` | Shared recurrence, civil-minute and intention timing grammar |
| `SchedulerJobNormalizer.swift` | Strict scalar, payload and watch admission shared by the rhythm grammar and scheduled reads |
| `TriggerSchedulerError+WireValues.swift` | Scheduler persistence errors |
<!-- END GENERATED BLUEPRINT -->

#### TrustCenter

Directory: `Modules/NativeAgentCore/Sources/DeskCore/TrustCenter/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/TrustCenter/ -->
| File | Owns |
|---|---|
| `AuthoredToolEffects.swift` | Profile and execute authored effects through their admission contracts |
| `CanonicalToolRisk.swift` | Order and decode advisory tool risks |
| `CapabilityCatalog.swift` | Read-only checked sources/roots. |
| `CapabilityRecords+Dynamic.swift` | Owner-derived capability rows preserve missing evidence. |
| `CapabilityTrust.swift` | `CapabilityTrust`: checked capability trust/catalog values, scoring, evaluation and display projections |
| `ConnectorActionDescriptor.swift` | `ConnectorActionDescriptor`, `connectorActionDescriptors`; Static schemas. |
| `ConversationSurfaceProfile.swift` | `ConversationSurfaceProfile`; One security-relevant surface identity. |
| `DrivenAgentLaunchPermission.swift` | Checked driven-agent launch permission |
| `FeatureSurfaceRecord.swift` | `FeatureSurfaceRecord`, `featureSurfaceRecords`; Manifest reach. |
| `FullMacYoloAuthorityAssessment.swift` | Typed Full Mac admission state and reasons |
| `MacControlGate.swift` | `MacControlGate`; Origin-aware Full Mac and resolved-path policy. |
| `MacInjectionArgRedaction.swift` | Detect and replace secret injection arguments; a Mac act's expectation (after, a step's until) is redacted like its typed text |
| `MacInjectionResultRedaction.swift` | Mask returned secret values recursively |
| `MacInjectionToolNames.swift` | Classify tool names for injection and replay |
| `ManifestSigner.swift` | `ManifestSigner`, `canonicalBytes`, `existingSigningKey`; Exact signing authority. |
| `PairedPhoneAuthority.swift` | Read and check stored phone pairing authority |
| `PeerTurnEffectPolicy.swift` | Untrusted peer effects ask; memory retains provenance. |
| `PermissionLaw.swift` | `PermissionLaw`: posture, class, reach, and Pause and unattended admission by kind of work |
| `SecurityCenter+FullMacPolicy.swift` | Origin-aware Full Mac admission and driven-agent launch permission |
| `SecurityCenter+InputScanning.swift` | `SecurityCenter`: audit `redactValue`, using Privacy's canonical detection predicates |
| `SecurityCenter+JSONUtilities.swift` | Resolved workspace containment shares execution spelling. |
| `SecurityCenter+PathPolicy.swift` | `capabilityWritesOutsideAppData`, `pathIsInsideRoots`, `pathLikeStrings`; Byte-exact path reach. |
| `SecurityCenter+ReceiptJSON.swift` | `SecurityToolEnvelope`: `toJSONValue` |
| `SecurityCenter+RegistryReceipts.swift` | `SecurityCenter`: `receiptSummary` |
| `SecurityCenter+ToolProfiles.swift` | Read checked security profiles for native and authored tools |
| `SecurityCenter.swift` | Origin-aware checked decisions and retained audit evidence: every decision is kept, except that an allowed read with no effects, identical in everything but its id and time to one kept within the last hour, is not kept again. |
| `SecurityCenterStatus.swift` | Security policy status and flags |
| `SecurityOriginContext.swift` | Record origin and steering evidence |
| `SecurityReason.swift` | Typed security refusal reasons |
| `SecurityReceiptSummary.swift` | Summarize a security receipt |
| `SecurityToolAdmission.swift` | Exact-call consent carried from the approval membrane to the app dispatcher |
| `SecurityToolDecision.swift` | Allow, ask and block decision values |
| `SecurityToolEnvelope.swift` | Record effect-time trust and security evidence |
| `TrustAccessModeCapabilityCatalog+Read.swift` | Effective grants preserve saved restricted settings. |
| `TrustAccessModeCapabilityCatalog.swift` | `TrustAccessModeCapabilityCatalog`, `normalizedMode`, `macControlPolicy`; Canonical presets. |
| `TrustCenter+Autonomy.swift` | `agentOwnsLevers(turn:)`: whether the agent holds its own levers for this turn |
| `TrustCenter+ChromeControl.swift` | `TrustCenter.authorizeChromeControlEffect`; Fresh authority per effect. |
| `TrustCenter+Defaults.swift` | Canonical scalar defaults shared with typed and phone reads. |
| `TrustCenter+PolicyLoading.swift` | One checked generation; only proven fresh policy bootstraps. |
| `TrustCenter+PolicyModels.swift` | `TrustCenterDefaultWorkspaceRoots`, `TrustCenterError` |
| `TrustCenter.swift` | `getTrust`, `applyPolicyPatchChecked`; Locked exact-generation writes preserve damaged authority. |
| `TrustPolicy.swift` | Checked Trust policy decoding and edit revision guard |
| `TrustPolicyActions.swift` | `TrustPolicyActions`, `saveMacIntegrationPreset`, `saveMacControlPolicy` |
| `TrustPolicyToolWriter.swift` | `TrustPolicyToolWriter` enum; `applyTrustPolicyPatch` |
<!-- END GENERATED BLUEPRINT -->

#### Git

Directory: `Modules/NativeAgentCore/Sources/DeskCore/Git/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/Git/ -->
| File | Owns |
|---|---|
| `SystemGitActions.swift` | `SystemGitActions` enum; `processDetail` |
<!-- END GENERATED BLUEPRINT -->

#### UpdateState

Directory: `Modules/NativeAgentCore/Sources/DeskCore/UpdateState/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/UpdateState/ -->
| File | Owns |
|---|---|
| `SoftwareUpdateState.swift` | checked update-notice persistence by offered build: absent, available, stale or byte-preserved unreadable evidence |
<!-- END GENERATED BLUEPRINT -->

### MacNerves

#### ActivityWatch

Directory: `Modules/NativeAgentCore/Sources/MacNerves/ActivityWatch/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/ActivityWatch/ -->
| File | Owns |
|---|---|
| `ActivityPolicy.swift` | Activity capture consent, exclusions and title policy |
| `ActivityPolicyStore.swift` | Checked activity policy persistence and owner invalidation |
| `ActivityQueries.swift` | `ActivityQueries.run`: gated activity reads, current-policy re-filtering, bounded rows and honest truncation |
| `ActivityRetentionRunner.swift` | `ActivityRetentionRunner`: checked prune cadence; unavailable state pauses cleanup; completion is durable |
| `ActivityRollups.swift` | `ActivityRollups`: timezone-relative buckets, top apps and exemplars; span overlap is clipped to the requested range |
| `ActivitySpan.swift` | `ActivitySpan` and `ActivityCloseReason`: persisted activity intervals, redacted titles and close vocabulary |
| `ActivitySpanEngine.swift` | `ActivitySpanEngine.process`: capture state transitions, policy gates, source title redaction and store commands |
| `ActivitySpanStore.swift` | `ActivitySpanStore`: per-root acquisition; retention owes compaction until VACUUM and checkpoints succeed |
| `ActivityTitleRedaction.swift` | `ActivityTitleRedaction.redact`: the source boundary that removes secrets before titles enter spans or disk |
| `ActivityWatchController.swift` | `ActivityWatchController`, `ActivityCaptureIssue`: policy, lifecycle, ordered purge and retention |
| `ActivityWatchPaths.swift` | `ActivityWatchPaths`: private ambient history paths, separate from exported activity event feeds |
| `ActivityWatcher+Foreground.swift` | Body nerve edges, policy-gated titles, motor provenance and the 60-second idle check |
| `ActivityWatcher+Policy.swift` | Capture policy and purge ordering; external policy may tighten only; deletion follows older writes |
| `ActivityWatcher.swift` | Ordered capture queue and span-store pump; the drained pump releases restart ownership |
<!-- END GENERATED BLUEPRINT -->

#### ApprovalInbox

Directory: `Modules/NativeAgentCore/Sources/MacNerves/ApprovalInbox/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/ApprovalInbox/ -->
| File | Owns |
|---|---|
| `ApprovalDecision.swift` | Approval decision vocabulary |
| `ApprovalExecutionOwners.swift` | Shared approval execution claims and retained outcome settlement for coordinator and resident drain |
| `ApprovalFilter.swift` | Approval status and action filter |
| `ApprovalInbox+ChatReceipt.swift` | Approval receipt rows and healing order; transcript bytes are written through ContactThread |
| `ApprovalInbox+Continuations.swift` | ApprovalInbox continuation claims, recovery and settlement |
| `ApprovalInbox+EffectSpend.swift` | `ApprovalInbox`; Durable spend fences replay, not outcome. |
| `ApprovalInbox+InjectionSpend.swift` | `ApprovalInbox`: `consumeInjectionApproval`, `loadSpends` |
| `ApprovalInbox+RestoreFences.swift` | `ApprovalInbox.mergeRestoreFences`; Monotonic restore merge. |
| `ApprovalInbox+SkillScriptInstall.swift` | Review and bind executable skill script installation |
| `ApprovalInbox+Storage.swift` | ApprovalInbox checked approval row storage and decision writes |
| `ApprovalInbox.swift` | Checked approval authority; its decision experience is born as a matter with its doors, then only appended |
| `ApprovalInboxApprovedReplayVerifier.swift` | `ApprovalInboxApprovedReplayVerifier`; Match grant, spend and effect. |
| `ApprovalLifecycleBus.swift` | `ApprovalLifecycleBus`; Post-commit fan-out, no decision authority. |
| `ApprovalRecord+SkillScriptInstall.swift` | Project whether an approval needs executable review |
| `ApprovalRecord.swift` | Checked approval record and its stored fields, matter and receipt projections |
| `ApprovalResolutionProvenance.swift` | Verified approval decision origin and checked provenance coding |
| `ApprovalWords.swift` | `ApprovalWords.call`: a tool call in the user's words, the act and what it does, for the card that asks them |
| `Door+ApprovalReach.swift` | Resolve the user's conversation and verified transport doors for an approval |
<!-- END GENERATED BLUEPRINT -->

#### Browser

Directory: `Modules/NativeAgentCore/Sources/MacNerves/Browser/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/Browser/ -->
| File | Owns |
|---|---|
| `BrowserActionRoutes+DOM.swift` | Document-lifecycle text and link snapshots, native text-field fills with immediate target and value checks |
| `BrowserActionRoutes+IPC.swift` | authenticated IPC route decisions over window effects |
| `BrowserActionRoutes+NativeActions.swift` | `runBrowserNativeAction` and `stringInput`; previews retain no artifacts |
| `BrowserActionRoutes.swift` | Canonical claims settle every exit; previews stay in memory; `retainRead` owns exact captures |
| `BrowserActiveRunRegistry.swift` | Token-fenced registration and cancellation of active browser runs |
| `BrowserCancellationProjectionError.swift` | Browser cancellation committed with a receipt projection error |
| `BrowserCaptureCache.swift` | `BrowserCaptureCache`: bounded grouped artifact eviction; expired captures require new observation |
| `BrowserClient+MotorReadModel.swift` | `BrowserClient.motorActionReadModel`: canonical payload-free projection |
| `BrowserClient+OperationStore.swift` | Browser run transition admission, commit and stranded-run recovery |
| `BrowserClient+ReceiptOutbox.swift` | Stage, deliver and acknowledge browser transition receipts |
| `BrowserClient+RunStorage.swift` | Checked browser rows reject retired projection fields; terminal reads, byte preservation and pruning share the run lock |
| `BrowserClient.swift` | Owner recovery and damaged-run status; capture paths; WebKit owns website data |
| `BrowserCompletionProjectionError.swift` | Browser completion committed with a receipt projection error |
| `BrowserIPCServer.swift` | Authenticated discovery precedes admission; failed publication stops listening; deadlines retain uncertainty |
| `BrowserLink.swift` | Browser link URL and visible text evidence |
| `BrowserOperationCommand.swift` | Browser operation transition command |
| `BrowserOperationCommandResult.swift` | Browser transition result and recovery count |
| `BrowserOperationCompletion.swift` | Browser run completion and captured receipt evidence |
| `BrowserOperationInitialState.swift` | Initial browser run states |
| `BrowserOperationStart.swift` | Browser run start request and receipt choices |
| `BrowserOperationStoreError.swift` | Browser run validation, transition and storage errors |
| `BrowserOperationTerminalState.swift` | Terminal browser run states |
| `BrowserRouteEffects.swift` | visible browser port; shared begin/finish/cancel lifecycle over BrowserActiveRunRegistry |
| `BrowserRun.swift` | Durable browser run result and rendering fields |
| `BrowserRunCancellationLatch.swift` | Hold browser cancellation until the run attaches |
| `NativeActionReceipt.swift` | Native action effect and failure receipt |
<!-- END GENERATED BLUEPRINT -->

#### ToolResults

Directory: `Modules/NativeAgentCore/Sources/MacNerves/ToolResults/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/ToolResults/ -->
| File | Owns |
|---|---|
| `ChatToolOutcome.swift` | ChatToolOutcome refusal shaping, result projection and checked outcome classification |
| `ToolResult.swift` | `ToolResult`: parse replies once for core decisions; retain the JSON payload for the model, transcript and trace |
<!-- END GENERATED BLUEPRINT -->

#### ChromeControl

Directory: `Modules/NativeAgentCore/Sources/MacNerves/ChromeControl/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/ChromeControl/ -->
| File | Owns |
|---|---|
| `BrowserConnectionMirror.swift` | `BrowserConnectionMirror`; Synchronous home reads; nil is unobserved. |
| `ChromeActiveTab.swift` | Chrome active-tab evidence |
| `ChromeControlChannel.swift` | `ChromeControlChannel`, `ChromeConversationTab`; ordered socket effects; tab/document authority; local preview responses wait at most two seconds. |
| `ChromeControlConnectionState.swift` | Chrome relay connection state |
| `ChromeControlEffect.swift` | Chrome relay effect vocabulary and driver and effect admission rules |
| `ChromeControlHandshake.swift` | `ChromeControlHandshake`; Authenticated relay identity and bounded hello. |
| `ChromeControlRuntime+ConnectionEvidence.swift` | `ChromeControlRuntime`; Historical facts never prove connection. |
| `ChromeControlRuntime+ConversationTabs.swift` | `ChromeControlRuntime`, `ChromeTabTaken`; Per-conversation tab memory, release evidence and the user taking a tab. |
| `ChromeControlRuntime+Reload.swift` | Accept Chrome reload only on a tab-ready reconnect with matching shipped identity, browser PID and birth stamp |
| `ChromeControlRuntime.swift` | Chrome relay listener, handshake ownership, effect authority and teardown |
| `ChromeControlRuntimeError.swift` | Chrome relay startup, handshake and effect failures |
| `ChromeExtensionFiles.swift` | `ChromeExtensionFiles`; Registered/shipped identity and executable digest. |
| `ChromeExtensionFolder.swift` | `ChromeExtensionFolder`; Checked staged setup and registered-host refresh. |
| `ChromeNativeHostRegistration.swift` | `ChromeNativeHostRegistration`; Locked registration ownership. |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for ChromeControl diagnostics |
| `Turn+Chrome.swift` | `Turn` part Chrome control owns: the authority origin of its invocation |
<!-- END GENERATED BLUEPRINT -->

#### Dispatcher

Directory: `Modules/NativeAgentCore/Sources/MacNerves/Dispatcher/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/Dispatcher/ -->
| File | Owns |
|---|---|
| `ClockReply.swift` | Clock response, time zone and UTC offset projection |
| `ConnectorDispatcher.swift` | Read-only connector dispatch admission, argument identity, execution and audit |
| `DispatchClockMonotonic.swift` | Monotonic elapsed time for native dispatch |
| `DispatchContext.swift` | In-process connector dispatch authority, roots and read options |
| `DispatchError.swift` | Structured connector dispatch error |
| `DispatchResult.swift` | Connector dispatch result, verification and timing |
| `DispatcherError.swift` | Connector dispatch admission and ledger failures |
| `LocalToolImage.swift` | `LocalToolImage`: explicitly supplied image sinks and bounded thumbnails; pixels never enter durable receipts |
| `NativeActionDispatch.swift` | `NativeActionDispatch` enum; `dispatchNativeAction` uses `LocalConnectorActions.nativeReadOnly` |
| `PersonaSystemActions.swift` | Workspace reads; the persona read's result |
<!-- END GENERATED BLUEPRINT -->

#### Dispatcher/Actions

Directory: `Modules/NativeAgentCore/Sources/MacNerves/Files/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/Files/ -->
| File | Owns |
|---|---|
| `FileReadOptions.swift` | Connector file-read mode, limits and admitted image output |
| `FileReadSourceMaterial+ShellLaunch.swift` | Prepare source-material shell launches with the Git read fence |
| `FileReadSourceMaterial.swift` | Classify readable native source material and binary descriptors |
| `FileSystemActions+DirectoryInventory.swift` | File metadata and bounded directory inventory |
| `FileSystemActions+Excerpt.swift` | Numbered lines and whole-source line search of one file; a position seeks its continuation and follows its lineage without rescanning |
| `FileSystemActions+FolderSearch.swift` | One text search across a folder's matching files, held inside that folder and to grep's 50-record and 30,000-character ceilings, continuing at the first omitted record |
| `FileSystemActions+GitReads.swift` | Read-only Git commands, sandbox policy and checked receipts |
| `FileSystemActions+Grep.swift` | Descriptor-confined repository search and bounded match framing |
| `FileSystemActions+Listeners.swift` | `FileSystemActions.localListeners`: which process owns each listening local TCP port, read with lsof and no network request |
| `FileSystemActions+MachineFacts.swift` | `FileSystemActions.systemInfo`: OS memory/power and bounded processes; per-field gaps |
| `FileSystemActions+Mutation.swift` | Guarded write, transfer and Trash operations |
| `FileSystemActions+Reading.swift` | Descriptor-bound UTF-8 windows and exact bytes; only ENOENT proves absence; metadata-only watches |
| `FileSystemActions.swift` | Resolve connector paths, scope allowed roots, fence sensitive stores and shape shared results |
| `MacFileAccess.swift` | `FileBytes`, `MacFileText`: Checked regular-file IO and lossless bounded text windows |
| `ProcessCapture.swift` | `runProcess`: `ManagedProcess` lifetime/group settlement; strict UTF-8 or caller-owned bytes |
| `SecurityCenter+Attachments.swift` | Trust-fenced outgoing attachment admission and descriptor reads |
| `VerifiedImageRead.swift` | `VerifiedImageRead`: verified file/Chrome bytes; metadata never claims pixel delivery |
<!-- END GENERATED BLUEPRINT -->

#### MacControl

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacControl/`

`MacAXExecutionLane` serializes Mac-control AX IPC and
`SystemMacAXEffectObserverSource` observation on its run loop.
`MacBodyNerve`'s foreground `JointObserver` installs and removes its observer
on a separate run loop. Interactive admission through `macAdmit`
uses a private AX element on a separate worker with a six-second IPC limit.
`macAppReply` waits up to ten seconds, capped by the operation's deadline.
`macSettle` collects evidence from fresh reads and observer events.
`PersonOnlyWindows` identifies the body's own process and its registered
Face child. See [Senses](SENSES.md) for capture, redaction and deed receipts.

`AppleScriptExecution` checks Automation off main. With `ask:false` it
checks the running app without launching it or prompting. Its `callApp`
reads the installed app's scripting dictionary for `dictionary:true` without
a script before checking for a running process. If a call reaches that check
with `launch:false` and finds no running process, it returns `not_running`
with `effects: none`. For authored AppleScript, the executor
wraps the body in a tell for the declared bundle ID and confines each send
to the resolved PID. It disables scripting additions and rejects resource
imports, script objects, explicit app tells, self references, raw code terms
and early closure of the wrapper. It reports script error locations against
the body and checks Accessibility for a sheet or dialog before reporting a
timeout as blocked by one.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacControl/ -->
| File | Owns |
|---|---|
| `AppControlRunResult.swift` | Mac application effect and corroborating observations |
| `MacAppActGate.swift` | Saved Write switches govern all acts; retain target/authority failures without cold-index waits; `actingLine`: the exact identity an act takes |
| `MacAttentionActionPermission.swift` | Mac attention authority verdict for an action |
| `MacAttentionSessionStore.swift` | Mac driver and attention session authority, observation and takeover |
| `MacControl+AXObservation.swift` | Anchored AX search retains optional-attribute and action-name gaps |
| `MacControl+ActAnswer.swift` | `MacControl`: `MacActAnswer`, `resolveActAnswer`, `settleActAnswer` (the one readout an exact act names as where its answer arrives: held by native identity before emission, read again at that same element after, and the act's verdict from it) |
| `MacControl+ActionTimeout.swift` | Mac control action response budgets |
| `MacControl+Admission.swift` | Canonical desktop policy and input admission; passive observation carries no motor authority |
| `MacControl+AnchoredAXSnapshot.swift` | Anchored AX snapshots and renderer-ready observation |
| `MacControl+AppNavigation.swift` | Mac application and resolved URL navigation receipts |
| `MacControl+AppleScript.swift` | Authorized AppleScript execution and effect receipts |
| `MacControl+AttentionObservation.swift` | Bounded attention readout and observation continuity |
| `MacControl+ClosedLoopAction.swift` | Run a Mac action through same-window admission and effect verification |
| `MacControl+ClosedLoopAdmission.swift` | `MacControl`: `parseActRequest`, `anchorActFrame`, `matchActWindow`, `readActIdentity`, `resolveActTarget`, `refreshActEntry` (the act's admission gates, in order: its fields, its recorded frame and process, the same window by persistent identity, a fresh identity read, the live target and its current rendered entry; each refuses before anything is touched) |
| `MacControl+ClosedLoopEffect.swift` | `MacControl`: `actEffectBaseline`, `installActObserver`, `actuateAct`, `settleActEffect`, `cleanupActText`, `composeActReceipt`, `reportActWithoutFrame`, `reportActFreshFrame` (baseline, observer, one forward actuation, event-paced verdict, and a text restore through ordinary act dispatch and receipt settlement) |
| `MacControl+DirectInput.swift` | `MacControl`: `handleKeystroke`, `handleClick` |
| `MacControl+DocumentObservation.swift` | Document reading and screen text extraction within the existing observation; `MacScreenDocumentRead` carries one screen read from its first frame through the scroll to the report |
| `MacControl+Factory.swift` | Assemble the native Mac control adapters and stores |
| `MacControl+Files.swift` | Fenced Mac file reads, writes, listing, moves and trash |
| `MacControl+FusedView.swift` | Anchor and capture a fused view and publish its exact-window evidence; the picture binds to the inspected window with the app's own pop-ups in front of it |
| `MacControl+FusedViewRendering.swift` | Fuse image masks, retained text and encoded screen output |
| `MacControl+HandCarry.swift` | `MacHandCarry`: a drag pressed on a window's title text takes the bar at its nearest open point, keeping the asked travel; a drag pressed on a window's title area confirms the window follows the pointer while the button is down, releases where the window lands; a drag of anything else is let go once the app shows its drag in flight (a new window at the dragging level), read at frame pace for up to 36 frames, and moves onto the drop point once more if it had to wait as asked, and judges the act by the window's travel |
| `MacControl+HandEmission.swift` | Deliver hand events under driver and watched-window checks; say what went out when hands yield to the person; a click on the menu bar or a Dock item with no window in view goes without a watched window |
| `MacControl+HandGestures.swift` | Plan, admit, emit and adjudicate a requested hand gesture; a gesture in flight belongs to its press: the press is judged before it goes, moves while held and a plain release are not judged again, and a drop's release is judged with what the press raised (its menu, its drag image) set aside; a hit test that stops at the view holding the target, as in a panel another process draws, lands on the target; a double-click waits for the window or app it opens to come forward; an image point on the app's own pop-up over the window is what the image showed; a drag's release over the window it moved or resized is the drag's own; a click in the app's pop-up waits for the pop-up to close before the after-look; a triple-click is three clicks at one point, judged by the text it selects once the selection has the gesture's own shape (a word, a whole paragraph); a key's effect may be its window's title changing, as a page loads, and a key, with a focused window or only a focused element (a menu-bar panel), is answered by its first change: its window's effects, another app or window come forward, or, observed but not verified as the effect asked for (verification not required), the focus, the focused element's value or its selection moving; a scroll's wheel is judged at its point against the image like a click; a plain click on the menu bar or a Dock item is not judged against the window in front, and reads back what it brought (an app in front, a window back on screen, a menu or panel); letters typed while the app's menu is open go to the menu as type-ahead, with no text field asked for |
| `MacControl+MenusAndClipboard.swift` | `MacControl`, `handleMenu`, `handleMenuPress` (stages `menuPressCommand`, `menuPressValidated` over one `MenuPressState`), `handleClipboardRead` |
| `MacControl+NativeAction.swift` | `MacControl.performAct`, `NativeActLedger`: Native actions share text/hand owners, exact resolved targets, per-event focus checks and effect verification; one act's ledger is read by its verb stages (pointer, dismiss, scroll) |
| `MacControl+Notification.swift` | Notification posting through the app's injected banner exit with truthful unverified acceptance |
| `MacControl+OperationReceipts.swift` | Stored Mac operation settlement, replay, timeout and cancellation receipts |
| `MacControl+Perception.swift` | Checked shallow menus retain availability/coverage for native pages and windowless apps |
| `MacControl+SemanticLook.swift` | Admit a semantic look, rooted at a window named by its title when asked, and carry its anchored window through perception and rendering; a four-verb look names the app's other titled windows; its read ends by its operation's deadline; a windowless background app (the Dock, Control Center) is pointed to the whole-desktop picture |
| `MacControl+Settlement.swift` | Settlement retains output and unknown effects; refusal audit failures never invent acknowledgement |
| `MacControl+Shell.swift` | Mac shell operation execution and bounded output receipt |
| `MacControl+Spotlight.swift` | Bounded Spotlight file search and partial-result receipts |
| `MacControl+TextAcknowledgment.swift` | Wait for focus and editable text delivery evidence |
| `MacControl+TextEditing.swift` | `MacControl.typeText` and its stages `typeTextAppending`, `typeTextContinuing`, `typeTextWithAXOrBackgroundKeys`, `typeTextWithKeys`: One writer; event-judged focus and selection acknowledgement |
| `MacControl+Volume.swift` | Mac output volume changes and readback |
| `MacControl.swift` | Mac control dispatch, admission, operation ownership and settlement |
| `MacControlActionRoutes+PlatformPolicy.swift` | checked Trust policy provider |
| `MacControlActionRoutes.swift` | Canonical MacControlResult dispatch receipts and bridge action paths |
| `MacControlContracts.swift` | `MacControlResult`, `MacControlClient`, `MacMotorCount`: Dispatch receipts and policy categories |
| `MacControlInFlightExecution.swift` | One stored Mac execution's response signal, cancellation and actual exit |
| `MacControlInFlightRegistry.swift` | Keyed ownership of in-flight stored Mac executions |
| `MacControlOperationStore.swift` | `MacControlOperationStore`: Payload-free lifecycle, recovery admission and cancellation |
| `MacControlReceiptOutcome.swift` | Project operation and verification status into a Mac receipt outcome |
| `MacControlSensitivePathFence.swift` | `MacControlSensitivePathFence`: Protect data, OS/store mutation and parent paths without widening read fences |
| `MacInjectionApprovalDigest.swift` | Digest the redacted Mac operation shown for approval |
| `MacInjectionCapability.swift` | Expiring, body-bound single-use Mac injection authority |
| `MacInjectionCapabilityLedger.swift` | Consume an expiring Mac injection capability at most once |
| `MacInjectionSecretVault.swift` | Short-lived secret storage for approved Mac operations |
| `MacNativeActionFailure.swift` | Typed native Accessibility action failure and refusal |
| `MacOperationContext.swift` | Stack-local Mac operation context and scoped refinements |
| `MacSnapshotUnavailable.swift` | Return an unavailable screen snapshot's receipt without publishing |
| `MacWorkContinuation.swift` | One request's bounded native takeover continuation |
| `TrustedRemoteEffectNodes.swift` | Provisioned SSH nodes retain bounded settlement evidence without claiming remote cancellation |
| `Turn+Mac.swift` | Per-turn Mac continuation, authority and operation context projection |
<!-- END GENERATED BLUEPRINT -->

#### MacIntegration

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacIntegration/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacIntegration/ -->
| File | Owns |
|---|---|
| `ConnectorActionContext.swift` | Resolved connector dispatch roots and sensitive data scope |
| `LocalConnectorActions.swift` | File/system handlers; `nativeReadOnly` selects six native/slash tools |
| `MacAssistantStatus.swift` | MacAssistantStatusClient readiness composition, access and watch readouts from the Mac watch catalog |
| `MacContactsExecutor.swift` | `CNContactStore`: checked Contacts reads and labeled mutations |
| `MacIntegrationPermissionStore.swift` | Checked, flocked consent; complete supported axes; explicit OFF fences Full Mac |
| `MacIntegrationPermissions.swift` | Integration identity, consent values and mutation provenance; persisted integration IDs are stable |
| `MacLocationReader.swift` | Held fixes and bounded waits for CoreLocation replies |
| `MailReadLocator.swift` | `MailReadLocator` |
| `SystemPermissionPreflight.swift` | Observed OS grants, request admission and one capability vocabulary for permission cards |
<!-- END GENERATED BLUEPRINT -->

#### Research

Directory: `Modules/NativeAgentCore/Sources/MacNerves/Research/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/Research/ -->
| File | Owns |
|---|---|
| `BoundedResearchDownload.swift` | `BoundedResearchDownload`: bound bytes before appending |
| `ResearchClient+Autodetect.swift` | Checked setup discovery; candidate gaps stay local |
| `ResearchClient+ReceiptRetention.swift` | Checked receipt retention preserves completed fetches |
| `ResearchClient+SearchFetch.swift` | Checked web search, HTTP fetch and document extraction |
| `ResearchClient.swift` | Research transports, configuration root and retained-read state |
| `ResearchClientError.swift` | Research configuration, transport and response failures |
| `ResearchFetchRecord+Paragraphs.swift` | Select and page paragraphs from a retained web read |
| `ResearchFetchRecord.swift` | Retained web read, extraction and coverage receipt |
| `ResearchHTMLExtraction.swift` | `ResearchHTMLExtraction`: cancellable HTML extraction |
| `ResearchHTTPResponse.swift` | Bounded research HTTP response and final URL evidence |
| `ResearchSearchResponse.swift` | Checked search envelope, result gaps and engine failures |
| `ResearchSearchResult.swift` | Checked search result and JSON projection |
| `ResearchTextDecoding.swift` | `ResearchTextDecoding`: strict response encoding |
| `SearXNGAutodetectResult.swift` | SearXNG discovery outcome, gaps and presentation |
| `SearXNGCandidate.swift` | Checked SearXNG setup candidate |
| `SearXNGStartError.swift` | Local SearXNG setup failure |
| `SystemDockerPSExecutor.swift` | Local Docker inventory, startup and SearXNG service setup |
| `URLSessionResearchHTTPClient.swift` | Bounded research HTTP downloads and cancellation |
| `WebSearchRoutes.swift` | `WebSearchRoutes`: checked SearXNG results and setup failures |
<!-- END GENERATED BLUEPRINT -->

#### MacPerception

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacPerception/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacPerception/ -->
| File | Owns |
|---|---|
| `BodyFieldMicrophone.swift` | CoreAudio observations of default microphone use and processes running audio output |
| `CoreGraphicsMacScreenImageRenderer.swift` | `CoreGraphicsMacScreenImageRenderer` struct; `renderPNG` masks secret frames before encoding; `encodePNG` |
| `MacAppAnatomy+AppIntents.swift` | Read checked App Intents metadata and localization |
| `MacAppAnatomy+Scripting.swift` | Read and render a bounded app scripting dictionary |
| `MacAppAnatomy.swift` | Select an installed app and inspect its checked bundle metadata without launching |
| `MacAppIndex.swift` | Resident Spotlight snapshots retain row/directory gaps; initial reads await gather, failure or shutdown |
| `MacAppMaps.swift` | `MacAppMapStore`: Verified control maps; scoped press evidence; checked reads/flushes |
| `MacAppSourceEvents.swift` | Descendant AX notifications and coalesced reads retain coverage gaps; bounded content-stall signals |
| `MacAppWindowText.swift` | `MacAppWindowText`: On-device window OCR; retain only redacted text/positions |
| `MacAttentionEvents.swift` | Passive input/scene events retain provenance; coalescing never delays synchronous takeover |
| `MacAttentionSnapshot.swift` | Bounded Mac attention session readout |
| `MacBackgroundSight.swift` | `MacBackgroundSight.resolve`: Exact identities precede partial names; preserve ambiguity and source failures; `names`: what an exact app name is; `choice`: ambiguous candidates by name and bundle id |
| `MacBodyNerve.swift` | Shared Mac workspace edges, foreground focus and intervention attribution |
| `MacDockItems.swift` | `MacDockItems`: the Dock's items as the screen holds them now, each its title and frame, read from the Dock's own list; a picture keeps them so a point on an icon follows that icon when the Dock shifts |
| `MacDocumentRead.swift` | `MacDocumentRead`: Bounded extraction, accumulation and observed scroll restoration |
| `MacDocumentReadTakeover.swift` | `MacDocumentReadTakeover.mark`: Physical takeover blocks later read-scroll emissions |
| `MacImageCapture+Provenance.swift` | Build image provenance and check captured target identity, after the act's own earlier steps too; where the look recognized a control at an image point, the app's own hit test there must find that control in the same frame, or the point is refused naming what is there now and, when one readable control like it is elsewhere in the window and a hit test at its center finds it, where it is now; a point where no control was recognized stays a coordinate; a drop's release asks only that the captured window is still there, with the windows its press raised set aside; a release over the window the drag moved or resized is not judged against the picture; a point on the system's chrome stands where the picture showed no window, and where the picture showed a window is refused when input there now reaches a process other than that window's owner |
| `MacImageCapture.swift` | Immutable captured image provenance and point targets, and the Dock's items as a whole-screen picture showed them; a picture of a window may hold the app's own pop-ups in front of it, and its targets belong to the window behind them |
| `MacImageFrames.swift` | Hold image geometry by image and session identity; a batch's held images resolve first |
| `MacLookCompileCaps.swift` | AX walk and perception compile bounds |
| `MacLookFrame.swift` | Retained percept, screen context and identity evidence |
| `MacLookFrameEntry.swift` | Retained AX control identity and redacted pre-action evidence |
| `MacLookFrameStore.swift` | Publish, resolve and expire Mac look frames by source |
| `MacLookPercept.swift` | Immutable semantic percept, handle and readout vocabulary |
| `MacLookReadoutRecord.swift` | Retained screen readout identity and redacted text |
| `MacLookScope.swift` | Mac look scope and parser |
| `MacObservationMode.swift` | Interactive and passive Mac observation modes |
| `MacPerceptionCompiler+Frames.swift` | Compile redacted snapshot text by AX path |
| `MacPerceptionCompiler.swift` | `MacPerceptionCompiler`: One AX snapshot supplies graded, redacted perception and stable target handles; its compile runs in stages over one `PerceptCompilation` |
| `MacPersonInput.swift` | `MacPersonInput`, `observeReturn`, `pressed(since:)`, `NativeAgentMacEventIdentity`, `ScriptedInputSources` |
| `MacPointMark.swift` | `MacPointMark`: where the agent points, resolved by reads alone from a look's handle or image point; what is no longer certain refuses |
| `MacPointerObservation.swift` | `MacPointerPosition`, `MacRegionAim`: Actual cursor and clear-region aim; unknown never invents origin |
| `MacPointerSight.swift` | `MacPointerSight`: what is under the user's pointer for "What is this?"; NativeAgent's windows, excluded apps and secure input refuse; a secure field's value is never read |
| `MacScreenCaptureDisplaySelection.swift` | Select a display against logical capture bounds |
| `MacScreenCaptureSource.swift` | Mac screen capture scope, image and failure contracts |
| `MacScreenCaptureWindowSelection.swift` | Exact captured window identity selection |
| `MacScreenImageRenderer.swift` | Screen image renderer port and image-pixel marker placement |
| `MacScreenPageCompiler+PageCompilation.swift` | One compile's indexes and output across its stages: captions, editors, control folding, composite rows, sections and the reading-order render; the focused text shows what is selected in it |
| `MacScreenPageCompiler.swift` | Structural AX reading order, scoped alias folding, whole sentences, secret redaction and exact related actions |
| `MacScreenReadiness.swift` | Session readiness; event-judged automatic screen wake and caller-requested explicit settling |
| `MacScreenRender.swift` | `MacScreenText`, `MacScreenRender`: Shared semantic/pixel formatting retains compiler redaction |
| `MacScreenViewBuilder.swift` | View and mark construction from captured geometry and accessibility |
| `MacScreenViewGeometry.swift` | Translate between logical screen and captured pixel coordinates; a point beyond the image projects onto the screen for a drag's end |
| `MacScreenViewMark.swift` | Captured AX mark identity, geometry and redacted output |
| `MacScreenViewResultRedaction.swift` | Persisted result previews omit image payloads |
| `MacScreenViewSnapshot.swift` | View ID, time, scope, app/window, logical bounds and marks. FusedView reply owns text and pixel geometry. |
| `MacScreenViewStore.swift` | Publish and resolve the latest fused Mac screen view |
| `MacScreenViewTextRedaction+Masks.swift` | Inspect native AX fields and establish checked secret-mask coverage |
| `MacScreenViewTextRedaction+SecretShapes.swift` | Recognize opaque tokens, verification codes, cards and secret phrases |
| `MacScreenViewTextRedaction.swift` | Shared AX field, legend and caption redaction decisions |
| `MacScreenWatch+Capture.swift` | `MacScreenWatch`: Exact capture with complete secret masks; inspect the newest pending frame even when static |
| `MacScreenWatch+FrameQueries.swift` | `MacScreenWatch.read`: Exact-frame pixel/text queries require current watch and secret verdicts |
| `MacScreenWatch+Hands.swift` | `MacScreenWatch.hand`: Watch-owned input, per-event authority, exact-window and secret drag checks |
| `MacScreenWatch.swift` | Window watch capture, checked frame delivery and held-turn settlement |
| `MacVisualWindowRecord.swift` | Native window stacking, bounds and obstruction evidence |
| `NativeScreenCapture.swift` | Screen vision owner; NativeScreenCapture encoding and capture error mapping |
| `PersonPresence.swift` | One Mac/phone presence; phone departure arms physical return, missing evidence stays unknown |
| `SystemMacScreenCaptureSource.swift` | Bounded ScreenCaptureKit capture and callback settlement; a window's picture includes the app's own pop-ups over it (lists, menus), as a person sees it |
| `SystemMacVisualObstructionProbe.swift` | Window stacking, obstruction and hit evidence; a point on the menu bar or on a Dock item is on the system's own chrome, which the Dock, the window server and the window manager (Mission Control) draw |
<!-- END GENERATED BLUEPRINT -->

#### MacControl/Drivers

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacControl/Drivers/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacControl/Drivers/ -->
| File | Owns |
|---|---|
| `JointObserver.swift` | Foreground Accessibility subscription, refresh and run-loop shutdown |
| `MacAXActSource.swift` | AX targets retain stage, cause and remedy; window identity and URL evidence stay exact; a window's title, minimizing, full screen, move or size changing is an effect a key or a click on the window's own title-bar buttons can show |
| `MacAXAttributeRead.swift` | Checked AX reads isolate node gaps, retain sibling evidence and share ordering; a title is drawn text even when the tooltip repeats it |
| `MacAXEffectObservation.swift` | `MacAXEffectObserverSource`: Payload-free signals; bounded waits and lane-owned cleanup |
| `MacAXElementSource.swift` | Read-only AX contracts preserve gaps and observation-bound focus |
| `MacAXExecutionLane.swift` | Dedicated Accessibility execution thread, run loop and result crossing |
| `MacAXQuery.swift` | Passive, bounded part AX query over the shared strict walk and redacted legend |
| `MacAXRead.swift` | One AX read epoch with root, focus and observed window identity |
| `MacAXTargets.swift` | Own AX process wait targets and renderer readiness |
| `MacAXValues.swift` | AX identity, geometry, bounded read evidence and shared window inventory |
| `MacAccessibilityActuator.swift` | Requested AX mutation only; unsupported outcomes stop without substitution |
| `MacAccessibilityReader.swift` | MacAccessibilityReader strict bounded AX tree walk, traversal limits and cut evidence |
| `MacChromiumAccessibility.swift` | Renderer identity and activation; descendant events wake async content judging; synchronous reads never sleep |
| `MacDriverBinding.swift` | Mac driver binding, revocation, held input settlement, the processes its input was delivered to, and yielding to the person's input or waiting word |
| `MacInputEvents.swift` | Per-event driver, target Write and person checks; a pointer move or press travels its reach first, passing over other windows without an event and posting moves only inside the window it lands in; reading and held-input release remain available; a stopped gesture lets its held button go where it was pressed, so a stopped drag drops nothing; an arrow or function key carries the Fn and keypad flags a keyboard sends, so system shortcuts such as Mission Control answer |
| `MacInputRouting.swift` | Epoch-bound face input identity; posts once through the windows that stepped aside |
| `MacKeyFront.swift` | `MacKeyFront`: the app the keys go to, the workspace's front app or a system panel raised above the windows that holds the keyboard (Spotlight, an open menu-bar panel) |
| `MacKeyboard.swift` | `MacKeyModifiers`, `MacKeyChord`, `MacKeySyntax`, `MacKeyEvent`, `MacSecureEventInput`: Layout and secure-input rules |
| `MacPointer.swift` | `MacMouseEvent`, `MacScrollEvent`, `AgentPointerHold`: where the hand last was; input-owned pointer holds restore the user's cursor; a hover keeps the cursor at its point through its dwell |
| `MacWaitSignals.swift` | `MacWaitSignals`: Cancellable AX/app signal waits with owned observer lifetimes |
| `SystemMacAXActSource+WindowActivation.swift` | `SystemMacAXActSource`: Window raise and activation observation off the AX lane |
| `SystemMacAXActSource.swift` | Scoped AX mutation handles, checked target resolution and native effect gates |
| `SystemMacAXElementSource+Attributes.swift` | Checked AX attributes, topology, masking and disclosure protection; an element that has no enabled attribute at all is enabled |
| `SystemMacAXElementSource.swift` | AX element identities, application and window selection, and child traversal |
<!-- END GENERATED BLUEPRINT -->

#### MacControl/Effects

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacControl/Effects/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacControl/Effects/ -->
| File | Owns |
|---|---|
| `AppleScriptExecution.swift` | Native OSA: per-event target/Write checks, bounded replies, held calls and their settle, volume recipe |
| `MacActClosedLoop+EffectDifferences.swift` | `MacActClosedLoop`, `diff`: Redacted diff and target-owned press evidence |
| `MacActClosedLoop+EffectVerification.swift` | Compare intended effects and adjudicate checked action evidence; typed text that differs only in letter case arrived, recased by the app; a change only observed (a key's focus, value or selection) is acted with verification not required, never verified |
| `MacActClosedLoop+SecureInput.swift` | Secure field and active secure-input refusals |
| `MacActClosedLoop.swift` | Closed-loop Mac read identity, focus gates, wait evidence and modal targeting |
| `MacActReceiptRendering.swift` | `MacActReceiptRendering` enum; `actedReadout`, `actedElementJSON` |
| `MacActScrollDirection.swift` | Closed-loop Mac scroll direction vocabulary |
| `MacActSerial.swift` | `MacActSerial`: FIFO acts/watch hands; release held input on transfer and pass raced slots |
| `MacActVerb.swift` | Closed-loop Mac action verb vocabulary |
| `MacAppWord.swift` | Event-paced effect settlement, off-lane app admission and payload-free mac.settled receipts |
| `MacApplications.swift` | Checked Mac application launch, activation, quit and installed app lookup |
| `MacChromeAnswer.swift` | `MacChromeAnswer`: what a click on the menu bar or the Dock brought, read from the screen's windows and the app in front: an app come forward, a window back on screen, a menu or panel opened or closed, Mission Control closed |
| `MacClipboard.swift` | Permission-bound pasteboard reads and writes, bounded redacted text and metadata-only copy observations |
| `MacCrossAppDrag.swift` | Match drag destinations and project release and obstruction evidence |
| `MacFocusAnswer.swift` | `MacFocusAnswer`: what a key moved inside the app it went to, read from the app's focused element: the focus moved or left, its selection or insertion point moved, its value changed; a change is two successful reads that differ, a failed read never counts, and a value is read only after the same element's role and subrole read as not secure |
| `MacHandRepertoire.swift` | `MacHandRepertoire`: Bounded gestures, the pointer's minimum-jerk reach and drags, balanced holds and residual releases; a chord presses its modifier keys around its key, as a person does |
| `MacMenuBar.swift` | Scoped AX gaps; a reading's `incomplete` marks capped or failed reads apart from its depth scope; exact-branch press discovery retains siblings; normalized paths and choices share identity |
| `MacNotificationDelivery.swift` | `NotificationPostReceipt`, `NotificationPosting`: Acceptance evidence never proves observed delivery |
| `MacOwnWindows.swift` | `MacOwnWindows`: the windows the agent's own acts brought into being, held by window number for the app's life through tab merges and title changes: a window is the agent's only when it appears in a process the act's input was delivered to, and of unknown origin when that process was launched during the act and may have restored it, unless it is the one new window of a `mac.go` whose requested document arrived; an act that closes a shown window, titled or not, of a process it acted in says whose it was (the agent's, or not known); an unreadable or partial window inventory, or an acted process whose window list cannot be read, changes nothing; a window whose frame the acted app no longer lists is waited on through the acted apps' window-change notifications, all installed before the wait, since the act hears of a close while the window still animates out |
| `MacSavePanelPlacement.swift` | Event-ordered Go-to-folder sheet, focused-field delivery and native directory URL proof |
| `MacTextRestore.swift` | Retained text and target handle for closed-loop restoration |
| `MacTransientMenus.swift` | Bounded near-focus menu reads retain scoped AX gaps and structure without widening window capture |
| `OpenTarget.swift` | Open a resolved URL and retain its workspace receipt |
| `ProcessExecution.swift` | `ProcessExecution`, `ProcessRunResult`, `ProcessRunCancellation`, `ProcessRunIOFailure`: Process lifecycle |
<!-- END GENERATED BLUEPRINT -->

#### MacFourVerbs

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacFourVerbs/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacFourVerbs/ -->
| File | Owns |
|---|---|
| `MacFourVerbs+Act.swift` | `MacFourVerbs`, `act`, `actHoldingSerial`, `addAttention`: Deadline-bound named acts, repetition and effect receipts held under `holdingActSerial`; a batch holds every look and image its steps name before step one, a bare handle step the latest look, a resumed one the latest look of the window the flow recorded; a refusal after a changed world says when input already went out; the act held under the act serial is its own stage; a named act may read and act in one of the app's windows by its title |
| `MacFourVerbs+AppMap.swift` | `MacFourVerbs`: Verified chrome maps and control-scoped pointer evidence; fresh identity remains required |
| `MacFourVerbs+Batches.swift` | `MacFourVerbs`: Live ordered selections, complete step digests and stop settlement; a step may wait, briefly and within the act's time, until text is on the movement's one window and a wait step only waits; a wait not met, a window changed or a step left unconfirmed, kept ones included, stops the flow before the next step, and a step seen after its input is done and its own record settled, a failed settlement carried in the step's and the batch's result; a finished batch reports execution and effect apart, a stopped one counts what went out across its steps |
| `MacFourVerbs+CrossAppDrag.swift` | Settle a drag against two checked window anchors: another app's window, or another named window of the same app; a drop on a window lands on its open ground, never on an item in it nor where another window covers it |
| `MacFourVerbs+DocumentArrival.swift` | `MacFourVerbs`: whether a go's file or web address arrived in the app that received it: a file when the app's focused or main window's AXDocument is the same file, a web address when the connected browser's active tab, read since the request, or else the window's AXDocument or AXURL equals it after scheme and host case and a trailing literal slash of the encoded path; a redirect or another address stays unresolved, never matched, and so does a file whose identity cannot be read; it is awaited while the app is still launching, its window is new during this go or the connected browser's tab has not answered, and unreadable only for an established window that exposes no address |
| `MacFourVerbs+Foreground.swift` | `MacFourVerbs`, `FrontExpectation`, `actBroughtForward`: an act whose app is not open opens it behind through go's application opening and acts on the verified landing, and an act in a named window reads that window first, `settlementDispatch`, `missBeforeRaise` |
| `MacFourVerbs+LookCoverage.swift` | `MacFourVerbs.LookCoverage`: one coverage verdict per look; its words, `partial` and `coverage` read the same gaps, where cut content, unreadable action names, attribute gaps that withhold a control's verbs, editor values, pixel text and a capped or failed menu read are missing and the remaining attribute gaps are metadata only |
| `MacFourVerbs+MenuCommands.swift` | `MacFourVerbs`: Menu/popup actions retain ambiguity, effect verification and read failures; with no window, a menu path goes to the app that owns the menu bar |
| `MacFourVerbs+Navigation.swift` | `MacFourVerbs`: Launch Services recipient landing, an app or `.app` path bound to the process it opened; `openApplication`: go's application opening alone, for an act, verified landing or none; event-judged sight when arrival is unconfirmed; a file or web address lands only when its document arrives in the app that received it, its looks bound to that process, said apart from activation and the app's arrival, and an established window that exposes no address ends the wait at the first read |
| `MacFourVerbs+Observation.swift` | `MacFourVerbs`, `screen` (of a window named by its title when asked), `otherWindowsLine`, `ownWindowsLine` (the app's windows the agent opened and those whose origin is not known), `observedReply` (a drag of an identified element says how its frame moved), `visible`, `appBehindMe` |
| `MacFourVerbs+OwnWindows.swift` | `MacFourVerbs`, `holdingActSerial`: an outermost act, named or by handle, runs under a bound driver and the act serial, and its reply names a window it closed and whose it was |
| `MacFourVerbs+PerceptionSupport.swift` | `MacFourVerbs`: shared rendering/targeting `partition` and `supplementalDuplicateIndex` |
| `MacFourVerbs+PhysicalActions.swift` | `MacFourVerbs`: Shared name/image gestures retain focus and capture identity; an image point takes a scroll; a triple_click is three clicks at one point; an image point on the menu bar, a Dock item or a Mission Control thumbnail is admitted beside the window in front, even one Mission Control covers; a point the image's own window still shows (a floating panel over the document) lands there, a window named or not; a point on a Dock icon follows that icon where it is now; keys go on while the same window holds the focus and its document, wherever it moves or grows; a click on the menu bar or a Dock item goes when the app in front shows no window |
| `MacFourVerbs+ScreenFusion.swift` | Call-local AX/pixel fusion binds window identity, targets and read gaps; empty looks grant no act window; `sight` runs in stages over one call's `SightState`; its reading names the app's other titled windows and which of them the agent opened |
| `MacFourVerbs+ScreenPresentation.swift` | `MacFourVerbs`: supplemental AX native-page merge, `zoom`, `parseVerb`, `isRightClick` |
| `MacFourVerbs+ScreenWatch.swift` | Open a watch from the exact window admitted by sight |
| `MacFourVerbs+SemanticAct.swift` | `actOnce`: admit, sight (`MacFourVerbs+SemanticResolution.swift`), hit (`MacFourVerbs+SemanticHit.swift`); in a window named by its title it acts by name only |
| `MacFourVerbs+SemanticExecution.swift` | Shared semantic/physical execution; uncertain delivered text remains unverified with a pixel-look remedy; a marked control that drifted or could not be read is looked at fresh once before the act is refused, and a refusal says why |
| `MacFourVerbs+SemanticHit.swift` | `MacFourVerbs`: `actOnHit`, `hitRefusal`, `hitRoute`, `dispatchHit`, `hitFailed`, `hitLanded` (one resolved candidate: admission, pointer/wheel/supplemental/popup routes, the closed-loop dispatch with one same-window second look, and the receipt naming what was actually acted on); a named click on a thing with no press goes by hand, the after-look reads the act's named window, and a named open in the front window is a double-click by hand; an accessibility action sent but answered with an error is judged by what the screen then shows; a type into a web page's field goes by real keystrokes |
| `MacFourVerbs+SemanticResolution.swift` | `MacFourVerbs`: `typeWithoutTarget`, `sightAndResolve`, `noMatchReply`, `ambiguousReply` (a named act's sight: targetless typing at focus, the fresh read held to its window or to the window named by its title, name resolution with motion samples, live-checked memory and bare fields; no match and ambiguity answer without acting) |
| `MacFourVerbs+TargetResolution.swift` | `MacFourVerbs`: Exact names, ordinals and visible main-content scroll targets; nested matches of one name are one thing, the innermost; a press that still matches several controls asks among the controls alone |
| `MacFourVerbs+Wait.swift` | `MacFourVerbs.wait`: Required AX/app signals, bounded text rechecks and settling within one deadline, ended at once by cancellation, Stop, a hand-back or the person's own input, one deadline taken when the wait begins bounds every read, the signal pacing and acceptance: no read starts past it, a match or a settle counts only from a read begun and returned before it, and a change signalled before it is read before it; text matches only what the window itself shows, never words the reader writes; a mac.act step's until and a plain after hold the movement's one window, and awaited text containing the call's typed text is called the typed text |
| `MacFourVerbs+WorkspaceControl.swift` | `MacFourVerbs`: One verb vocabulary and exact frame/handle admission with canonical effects; a plain text after is judged inside the act on the window it was admitted for (a handle's own look's window), unread if that window is gone or no longer selected, and a met one shows the view that matched; a sight verdict settles its operation record before any expectation judges the reply |
| `MacFourVerbs.swift` | MacFourVerbs host, observation binding and four-verb contracts |
| `MacFourVerbsContracts.swift` | `MacFourVerbsSupplementalTarget`, `MacFourVerbsSupplement`, `MacFourVerbsSupplementalPerceptionSource`; four verbs dispatch through `MacControlClient`; permissionRemedy is the shared macOS grant remedy builder consumed by SystemPermissionPreflight and lower-level MacControl producers |
<!-- END GENERATED BLUEPRINT -->

#### MacPerception/Vision

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacPerception/Vision/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacPerception/Vision/ -->
| File | Owns |
|---|---|
| `MacVisionTextGeometry.swift` | `VisionRect`, `VisionSize`, `VisionTextBox`; shared image-pixel OCR geometry |
| `MacVisionTextRedaction.swift` | `VisionTextRedaction`, `VisionRedactedText`: Shared OCR caption/proximity and overlap redaction |
| `VisionColorRegionLayer.swift` | `VisionColorRegionResult`, `VisionPixelGrid`, `VisionColorRegionLayer` |
| `VisionFourVerbAdapter.swift` | `VisionPercept.fourVerbSupplement` and its stages `fourVerbRowRendering`, `fourVerbRowTarget`, `fourVerbSurface`, `fourVerbValues` over one `VisionSupplementState`: Additive physical evidence retains provenance and abstention |
| `VisionHandles.swift` | Quantized OCR text-region identity for vision handles |
| `VisionImageGeometry.swift` | Owned bitmaps and geometry-preserving crops; failed requested crops remain unavailable |
| `VisionPercept.swift` | `VisionAffordanceRow`, `VisionReadoutRow`, `VisionRecognizedText`, `VisionPercept` |
| `VisionPerceptionCompiler.swift` | `VisionPerceptionError`, `VisionRowDraft`, `VisionPerceptionCompiler` |
| `VisionPerceptionTypes.swift` | `VisionConfidence`, `VisionStateGuess`, `VisionEvidenceSource`, `VisionCandidate` |
| `VisionRoleGuess.swift` | Infer visual control roles and state from OCR and geometry |
| `VisionSaliencyLayer.swift` | `VisionSaliencyLayer`, `VisionKitSalienceProvider` |
| `VisionTextBandLayer.swift` | `VisionTextBand`, `VisionTextBandLayer` |
| `VisionTextLayer.swift` | `VisionTextLayerResult`, `VisionTextLayer`, `VisionKitTextRecognizer` |
| `VisionVisualObjects.swift` | `VisionLiveRegionIdentity`, `VisionLiveOccludedRegion`, `VisionPercept`: Physical evidence and spatial relations |
<!-- END GENERATED BLUEPRINT -->

### ProviderRouting

Directories: `Modules/NativeAgentCore/Sources/ProviderRouting/ModelTransports/`
and `Modules/NativeAgentCore/Sources/ProviderRouting/ToolWire/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/ModelTransports/ Modules/NativeAgentCore/Sources/ProviderRouting/ToolWire/ -->
| File | Owns |
|---|---|
| `AmazonBedrockTransport.swift` | `AmazonBedrockTransport`: bearer-key Chat Completions and native streamed tools for Amazon Ergo |
| `AnthropicMessagesWire+Decoding.swift` | Anthropic native and marker message stream consumption |
| `AnthropicMessagesWire.swift` | Anthropic Messages request and native or marker payload |
| `AnthropicOAuthTransport+RequestBody.swift` | `AnthropicOAuthTransport`, `ephemeralCacheControl`, `currentTurnUserIndex`; the previous-history marker on the last sealed exchange |
| `AnthropicOAuthTransport.swift` | Anthropic CLI headers, marker streams and credential storage |
| `AnthropicThinkingBlock.swift` | Signed and redacted Anthropic thinking blocks for replay |
| `AnthropicThinkingRecord.swift` | Anthropic thinking blocks bound to their originating request digest |
| `AnthropicTransport+NativeTools.swift` | Anthropic native tool schemas, request encoding and replay-bound stream preparation |
| `AnthropicTransport+StreamEvents.swift` | Anthropic content-block admission and native message event decoding |
| `AnthropicTransport.swift` | `AnthropicTransport`: shared Messages transport |
| `AsyncSerialQueue.swift` | FIFO completion of shared single-use OAuth token refreshes; a stopped caller returns while its refresh settles |
| `ChatCompletionsMessageEncoding.swift` | Encode Chat Completions message roles, blocks and tool calls |
| `ChatCompletionsStreamDecoder.swift` | `ChatCompletionsStreamDecoder`: checked stream terminals and fragments |
| `ChatCompletionsWire.swift` | Chat Completions request and stream decoder binding |
| `ChatGPTTransport+CredentialRenewal.swift` | ChatGPT credential discovery, CLI-owned sessions and account-bound renewal |
| `ChatGPTTransport+CredentialStorage.swift` | ChatGPTTransport pinned auth source, sign-in consent, checked auth storage, child mirroring and account evidence |
| `ChatGPTTransport+ResponsesBody.swift` | ChatGPTTransport Responses wire body, structured input roles and native tool encoding |
| `ChatGPTTransport+ResponsesDecoding.swift` | `ChatGPTTransport`: `consumeResponsesStream`, `incompleteReasonText`, `incompleteNote` |
| `ChatGPTTransport.swift` | ChatGPT OAuth request/stream/error execution with conversation or stable workshop-surface cache routing; `cachesOnlyWholeEarlierInputs`, the routes whose cache reuses only an earlier request's whole input |
| `ChatReasoningReplay.swift` | Call-bound reasoning replay, request sizing and required assistant reasoning fields |
| `CodexExecutable.swift` | `CodexExecutable`: shared executable selection |
| `ConversationPrefixTelemetrySink.swift` | Call-owned prefix measurement and tool weight publication |
| `ConversationPrefixTelemetrySnapshot.swift` | Bounded conversation-prefix receipt with digests and redacted previews |
| `DeepSeekTransport.swift` | DeepSeek API-key Chat Completions, model-bound thinking and vision, required assistant reasoning fields and HTTP diagnostics |
| `GoogleTransport.swift` | `GoogleTransport`: Gemini API-key Chat Completions with tool-call signatures carried across tool loops |
| `HTTPProviderProfile.swift` | Provider HTTP profile and connection failure mapping |
| `HTTPStreamTransport.swift` | Shared provider HTTP request, bounded diagnostics and stream settlement |
| `LLMCacheMarker.swift` | Provider prompt cache marker facts |
| `LLMCall+PrefixTelemetry.swift` | Call slots for prefix telemetry and Anthropic cache reuse |
| `LLMCall+SentCredential.swift` | Call-owned slot for credential evidence |
| `LLMCallTelemetry.swift` | One trace per upstream attempt, with provider usage for spend, run accounting and eligible session receipts |
| `LLMClient+CodexAdapter.swift` | `CodexProcess`: one process lifecycle; strict UTF-8 pipes |
| `LLMError.swift` | Provider routing, credential and stream failures |
| `LLMMessageStreamEvent+Collection.swift` | Whole-reply collection and stream settlement |
| `LLMMessagesStreamKind.swift` | Call-scoped message delivery kind |
| `LLMTransport.swift` | Checked provider transport request and message-stream contract |
| `LLMUsage.swift` | Provider usage parsing and streaming accumulation |
| `MoonshotTransport.swift` | `MoonshotTransport`: structured Chat Completions, vision/SSE and Kimi reasoning state across tool loops |
| `OpenAIExecutionControls.swift` | `OpenAIExecutionControls`: route-owned controls |
| `OpenAITransport.swift` | `OpenAITransport`: checked API transport and message encoding |
| `OpenRouterTransport.swift` | `OpenRouterTransport`: gateway-owned model transport |
| `ProviderErrorBodyDrain.swift` | Error diagnostics settled by body EOF, read error, byte cap or cancellation |
| `ProviderFailure.swift` | Typed provider diagnostics, failure classification and work evidence |
| `ProviderHTTP.swift` | Shared provider sessions, request headers, transport errors and retry timing |
| `ProviderLLMClient+Assembly.swift` | Resident provider assembly and explicit alternate-root refusal |
| `ProviderLLMClient.swift` | Checked provider request admission, dispatch and lifecycle receipts |
| `ProviderOutputDiagnostics.swift` | Redacted provider-output diagnostics and checked retention |
| `ProviderReplyWork.swift` | ProviderReplyWork and its LLMCall slot own transport cancellation and draining |
| `ProviderStreamGuard.swift` | Provider attempt lifetime, output accounting and reconnect settlement |
| `ProviderStreamGuardConfig.swift` | Validates provider timeout settings from the environment for dream preview and delegation |
| `ProviderStreamInput.swift` | Provider message request input and call context |
| `ProviderWire+JSON.swift` | Checked provider JSON and shared tool-result encoding |
| `ProviderWire.swift` | Provider HTTP byte transfer, request receipts and response lifetime |
| `ProviderWireCodec.swift` | Streaming wire codec, provider events and reply stream |
| `RequestPrefixReceipt.swift` | `RequestPrefixReceipt`: hash exact bytes without retaining prompt text: each input item, a running ladder over every 16 KB of the body, the order of its members and its settings, and on Responses routes alone the authored stable segment apart from the whole transmitted instructions, so two calls show the byte where they part |
| `ResponsesWire.swift` | Responses request and stream decoder binding |
| `SentConversation.swift` | `SentConversation`: the request a whole-request cache holds, sent back as the start of the next one |
| `SentCredential.swift` | Fingerprint evidence for the credential actually sent on a call |
| `ToolCallReplayLedger.swift` | Bounded provider replay ledger keyed by tool call ID |
| `XAIOAuthTransport.swift` | xAI request profile, Keychain renewal and account checks |
| `ParsedToolCall.swift` | Parsed text-wire call and invoke text |
| `ToolCallParser.swift` | Provider text-wire framing, invocation parsing and protocol validation |
| `ToolCallProtocolViolation.swift` | Text-wire protocol violation and refusal wording |
<!-- END GENERATED BLUEPRINT -->

#### AgentLinkTransport

Directory: `Modules/NativeAgentCore/Sources/ProviderRouting/AgentLinkTransport/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/AgentLinkTransport/ -->
| File | Owns |
|---|---|
| `AgentA2APushReceiver.swift` | `AgentA2APushReceiver`, `receive`, `consume`; Push hints wake canonical task reads. |
| `AgentA2AStream.swift` | `AgentA2AStream` enum; `normalize`; shared stream accumulator |
| `AgentA2AWire+Mapping.swift` | `AgentA2AWire`: `canonicalPart`, `wirePart`, `canonicalState` |
| `AgentA2AWire+Operations.swift` | `AgentA2AWire`: `operationRequest`, `operationResult`, `normalizeTaskList` |
| `AgentA2AWire.swift` | `AgentA2AWire`, `selectInterface`, `messageRequest`; One versioned part encoder. |
| `AgentACPClient.swift` | ACP handshake, conversation turns, permissions and process shutdown |
| `AgentACPConnections.swift` | Retained ACP connection leases, restoration and memory-pressure release |
| `AgentACPExecutable.swift` | `AgentACPExecutable` struct; `capture`, `verify` |
| `AgentACPPipeReader.swift` | Bounded ACP pipe reads, backpressure and closure |
| `AgentACPPipeWriter.swift` | Bounded ACP pipe writes and per-frame completion receipts |
| `AgentACPProcess.swift` | `AgentACPProcess`, `OwnedProcessGroup`; Verified, group-contained launch and settlement. |
| `AgentLineProcess.swift` | `AgentLineProcess`: one approved program speaking line-delimited or whole-document JSON over stdio, in its own process group |
| `AgentPeerHTTP.swift` | `AgentPeerHTTP` enum; `send` owns the bounded live-update channel and forwarder for either binding; `get` |
<!-- END GENERATED BLUEPRINT -->

#### MultimodalTTS

Directory: `Modules/NativeAgentCore/Sources/ProviderRouting/MultimodalTTS/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/MultimodalTTS/ -->
| File | Owns |
|---|---|
| `MultimodalTTS.swift` | `MultimodalTTSError`, `SwiftOpenAITTSClient` |
| `SwiftOpenAITTSClient+ChatVoice.swift` | Cloud speech synthesis bound to Chat's provider |
| `VoiceOutputController.swift` | Generation-bound native and cloud audio playback, cancellation and delegate settlement |
| `VoiceOutputModeSelection.swift` | Trust policy resolution for voice output |
| `VoicePreference.swift` | Stored quiet, native voice and cloud voice preferences |
<!-- END GENERATED BLUEPRINT -->

#### ModelCatalogs

Directory: `Modules/NativeAgentCore/Sources/ProviderRouting/ModelCatalogs/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/ModelCatalogs/ -->
| File | Owns |
|---|---|
| `ChatGPTAccountModelRefresh.swift` | `ChatGPTAccountModelRefresh`: account discovery outside dispatch; says when it cannot ask |
| `CodexAccountModelCatalog.swift` | `CodexAccountModelCatalog`, `load`, `matchingModels`, `codex.model_catalog:<file path>` |
| `FirstPartyModelCatalog.swift` | `FirstPartyModelCatalog`: shipped floor rows, route contracts, effective lookups and one output allowance |
| `FirstPartyModelDiscovery+Contracts.swift` | Exact first-party model descriptors, date normalization and sibling rules |
| `FirstPartyModelDiscovery+DeepSeek.swift` | DeepSeek's live model capabilities, shipped limits for ID-only lists and Flash alias resolution |
| `FirstPartyModelDiscovery+Fetching.swift` | First-party model endpoint requests, checked decoding and offered-list ordering |
| `FirstPartyModelDiscovery.swift` | Credential-bound first-party model list publication, freshness and cache decoding |
| `ModelCatalogCache.swift` | Credential-bound catalog reads, route-supplied credentials and explicitly refreshed, ordered publication |
| `MoonshotModelCatalog.swift` | `MoonshotModelCatalog`: authenticated model discovery |
| `OpenRouterModelCatalog.swift` | `OpenRouterModelCatalog`: live-backed membership and controls |
<!-- END GENERATED BLUEPRINT -->

#### ProviderAccounts

Directory: `Modules/NativeAgentCore/Sources/ProviderRouting/ProviderAccounts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/ProviderAccounts/ -->
| File | Owns |
|---|---|
| `CodexOAuthAccessContext.swift` | Checked Codex OAuth access identity and stable re-sign-in-required exhaustion marker |
| `Keyring+Grants.swift` | Destination-bound secret grants, invalidation, renewal and revocation |
| `LLMCredentialResolver.swift` | Checked provider API-key configuration and Keychain references |
| `NativeOAuthCallbackPolicy.swift` | NativeOAuthFlow callback query parsing, provider errors and exact state validation |
| `NativeOAuthFlow+Configs.swift` | ProviderOAuthConfig owns provider client identities and token endpoints; buildAuthURL, exchangeCode |
| `NativeOAuthFlow+InlineSetupFeedback.swift` | Redacted OAuth inline setup outcome and failure feedback |
| `NativeOAuthFlow+Loopback.swift` | ChatGPT loopback sign-in and token exchange |
| `NativeOAuthFlow+SecretGrants.swift` | Pasted-secret grants and interactive Keyring sign-in |
| `NativeOAuthFlow+TokenStatus.swift` | Adapter-owned sign-in verdicts and off-UI credential deletion, CLI consent and confirmed repair |
| `NativeOAuthFlow+XAI.swift` | `NativeOAuthFlow`: `startXAIOAuthFlow` |
| `NativeOAuthFlow.swift` | Checked sign-in ownership and setup-token persistence off the UI actor; browser presentation uses its platform port |
| `NativeOAuthLoopbackCallbackServer.swift` | callback-owned wait; cancellation closes blocking socket I/O on Dispatch |
| `NativeOAuthPlatformPort.swift` | `NativeOAuthPlatformPort`, `runAuthSession`, `isCanceledLogin`, `makeLoopbackSession`, `openBrowser`, `runLoopbackAuthSession` |
| `OAuthCredentialDecoding.swift` | Shared JWT payload and OAuth expiry decoding; `OAuthRefreshBinding`: account identity and refresh continuity |
| `OAuthCredentialHealth.swift` | Secret-free maintenance projection of adapter-owned expiry, refresh binding and readiness verdicts |
| `OAuthGrantOperations.swift` | Redirect-refusing grants, checked token replies and server-paced device authorization |
| `OAuthLoopbackCallbackPolicy.swift` | Loopback listener errors and callback target validation |
| `OAuthTokenManager.swift` | Credential-scoped renewal, account-bound exchange and compare-and-save |
| `PKCE.swift` | PKCE verifier and SHA-256 challenge generation |
| `ProviderAPIKeyStore.swift` | Provider reference/string validation; byte insertion, readback and deletion delegate to DeviceSecretKeychain |
| `XAIOAuthCredentialStore.swift` | Locked xAI token storage, immutable Keychain references, refresh reads and sign-out cleanup |
<!-- END GENERATED BLUEPRINT -->

#### Routing

Directory: `Modules/NativeAgentCore/Sources/ProviderRouting/Routing/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/Routing/ -->
| File | Owns |
|---|---|
| `LLMProviderStatusFeed.swift` | checked, credential-bound observation |
| `LLMToolSchema+WireEncoding.swift` | Checked provider tool schema parameters |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for ProviderRouting diagnostics |
| `Provider.swift` | Saved provider record and checked coding |
| `ProviderCatalogSnapshot+ProbeModel.swift` | Choose an available model from a checked probe catalog |
| `ProviderCatalogSnapshot.swift` | Checked provider account catalog and offered models |
| `ProviderGroupWriteFailure.swift` | Provider group write failure and projection state |
| `ProviderGroupWriteResult.swift` | Committed provider group write receipt |
| `ProviderModelChoice.swift` | Model and effort checks. Tiers use `ProviderRouter.requireAdmittedRoute` |
| `ProviderReasoningSelection.swift` | Preserves an explicit effort or the row's declared default; capability admission belongs to routing |
| `ProviderRecovery.swift` | One stem's provider reconnect allowance, carried on its calls, and server-directed waits |
| `ProviderRecoveryPolicy.swift` | `ProviderRecoveryPolicy`: typed failure classification and descriptions |
| `ProviderRegistry.swift` | Built-in provider connectability, transport profiles and root-bound adapter construction |
| `ProviderRouter+Admission.swift` | Checked turn admission through the provider routing owner |
| `ProviderRouter+Configuration.swift` | Byte-checked provider configuration decode under the writer's lock with fresh credential/readiness facts |
| `ProviderRouter+ConnectionProbe.swift` | Native connection-probe capability, execution and evidence |
| `ProviderRouter+OAuthAdmission.swift` | Observed OAuth credential admission and expiry interpretation |
| `ProviderRouter+Readiness.swift` | ProviderRouter credential readiness, catalog availability and model selection verdicts |
| `ProviderRouter+RouteDerivation.swift` | ProviderRouter effective route derivation, provider accounts and context limits |
| `ProviderRouter+Selection.swift` | ProviderRouter picker inventory, selection writes and projection settlement |
| `ProviderRouter+Values.swift` | checked scalar vocabulary; no inferred controls |
| `ProviderRouter.swift` | ProviderRouter checked picker state, routing snapshots and reconstruction |
| `ProviderRoutingError.swift` | Provider routing and configuration failures |
| `ProviderRoutingSnapshot+Admission.swift` | Admit a turn against one provider routing snapshot |
| `ProviderRoutingSnapshot+UnusablePicks.swift` | Read the refusal for a saved provider selection |
| `ProviderRoutingSurfaceLookup.swift` | Routing surface and preference vocabulary and normalized surface lookup |
| `ProviderStateValidation.swift` | `ProviderStateValidation` enum; `dataIfPresent`, `credential` |
| `ProviderSurfaceGroups+Lookup.swift` | Find routing groups and member surfaces |
| `ProviderSurfaceRowSet+Matching.swift` | Match stored provider settings to current routing surfaces |
| `ProviderToolCapability+Profile.swift` | Checked provider tool-wire selection |
| `ProviderToolCapability.swift` | `ProviderToolCapability`: adapter-declared wire grammar |
| `ProviderVitalsSensor.swift` | `ProviderVitalsSensor`: passive bounded lifecycle evidence |
| `ToolContractWeight.swift` | Measure request tool schema bytes |
| `Turn+Provider.swift` | `Turn` part ProviderRouting owns: the per-turn provider/model choice |
| `TurnRouteAdmission.swift` | Admitted model, account, effort and tier for one turn |
<!-- END GENERATED BLUEPRINT -->

### MindCore

#### ChatTurnContracts

Directory: `Modules/NativeAgentCore/Sources/MindCore/ChatTurnContracts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/ChatTurnContracts/ -->
| File | Owns |
|---|---|
| `ApprovalFiler.swift` | Durable approval filing and resolution port bound to the turn |
| `ApprovedChatToolReplay.swift` | Verified approval replay inputs and origin bindings |
| `AutonomyDecision.swift` | Autonomy gate verdict and its reason |
| `AutonomyGateError.swift` | Gate errors and refusal status mapping |
| `ChatMessageOrigin.swift` | Ingress provenance, authorship and peer steering carried on message rows |
| `ChatToolSessionContext.swift` | Tool session context and reply routing with destination and inline-card eligibility |
| `ChatTurnExecution.swift` | `ChatTurnExecution` class |
| `ChatTurnRuntimeContext.swift` | The provider route and model held by the active turn |
| `CodexCompletionTranscriptBinding.swift` | Durable delivery, request digest and model binding for a Codex completion |
| `EphemeralToolTurnIncomplete.swift` | Incomplete ephemeral turn outcome with its retained reply |
| `MacIntegrationToolBridge.swift` | Injected Mac port for calendar, reminders, notifications, contacts, Spotlight and scheduling |
| `NonBlockingApprovalFiler.swift` | Approval filing port for transports that keep receiving while a decision is pending |
| `PeerDataTaint.swift` | Peer provenance, steering, task elevation and the caller trust rule |
| `PreApprovalToolValidating.swift` | Preapproval argument checks and card reason disclosure |
| `PureToolArgumentValidating.swift` | Execution-parser preflight port without I/O |
| `ReplyChoices.swift` | Reply paths selected across a turn and its nested calls |
| `ToolDispatchClient.swift` | Tool dispatch, admitted execution and offered tool catalogs |
| `ToolDispatchRecord.swift` | Pre-execution call identity, result and whether a thought can read it back |
| `ToolNotRunStatus.swift` | Tool refusal and approval outcomes projected into result status and detail |
| `Turn+Contracts.swift` | Turn admission, execution, sinks, message-decision evidence, rows and one live trust read per steering decision |
| `Turn+ToolNotices.swift` | A turn's explicit notice sink; no ambient notice route |
| `TurnEnvelope.swift` | Turn provenance, transport-bound delivery and persisted attribution |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/ -->
| File | Owns |
|---|---|
| `CognitionAtTurn.swift` | Fixed-time cognition, body posture and turn presentation |
| `CognitiveConfiguration.swift` | `CognitiveConfiguration`: cognition settings, Observatory availability and reflection spend ceilings |
| `CognitiveEvent+Session.swift` | Cognitive event session identity from its metadata |
| `CognitiveEvent.swift` | `CognitiveEvent`: typed observations, turn kinds and mechanical-row metadata |
| `CognitiveLivedMoment.swift` | Lived moment input, interpretation part progress and journal ports |
| `CognitiveMetadataSignals.swift` | `CognitiveMetadataSignals` enum; `stringSignals` |
| `CognitiveModels.swift` | `CognitiveNode`, snapshots and `CognitiveFrozenRead`: bounded state and health |
| `CognitiveNode+Session.swift` | Cognitive node session identity from its metadata |
| `CognitiveRuntimeProviding.swift` | Runtime port for attention, prepared cognition and turn presentation |
| `CognitiveSubstrate+Ingest.swift` | `CognitiveSubstrate`: `ingest`, `ingestResident`, `reconsolidateCompletion` |
| `CognitiveSubstrate+InnerState.swift` | `CognitiveSubstrate.innerStateReading`: bounded mind/body introspection |
| `CognitiveSubstrate+Maintenance.swift` | `CognitiveSubstrate`: microcycle settlement, maintenance deadlines and emotional consolidation |
| `CognitiveSubstrate+MindLedger.swift` | `CognitiveSubstrate`: bounded suppressions and disposition undo |
| `CognitiveSubstrate+Research.swift` | `CognitiveSubstrate`: workspace intervention and frozen Observatory reads |
| `CognitiveSubstrate+Session.swift` | Session identity normalization for cognitive records |
| `CognitiveSubstrate+StudioEvents.swift` | Studio journal event and felt projections, ingestion and cognitive delivery bus |
| `CognitiveSubstrate+Values.swift` | `CognitiveSubstrate` `isConversationalPresenceStatement` `isOperationalSubconsciousNoise` |
| `CognitiveSubstrate+Workspace.swift` | `CognitiveSubstrate`: `workspaceSnapshot`, `frozenRead` from copied fields |
| `CognitiveSubstrate.swift` | Resident cognitive state, continuity, observation, maintenance and lifecycle |
| `CognitiveSubstrateContracts.swift` | `CognitiveSubstrateDependencies`, `CognitiveEmbeddingBatch`: checked reads |
| `CognitiveWorkspaceSnapshot.swift` | Bounded workspace items, capsule mode and snapshot |
| `ContinuityField+Associations.swift` | Association graph weights, token matching and activation spread |
| `ContinuityField.swift` | Continuity field ingestion, affect, decay, restore and capacity |
| `Dictionary+SessionID.swift` | Checked session identity projected from JSON metadata |
| `Double+Clamping.swift` | `Double.clamped01`, `finiteClamped01` and `clampedSigned`: shared unit/signed clamps for substrate and organism magnitudes |
| `JSONValueBounding.swift` | `JSONValueBounding`: shared metadata bounds and secret redaction |
| `PersonRhythm.swift` | `PersonRhythm`: zone-bound daily evidence, standing claims and break identities |
| `PersonalityDynamicsConfiguration.swift` | `PersonalityDynamicsConfiguration`: bounds and checked persona warmth/humor |
| `Turn+Cognitive.swift` | `Turn` parts cognition owns: the incoming row's after-turn origin, claimed care wakes and what a thought attends |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Organism

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Organism/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Organism/ -->
| File | Owns |
|---|---|
| `ApprovalPathReading.swift` | Approval path evidence and category |
| `BodyEvidence.swift` | Body evidence classes, secret-free identities and bounded freshness/uncertainty metrics |
| `BodySchema.swift` | Typed body schema, resource pressure and persisted codec |
| `ChemicalState.swift` | Body chemical channels and their snapshot values |
| `CognitiveSomaticSignals.swift` | `CognitiveSomaticSignals` enum; `signal`, `safeSourceComponent` |
| `DreamIntegrityReading.swift` | Dream integrity evidence and category |
| `MemoryIntegrityReading.swift` | Memory integrity evidence and category |
| `NotificationDeliveryBelief.swift` | Notification delivery evidence and category |
| `OrganismAnalyticDecay.swift` | Analytic body decay dynamics |
| `OrganismBehaviorPosture.swift` | Behavior posture with claim discipline, tool strategy and fixed normal loop budget |
| `OrganismBodyRead.swift` | Frozen read of typed body beliefs |
| `OrganismBodySchemaSampler.swift` | Projects whole-body state from typed observations |
| `OrganismCapabilitySelfModel.swift` | `OrganismCapabilitySelfModel` enum; `beliefs` |
| `OrganismCaringEvent.swift` | `OrganismCaringEvent`: rolling encounters and once-per-encounter dosing |
| `OrganismChemistry.swift` | Chemical dynamics, body line and felt modulation |
| `OrganismCircadian.swift` | Circadian phase, sleep pressure and chemical targets |
| `OrganismConfiguration.swift` | Organism decay and sampling configuration |
| `OrganismDiurnalClock.swift` | Diurnal clock and derived sleep rhythm reading |
| `OrganismDreamRepair.swift` | Typed field repair readings, plan validation and durable receipts |
| `OrganismField.swift` | `OrganismField` struct; `summary` |
| `OrganismFrozenRead.swift` | Frozen body read with its held observation time |
| `OrganismKernel.swift` | `OrganismKernel` actor; configure the body and fold caring and affect with their own receipts |
| `OrganismMetadataBounds.swift` | Organism observation metadata bounds |
| `OrganismPersistentState.swift` | `OrganismPersistentState`: checked identity, body continuity and restore decay |
| `OrganismPredictionModels.swift` | Shared prediction rows, ledger, body confidence and cumulative outcome evidence |
| `OrganismPredictionRetention.swift` | Prediction receipt retention and restore bounds |
| `OrganismPredictiveBody+Horizon.swift` | Dated horizons and job-backed peer waits; identity, projection and settlement |
| `OrganismPredictiveBody+Semantic.swift` | `OrganismPredictiveBody`: scoped expectations, reactions and stable IDs |
| `OrganismPredictiveBody.swift` | Predictive body registers, expectations and learning |
| `OrganismProspectiveAffect.swift` | `OrganismProspectiveAffect`: pure prediction/horizon chemistry projection |
| `OrganismReadout.swift` | Live body readout and its evidence |
| `OrganismResidualRepair.swift` | `OrganismResidualRepair` enum; `combinedPressure`, `opportunity` |
| `OrganismResolutionFelt.swift` | `OrganismResolutionFelt`: bounded notable resolutions with aboutness |
| `OrganismSleepPressureComponents.swift` | Circadian and homeostatic sleep pressure components |
| `OrganismSnapshot.swift` | Frozen snapshot of chemistry, pressure and body schema |
| `OrganismToken.swift` | `OrganismToken` enum; `canonicalToken` |
| `PeerPresenceBelief.swift` | Peer presence evidence and category |
| `ProviderPathBeliefProjector.swift` | Weighted inference over recent provider path evidence |
| `ProviderPathEstimate.swift` | Provider path estimate and belief category |
| `ProviderPathEvidence.swift` | Provider observation outcome and typed evidence |
| `ResourcePressureReading.swift` | Resource pressure evidence and projection |
| `SomaticSignal.swift` | Somatic signal kinds, inputs and bounded metadata |
| `SomaticSignalBus.swift` | `SomaticSignalBus` actor; `observe`, `configure` |
| `SomaticSignalKind+Valence.swift` | `SomaticSignalKind`: shared intrinsic valence for adaptation and field defaults |
| `ToolCapabilityReading.swift` | Tool capability evidence and category |
<!-- END GENERATED BLUEPRINT -->

#### Context

Directory: `Modules/NativeAgentCore/Sources/MindCore/Context/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/Context/ -->
| File | Owns |
|---|---|
| `ContextArena.swift` | `ContextArena`: generations, leases, pressure and post-lock health invalidations |
| `ContextAssociationGraph.swift` | Generation-held memory associations, masked transitions and per-seed PageRank |
| `ContextAtomDraft.swift` | Draft context atom shape, embeddings and source provenance |
| `ContextAtomID.swift` | Canonical context atom identifier and stable source, atom and delivery digests |
| `ContextCandidateScore.swift` | Context eligibility decisions and candidate scoring values with their existing codecs |
| `ContextClient.swift` | `ContextClient`: current feature-surface lookup with one typed query and bounded results |
| `ContextCompiledSource.swift` | Compiled descriptor, content hash and atoms. See `ContextStoredSource` for source health |
| `ContextCorrectionScope.swift` | `ContextCorrectionScope`: canonical scope gates and the standing agreements a scope admits, never authority |
| `ContextExpander.swift` | `ContextExpander.expand`: offered-pointer expansion without mutation or authority |
| `ContextFeedbackReducer.swift` | `ContextFeedbackReducer`: rebuildable utility and use reachability; a use is a deliberate pursuit (expansion), never a selection |
| `ContextFlowStoreError.swift` | Context store pruning receipt and checked storage failures |
| `ContextFreshness.swift` | Time bounds and freshness of context atoms |
| `ContextGenerationDraft.swift` | Context generation draft and committed generation record |
| `ContextHealthEvents.swift` | Root-owned context health invalidations; readers subscribe before reading and release on cancellation |
| `ContextInjectionPolicy.swift` | Context privacy, injection policy, content roles and `ContextSourceRange` UTF-8 range validation |
| `ContextLexicalTokenizer.swift` | Shared lexical normalization and tokenization |
| `ContextMemoryLead.swift` | `ContextMemoryLead`: rendered age at the turn's pinned instant, roots and source |
| `ContextPacket.swift` | Context packet, expandable pointers, safe representation leads and retained memory roots |
| `ContextPersonaSourceNaming.swift` | Canonical persona document and scoped memory record locators |
| `ContextPreparation+Feedback.swift` | ordered feedback replay and delivery-backed local rest |
| `ContextPreparation+SourceReconciliation.swift` | source compilation, checked faults and gated generation publication |
| `ContextPreparation+TurnSelection.swift` | turn leases, authorization, precoverage and verified delivery |
| `ContextPreparation.swift` | Context lifecycle, health invalidation, publication admission and shutdown drain |
| `ContextPreparedTurn+CameToMind.swift` | Prepared turn ambient recall: standing agreements the moment meets first, then ranked memory, walked in that order until the verified allowance fills, never what the turn already holds or has read nor a second moment of a care it holds; disclosed items and degradation |
| `ContextPreparedTurn.swift` | Prepared context lease, packet, feedback, what the turn deliberately read, and expansion budget |
| `ContextProjectionSources.swift` | `ContextCompiledProjectionProvider`: derived sources, exclusions and checked publication |
| `ContextQueryEmbeddingTicket.swift` | Turn query embedding request, waiter and publication ticket |
| `ContextSQLiteStore+Codecs.swift` | Context row and vector codecs, exact usable retained embeddings |
| `ContextSQLiteStore+Maintenance.swift` | `ContextSQLiteStore`: feedback, health, pruning and vacuum |
| `ContextSQLiteStore+Schema.swift` | checked current Context schema and fresh creation |
| `ContextSQLiteStore.swift` | `ContextSQLiteStore`: derived generations; canonical sources remain truth |
| `ContextSelectionConfiguration.swift` | Context selector limits, ranking weights and named admission errors |
| `ContextSelectionReceipt.swift` | Selection degraded sources, budget, index and explicit current receipt evidence |
| `ContextSelector+Associations.swift` | Verified indirect context pointers and their selection receipt |
| `ContextSelector+Eligibility.swift` | Shared context admission predicates for selection and expansion |
| `ContextSelector+Relevance.swift` | Score features and semantic or lexical relevance for context selection |
| `ContextSelector.swift` | Deterministic direct context packet selection and receipt assembly |
| `ContextSourceDescriptor.swift` | Context source descriptors and entity contracts |
| `ContextSourceID.swift` | Canonical context source identifier |
| `ContextSourceRegistry.swift` | Source registrations, inventories and health publication |
| `ContextStoredGeneration.swift` | Immutable stored generation, source and atom rows and their indexes |
| `ContextSurface.swift` | Context surface, source and atom kinds and authority ordering |
| `ContextTurnPreparing.swift` | Turn context preparation port and checked failure |
| `ContextTurnRequest.swift` | Admitted context with its original message, optional recall subject, semantic query and delivery keys |
| `ContextVectorIndex.swift` | Generation-held vector index and similarity lookup |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for Context diagnostics |
| `NeedSignal+CameToMind.swift` | Moment query projection preserving held turn authorization and coverage |
| `NeedSignal.swift` | Context need, admitted origin/authorization, cache identity vocabulary |
| `RequiredDocumentMirror.swift` | Required documents, ordering, coverage and mirror validation |
| `StablePromptKernel.swift` | Stable prompt kernel identity, included documents, surface guidance and fingerprint |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/ -->
| File | Owns |
|---|---|
| `MemoryBringBack.swift` | `MemoryBringBack`: an old store's memories come back through the agent's own write, each rooted in its recorded provenance |
| `MemoryDataProvenance.swift` | `MemoryWriteContext` builds roots from tellings and attested tellers; `MemoryDataProvenance` reads steering and presents each root |
| `MemoryDueDateStamp.swift` | `MemoryDueDateStamp`: writer-named instants |
| `MemoryKindStamp.swift` | `MemoryKindStamp`, `writerKinds`, `personKinds`: shared kind vocabulary and conservative defaults |
| `MemoryLifecycle.swift` | Canonical lifecycle and recall exclusion rules |
| `MemoryMoments.swift` | `MemoryMoments`: moment-row classification and recall origin |
| `MemoryPatch+DoorUpdate.swift` | Decodes memory door update fields into a canonical patch |
| `MemoryPatch.swift` | Canonical memory mutation fields and metadata merge |
| `MemoryPolicyGate.swift` | `MemoryPolicyGate`: checked saved memory authority |
| `MemoryRecord.swift` | Durable memory record and lossless unknown-field codec |
| `MemoryRecordDisclosure.swift` | `MemoryRecordDisclosurePolicy`: record privacy independent of tool admission |
| `MemorySenseProvenance.swift` | `MemorySenseProvenance`, `MemoryStorage.markVersionWrong`: warnings and sense-version metadata |
| `MemoryStatusModels.swift` | MemoryV2 counts, embedding and after-turn recovery (the journal's owed turns) wire models |
| `MemoryStatusProjection.swift` | `MemoryV2NativeStackSnapshot`: memory and embedding health, recent misses |
| `MemoryStore+AdaptivePromoter.swift` | Recovers the canonical memory promoter for a data root |
| `MemoryStore+EmbeddingRuntime.swift` | Memory-owned backend convergence and action-index updates |
| `MemoryStore+Proposals.swift` | `MemoryStore`: `propose`, `acceptProposal`, `supersedingAcceptance` |
| `MemoryStore+Recall.swift` | `MemoryStore`, `recordRecallHits`, `recall`, `readMemoryRecord`: paged recall and delivered-hit credit |
| `MemoryStore+SelfInMind.swift` | `MemoryStore.selfStorage`: the store that holds the self in mind, one per data root |
| `MemoryStore+SelfStanding.swift` | `MemoryStore.hold`, `MemoryStore.rest`: what the agent knows moves between held in mind and recalled, and stays itself |
| `MemoryStore+SharedInstance.swift` | Shared and explicit-root memory ownership, projections and canonical context records with validated roots |
| `MemoryStore+Wiring.swift` | `MemoryStore`: `duplicateProvenancePatch`, `store` |
| `MemoryStore.swift` | Canonical memory actor for store, recall, standing candidates, proposals, projections and embedding convergence |
| `MemoryTextClip.swift` | `MemoryTextClip`: shared sentence/word-safe display clipping and bounded memory text presentation |
| `MemoryV2+KindBackfill.swift` | Approved canonical category writes; the approval is the one matter the user sees and its owner draws its face |
| `MemoryV2Contracts.swift` | `MemoryCommitArguments`, `MemoryProposalEvidence`, `MemoryPatchContract` |
| `MemoryV2Defaults.swift` | Canonical default persona for durable memory |
| `MemoryV2Error.swift` | Memory operation and candidate errors and typed refusal |
| `PresentationMemory.swift` | One reading of the user's decisive presentation choices for behavior, Memories and reflection |
| `SelfInMind.swift` | `SelfInMind`: the parts of itself the agent holds in mind, their blocks and their reconciliation |
| `UserMDGenerator.swift` | Render eligible pinned facts into the bounded generated section of the USER document held in mind and preserve the rest of it |
<!-- END GENERATED BLUEPRINT -->

#### Onboarding

Directory: `Modules/NativeAgentCore/Sources/MindCore/Onboarding/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/Onboarding/ -->
| File | Owns |
|---|---|
| `OnboardingClient+Completion.swift` | The completion intent: the self is born in mind and the profile written before the sentinel, then the intent clears |
| `OnboardingClient+Identity.swift` | Checked identity, whether a USER held in mind was authored, and the shared manifest/byte writer |
| `OnboardingClient+ProfileRepair.swift` | Missing-only profile repair under completion and profile locks; completed persona bytes stay intact |
| `OnboardingClient+Reset.swift` | Durable reset intent and recovery: the self leaves mind into its history, then completion evidence is removed |
| `OnboardingClient.swift` | Onboarding client roots, start verdict and ability catalog |
| `OnboardingValues.swift` | Onboarding payload, result and recovery verdict vocabulary |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Affect

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Affect/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Affect/ -->
| File | Owns |
|---|---|
| `CognitiveAffectState+Payload.swift` | Affect checkpoint with active memory cooldowns and named-feeling codec |
| `CognitiveAffectState.swift` | Affect state and named feelings held across turns |
| `CognitiveSubstrate+Affect.swift` | Affect projection and recovery, dream influence on completed replies and the one-hour cooldown on feeling a memory again |
| `CognitiveSubstrate+ConversationalAppraisal.swift` | `CognitiveSubstrate`: phrase appraisal, provenance and completions |
| `CognitiveSubstrate+Mood.swift` | `CognitiveSubstrate` mood: read-time emotional-tag integration, disposition, congruence, felt-day summaries |
| `CognitiveSubstrate+SemanticAppraisal.swift` | `SemanticAppraisal`: meaning, care stakes and grounded belief reactions |
| `CognitiveSubstrate+TopicNaming.swift` | `CognitiveSubstrate`: privacy-filtered comparison terms for non-chat felt ambivalence |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Attention

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Attention/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Attention/ -->
| File | Owns |
|---|---|
| `CognitiveAttentionSignals.swift` | Attention cues, candidate scores and token budgets |
| `CognitiveSubstrate+Attention.swift` | Checked care identity, atomic worth landing, drive claims and returns |
| `CognitiveSubstrate+AttentionSignals.swift` | Bounded resident attention and removal of forgotten memory nodes and cooldowns |
| `CognitiveSubstrate+RemindedOf.swift` | `CognitiveSubstrate`: cached association, cadence and revalidation |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Capsule

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Capsule/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Capsule/ -->
| File | Owns |
|---|---|
| `CognitiveCapsule.swift` | Prompt capsule, pinned request and felt frame |
| `CognitivePreparedCapsule.swift` | Prepared capsule and its presentation commit |
| `CognitiveSubstrate+Capsule.swift` | `CognitiveSubstrate`: frozen cues, shared presence and presentation commits |
| `CognitiveSubstrate+CapsuleCadence.swift` | `CognitiveSubstrate`: fingerprint cadence and the Since gap cue |
| `CognitiveSubstrate+CapsuleFeltSignals.swift` | `CognitiveSubstrate`: felt contributors, exchange-care objects, and ambivalence |
| `CognitiveSubstrate+CapsuleSoundEcho.swift` | `CognitiveSubstrate`: `soundEchoRegisterScore`, `soundEchoLandingFactor`, `soundEchoShouldSpeak` |
| `CognitiveSubstrate+Continuity.swift` | `CognitiveSubstrate`: dream and gap candidates for the single felt slot |
| `CognitiveSubstrate+FeltFingerprint.swift` | `CognitiveSubstrate` felt fingerprint: graded live feeling words and capsule line composition |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Cares

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Cares/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Cares/ -->
| File | Owns |
|---|---|
| `CognitiveCare.swift` | Care stance, relationships, depth and bounded story; durable merge links retain movement evidence |
| `CognitiveCareJudgment.swift` | Decodes checked care judgments and grounds them in presented cares |
| `CognitiveCareLine.swift` | Presented care and exact judgment identity |
| `CognitiveCareMigration.swift` | Persisted care seed and import marker fields |
| `CognitiveCareNotSaved.swift` | Care persistence failure and affected identities |
| `CognitiveCareProvenance.swift` | Trusted care speaker evidence and normalized principal keys |
| `CognitiveSubstrate+Cares.swift` | Presented cares, embedding sources, provenance-gated care judgments and durable merges |
| `CognitiveSubstrate+CaresEstablishment.swift` | Establishes initial cares and imports retired standing-view and thought-seed rows |
| `CognitiveSubstrate+CaresMind.swift` | Care pressure, vector reuse by source and epoch, the stories attention and recall read and the hour's wondering |
| `CognitiveSubstrate+CaresNight.swift` | `CognitiveSubstrate`: checked nightly care/self settlement and pure previews |
| `CognitiveSubstrate+CaresSettlement.swift` | Shared care answers, stance and complete-link merge transformations |
| `CognitiveSubstrate+CaresTouch.swift` | `CognitiveSubstrate`: the agent's own open questions touched by what it lives |
| `CognitiveSubstrate+CaringAppraisal.swift` | `CaringAppraisalRequest`: caring judgment and distinctness contracts |
| `CognitiveSubstrate+CaringEvent.swift` | `CognitiveSubstrate`: provenance-gated caring and encounter accounting |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Persistence

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Persistence/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Persistence/ -->
| File | Owns |
|---|---|
| `CognitiveArtifactCodec.swift` | Checked encoding and decoding of cognitive artifacts |
| `CognitiveSQLiteStore+LivedMoments.swift` | `CognitiveSQLiteStore`: checked `lived_moments` journal and settlement |
| `CognitiveSQLiteStore+Reads.swift` | `CognitiveSQLiteStore`: `loadRestoreBundle`, `loadReceiptRecords` |
| `CognitiveSQLiteStore.swift` | `CognitiveSQLiteStore`, `backupForDoctor`, `commitMaintenance`: checked storage |
| `CognitiveSubstrate+Persistence.swift` | `persistAffectAndNodes`, shared affect checkpoint with memory cooldowns and checked stage repair |
| `CognitiveSubstrate+Restore.swift` | Doctor backup and checked restore excluding forgotten memory nodes and cooldowns |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate/Reflection

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Reflection/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/Reflection/ -->
| File | Owns |
|---|---|
| `CognitiveDevelopmentalTimelineEvent+Payload.swift` | Checked developmental timeline payload codec |
| `CognitiveEpisodeReference+Payload.swift` | Checked episodic reference payload codec |
| `CognitiveEpisodeReplay.swift` | Episode, schema proposal, developmental timeline and dream/REM replay values |
| `CognitiveReflection.swift` | Captured reflection provenance, judgment, request, receipts and observatory values |
| `CognitiveReflectionReceipt+Payload.swift` | Checked reflection receipt payload codec |
| `CognitiveSchemaProposal+Payload.swift` | Checked cognitive schema proposal payload codec |
| `CognitiveSelfKnowledge.swift` | Evidence-linked nightly self reading; cached, epoch-checked atomic mind/self.json |
| `CognitiveSubstrate+DreamResidue.swift` | `CognitiveSubstrate`, `CognitiveDreamResidue`: durable night claims |
| `CognitiveSubstrate+GrowthWeek.swift` | `growthWeek`: frozen evidence for `growth-week.js` |
| `CognitiveSubstrate+Reflection.swift` | `CognitiveSubstrate`: `planReflectionChecked`, frozen causes and receipts |
| `CognitiveSubstrate+Replay.swift` | `CognitiveSubstrate`: `integrateReplayChecked`, proposal-owned REM history |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/Embeddings

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Embeddings/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Embeddings/ -->
| File | Owns |
|---|---|
| `CoreMLEmbeddingProvider.swift` | Loads checked Core ML assets and serves corpus and query embeddings |
| `EmbeddingError.swift` | Checked embedding setup, loading and inference errors |
| `EmbeddingModelDownload.swift` | `EmbeddingModelDownload`: checked resumable installation and convergence |
| `EmbeddingProvider.swift` | Corpus and query embedding port with per-item and epoch evidence |
| `EmbeddingRuntimeSnapshot.swift` | Serving embedding backend, availability and generation snapshot |
| `ManagedEmbeddingProvider.swift` | Serving backend selection, model attachment announced to derived readers once resident, and embedding observation |
| `MemoryEmbeddingEpoch.swift` | vector-space identity, item outcomes and owned convergence |
| `MemoryEmbeddingEpochState.swift` | Embedding corpus rows, staged vectors and activation state |
| `MockEmbeddingProvider.swift` | Explicit deterministic mock embeddings and unit normalization |
| `WordPieceTokenizer.swift` | `WordPieceTokenizer`: bge BERT vocabulary tokenization, greedy subwords and encoded token IDs |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/Interpretation

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Interpretation/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Interpretation/ -->
| File | Owns |
|---|---|
| `AdaptiveMemoryPromoter+Interpretation.swift` | Interpret each checked moment with eligible pins, corrections and recall |
| `AdaptiveMemoryPromoter+PartSettlement.swift` | Settle the accepted parts of a saved judgment through their effect owners |
| `AdaptiveMemoryPromoter+Promises.swift` | `AdaptiveMemoryPromoter`: which turns are moments and of what share, turn-owned completed acts, promise matching, evidence-backed closure and the way of being the agent undertakes held in its self |
| `AdaptiveMemoryPromoter+Recovery.swift` | `AdaptiveMemoryPromoter`: event-owned owed-turn recovery with recorded provenance |
| `AdaptiveMemoryPromoter+Staging.swift` | Stage checked memory decisions and settle superseded proposals |
| `AdaptiveMemoryPromoter.swift` | Admit owed turns, checking conversation kind only when it can change their share |
| `AdaptiveMemoryValues.swift` | Adaptive candidates, extraction evidence, observation and shared hygiene vocabulary |
| `AfterTurnInterpretation.swift` | Saved after-turn judgments and the sections still owed |
| `AfterTurnMemoryFailure.swift` | Checked after-turn interpretation and storage failure |
| `MemoryCandidateQuality.swift` | `MemoryCandidateQuality`: source-independent shape gates |
| `MemoryManagerAct.swift` | Act evidence presented for memory and promise judgment |
| `MemoryManagerDecision.swift` | Memory judgment action, reviewed target, grounding and decision |
| `MemoryManagerLane.swift` | Parses, grounds and validates after-turn memory judgments |
| `MemoryManagerPromise.swift` | Promise candidates and the standing conduct handed on beside them, binding and capture validation |
| `MemoryManagerRequest.swift` | Grounding input and held memory for after-turn judgment |
| `MemoryManagerSettlement.swift` | Promise completion and settlement evidence |
| `MemoryManaging.swift` | Memory judgment port for the after-turn interpreter |
| `OnDeviceClassification.swift` | `OnDeviceClassification`: exact category prompt and reply parsing |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/KnowledgeGraph

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/KnowledgeGraph/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/KnowledgeGraph/ -->
| File | Owns |
|---|---|
| `JSONValue+GraphInteger.swift` | Exact nonnegative integer projection for graph identities |
| `KnowledgeGraphExtractedEntity.swift` | Entity identity extracted for graph indexing |
| `KnowledgeGraphIndexer+CanonicalRebuild.swift` | `KnowledgeGraphIndexer`, `rebuildMemoryDerivedGraphFromCanonicalStore`, `reconcileMemoryIndexFingerprints` |
| `KnowledgeGraphIndexer+ContextRelations.swift` | Bounded typed entity relations with disclosure and provenance evidence |
| `KnowledgeGraphIndexer+EntityExtraction.swift` | `KnowledgeGraphIndexer`: `extractCorpus`, `taggedNameIsCredible` |
| `KnowledgeGraphIndexer+GC.swift` | Explicit/approved orphan collection retaining source provenance and the primary-user role hub |
| `KnowledgeGraphIndexer+PrimaryUserIndexing.swift` | `KnowledgeGraphIndexer`, `profileNames`, `primaryUserName`, `consolidatePrimaryUserEntities`, `removeUnreferencedPrimaryUserRole` |
| `KnowledgeGraphIndexer+RelatedEntities.swift` | Bounded one-hop entity reads for already-disclosed memory IDs |
| `KnowledgeGraphIndexer+StudioRelationAudit.swift` | Checked Studio relation audit and reconciliation evidence |
| `KnowledgeGraphIndexer+StudioRelations.swift` | Studio journal relation publication with its own provenance |
| `KnowledgeGraphIndexer.swift` | Indexes canonical memory facts and reconciles their graph projection |
| `KnowledgeGraphMaintenanceActions.swift` | `KnowledgeGraphMaintenanceActions`: exact-reviewed-set orphan removal |
| `KnowledgeGraphMemoryDisclosure.swift` | `KnowledgeGraphMemoryDisclosure`: source-backed audience checks |
| `KnowledgeGraphMemoryFact.swift` | Canonical fact text, provenance, time and indexing input |
| `KnowledgeGraphPoolCache.swift` | MemoryStorage pool resolution, missing-file refusal and per-path single-flight |
| `KnowledgeGraphProjectionModels.swift` | `AgentGraphEdge`, `GraphEntity` structs |
| `KnowledgeGraphReadProjection.swift` | `canonicalAgentGraphProjection`, `canonicalKnowledgeGraphSnapshotData`: checked graph projections |
| `KnowledgeGraphReader.swift` | `KnowledgeGraphReader`: bounded checked canonical reads |
| `KnowledgeGraphStore+SQLite.swift` | checked canonical SQLite reads and strict bounded graph serialization |
| `KnowledgeGraphStore.swift` | Canonical graph candidate ranking, entity search and name matching |
| `KnowledgeGraphTypedRead.swift` | Typed checked projections on `KnowledgeGraphReader` |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/Recall

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Recall/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Recall/ -->
| File | Owns |
|---|---|
| `MemoryRecallHit.swift` | Recall result with score, preview and retained fields |
| `MemoryRecallQueryExpansion.swift` | `MemoryRecallQueryExpansion`: persona/user name-aware first-person recall rewrites |
| `MemoryRecallScoring.swift` | `MemoryRecallScoring`: candidate bounds, decay and explicit kinds |
| `MemoryRecaller.swift` | Disclosure-aware recall projection and delivered-hit credit |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/Spotlight

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Spotlight/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Spotlight/ -->
| File | Owns |
|---|---|
| `MemoryIndexer.swift` | Serializes Spotlight projection and rebuilds on generation or indexing-policy mismatch |
| `MockSpotlightIndexClient.swift` | Isolated Spotlight backend |
| `SpotlightIndexClient.swift` | Spotlight index port and item contract |
| `SystemSpotlightIndexClient.swift` | System Spotlight writes, removals and expiry projection |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2/Storage

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Storage/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/Storage/ -->
| File | Owns |
|---|---|
| `MemoryRecord+Stored.swift` | Converts canonical database rows to memory records |
| `MemoryStorage+Admission.swift` | Transactional memory admission and duplicate folding |
| `MemoryStorage+Attachment.swift` | Checks canonical memory and its indexes on attachment |
| `MemoryStorage+Codecs.swift` | Memory and proposal row codecs, validated roots and temporal evidence, embeddings and content hashes |
| `MemoryStorage+Comparison.swift` | `MemoryStorage`: comparison keys, scope, epochs and polarity |
| `MemoryStorage+Corrections.swift` | `MemoryStorage`, `correctionMoments`: idempotent canonical correction occurrences; session-and-time read |
| `MemoryStorage+Curation.swift` | Paged memory curation, standing candidates, filtering and status counts |
| `MemoryStorage+Dreams.swift` | Dreams held in mind: each dream a row, published with the night's boundary in one transaction, rested in place, and the earlier diary's one Arrival |
| `MemoryStorage+EmbeddingEpoch.swift` | `MemoryStorage`: atomic corpus activation and per-item failures |
| `MemoryStorage+Integrity.swift` | `MemoryStorage`, `requireSemanticIntegrity`, `spotlightSnapshot`, `createConsistentBackup` |
| `MemoryStorage+Migrations.swift` | `MemoryStorage.migrator`; registered GRDB schema migrations |
| `MemoryStorage+OwedVectors.swift` | Queries missing vectors and settles late landings and refusals |
| `MemoryStorage+Presentation.swift` | Transactional adoption, settlement, publication and retirement of optional presentation choices |
| `MemoryStorage+Projections.swift` | Page regions, Today moments, projection hooks and pin-first reads for the user picture |
| `MemoryStorage+Proposals.swift` | `MemoryStorage`: `repairSupersededProposals`, `stagePendingProposal` |
| `MemoryStorage+Recall.swift` | `MemoryStorage`, `invalidateRecallCache`, `rankedRecall`, `recall` |
| `MemoryStorage+Retention.swift` | Active-memory bound, eviction order and persisted archival |
| `MemoryStorage+SelfInMind.swift` | The self held in mind: its rows, the one change as one transaction, and the earlier form's documents arriving once |
| `MemoryStorage+Tombstones.swift` | `MemoryStorage`: exact/semantic suppression and owed vectors |
| `MemoryStorage.swift` | Memory database pool, canonical row mutation and projection state |
| `MemoryStorageError.swift` | Errors from canonical memory storage and projection |
| `ProposalRecord+Stored.swift` | Converts stored proposal rows into proposal records |
| `StoredMemory.swift` | Canonical stored memory row with temporal and vector evidence |
| `StoredProposal.swift` | Stored memory proposal and resolution evidence |
<!-- END GENERATED BLUEPRINT -->

### BodyRuntime

#### Contacts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/ -->
| File | Owns |
|---|---|
| `AgentACPApproval.swift` | `AgentACPApproval` enum; `connect`, `request`, `job` |
| `AgentContactIdentity.swift` | Read checked peer identities and exact display names |
| `AgentConversationApproval.swift` | Approved contact replay through the initiating exchange and ordinary gates. |
| `AgentConversationContinuation+BotResults.swift` | Validate a requested helper run and its delivered result against the same address for conversation, attention and workspace |
| `AgentConversationContinuation.swift` | Queued send resumption, delayed contact replies and retained reply delivery. |
| `AgentConversationDelivery.swift` | Delivery states and exact contact acceptance evidence beyond the retained exchange window |
| `AgentConversationExchange+Lifecycle.swift` | `AgentConversationExchange`: `started`, `absorb`, `validate` |
| `AgentConversationExchange.swift` | Retain a contact exchange and its delivery evidence |
| `AgentConversationHistoryView.swift` | `AgentConversationHistoryView` enum; `adding` |
| `AgentConversationLive.swift` | `AgentConversationLive`, `projection` |
| `AgentConversationNotice.swift` | Carry a contact notice into its continuation |
| `AgentConversationQueued.swift` | Queued send, delivery holds and saved turn restrictions. |
| `AgentConversationRecord+PeerHealth.swift` | Peer-health projection from recorded exchange and receipt evidence. |
| `AgentConversationRecord.swift` | Retain conversation and send evidence |
| `AgentConversationRouting.swift` | `AgentConversationRouting` enum; `route`, `wrap` |
| `AgentConversationRunning.swift` | Process-local contact sends, reply watches and settlement handoff. |
| `AgentConversationSession+ApprovalReplay.swift` | Exact approved exchange lookup and replay with retained turn steering. |
| `AgentConversationSession+Followups.swift` | Queued sends keep the initiating live turn; restart checks each saved continuation. |
| `AgentConversationSession+Presentation.swift` | Canonical receipt interpretation and retained-history reads through AgentConversationView |
| `AgentConversationSession+Send.swift` | Admit and dispatch contact sends on the initiating turn and transport. |
| `AgentConversationSession+Settlement.swift` | Retained contact send outcomes, the default wait a contact's record sets, inline wait and authored reply settlement. |
| `AgentConversationSession+Waiting.swift` | Checked waits and restart reads settle sends from retained handles or their restart cause. |
| `AgentConversationSession.swift` | Contact admission, single-conversation limits and receipts from the route used for dispatch |
| `AgentConversationStop.swift` | Retain the state and time of a stopped contact send |
| `AgentConversationStore+Persistence.swift` | Atomic conversation saves, indexed queue and release transitions, changed sends and birth steering |
| `AgentConversationStore+Release.swift` | Project changed conversations and open sends, reconcile gaps and release retained exchanges |
| `AgentConversationStore+Replies.swift` | Locked replies, ordered pickup, inline delivery and exact acceptance receipts for changed or owed sends |
| `AgentConversationStore.swift` | Retained conversation identity, send evidence and ordered admission of sends and reports to a caller. |
| `AgentConversationView+MessageFacts.swift` | Read exact exchange, queued and held delivery evidence independently of answer state |
| `AgentConversationView+Worklog.swift` | Read dated worklog leads and whole entries by exact time |
| `AgentConversationView.swift` | Retained send evidence, live progress, queues and conversation presentation. |
| `AgentConversationWatches.swift` | Begin and end process-local tracking for background sends. |
| `AgentMessageFiles.swift` | Admit outgoing files before sending. |
| `AgentPeerHTTP+Conversation.swift` | Conversation transport callbacks retain task handles before forwarding live progress. |
| `AgentTableRead.swift` | A contact's observed Desk and Table reads or mutations. |
| `ContactAddressBook.swift` | ContactListFacade owns checked address-book doors and their LatestRead publication |
| `ContactConversationReads.swift` | Canonical contact history, helper results and isolated live flights |
| `ContactReplyReads.swift` | Retain checked acknowledgments of contact replies |
| `ContactReturns.swift` | Returned contact happening publication and retained evidence locators. |
| `ContactThread+Projection.swift` | Project exact contact transcripts and dispatch typed contact entries |
| `ContactThreadReadouts.swift` | Root-scoped contact and independent helper watches; checked in-memory publication feeds the Helpers face |
| `HeldSend.swift` | Held send records, scoped work reads, unanswered questions, withdrawals and delivery of exact answers |
| `HelperContact.swift` |  |
| `MessageFacts.swift` | Project acceptance, reach and read evidence for an exact message. |
| `NativeAgentEngine+ContactCommands.swift` | User-initiated sends, atomic held-message replacement and original-scope Stop |
| `NativeAgentEngine+ContactEntries.swift` | Bind contact writes to the engine and data root |
| `Turn+Agents.swift` | `Turn` parts agent conversations own: the user's own send and a user-approved host act |
| `UserInitiatedSend.swift` | Exact user-requested contact send matching and one-shot consumption. |
<!-- END GENERATED BLUEPRINT -->

#### AgentWorkspace

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/ -->
| File | Owns |
|---|---|
| `AgentMemo.swift` | `AgentMemo`: checked retained reads, invalidations and turn pins |
| `AgentNamed.swift` | Bind room-scoped actions and look up current workspace names |
| `AgentOpened.swift` | Application-launch attribution; observers close at work end or shutdown; apps still running are a body happening |
| `AgentReadBadges.swift` | Retain per-root read badges and publish invalidation |
| `AgentRoomCache.swift` | Session-scoped room bindings with bounded lasting item names and current-draw verbs |
| `AgentWorkSession.swift` | Select and project the agent's work conversations |
| `AgentWorkspace+MailBinding.swift` | Resolve bound Mail arguments from workspace references |
| `AgentWorkspace+ReadReferences.swift` | Number a batch of workspace evidence references in the order they were read |
| `AgentWorkspace.swift` | `AgentWorkspace`, `dispatch`: Home and named items through gated owner calls |
| `AgentWorkspaceActionReadback.swift` | `AgentWorkspaceActionReadback`: surviving item effects and exact-owner readback without replay |
| `AgentWorkspaceActivity.swift` | Owner work, calendar, reminder and reply reads; existing app actions and paging |
| `AgentWorkspaceApps.swift` | `AgentWorkspaceApps`: file/Mac/browser projections, app action discovery, and bounded workspace text fields |
| `AgentWorkspaceArrivalMonitor.swift` | Observe exact source invalidations for workspace arrivals |
| `AgentWorkspaceArrivals.swift` | Project arrival addresses and match a delivered requested check to the same helper shelf event |
| `AgentWorkspaceBuild.swift` | Discover build-room pages and locations |
| `AgentWorkspaceChanges.swift` | `AgentWorkspaceChanges`: resident source-stamped conversation comparison |
| `AgentWorkspaceConversation.swift` | `AgentWorkspaceConversation` enum; `project` |
| `AgentWorkspaceEnvironment.swift` | Owner reader catalog, home rooms and existing app action discovery |
| `AgentWorkspaceKnowledge.swift` | `AgentWorkspaceKnowledge`: memory/web reads and existing app memory actions |
| `AgentWorkspaceLife.swift` | Project Life tools and destinations |
| `AgentWorkspaceLocation.swift` | Owner locations, named actions, returned text evidence and page rows |
| `AgentWorkspaceMail.swift` | Read checked Mail coverage and bind workspace actions |
| `AgentWorkspaceMessages.swift` | Messages thread projections and existing app compose action |
| `AgentWorkspaceNavigation+Arrivals.swift` | Refresh and acknowledge arrivals for one session |
| `AgentWorkspaceNavigation+Awareness.swift` | Read workspace awareness and classify its checked changes |
| `AgentWorkspaceNavigation.swift` | `AgentWorkspaceNavigation`, `Session`: Resident item context, arrivals, undo receipts and door page |
| `AgentWorkspaceReadiness.swift` | Per-call permission evidence and named owner action filtering |
| `AgentWorkspaceSavedReply.swift` | `AgentWorkspaceSavedReply` struct; `title`, `evidence` |
| `AgentWorkspaceScreenPreview.swift` | Read-only home and current room previews |
| `AgentWorkspaceWork.swift` | `AgentWorkspaceWork`: Desk reads, existing app edits and owner continuations |
| `AgentWorld+Consequence.swift` | What a thought changed: per invocation of its turn, every distinct handle a folded act with an occurred effect changed, else the outermost standing receipt |
| `AgentWorld.swift` | Hold retained world evidence, freshness and source failures |
| `BodyQueue.swift` | `BodyQueue`, `BodyFinding`, `file`, `resolve`: stable finding identities |
| `CarriedHabits.swift` | `CarriedHabits`: bounded trials; daily offers never bind |
| `ChatWorkspaceBinding.swift` | Bind workspace reads to the originating turn |
| `ChromePageMirror.swift` | Retain mirrored Chrome tabs and resolve exact page rows |
| `FamiliarLines.swift` | `FamiliarLines`, `mind/familiar.bin`: first encounters alone prime recall |
| `HumanConversationIndex.swift` | bounded human index; unavailable source/revision never invents provenance |
| `HumanConversationRead.swift` | Project checked user conversation evidence |
| `MacRoomBody.swift` | Turn-free body readings for Home and the Mac room, and the window observed by a Mac verb |
| `MacScreenPreviewBus.swift` | Shared masked screen previews, capture geometry and bounded read text; source replacement clears stale content. |
| `MyQueueReady.swift` | Match steps to a turn before checking full Desk readiness, project due times, delivery identity and full task ranges |
| `SurfaceLayoutLive.swift` | Observe and publish live layout snapshots through LatestRead |
| `SurfaceLayoutStore.swift` | Read, check and write versioned surface layout snapshots |
| `ToolSignature.swift` | `call`, `doorArgs`: checked argument shapes |
| `Turn+Workspace.swift` | `Turn` part the workspace owns: the turn's screen-preview sink |
| `UntrustedText.swift` | Neutralize action-like markup in room text |
| `WorkContextQuery.swift` | `WorkContextQuery` struct; `matchedTerms`, `score` |
| `WorkspaceFaces.swift` | Publish and invalidate workspace faces under their held host |
| `WorkspaceMacCall.swift` | Refuse workspace reads of the agent's own app and supply the receipt |
| `WorkspaceOperation.swift` | Native owner ports, held reading context and glance delivery stamps |
| `WorkspacePage+Projection.swift` | Project an owner result into a workspace page |
| `WorkspaceReadout.swift` | `workspace-readout.js`: bound owner facts, named actions and app discovery |
<!-- END GENERATED BLUEPRINT -->

#### AgentLink

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/AgentLink/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/AgentLink/ -->
| File | Owns |
|---|---|
| `AgentBridgeCompletionRouter.swift` | `AgentBridgeCompletionRouter`, `validatedRoute`, `deliverAnswer` |
| `AgentBridgeSurface.swift` | Peer framing grants no authority. |
| `AgentContactA2AEndpoint.swift` | Authenticated A2A request admission, task and reply response handling. |
| `AgentContactHeldAnswer.swift` | `AgentContactHeldAnswer`: a contact's answer held as its one send row for the conversation store to deliver |
| `AgentContactHeldResponse.swift` | Retained held-message claim projected onto the successful response. |
| `AgentContactRoutes+MCP.swift` | Authenticated MCP transport and retained contact message responses. |
| `AgentContactRoutes+Replies.swift` | Retained reply projection, HTTP and SSE delivery and exact reply-fetch accounting. |
| `AgentContactRoutes+Table.swift` | Checked contact Table reads and scoped writes with recorded evidence. |
| `AgentContactRoutes.swift` | Authenticated contact routing, shared HTTP wait and retained task admission. |
| `AgentContactRuntime.swift` | Contact worker execution, current authority and reply or repair settlement. |
| `AgentContactSSE.swift` | A2A event-stream framing, delivery acknowledgement and subscription settlement. |
| `AgentContactTaskCallbacks.swift` | Durable callbacks retain per-task recovery debt. |
| `AgentContactTaskReceipts.swift` | SQLite owns checked task receipts and payload debt. |
| `AgentContactTaskValues.swift` | Contact task records, worker inputs and results, event parts, reply recovery and job artifacts. |
| `AgentContactTaskWire.swift` | A2A wire projection of retained task and stream facts |
| `AgentContactTasks+Bridge.swift` | Builder ingress shares retained task admission. |
| `AgentContactTasks+BridgeLifecycle.swift` | Ordered bridge activation, approval and receipt observation, and worker refresh. |
| `AgentContactTasks+Replies.swift` | Retained caller results, canonical task reply recovery and exact fetch accounting. |
| `AgentContactTasks.swift` | Contact task ownership, replay admission, workers, subscriptions and terminal settlement. |
| `AgentContacts.swift` | Engine-owned contact tasks and execution across peer doors and continuations. |
| `AgentPeerReplayClaimStore.swift` | `AgentPeerReplayClaimStore` |
| `ClaudeBridgeMessageRuntime.swift` | Claude bridge reply waits and settlement through accepted turn exit. |
| `ClaudeBridgeRuntime+Debug.swift` | Authenticated organism debug routes using the listener's existing request claim and response latch |
| `ClaudeBridgeRuntime+Operations.swift` | Bridge admission records the direct tool request as the origin of its acts and preserves steering through settlement |
| `ClaudeBridgeRuntime.swift` | Retain accepted work until exit; connections own passive reads. |
| `ClaudeBridgeStateProjection.swift` | Bridge state; recent notes read ForPerson's in-memory inbox and retain read failures |
| `EngineAgentBridgeCompletionSender.swift` | Deliver bridge completion to local chat, connectors and the phone |
| `HumanConversationReplyService.swift` | `HumanConversationReplies.reply` |
| `NativeAgentA2AWire+Parts.swift` | A2A content validation; file byte ceiling comes from Shared's `ChatAttachmentTypeResolver` |
| `NativeAgentA2AWire+Push.swift` | `AgentContactCallback`, `AgentContactPushConfig` |
| `NativeAgentA2AWire+REST.swift` | `AgentContactA2AEndpoint.handleREST` |
| `NativeAgentA2AWire.swift` | A2A HTTP bindings use contact task workers; turns execute through shared chat |
| `NativeAgentMCPWire.swift` | MCP negotiation, parsing, caller-supplied request identity and reply projection |
| `ReplyCompletionLedger+Delivery.swift` | Retained reply delivery reconciliation, artifact acceptance and terminal receipts. |
| `ReplyCompletionLedger+Locations.swift` | Completion receipt locations for Claude, contact and human replies. |
| `ReplyCompletionLedger.swift` | Digest claims, cached replies, uncertain outcomes, recovery and terminal receipt retention. |
| `TurnRequest+AgentContacts.swift` | Run an admitted contact turn through chat with the held turn identity. |
<!-- END GENERATED BLUEPRINT -->

#### Pages

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Pages/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Pages/ -->
| File | Owns |
|---|---|
| `AppToolExecutor+ActionAdmission.swift` | Action resolution, binding, ownership and preview |
| `AppToolExecutor+ActionArguments.swift` | Shared argument binding and normalization |
| `AppToolExecutor+ActionReceipts.swift` | Execute admitted calls and settle receipts with owner observations |
| `AppToolExecutor+AppDoor.swift` | Resolve mounted visible input and route admitted calls, deeds, actions and undo replay |
| `AppToolExecutor+BatchApproval.swift` | Group eligible calls on one card |
| `AppToolExecutor+BatchValues.swift` | Returned-value binding, checks and closing words: one judge for a batch's and a script's `then_say` and for the words a script returns as `say` |
| `AppToolExecutor+Browser.swift` | Browser calls and transient preview |
| `AppToolExecutor+BrowserReads.swift` | Fresh and sense-backed page reads |
| `AppToolExecutor+BrowserSetup.swift` | Chrome status and platform runner |
| `AppToolExecutor+CardVerbs.swift` | Match bound app arguments to handler input and delegate to `PermissionLaw.personDecided` |
| `AppToolExecutor+ChromeControl.swift` | Checked Chrome control and motor receipts |
| `AppToolExecutor+ChromeFields.swift` | `AppToolExecutor`, `resolveChromeTarget`, `chromeFields`, `runChromeFieldsCall`; observed-field batches |
| `AppToolExecutor+ComposerActions.swift` | Read and act on a held composer |
| `AppToolExecutor+DoorBatch.swift` | Apply step-by-step admission, ordered effects, Stop and settlement |
| `AppToolExecutor+DoorPages.swift` | Resolve the current sidebar page, page and item lookup, access and versions |
| `AppToolExecutor+DoorReading.swift` | Direct home engine entry, page/item/find reads and call-fit census |
| `AppToolExecutor+DoorScript.swift` | Run gated scripts, prove closing words, show safe read shapes on TypeError and withhold handles superseded by new steering sources |
| `AppToolExecutor+DoorUndo.swift` | Undo admission and replay |
| `AppToolExecutor+FoldedActions.swift` | Folded execution and preflight; a named ability action's answer is its run's `returned` with the run's receipt (`partRunReceipt`) laid over it |
| `AppToolExecutor+HealthReads.swift` | Doctor and Telegram results |
| `AppToolExecutor+HomeArrive.swift` | One world happening from the admitted caller |
| `AppToolExecutor+InteractionCards.swift` | Card admission, actions and grant settlement |
| `AppToolExecutor+InteractionReceipts.swift` | Shared interaction failures and results |
| `AppToolExecutor+Make.swift` | `AppToolExecutor`; Studio versions, intake and workspace-fenced reply images |
| `AppToolExecutor+MemoryActions.swift` | Memory owner and checked rewrite actions |
| `AppToolExecutor+MyQueue.swift` | `runMyQueue`; Exact-id intentions, watch reporting, schedules, habits and closure receipts |
| `AppToolExecutor+Notifications.swift` | Notification and chat post effects and receipts |
| `AppToolExecutor+PagePresentation.swift` | Present held pages and their read evidence |
| `AppToolExecutor+PaneLook.swift` | pane.look: the agent's own pane (or kept page, or a pane pane.show only tried) drawn by the window process apart from every window and handed to the turn as an image the way a look's pixels are, with its words, the surface and width it was drawn at and, for a live pane, the window's one presentation of it (the same a show and a room answer with), else whether the user has it on screen; a closed pane a show brings back is not drawn, and the answer says how to bring it back; no window, no drawing |
| `AppToolExecutor+PaneRead.swift` | pane.read: the pane's declaration as a value (what pane.show last accepted, with its revision; a closed one kept until closed, or one not back since launch, from its ask, said so; no declaration needs a window) and what each view in the agent's pane holds now: a source that failed to load or play, said as the window holds it, and for each live page what it shows now as the window process holds it (the address it is on after the user's clicks, its title and the text in its viewport, from one snapshot of the page the pane was admitted with), or why it could not be read (refused, not seen, an earlier source still in the window, failed); every field and the words built from the same values through the redactor browser.read_text uses, an address's user and password dropped; marked as web content; with no window, the views are said unread beside the declaration |
| `AppToolExecutor+PaneRoom.swift` | The room pane.room reads and pane.show and pane.hide answer with: the pane's own window frame as applied, each display's visible frame, the HUD's panes, every pane window of the agent's and the frontmost app's windows (name and frame), as fields and one plain paragraph, and the rule for place, x, y, width and height; hud.set: the HUD chat and layout lock through the window, and the standing choices saved in the preferences with no window needed: the panes' until (`pane_until`, turn or closed) and the HUD's glass (`glass`, a `GlassLook` or default), hud.set saying the glass as saved and pane.room as the window resolved it (whether Reduce Transparency draws it solid included), with its measured contrasts; a show's answer saying whether its height settled to the revision it showed, or why not; a show's answer saying the window's one presentation of the pane (`presentation`) and a room's saying each pane this conversation holds (`presentations`), in the window's words, from the presentation it has mounted, never a guess from the mode; a glass argument read once (`glass`); pane.room also says which panes kept until closed did not come back, and this conversation's closed panes a show brings back |
| `AppToolExecutor+PartRun.swift` | Part admission, previews, stopped-run checkpoints from the private journal, Desk reservations and settlement |
| `AppToolExecutor+Photos.swift` | `AppToolExecutor`, `runPhotosRead`; Read-only PhotoKit metadata and permission remedies |
| `AppToolExecutor+QuietMind.swift` | Owner previews precede bootstrap and effect callbacks |
| `AppToolExecutor+QuietSelfAdmin.swift` | `AppToolExecutor`, `performMacSelfAppRoute`, `behind`, `quietPosture`, `freshQuietPosture`; posture |
| `AppToolExecutor+RecordRead.swift` | Scoped history pages with indexed dispatch action filtering and forward review of committed trace evidence for an open assignment |
| `AppToolExecutor+RepairRelease.swift` | Explicit release of owed repairs and turn reconciliation |
| `AppToolExecutor+RepairReport.swift` | Accept a helper or scheduled run's blocker through RepairOwed |
| `AppToolExecutor+ScriptHost.swift` | Bind an app turn to the script host |
| `AppToolExecutor+SenseMake.swift` | `AppToolExecutor`; Author captured material under owner-off authority |
| `AppToolExecutor+Senses.swift` | Gated corner reads and in-turn acts |
| `AppToolExecutor+ToolSchemas.swift` | `AppToolExecutor`, `appToolSchemas`, `modelSchemas`; the agent's hand, kept across launches in `chat/hand.json` and drawn again when One Door's kept-hand rule does not keep it |
| `AppToolExecutor+TurnPlan.swift` | Bind plan edits to the caller's live turn and refresh its face |
| `AppToolExecutor+TurnRecord.swift` | `turn.record`: the record the turn faces' projection keeps of a turn (by default the calling turn, else the one named), read whole with the time it was read (its declared plan kept out of the conversation's saved receipt, wherever in an `app` call's answer, a batch's receipts included, a turn record stands), or refused when the app holds no record of that turn (or, in a turn an untrusted peer steers, when it is another conversation's) |
| `AppToolExecutor+UnfinishedFace.swift` | A fixed face a pane.show refused as bad_face, held on its turn by the pane's id with the title, reads, keys, until and glass that call gave (`UnfinishedFaces`, a turn part `TurnDispatchClosure.withTurn` makes for its own turn id and clears when that turn settles); the refusal names the repair call (dry when the refused call was dry), and the same pane.show with repair {at, value} or a list of them (at a path as a fault names it, value null removing a key or item that is there) mends that held face at the door, before the script credential check, and shows it through the ordinary show, nothing published until it draws; a repair that cannot reach its path changes nothing held, a mended face refused again is held in its place, a repair with no held face says so, and a show of a face or code under that id that succeeds lets the held face go |
| `AppToolExecutor+UpkeepTarget.swift` | Read and check the target for app upkeep |
| `AppToolExecutor.swift` | Composition, presentation binding and platform entry |
| `AppToolPresentationBinding.swift` | A turn’s attached host and presentation |
| `BrowserToolPlatformPort.swift` | Platform browser operations |
| `ChatToolInvocation+AppExecution.swift` | Held execution and interaction wait |
| `ChatToolPlatformPort.swift` | Platform chat adapters |
| `ChromePageText.swift` | `ChromePageText`, `VisiblePageText`, `project`, `rows`, `next`, `contentVersion`; shared text, rows and versions |
| `DoorNotesSnapshot.swift` | Script-owned inbox snapshot and nested batch versions, handed through `AppActionExecution` |
| `DoorPageAccess.swift` | Declare page read access |
| `ExistingCornerReadOperation.swift` | Held corner-read context |
| `ExistingCornersReaders.swift` | Resolve source addresses and check read evidence |
| `ExistingCornersSourceProvider+NativeReads.swift` | Gated corner reads and observations |
| `NativeChromeNews.swift` | Chrome watch lifecycle and sense news |
<!-- END GENERATED BLUEPRINT -->

#### Approvals

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Approvals/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Approvals/ -->
| File | Owns |
|---|---|
| `ApprovalActionText.swift` | `ApprovalActionText`: approval action/reason presentation; original arguments remain execution authority |
| `ApprovalChatCards+Interactions.swift` | Conversation mirrors and Telegram receipts read the matter's doors; every answer settles the origin |
| `ApprovalChatCards.swift` | One mirror writes the ask's card in the user's conversation when owed, then accepts the door with the row |
| `ApprovalExecution+ApprovedTurn.swift` | Approved effect turn constructed from its host context and resolution envelope. |
| `ApprovalExecution+Browser.swift` | Retain returned browser outcomes until receipted. |
| `ApprovalExecution+Connectors.swift` | Connector approval replay and verified execution |
| `ApprovalExecution+Reconciliation.swift` | Approval execution reconciliation and Desk settlement |
| `ApprovalExecution+Replay.swift` | Exact chat tool approval replay interpretation |
| `ApprovalExecution+Settlement.swift` | Provenance checks precede spend; receipts precede continuation. |
| `ApprovalExecution+Subjects.swift` | Domain outcomes feed shared settlement. |
| `ApprovalExecution.swift` | Shared tap or user-message authority; approval execution retains outcomes until receipt settlement |
| `ApprovalInboxInjectionApprovalVerifier.swift` | Verify exact injection approval against the inbox |
| `ApprovalLoadFailurePresentation.swift` | Explain a failed approval read with the retained row count |
| `ApprovalNotificationDelivery.swift` | Approval observation delivers conversation cards; ForPerson owns the inbox reading and owed doors |
| `ApprovalRequest+Recovery.swift` | Project retained approval decisions and recovery routes |
| `ApprovalTransactionEffects.swift` | Host effect port for approval execution and approved replay. |
| `ApprovalsFacade.swift` | Publish checked approval reads and compare and settle decisions |
| `AutonomyGate.swift` | Resolve Trust and file approval requests |
| `DeskClickApprovalFiler.swift` | Package-scoped local-click approval filing under `ApprovalTransactions` |
| `ICloudChatFileAccessPolicy+ApprovalJSON.swift` | Core JSON projection of the phone chat file-access ceiling. |
| `InboxCardActions.swift` | Inbox actions change the matter's reading; putting away an open ask first declines through its resolver |
| `MacChatTurnApproval.swift` | canonical turn approval projection, card visibility and inline authority state |
| `MemoryApprovalTransactions.swift` | `MemoryApprovalTransactions` enum; `applyResolvedKindBackfill`, `stageKindBackfillIfNeeded` |
| `NativeAgentChatApprovalFiler.swift` | File chat approval requests and retain exact peer attribution. |
| `REMLessonOrigin.swift` | `REMLessonOrigin`; Idempotent origins preserve source disclosure. |
| `Turn+Approvals.swift` | `ApprovalResolutionProvenance.resolvingTurn`: tap envelopes; message records recreate no user authority |
<!-- END GENERATED BLUEPRINT -->

#### PersonDelivery

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/PersonDelivery/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/PersonDelivery/ -->
| File | Owns |
|---|---|
| `AttentionDelivery.swift` | Define attention delivery intent |
| `AttentionDeliveryPorts+EngineDelivery.swift` | Connect phone and engine attention delivery |
| `AttentionDeliveryPorts.swift` | Host ports classify delivery; phone receipts never imply acceptance |
| `AttentionOrigin.swift` | Carry the source attribution for an attention delivery |
| `AttentionOutcome.swift` | Carry the observed transport result of attention delivery |
| `AttentionRouter+HeldDelivery.swift` | Release ForPerson's owed deliveries; retain failed observation results |
| `AttentionRouter+Policy.swift` | The user's door rules: paired phone, originating thread, Mac while the user is there; quiet hours |
| `AttentionRouter+RequestedResults.swift` | Direct and recovered private helper reports share one checked delivery per run. Requested results and person notifications acknowledge after acceptance |
| `AttentionRouter.swift` | Reserve attention deliveries and private helper reports in flight and settle their outcomes |
| `AttentionSurface.swift` | Define eligible attention delivery surfaces |
| `NativeAgentEngine+NotificationActions.swift` | `NativeAgentEngine.handleNotificationAction`; Authenticated native response admission |
| `NativeAgentNotificationActions.swift` | Handle notification responses and copy callback values |
| `NativeAgentNotificationPostResult.swift` | `NativeAgentNotificationPostResult`: confirmed native delivery fields |
| `NativeAgentNotificationRoute.swift` | Define notification route, Desk handle and card keys |
| `NativeAgentNotifications+MemoryReview.swift` | Post memory review notifications through the native notification owner |
| `NativeAgentNotifications.swift` | Post Mac notifications and settle callbacks, authorization and shutdown |
| `NativeAgentScheduledProactiveScan.swift` | Checked source opportunities; ProactiveScanArguments owns admission and execution |
| `NotificationDefaults.swift` | `NotificationDefaults`; Shared title resolution. |
<!-- END GENERATED BLUEPRINT -->

#### BackgroundWork

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/BackgroundWork/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/BackgroundWork/ -->
| File | Owns |
|---|---|
| `AssistanceCardContent.swift` | Assistance content supplied to background work |
| `BackgroundWorkLease.swift` | `BackgroundWorkLease` actor; persisted window claims and release of the holder’s newest unused claim |
| `BackgroundWorkNotificationPort.swift` | Attention notification dependency for background work |
| `BodyNotice.swift` | Publish and resolve one ordered body-notice episode |
| `BodyReport.swift` | Fatal-signal/process-exit logging into the lives record `BodyReport` reads |
| `DataRootDiskHygiene.swift` | Measure disk use and classify storage residue |
| `DataRootDiskHygieneCheck.swift` | Record daily disk accounting completion, or its partial reading, after handling its notice |
| `DeskNotifyRunner.swift` | Arm Desk and live matter changes before startup reconciliation; release owed doors at quiet-window end and settle Desk notices and nags |
| `DiskHygieneReport.swift` | Measured disk use, offenders and per-owner read failures |
| `EngineBackgroundWorkHost.swift` | Platform effects supplied to resident background work |
| `EngineBackgroundWorkPort+MaintenanceParts.swift` | Effect-free authored maintenance words, deadlines and trigger choices |
| `LoopRestartOutcome.swift` | Reported outcome of a maintenance loop restart |
| `MaintenanceBackgroundWork+Doctor.swift` | Register Doctor and publish or resolve its notice episodes |
| `MaintenanceBackgroundWork+LoopRestart.swift` | Reload maintenance loops and resolve restart failures |
| `MaintenanceBackgroundWork+OffDiskBackup.swift` | Register protected off-disk backups |
| `MaintenanceBackgroundWork.swift` | Compose maintenance and settle guarded reclamation |
| `MaintenanceBackgroundWorkPort.swift` | Maintenance, storage and backup effects |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for BackgroundWork diagnostics |
| `UnattendedWork.swift` | Read checked Trust for unattended work; report admission from `PermissionLaw` |
<!-- END GENERATED BLUEPRINT -->

#### ChatSessionWork

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Conversations/History/`

Start with `SessionHistoryMessages` for replay admission and
`SessionHistoryTail` for the retained window. The
[conversation context contract](conversation-context-history.md) owns the
input budget and history fitting.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Conversations/History/ -->
| File | Owns |
|---|---|
| `ChatHistoryIndex+Day.swift` | Tally daily speech and routes by conversation from the existing history index |
| `ChatHistoryIndex.swift` | Hash shared transcript rows for search and stream SQLite projections and receipts back in manifest order |
| `ChatHistorySearchRow.swift` | Persisted transcript row indexed for history search |
| `ChatHistorySessionMetadata.swift` | Shared session metadata value |
| `ConversationSearch.swift` | Canonical conversation ranking, saved-result readers and cause-preserving message index |
| `HistoryChatMessage.swift` | Retain the checked row's date and contact classification, and compute its replay shape and rendering on demand |
| `PriorChatSession.swift` | Participant-bound previous conversation lookup for transcript recall. |
| `SessionHistoryMessages.swift` | Project the held slice into adjacent roles and shared delivered identities. Measure individual rows in their replay form only for a budget cut |
| `SessionHistoryPromptRenderer.swift` | Share each row's shape across lineage and replay, resolve contact names at reading, render earlier leads and recall the user's last exchange outside the mind stream. Whole-input-cache routes also send the live user row in replay form |
| `SessionHistoryReader+SearchHits.swift` | Reuse exact hits from one script's search page while the authorized transcript revision holds |
| `SessionHistoryReader.swift` | Match exact live row bytes for replay, search evidence and admitted prefixes, preserving provenance and damage evidence |
| `SessionHistoryTail.swift` | Locate the held whole-turn boundary before projecting messages. Compute half-budget checkpoints and final release only when the request needs a cut |
| `SessionMessageProvenance.swift` | Preserve session-message identity, location and provenance |
| `SessionStrand.swift` | `SessionStrand`: the user's conversations as one lineage; another conversation gives only whole exchanges of one run, spoken and answered at the user's own door, and the mind stream gives the agent's own worded thoughts, woven in the order they settled; the lineage carries only the exchanges whose runs reach the model |
| `TranscriptSearch.swift` | `TranscriptSearchDocument`, `TranscriptSearch` |
<!-- END GENERATED BLUEPRINT -->

#### Mind

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mind/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mind/ -->
| File | Owns |
|---|---|
| `ArtifactContext.swift` | Score and project historical artifact evidence |
| `ArtifactFindArgs.swift` | Declared arguments for `ArtifactFindArgs` |
| `CommitMemoryArgs.swift` | Declared arguments for `CommitMemoryArgs` |
| `ContextExpandArgs.swift` | Address an exact context item |
| `ContextExpandRoute.swift` | Route exact context expansion under its held call |
| `ContextLookupArgs.swift` | Declared arguments for `ContextLookupArgs` |
| `DreamDiaryReadArgs.swift` | Declared arguments for `DreamDiaryReadArgs` |
| `ForgetMemoryArgs.swift` | Declared arguments for `ForgetMemoryArgs` |
| `GetPersonaDocArgs.swift` | Declared arguments for `GetPersonaDocArgs` |
| `InnerStateArgs.swift` | Declared arguments for `InnerStateArgs` |
| `InnerStateProviding.swift` | Injected read port for inner-state evidence |
| `MemoryActions+Memory.swift` | Register recall, commit, graph and proposal actions |
| `MemoryActions.swift` | Register inner-state actions |
| `MemoryCuration.swift` | Checked memory curation and its outcomes |
| `MemoryProposalReviewArgs.swift` | Declared arguments for `MemoryProposalReviewArgs` |
| `MemoryProposalsPendingArgs.swift` | Declared arguments for `MemoryProposalsPendingArgs` |
| `PersonaAppendSectionArgs.swift` | Declared arguments for `PersonaAppendSectionArgs` |
| `PersonaReadArgs.swift` | Declared arguments for `PersonaReadArgs` |
| `PersonaRestArgs.swift` | Declared arguments for `PersonaRestArgs` |
| `PersonaWriteArgs.swift` | Declared arguments for `PersonaWriteArgs` |
| `RecallMemoryArgs.swift` | Declared arguments for `RecallMemoryArgs` |
| `RecentTraceSummaryArgs.swift` | Trace selectors for events, receipts, scoped calls and usage |
| `ScratchpadReadArgs.swift` | Declared arguments for `ScratchpadReadArgs` |
| `SearchKGArgs.swift` | Declared arguments for `SearchKGArgs` |
| `ToolDispatcher+ArtifactContext.swift` | Assemble an artifact search reply |
| `ToolDispatcher+ContextExpand.swift` | Execute a checked context expansion route |
| `ToolDispatcher+ContextTrace.swift` | Shared scope resolution for events, receipts and kept calls, page access checks and validated script selections |
| `ToolDispatcher+DreamDiary.swift` | `ToolDispatcher`: `impl_dream_diary_read`, `dreamDiaryEntryJSON` |
| `ToolDispatcher+InnerState.swift` | Read and project inner-state evidence, including retained axis:word history |
| `ToolDispatcher+KnowledgeGraph.swift` | `ToolDispatcher`, `impl_search_kg`, `kgSeenDate`; partial search preserves causes |
| `ToolDispatcher+MemoryCommit.swift` | Commit, correction, agreement and trace evidence |
| `ToolDispatcher+MemoryCuration.swift` | Execute admitted memory curation |
| `ToolDispatcher+MemoryProposalReview.swift` | `ToolDispatcher`: `impl_memory_proposals_pending`, `impl_memory_proposal_review` |
| `ToolDispatcher+MemoryRecall.swift` | Eligibility, recall projection and paging |
| `ToolDispatcher+Persona.swift` | `ToolDispatcher`; persona reads and writes through mind; build and route owners |
| `ToolDispatcher+TraceCalls.swift` | Landed calls by action, optional conversation and cutoff. Untrusted steering cannot read kept arguments |
| `ToolDispatcher+WorkContext.swift` | `ToolDispatcher`: `impl_work_context`, `workContextDeskItem`, `boundedWorkContextValue` |
| `WorkContextArgs.swift` | Declared arguments for `WorkContextArgs` |
<!-- END GENERATED BLUEPRINT -->

#### Execution

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/ -->
| File | Owns |
|---|---|
| `AgentMade.swift` | `AgentMade`: what the agent's own creates made and no removal has taken away, so removing one is undoing its own act |
| `BodyFelt.swift` | `BodyFelt`: the one body line a turn carries for deviations the agent's turns have not been told and told faults a real pass cleared, and its said-memory |
| `DelegatedCampaignGuidance.swift` | `DelegatedCampaignGuidance`; Delegated campaign guidance; Trust retains authority |
| `ModelRound.swift` | Adapt provider movement to the model round kernel's stream |
| `ModelRoundKernel.swift` | Fit resident and helper rounds, stream prose and bound each unfinished call before dispatch |
| `NoEffectsTurnHost.swift` | Effect-free host profile shared by turn program calls |
| `ParallelToolDispatch.swift` | `ParallelToolDispatch`; `isParallelSafe` |
| `PersistedToolReceipt.swift` | `PersistedToolReceipt.project`; `TurnEngine.landedEffect` |
| `PersonParkedCalls.swift` | `PersonParkedCalls`: the cards a call the user decided waits on, so the call resumes as the user's when the user answers |
| `ProviderToolNameMap.swift` | `ProviderToolNameMap`: stable provider-safe tool aliases with reverse mapping to canonical dispatch names |
| `TextMarkerCodec.swift` | `TextMarkerCodec` struct; `calls`, `throughLastMarker` |
| `ToolCallCodec.swift` | `ToolCallCodec`; Offered wire grammar; dispatch stays with the loop |
| `ToolLoopSupport.swift` | `ToolLoopTraceObservation`: retained loop evidence |
| `Turn+DispatchCancellation.swift` | Hold the dispatch cancellation flag on its turn |
| `Turn+Runtime.swift` | `Turn` holds runtime state; `ChatTurnWork` holds operation dependencies and LLMCall refinement |
| `TurnAssembly.swift` | The resident agent reads a hypothetical opening through shared context preparation, with a call-local persona and bounded text |
| `TurnCallWriting+Streaming.swift` | Project a streaming tool call into its displayed name and input |
| `TurnContext.swift` | Prepared turn input, reach and agent-now cursor |
| `TurnDispatchClosure.swift` | `TurnDispatchClosure.withTurn` settles dispatch coverage, observations, unfinished faces and the turn's Codex reader after deferred work or abandonment, even on Stop |
| `TurnEngine+AfterReply.swift` | Retain private work until the reply releases or abandons it |
| `TurnEngine+AfterTurn.swift` | Record owed turns and queue interpretation with sense reads and dispatch count |
| `TurnEngine+CameToMind.swift` | `TurnEngine.cameToMind(after:turn:held:sessionId:surface:)`: non-preview lines first met (`FamiliarLines`) form a moment; the recorder's dispatch predicate excludes previews before familiarity and recall; memory reads delivered whole are held on the prepared turn first, and a nonempty exact-id read of a source the turn may read is a pursuit when live recall is allowed, evidenced by its own dispatch receipt; successful folded and wrapped owner results form the moment alike; standing agreements the moment meets come before ranked memory in two slots a round and four a turn, never what the turn holds or read, when live Trust permits recall at delivery, traced as `mind.came_to_mind`; a lived moment from an exchange carries the `chat.message` pointer (session and message) to read it |
| `TurnEngine+ContextAttention.swift` | Read attention evidence and admit recall for the context build |
| `TurnEngine+ContextPacket.swift` | Assemble context flow, persona and tool catalog, then rank app parts alongside packet rendering and recent life |
| `TurnEngine+ContextPreparation.swift` | Share the context clock and trace across preparation and close the final summary |
| `TurnEngine+ContextRecall.swift` | Read query embeddings, user memory core and recalled memories |
| `TurnEngine+ContextSnapshot.swift` | Trace opening-request measurements and render bounded context snapshots |
| `TurnEngine+Continuation.swift` | Admit, resume and settle a retained turn continuation |
| `TurnEngine+CurrentTurnFacts.swift` | Parallel facts; the last clean thought and body lead every turn's inner stream, then a revision the user made of the agent's words (`UserEye`) on the user's own turn |
| `TurnEngine+DeterminedReads.swift` | Follow exact determined reads and record repeated receipts |
| `TurnEngine+DispatchBookkeeping.swift` | Join dispatch bookkeeping on success, failure and Stop, skipping the user-row search for a confirmed hidden input at the same revision |
| `TurnEngine+DispatchRound.swift` | Collect whole results for attention and helpers, sharing repeated argument forms only in the model's script receipt |
| `TurnEngine+DispatchSettlement.swift` | Retain execution, write checkpoints and settle even on Stop |
| `TurnEngine+EpisodicContext.swift` | Person continuity, lived recall, private choices and recent acts with verified standalone bridge inspections kept out of conversation |
| `TurnEngine+EpisodicStanding.swift` | The changes that stand inside a failed or unknown act, each named once by its outermost standing receipt; the one walk that finds outermost standing receipts |
| `TurnEngine+Intentions.swift` | Check the audience once, then read Desk for waking steps and the queue visible to this turn |
| `TurnEngine+SessionHistory.swift` | Assemble checked transcript history held at the route's boundary before anything reads what it carries, bounded replay and its trace evidence |
| `TurnEngine+StemEffects.swift` | `TurnEngine`: `drive` (the stem's loop: runs the agent's turn part's effects, hands it each event with each result's declared effect (and, for a round's one deed whose call asked for `then_say` or one script whose returned `say` stands, its standing words as `say`), logs at every host-call boundary; the agent's own `app` calls run once as their own dispatch round through the same door and gates, and a turn may act or end before any model call; the turn returns at `reply.end` and `after`, and nothing of the agent's runs after it); after each tool round a familiar sequence of reads, landed work or a repeated call can put `practice` on the last result once a turn, traced as `practice.keep`; a `provider_failure` event carries the failure's code, work state and whether repair is owed, and an empty completion is counted as its event is recorded. A draft correction carries its size across restart |
| `TurnEngine+StemModelRound.swift` | Open, stream and settle a model round with one checkpointed correction for an oversized draft |
| `TurnEngine+StemOpening.swift` | Open the turn and resume its checkpoint with saved receipts, arrival facts and any consumed draft correction before committing delivery |
| `TurnEngine+StreamingToolLoop.swift` | `TurnEngine`: `executeContinuationTurnBody` (the stem's loop: opens the agent's turn part and its `TurnStem` (`TurnEngine+StemOpening.swift`), drives the stem (`TurnEngine+StemEffects.swift`, `TurnEngine+StemModelRound.swift`) and settles the part's run); `practiceRoutes` and `practiceSignal` recognize familiar hand work, completed reads and distinctive openings of successful ability runs; `joinedProse`; `took` is the after-turn line, and each part called records its rounds |
| `TurnEngine+ToolLoop.swift` | Prepare offered-call dispatch, queue stopped runs and settle replies and waits |
| `TurnEngine+TurnReach.swift` | Render frozen packet news and memory receipts by atom ID, withheld-context notices and exact delivery credit |
| `TurnEngine.swift` | TurnEngine actor dependencies and retained task lifetimes |
| `TurnEngineError+ProviderFailure.swift` | Expose typed provider-failure evidence from turn errors |
| `TurnEngineError.swift` | Typed turn failures and their recovery evidence; `beforeWork` is the cause of a turn that stopped before anything was sent |
| `TurnEngineResult.swift` | Completed output, dispatch evidence and counters |
| `TurnLifecycleFirstOutputGate.swift` | Claim first output once |
| `TurnLifecycleTelemetry.swift` | Emit payload-free lifecycle milestones and elapsed time |
| `TurnObservation.swift` | Turn observations and one evidence-only helper report correction |
| `TurnProgram+Recovery.swift` | Validate the saved turn log and pair starts with calls and results since the last resume |
| `TurnProgram.swift` | Hold the installed turn program, step, replay and repair it within its bounds |
| `TurnQuietHoursWindow.swift` | Read local quiet hours with checked input |
| `TurnRoundEvents.swift` | Order provider movement and readable arrivals in one stream |
| `TurnStem.swift` | `TurnStem`: one turn's living state, which the stem's stages read and write from the opening to the settlement: its inputs and part, and its mutable state grouped by owner (`Wire`, what goes to the model, with `seeded`/`reseed`; `Owed`, deliveries owed once the model reads them; `Voice`, the agent's words as they stream and are kept, with `retainProse`; `Tally`, the turn's measure); the user's turn is measured as it goes (model rounds, its own calls' tokens, minutes, the longest stretch of one round's calls repeated for `took`) |
| `TurnStreamEvent.swift` | Carry transient stream events and terminal turn results |
| `TurnToolResultPointers.swift` | Keep the prepared messages and their size together through fitting. Replace only overflowing tool results with pointers to their exact retained bytes |
| `TurnWeigh.swift` | Invoke checked CPU weighing and read its shipped seed |
| `UserEye.swift` | A revision the user made of the agent's words is held for its next turn in that conversation as one line in its inner stream. Only the revision shown is stamped on provider acceptance |
<!-- END GENERATED BLUEPRINT -->

#### Cognition

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/ -->
| File | Owns |
|---|---|
| `CapsulePreviewInfo.swift` | Identify the cognitive capsule preview's source |
| `CaringReceiptLog.swift` | Read and amend checked caring receipts |
| `CognitionViewFacade.swift` | Read and control cognition, diary and context health |
| `CognitiveAffectState+Validation.swift` | Validate checked affect values for observatory reads |
| `CognitiveBackgroundLoops.swift` | Run cognitive maintenance and replay work |
| `CognitiveBridgeCapsuleSummary.swift` | Summarize the bridge's cognitive capsule |
| `CognitiveDoctorRead.swift` | Hold checked cognitive Doctor evidence |
| `CognitiveMicrocycleTelemetry.swift` | Record microcycle timing and outcome counts |
| `CognitiveObservatoryDetail.swift` | Hold a detailed observatory snapshot |
| `CognitiveTransientStateClearOutcome.swift` | Report clearing transient cognitive state |
| `EventDeadlinePhysiology.swift` | Observe ordered file, store and deadline signals for the body and root |
| `FieldRepairPart.swift` | Hold a field repair's call and settle its result |
| `GrowthWeekFace.swift` | Read weekly Growth evidence for its page |
| `LivingAttentionPolicy.swift` | `LivingAttentionPolicy.organismNeedsAttention`; Desk owns attention for work that needs the user. |
| `NativeCognitionRuntime+AssociationRejection.swift` | Reject exact memory associations after authority checks |
| `NativeCognitionRuntime+Attention.swift` | Admit committed attention, serialize weighing, ignite thoughts and settle sleep; a dream opens its thought without waking the mind |
| `NativeCognitionRuntime+BodyContinuity.swift` | Restore and persist checked organism continuity |
| `NativeCognitionRuntime+BodyEvidence.swift` | Read checked device, provider, memory, dream and approval evidence |
| `NativeCognitionRuntime+CarriedDelivery.swift` | Run habits, deliver fixed words and reconcile their settlements |
| `NativeCognitionRuntime+ConversationGap.swift` | Find conversation-gap candidates and check provenance |
| `NativeCognitionRuntime+Deadlines.swift` | Register and fire coalesced cognition deadlines |
| `NativeCognitionRuntime+DreamThemes.swift` | Read cached dream themes and extract bounded themes |
| `NativeCognitionRuntime+Events.swift` | Admit cognitive events and record intake failures |
| `NativeCognitionRuntime+Expectations.swift` | Refresh the organism's expectation horizon |
| `NativeCognitionRuntime+Lifecycle.swift` | Bootstrap the mind, close admission and settle final saves |
| `NativeCognitionRuntime+LivedMoments.swift` | Journal owed moments, readmit them and reconcile checked reads and settled queue posts |
| `NativeCognitionRuntime+MomentFolding.swift` | Sequence and settle cognition parts, and resume interrupted folds |
| `NativeCognitionRuntime+Notify.swift` | `NativeCognitionRuntime.innerStateReading`. |
| `NativeCognitionRuntime+Organism.swift` | Organism signals, affect updates and debug override receipts |
| `NativeCognitionRuntime+Preferences.swift` | `NativeCognitionRuntime` preferences, checked configuration refresh and onboarding transitions |
| `NativeCognitionRuntime+ProviderEvidence.swift` | Read checked provider-path evidence for the body |
| `NativeCognitionRuntime+ProviderLifecycle.swift` | Observe provider call lifecycle events |
| `NativeCognitionRuntime+ProviderVitals.swift` | Read persisted provider vitals and admit somatic transitions |
| `NativeCognitionRuntime+Pursuit.swift` | Observe Desk work and compare the previous and current readiness of parked steps |
| `NativeCognitionRuntime+QueueCausalRelease.swift` | Release exact causal and news waits with readiness checked against the current items |
| `NativeCognitionRuntime+QueueMoments.swift` | Admit and schedule exact occurrences, carry full assignments and settle verified handoffs without reposting |
| `NativeCognitionRuntime+Readouts.swift` | Read checked cognitive observatory and Doctor evidence |
| `NativeCognitionRuntime+Reflection.swift` | Retain reflection work and settle its receipts |
| `NativeCognitionRuntime+Replay.swift` | Integrate retained replay evidence into cognition |
| `NativeCognitionRuntime+Rhythm.swift` | Track verified-user rhythm and sense when night is due |
| `NativeCognitionRuntime+RunNow.swift` | `MindClockVerb`, `MindClockResult`. |
| `NativeCognitionRuntime+SourceWakes.swift` | Source observations, the live care stories handed to recall and cleared when the mind is disabled or closes, and checked care-movement consumption |
| `NativeCognitionRuntime+StudioCanon.swift` | Admit Studio canon tending and apply its checked decisions |
| `NativeCognitionRuntime+StudioWander.swift` | The hour's presence opportunity, material and wondering inside its ordinary thought |
| `NativeCognitionRuntime+TurnPresentation.swift` | Project cognition for a turn and bind its presentation |
| `NativeCognitionRuntime+Undo.swift` | Admit undo and return its checked receipt |
| `NativeCognitionRuntime+Why.swift` | Read checked explanation evidence and disclose it at its permitted scope |
| `NativeCognitionRuntime.swift` | Hold injected cognition state and its runtime admission |
| `NativeCognitionRuntimeChange.swift` | Describe a cognitive runtime change |
| `NativeCognitionSleepOutcome.swift` | Report terminal substrate, body and journal save outcomes |
| `NativeCognitiveEventFactory.swift` | Construct cognitive events with checked provenance |
| `NativeReflectionRouteStatus.swift` | Report the configured reflection route's readiness |
| `NativeSubconsciousRuntimeState.swift` | Report active subconscious controls |
| `OrganJudge.swift` | `OrganJudge` beat law for the mind's judges; organ names of the clock owners; loop-shaped passes as beats |
| `OrganismContinuityApplyOutcome.swift` | Report the applied continuity state and its outcome |
| `OrganismDebugBodyOverride.swift` | Define debug body scenarios, override state and failure |
| `OrganismSnapshot+Validation.swift` | Validate organism sample freshness and readout bounds |
| `SignedPeerEvidence.swift` | Carry signed peer contact evidence and clamp receipt time |
| `SignedPeerEvidenceStore.swift` | Read and write checked root-scoped signed peer evidence |
| `StudioWanderLane.swift` | The hour's installation, material and Desk projection of its ordinary thought |
<!-- END GENERATED BLUEPRINT -->

#### Connectors

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Connectors/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Connectors/ -->
| File | Owns |
|---|---|
| `AppConnectorActionPlatform.swift` | Perform platform effects for connector actions |
| `AppConnectorStatusPlatform.swift` | Read Mac-specific connector status and grants |
| `ConnectorActionPlatform.swift` | `ConnectorActionPlatform` protocol; `spotlight`, `postMessage`, `macAssistantStatusClient` |
| `ConnectorActionRecord+Statuses.swift` | Check and project connector dispatch status |
| `ConnectorActionRegistry.swift` | Stored connector action registration and dispatch receipts |
| `ConnectorActions.swift` | Shared connector admission, integer input bounds, Codex handoff reads and receipts |
| `ConnectorHealthDecay.swift` | Connector proof freshness and receipt-backed health decay. |
| `ConnectorOAuthRegistry+EntryRead.swift` | Connector registry entry reads under the persistence lock |
| `ConnectorOAuthRegistry.swift` | Registry owner: `mutateConnectorRegistryEntry` |
| `ConnectorProofLedger.swift` | Checked writes and reads of connector proof receipts. |
| `ConnectorReadiness+Face.swift` | Read accounts, secrets and workspace rows and route account effects |
| `ConnectorReadiness+LocalIntegrations.swift` | Read local connector proof and readiness |
| `ConnectorReadiness+Mobile.swift` | Credential-free mobile snapshots and checked mutations |
| `ConnectorReadiness+RegistryRefresh.swift` | Refresh connector workspaces and actions through `LatestRead` |
| `ConnectorReadiness.swift` | Connector snapshots, readiness observation and coalesced EventKit invalidation for Calendar and Reminders watches |
| `ConnectorRecord+Face.swift` | Present connector descriptions, access labels |
| `ConnectorRecord.swift` | `ConnectorRecord`, `ConnectorActionRecord` and descriptor readiness projection |
| `ConnectorRegistryActions.swift` | Workspace registry reads and writes; disconnect intent precedes credential removal |
| `LocalPIMConnectorActions+Authorization.swift` | EventKit read/write grants, permission prompts and wizard status |
| `LocalPIMConnectorActions+Calendar.swift` | EventKit calendar and free-busy reads, title-only projection and exact date bounds. |
| `LocalPIMConnectorActions+CalendarMutations.swift` | Checked EventKit calendar creation, modification and deletion. |
| `LocalPIMConnectorActions+Reminders.swift` | Reminder CRUD; exact IDs; unknown saves and unavailable callbacks stay explicit |
| `LocalPIMConnectorActions.swift` | Shared EventKit grants, checked query flags and Calendar/Reminders refusals |
| `LocalPIMStore.swift` | `LocalPIMStore`: main-actor mutations, queue-confined reads and nonisolated callbacks |
| `MacIntegrationDeliveryActions.swift` | Rooted integration execution with native evidence and shared notification delivery |
| `NativeAgentEngine+ConnectorDispatch.swift` | `NativeAgentEngine.withPartDoor`; Checked connector reads and rooted gated execution |
| `NativeOAuthFlow+Connectors.swift` | `NativeOAuthFlow`: `saveInlineConnector`, a connector card's token save (Slack, Telegram) |
| `NativeOAuthFlow+Slack.swift` | `saveSlackToken` verifies via `SlackWebAPI`; SlackCredentials owns revision-checked publication |
<!-- END GENERATED BLUEPRINT -->

#### ContextFlow

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ContextFlow/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ContextFlow/ -->
| File | Owns |
|---|---|
| `ContextBudgetPolicy.swift` | Resolve model-window budgets for replay, recall and context packets |
| `ContextCompiledProjectionProvider+Verification.swift` | Verify prepared atoms against canonical sources and surfaces |
| `ContextFedRecord.swift` | Publish fed-context evidence in order by data root and session |
| `ContextFlowInvalidationRelay.swift` | Relay invalidations to the attached ContextFlow runtime |
| `ContextStageTrace.swift` | Accumulate repeated context stages before reporting milliseconds, keeping explicit timings and recall outcomes |
| `ContextWindowPolicy.swift` | Context-window readout from the powering model's verified default and the input room it gives. |
| `ConversationPrefixSeeding.swift` | Thought, body, capsule, private choice, then the world; private words stay out of sent evidence; on a whole-input-cache route that live text ends the instructions and the user words go out in their replay form |
| `DerivedPersonaPinInvalidationSink.swift` | Invalidate derived pins when persona sources change |
| `DispatchContextMemoryPressureObserver.swift` | `DispatchContextMemoryPressureObserver`: cancellable shared memory-pressure subscription; ContextFlow retains policy |
| `DocumentExcerpt.swift` | `DocumentExcerpt.selected`; Bounded query-scored passages; absence stays explicit |
| `KnowledgeGraphContext.swift` | `KnowledgeGraphContext`: bounded selectable graph atoms; canonical verification |
| `LazyContextBox.swift` | A turn shares one prompt preparation between its part's reaches and its first model request |
| `LivedMomentContext.swift` | Admit and recheck live stories and steering, reuse exact usable vectors and withhold only cares with damaged evidence |
| `MemoryContext.swift` | `MemoryContext`: canonical records, immutable untrusted-source entities and hashes |
| `NativeContextFlowConfiguration.swift` | `NativeContextFlowConfiguration`: checked modes; absent defaults; invalid unavailable |
| `NativeContextFlowRuntime+QueryEmbedding.swift` | `NativeContextFlowRuntime`: actor-owned joined embeddings and epoch-checked cache |
| `NativeContextFlowRuntime.swift` | Association audience, checked admission, joined lifecycle, health events, drain and provenance |
| `NativeContextMemoryProvenance.swift` | `NativeContextMemoryProvenance.attach`: advisory lookup on the exact lease |
| `NativeContextProjectionText.swift` | Normalize projection text, dates and trigger tokens |
| `PersonaContextFlowProvider.swift` | `PersonaContextFlowProvider`: persona mirrors built from mind, with provenance |
| `REMPinRebuildCoalescer.swift` | Coalesce REM pin rebuild requests |
| `ResidentWorkContext.swift` | Current work and its direct blockers for recall and waking context, without work authority |
| `SentTurnContext.swift` | Persist the exact sent context on the matching transcript row, with the time stamp and origin label its replay keeps and the recent-life lines delivery committed |
| `SessionContextMeasurement.swift` | Size the built request with the route's observed calibration and check its physical input limit |
| `SessionContextRequest.swift` | Size the request from checked history, reuse earlier leads for the same delivered rows within a replay, narrow the lineage to what the replay carries, and hold whole-turn boundaries for the live request |
| `SessionContextRequestBuilder.swift` | `SessionRequestFit.held`: the half-budget boundary the conversation's last request on this route held; fit the already-read replay from it, advancing only past the budget. |
| `StudioContext.swift` | `StudioContext`: bounded journal/canon pointers; judgments stay on demand |
| `UnreadSenseNews.swift` | `UnreadSenseNews`: bounded `news` from `SenseNewsBoard`; verify unread, acknowledge on output |
<!-- END GENERATED BLUEPRINT -->

#### DeviceSync

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/DeviceSync/`

CloudKit chat and notification delivery records become eligible for deletion
after 14 days (`CloudKitDeviceTransport.retentionWindow`). Phone catch-up uses
snapshots bounded to **16 sessions**, the last **80 messages** per session and
the first **6,000 characters** of each message (plus a truncation marker),
subject to a **2 MiB** transcript group budget and transport limits, enforced
by `MacSyncEngine+ChatSnapshots.swift`. Optional attachment previews are omitted
before dropping sessions to meet raw or compressed transport budgets; history
pages likewise omit previews before dropping rows or clipping words to 256 KiB.
Older missed content may remain unavailable
on the phone; Mac transcripts are unaffected.

Phone history pages select checked rows under the transcript lock in
`TranscriptsFacade+Reading.swift`. Only a generation that covers the captured
file goes to the phone. The reader prepares the selected cards, previews
and tool outcomes after releasing the lock. Snapshot encoding,
payload/wire hashing, revision wrapping and file
inspection run off main; main holds lifecycle/publication state and takes finished
values. Snapshot payload clocks describe the state's last change, never a repeated read.
The writer canonicalizes sorted-key JSON and compares its payload digest with the
digest last confirmed by publication before adding its revision envelope. Equal
confirmed digests skip file reads. Older digests supply only local integrity evidence.
The armed file observer owns wire-integrity reconciliation
and invalidates damaged files' digests before repair. There is no per-filename clock
filter. An ineligible publication preserves open skips and leaves changed pages
eligible for retry. Unchanged confirmed state preserves the file and digest metadata
without sending again. Pairing reclaim and integrity repair use the same writer.
Cognition events compare the phone-visible organism
status with `generatedAt` cleared and call plain `writeSnapshots()` only when
that status changes. Experience changes skip snapshot publication when their
mobile projection is equal. Typed mobile producers compare against the committed
phone file through `MobileSnapshotBuilder.state`, at the file's encoded date precision.
The integrity owner names the damaged files it reconstructs from canonical producers;
normal reads cannot treat an unreadable prior copy as an empty state.
An equal state retains every clock, including across app launches;
a changed state advances at least one encoded unit (milliseconds for overview,
seconds for organism's Date codec), preserving newer-wins ordering on the phone.
The phone derives uptime from Health’s `launchedAt`, or `startedAt` in older snapshots.
New encodings include `launchedAt`, `startedAt` and `uptimeSeconds`. Outside a rebuild,
equal health facts reuse the committed bytes if they already carry `launchedAt`.
Trust keeps only a saved policy's date. Telegram retains `observedAt` for equal
state while publishing actual `lastSuccessfulPollAt` evidence; a newer poll is a change.
Health, overview, Telegram and organism publish bare objects. The phone orders overview by `capturedAt`,
Telegram by `observedAt` and organism by `generatedAt`. The status intent dates
organism's `generatedAt`; Mac last-seen still reads transport presence. Unavailable work
carries a reason, not an activity with invented dates, and cannot remove current
phone activities. Age or an omitted row cannot end a work Live Activity; canonical
terminal evidence, opt-out and ActivityKit's ended/dismissed events settle it.
The canonical work activity title is "Working on your message", carrying no
message text to the Lock Screen or Dynamic Island.
The Mac push sender resolves registered activities outside the bounded snapshot
through the same exact experience lookup as the phone's signed work-state action.
It needs no retained pushed content to read settlement; missing or unreadable
evidence leaves that activity unresolved and reports its cause without blocking siblings.
Page snapshots retain their epoch until their face, version,
status, error, owed state or levers change; Diagnostics carries the stable start
time and Privacy's face omits its inventory read clock. The Telegram face omits
the idle poll clock and formats reply/diagnostic source dates absolutely, so a
read alone cannot change its words.

Each approval decision experience reads its computed matter once.

CloudKit inbound chat reserves the authenticated envelope in local
`icloud/chat_transactions` before starting a turn. `iCloudBridge` owns its typed
chat schema and every mutation under the same file lock; completion preserves
reply-session, resend and publication bindings. Recovery rereads the exact
retained publication named by its transaction or an existing delivery receipt.
For a terminal error without a saved reply, `iCloudBridge` must send or durably
retain a signed, publishable error envelope for the request, session, and phone
route before ingress finishes the request.
During metadata drains, device-sync storage remembers checked non-candidates
by full file revision in memory. Pending outcome publications and unreadable
or damaged transactions are read on each drain.
Legacy replies retained before either named them recover by verified correlation
and are linked under their original publication ID.
Terminal writes run through `settle`.
Rejected CloudKit envelopes create no unread local journal or payload copy.
The signed request remains reserved through the admission wait and can reenter
within its request window. The admitted operation claims execution at dispatch.
Once claimed, recovery uses the run owner's terminal evidence.
The forwarder checks `ChatCancelFlag` after session preparation, before starting
the task that can offer the message to an open turn. The execution claim checks
the same Stop owner under the admission row's lock. The phone's saved Stop
fields import into that owner.
Accepted CloudKit actions retain their tasks through actual settlement. Accepted
actions keep their captured ledger directory for completion. An action retired
before dispatch restores only its exact written reservation to `received` at
the captured path, leaving changed rows intact.
Accepted phone turns hold their ingress Stop registration until the forwarder
settles. Signed Stop records named intent through `ChatCancelFlag`, including
for a run that has yet to arrive. Completion markers survive until their
bookkeeping succeeds. The local chat transaction retains the delivery evidence.
The snapshot integrity owner observes exact snapshot files and `snapshot_skips`
before launch reconciliation. Launch checks all retained managed files and retries
skipped groups. Later passes combine changed filenames behind the writer and
verify only those files. A skip-only event checks the ledger without hashing
snapshots. Uncertain coverage requires a whole-set check. Later passes retry
skipped groups when their saved page details change.
Live Activity start reservations retain their
expiry and are retired after a day only when no eligible start or token remains.
Permanent APNs activity-token rejections remove the token without releasing the
start reservation. Mac Integration permissions ride in the core CloudKit snapshot
as a canonical read projection. Generated phone replies carry JPEG previews
sharing the chat record budget. Full image artifacts remain on the Mac, and
failed preview preparation during recovery leaves the reply checkpoint owed.

Mac receive has its own 20-second transport lifetime regardless of push proof,
phone activity or presence publication. Launch, CloudKit push,
wake and network regain also drain incoming work; foreground phone contact
adds the 0.75-second message/control reader. That reader and the push-woken
drain read the phone's bell by ID instead of the query, and every other drain pass reads it before its query; the
[mobile transport contract](mobile_companion.md#transport-architecture) owns it.
Signed foreground or active-talk phone contact supplies observed activity; the
[mobile transport contract](mobile_companion.md#transport-architecture) owns
its beat and foreground receive cadence. Pairing/status reads have one retained
task beside chat fetching so their latency cannot hold the chat drain's slot.
The phone's contact loop also reads signed Mac presence. Connection facts expire
to waiting at `phoneWindow` from the bridge's single contact timestamp, even
while a remote read remains open; snapshot delivery age alone is no stale verdict.
The receive timer owns its sleep and a separate retained drain owns accepted
work through actual exit; teardown cannot reopen its exclusion or let it
rearm an old transport's housekeeping. Subscription registration is retained
and serialized, and metadata callbacks require their exact live query.
Phone-request teardown settles its waiter with an unknown-delivery error and
cancels the send; that send keeps its exclusion until its actual exit.
Mac presence publishes on launch, app activation/deactivation, wake, network regain
and completed conversation edges, with a 240-second renewal after completion.
It does not renew unchanged snapshots. `BackgroundLoops` owns that deadline and
a 300-second due-only reconciliation cadence; the transport owns independent
20-second reads. Start/stop registration
changes are ordered, and late publication cannot update a new lifecycle.
Skipped beats are health-neutral: only a successful current publication can clear
an unresolved presence failure. Missing CloudKit transport, unsettled pairing,
or a phone deliberately paired elsewhere makes publication ineligible, not
failed. Each completion schedules the next protocol renewal; an eligible failed
attempt records its failure without selecting a retry path or a different cadence.
Phone delivery owns a pairing-scoped durable map of unaccepted record identities.
Verified correlated Mac progress/replies/action responses retire that ownership;
messages with no answer use the same signed progress path for acceptance.
No delivery re-signal or confirmation-poll timer runs. Missing transport or reply
evidence stays pending until an actual owner event or cancellation. Failed
no-text terminals retain a stable signed envelope in the chat ledger and complete
their presentation only after transport acceptance. Admission failure preserves queued work and exposes its cause through the
connection owner. Correlated failure replies still require separating retained
action settlement from control traversal; the initial response acknowledges only
the offer.

Phone catch-up runs through the full bridge drain at most once per existing
30-second foreground/talk presence beat, only while owed. Busy drains receive
no beat-driven rerun; the independent 0.75-second message reader starts no status
or cache work. One retained catch-up task leaves chat and presence renewal free
of status latency. Foreground/talk exit cancels it; its actual exit releases
admission. Failed reads retain their actual cause in the sync warning until
complete catch-up or reset, without changing either cadence.

CloudKit operations await their own completion/error, without an app timeout race
or custom SDK resource limit. The Mac has no KVS wake path. Transcript and work-activity
publications enter the existing snapshot writer immediately; its completion owns
the dirty follow-up. Each pass consumes pending face changes at capture and
flushes changed bytes before publication. Later changes queue one follow-up pass.
Faces encode as a complete dictionary or fail that group. The writer uses an
in-memory face digest to skip equal writes.
Desk question-read and publication failures retain pending items and their cause;
replacement publication precedes retirement, while atomic multi-question replacement
still requires a transaction in the matters owner.

`TranscriptsFacade` checks file revision and index acknowledgment around the read. History rechecks after rendering.
Both snapshot passes recheck the assembled transcript group before `MobileSnapshotBuilder` encodes it.
The builder reuses compressed group statuses for equal committed bytes and disk
stamps. The face and chat budget checks share the same exact-byte encoder memo
as publication. Settled overview values and checked routing
preferences reuse their last encoded bytes when their inputs are equal.
`VolumeIO` reads the local snapshot cache. The writer awaits the physical commit and checks its lifecycle.
`CloudKitDeviceTransport` on the Mac sweeps chat and notification delivery
records whose server modification dates are older than 14 days.
`MacSyncEngine` caps catch-up snapshots at 16 sessions and clips message text
after 6,000 characters, adding a truncation marker. It omits optional
attachment previews before dropping sessions to meet the raw budget.
`MobileSnapshotBuilder` applies the same order for the compressed budget.
`MacSyncActionRouter` drops previews before dropping rows or clipping text
to fit a 256 KiB history response. See [Mobile companion](mobile_companion.md)
for the snapshot row and group limits.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/ -->
| File | Owns |
|---|---|
| `APNSSender+Delivery.swift` | Transport-owned APNs fan-out, per-target receipts and confirmed token retirement. |
| `APNSSender+Readiness.swift` | Checked pairing, registration and optional APNs configuration. |
| `APNSSender.swift` | One APNs sender actor owns bounded transport, credential state, JWT reuse/expiry, rejection holds and signing |
| `ChatDeliveryReceiptStatus.swift` | Saved outbound receipt vocabulary, including pre-dispatch refusal, and delivery confirmation. |
| `DeskNeedsUser.swift` | One Desk question per occurrence of an item's wait on the user, read whole from the experience store; wording changes refresh it, the user's answer holds for the rest of that wait, and the wait ending or the item leaving the Desk closes it |
| `DeviceSync.swift` | Canonical-root phone runtime composition and Desk attention delivery. |
| `DeviceSyncStorage+OwedOutcomes.swift` | Retained phone outcome scan and revision-checked read cache. |
| `DeviceSyncStorage.swift` | Serial phone storage work and retained outcome-read state. |
| `EngineDeviceSyncPlatform.swift` | Platform-supplied Mac effects for phone requests |
| `EngineICloudIncomingTurnPort.swift` | Admit and settle incoming CloudKit turns |
| `MacPhoneRequestChannel.swift` | Authenticated phone-request results; a late answer to an issued request returns once with its photo kept. |
| `MacSyncActionRouter+ChatHistory.swift` | `MacSyncActionRouter`, `chatHistoryPage`; Generation-bound history. |
| `MacSyncActionRouter+Face.swift` | Bounded phone Face reads and action responses. |
| `MacSyncActionRouter+Helpers.swift` | `MacSyncActionRouter`: `helpersAction` |
| `MacSyncActionRouter+Inbox.swift` | Signed Inbox and approval responses with canonical mutation and readback. |
| `MacSyncActionRouter+Notifications.swift` | Phone push registration and exact work-activity state and registration. |
| `MacSyncActionRouter+Table.swift` | Element-scoped phone Table mutations and checked owner readback. |
| `MacSyncActionRouter.swift` | Signed paired-phone action dispatch, session control and selection responses. |
| `MacSyncEngine+ChatSnapshots.swift` | Bounded phone session index, pins and transcript reads at the pass revision. |
| `MacSyncEngine+Helpers.swift` | `MacSyncEngine`: `startHelpersSnapshotObservation`, `helpersSnapshotData` |
| `MacSyncEngine+Inbox.swift` | CloudKit actions use ledger admission, replay, recovery and settlement. |
| `MacSyncEngine+Lifecycle.swift` | `MacSyncEngine`, `start`, `stop`; Local CloudKit projection roots; one snapshot lifecycle. |
| `MacSyncEngine+LiveTurns.swift` | `MacSyncEngine`: `startLiveTurnRelay`, `stopLiveTurnRelay` |
| `MacSyncEngine+Security.swift` | Pairing verification gates signing; bounded signed responses settle ledger outcomes. |
| `MacSyncEngine+SnapshotFaces.swift` | Face change capture and reuse inside the owning snapshot pass. |
| `MacSyncEngine+SnapshotFiles.swift` | Revisioned wire bytes, checked file commits, publication and staleness accounting. |
| `MacSyncEngine+SnapshotFreshness.swift` | Manifest-derived stale-page accounting and group build outcomes; cancelled reads remain unavailable |
| `MacSyncEngine+SnapshotProjections.swift` | Phone source reads and projections of work, Inspector and runtime state. |
| `MacSyncEngine+Snapshots.swift` | Revision-fenced phone snapshot pass orchestration and shared pass accounting. |
| `MacSyncEngine+Storage.swift` | `MacSyncEngine`, `DeviceSyncStorage`; Checked replay/digest and ledger storage. |
| `MacSyncEngine+Telegram.swift` | `MacSyncEngine`: `telegramSnapshotData` |
| `MacSyncEngine+WorkActivity.swift` | `MacSyncEngine`, `startWorkActivityObservation`, `requestWorkActivityPublication` |
| `MacSyncEngine.swift` | Snapshot/inbox lifecycle state; durable scoped Stop and active phone turns. |
| `MacSyncInboxAction.swift` | Shared `InboxAction` alias and checked remote message/transaction filename identities |
| `MacSyncMobileNotificationRelay.swift` | Sole registration writer; immutable publication intents keyed by the canonical event |
| `MacSyncSnapshotIntegrity.swift` | Checked integrity reconciliation of files in the phone snapshot manifest. |
| `MemoryProposalRecord+Mobile.swift` | Encode memory proposals for the phone |
| `MobileInbox.swift` | Inbox rows projected into the phone snapshot format. |
| `MobileNotificationDeliveryReceipt.swift` | CloudKit alert receipts; optional APNs wakes never prove display. |
| `MobileSnapshotBuilder.swift` | Bounded mobile projection encoding and signed Desk Table drawings. |
| `MobileToolCatalog+DesktopSnapshot.swift` | Project the credential-free phone tool inventory |
| `NAProviderCatalogProvider+DesktopSnapshot.swift` | Project providers and account readiness for the phone |
| `NativeAgentEngine+DeviceSyncHelpers.swift` | `botsShelfRead`, the phone's helpers snapshot and its agent thread: read, or the user's words sent through the door |
| `NativeAgentEngine+DeviceSyncSnapshots.swift` | Publish phone snapshots and route phone face actions |
| `PairedPhoneStore.swift` | Canonical pairing-array mutations; local approval authority excluded from export and sync. |
| `PairingSecret.swift` | `PairingSecret`; Device-only secret, explicit rotation and readback. |
| `PhoneSensesGuide.swift` | Pairing guide reads canonical phone evidence and per-organ setup |
| `PhoneTurnPresence.swift` | `PhoneTurnPresence`: one turn's events folded into its shared presentation; the phone's presence line, given only when it changes |
| `SnapshotFileDigest.swift` | Snapshot payload and phone wire digests. |
| `SnapshotFileWriteResult.swift` | Snapshot file outcome with publication bytes and candidate digest when changed. |
| `SyncFacade.swift` | `SyncFacade`, `LatestRead`; Checked pairing and owed key publication |
| `WorkActivityPushRegistration.swift` | Push registration, retained start reservations and pairing fingerprints. |
<!-- END GENERATED BLUEPRINT -->

#### Doctor

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Doctor/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Doctor/ -->
| File | Owns |
|---|---|
| `AbilityFilesCheck.swift` | Check ability and bundled seed integrity |
| `AutoDoctorConfig.swift` | Retain checked automatic Doctor configuration |
| `ChatMessagesIntegrityCheck.swift` | Validate saved chat rows and pass exact-revision source counts to the session identity check |
| `ChatSessionsCheck.swift` | Check the canonical conversation index |
| `CoreMLEmbedderCheck.swift` | Measure installed embedding and repair a refused epoch |
| `DiagnosticsPacket.swift` | Diagnostics' packet for `native-diagnostics`: measured verdicts and row keys, each action calling its Doctor verb |
| `DoctorAutoRunLoop.swift` | Run the configured Doctor pass and report its saved outcome; a run refused admission is busy |
| `DoctorChecks.swift` | Run storage first and identity after transcript integrity, preserving inventory order across concurrent checks |
| `DoctorEmbeddingDownloadCheck.swift` | `DoctorEmbeddingDownloadCheck` enum; embedding download health `read`, `repair` |
| `DoctorFacade+CapabilityActions.swift` | Verified exports live in Doctor, publishing start and settlement to Capabilities |
| `DoctorFacade+FirstTurnRefresh.swift` | Keep the launch refresh armed across local completions and pending until Doctor measures the first eligible turn |
| `DoctorFacade+StatusChecks.swift` | `DoctorFacade`; Native Desk and Activity evidence with authored narration |
| `DoctorFacade.swift` | Shared report availability, route health, liveness and checked publication |
| `DoctorLoopHealth.swift` | `DoctorLoopHealth`, `LoopHealthVerdict`; Health and schedule rules |
| `DoctorLoopRecovery.swift` | `DoctorLoopRecovery` enum; `checks`, `repair` over core loop-manager state |
| `DoctorPlainCopy.swift` | Render Doctor status as plain text |
| `DoctorProviderPathReading.swift` | Capture route faults before catalog recovery |
| `DoctorReadings.swift` | Checked findings and recovery; explicit human_action; CheckResult report/experience projection |
| `DoctorReadout+Config.swift` | Read, validate and set automatic Doctor configuration |
| `DoctorReadout.swift` | Persist Doctor snapshots and project readings and repairs |
| `DoctorRuntime+Cognition.swift` | `DoctorRuntime`; Mounted cognition health and canonical phone authority |
| `DoctorRuntime+HealthReads.swift` | Merge live Doctor checks into reports and bound completed-report reuse for support snapshots |
| `DoctorRuntime+Measurements.swift` | Mounted provider, memory, tool, transport and organ health |
| `DoctorRuntime+Repairs.swift` | Owner repairs with receipts; search stays on its configured endpoint |
| `DoctorRuntime.swift` | Frozen repair admission, cancellation, rechecks and obligations |
| `DoctorSafeRepairPolicy.swift` | `DoctorSafeRepairPolicy` enum; `checkIDs`, `appliedRepairCount` |
| `DoctorScanCache.swift` | Reuse fresh scan results with their measurement time |
| `DoctorWindowFloor.swift` | Resolve the measurement floor of the running build |
| `ICloudBridgeStateCheck.swift` | CloudKit and local sync verdicts; signed evidence stays with its owner |
| `InspectorFeedHealth.swift` | Read persisted turn-trace observation health |
| `MemoryStoreCheck.swift` | Check canonical SQLite memory and graph counts |
| `MemoryV2NativeStackSnapshot+CloudKit.swift` | Memory stack diagnostics with opt-in CloudKit account status. |
| `ModelCompensationsCheck.swift` | Bounded Doctor-only `shim.fired` counts since this build first launched; no judgment or repair |
| `OAuthTokenExpiryCheck.swift` | Owner-measured credential expiry; inspection never exchanges; repair refreshes expired credentials |
| `OpLogHealthCheck.swift` | Check Desk feed readability and compaction |
| `PersonaEngineCheck.swift` | Check the self compiles from mind and the personality profile loads |
| `PromptPrefixHealthCheck.swift` | `PromptPrefixHealthCheck`: measured prefix/cache health from turn and provider evidence; Anthropic turns are judged against their marked prefix, every other provider's new turns against the previous turn's first input |
| `RunLedgerIntegrityCheck.swift` | Check run ledger integrity and retain damage evidence |
| `RuntimeJSONStoresCheck.swift` | Read saved JSON stores through checked owners where available |
| `SessionIdentityCheck.swift` | `SessionIdentityCheck.run`: session mint-site counts and source/row disagreement diagnostics |
| `StorageCheck.swift` | Check required storage scaffold and writability |
| `SubconsciousVitalsCheck.swift` | `SubconsciousVitalsCheck`: measured capsule, felt vocabulary and chemistry |
| `SupportDiagnostics.swift` | support diagnostics read model |
| `TurnTraceWindowReader.swift` | Read framed trace events and report window coverage |
<!-- END GENERATED BLUEPRINT -->

#### DreamREMCycle

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/DreamREMCycle/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/DreamREMCycle/ -->
| File | Owns |
|---|---|
| `DreamArchiver.swift` | Rest aged dreams in place while holding the dream reservation |
| `DreamBackgroundWork+Surprises.swift` | Read and render settled dream surprise evidence |
| `DreamBackgroundWork.swift` | Dream and REM settlement; care and growth approvals tell their one ForPerson face |
| `DreamCycleContracts.swift` | Dream reports (with the dreams written, each told in one line its happening carries), source ports, effect requests and receipts |
| `DreamCycleRunner+Messages.swift` | `DreamCycleRunner`, `gatherRecentMessagesAcrossSessions`: oldest-first whole exchanges, none an untrusted source steered (`ConversationHistory.unsteered`), so a dream is made only of what is the agent's own. |
| `DreamCycleRunner+PendingWork.swift` | Reconcile diary publication and deliver retained effects; a dream's publication posts it to attention as an owed happening of its own, so the dream is thought whenever the app next runs, however the night ended |
| `DreamCycleRunner.swift` | Reserve dream work, gather evidence, publish diary rows and settle effects |
| `DreamDiary+Reading.swift` | `DreamDiary.Reading`: a bounded reading of the held dreams with the dream switch |
| `DreamDiary.swift` | The agent's dreams as its memory store holds them: the night's boundary, publication, and the entries its readers take |
| `DreamEntry+Text.swift` | Project dream entry text into plain readout |
| `DreamEntry.swift` | Encode durable diary entries and retain unknown fields |
| `DreamNight.swift` | `DreamNight`, `DreamDiaryWeeks`. |
| `DreamPart.swift` | Night-owned dream and REM policy calls; redacted evidence and checked returns before run accounting |
| `DreamPayload.swift` | `DreamPayload`, `DreamClaim`, `DreamLesson`. |
| `DreamPendingWork.swift` | Journal checkpoints for diary publication, dream effects and canonical IDs of saved lessons |
| `DreamPersonaContext.swift` | Read the held persona and render the shared dream and REM context |
| `DreamProvenance.swift` | `DreamEntryProvenance`, `DreamClaimSection`, `DreamSourceRef`. |
| `DreamREMCycle+Consolidation.swift` | Validate REM support and generate checked proposals |
| `DreamREMCycle.swift` | Dispatch cycle work and retain dream and REM accounting |
| `DreamREMCycleError.swift` | Name checked diary and cycle failures |
| `DreamREMGatePolicy.swift` | Decide dream and REM admission from the supplied facts |
| `DreamREMSchedule.swift` | Project dream and REM due times in the local calendar |
| `DreamRunReservation.swift` | `DreamRunReservation` struct; `acquire`, `release` |
| `DreamSurprises.swift` | Project counted surprise evidence for the dream: each entry one `- ` line, a heading unbulleted |
| `EngineSleep+Night.swift` | `EngineSleep`: night cursor, decided-trial settlement and durable surprise-window accounting |
| `EngineSleep.swift` | `EngineSleep`: evidence-based trial and candidate readings, measured costs and explicit source gaps |
| `HorizonViolation.swift` | Name and retain missed horizon prediction evidence |
| `NativeAgentEngine+Dreams.swift` | Manual and scheduled dreams share one matter and delivery receipt; previews commit nothing |
| `REMConsolidator+GrowthEviction.swift` | `REMConsolidator`: `runGrowthEviction` rests the oldest approved lessons and undertaken ways of being once GROWTH holds too many; `retireRestedLessons` keeps a rested lesson from being offered again |
| `REMConsolidator.swift` | `REMConsolidator`, `runWeeklyREM`: weekly claim, verified proposals and settlement |
| `REMGrowthWriter.swift` | An approved lesson enters GROWTH in mind as its own part, authored by the lesson |
| `REMPinsReader.swift` | Certify saved pins against GROWTH in mind and proposal revisions before recall |
| `REMProposalStore.swift` | Store, deduplicate and compact REM proposals, cards and decisions |
| `REMReport.swift` | Internal REM results and encoded run-report payloads |
| `REMTombstoneStore.swift` | Fingerprint denials and read and write checked REM tombstones |
| `SurpriseReading.swift` | Read bounded settled traces, outcomes and owner evidence |
<!-- END GENERATED BLUEPRINT -->

#### EngineRuntime

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/EngineRuntime/`

`NativeAgentEngine` owns composition, startup, bundled seed installation
and shutdown. Its `FaceActRouter` routes typed Face commands to the
engine's owners.

`DeskFacade` builds and publishes one retained board revision using a shared
snapshot time for sequencing and row projection. It installs the next row
deadline from that revision. The deadline and system clock, time zone and
calendar-day changes trigger a refresh.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Face/Packets/ -->
| File | Owns |
|---|---|
| `BotsFace.swift` | Helpers rows and brief document bodies from the helper owner; Run once and Paused call their owners |
| `CapabilitiesFace+ActionSections.swift` | Present connector and native actions and checked readiness |
| `CapabilitiesFace+Inventory.swift` | Read senses, grown abilities, chat tools and the build row |
| `CapabilitiesFace+Verbs.swift` | Prepare checked capability row effects |
| `CapabilitiesFace.swift` | Compose owner-backed capability readings for the face |
| `CapabilitiesFaceHost.swift` | Mac effects supplied for capability rows |
| `ConnectorFace+Agents.swift` | Connectors' agent rows: contact doors, their threads and the user's send; Connect, Test and Disconnect ask in a new Mac chat; a read never discovers; each row is a door call, and the agent verbs no other verb runs run here |
| `ConnectorFace+Phone.swift` | Connectors' iPhone rows: iCloud pairing facts, paired devices, notification route, phone senses; Pair, Remove and Rotate are the user's; each row is a door call, and the pairing verbs no other verb runs run here |
| `ConnectorFace+Telegram.swift` | Connectors' Telegram rows: transport health, the user's levers (on, token card, who may reach, mention, model), receipts, blocked and errors; each row is a door call, and the Telegram verbs no other verb runs run here |
| `ConnectorFaceState.swift` | Resolve connector readiness for presentation |
| `ConversationPanes+Ask.swift` | A pane's asks: held (dimmed, a tap refused) while a turn runs in its conversation and every pane of it published again when that changes, the pane a tap's page names, the current control values a tap carries, and the words that say what on the pane asks |
| `ConversationPanes+Declaration.swift` | A pane's declaration read back as a value: what pane.show last accepted for it (view, id, the title the agent gave, face or code, reads and keys as given, until, its own glass, and the place and size the agent last gave a pane kept until closed), masked as the turn's trace masks arguments, with the showing it belongs to (`revision`) for an open pane; a closed pane kept until closed answers from its ask, marked closed, and one kept until closed that has not come back since launch answers marked waiting; an id no pane or ask holds is no pane |
| `ConversationPanes+Keep.swift` | The user's Keep, refused by the one eligibility the lever and the pane's words use too (a failing face, or a resolved face that shows any source, binds included; only a live pane admits one): the pane becomes a part of the same id through the ability save and keep doors with the tap's authority (a fixed face its packet with its current values and only the reads its compositions' binds name, so those binds stay live while seen and a face that binds none keeps no reads; code the same face(input) and reads, its controls and reads declaration in the notebook, live while seen), and the kept page opens where the pane was |
| `ConversationPanes+Live.swift` | A pane drawn again: its reads read once through the calling turn, its face recomputed on CPU when a control changes its input or the live feeder tells it (a read's answer, a read going stale, the pane back in sight) (`{controls, reads, now}`, prepared and masked once, its masked reads the only source its compositions bind from; a read's age is stamped only when it draws), a face that fails shown as that failure, an accepted user's move published even when it draws the same, and what the pane is doing in words, where it shows left to the window's one presentation, and why Keep is unavailable when it is |
| `ConversationPanes+Maker.swift` | The agent's own hand on its pane: pane.set moves its controls exactly as the user's moves do (kept, the face drawn again, nothing rebuilt, its reads untouched), each value checked against its control's kind and bounds first, and pane.look's face, levers and words for a drawing apart from every window (its face first drawn again from the answers it holds, nothing read again, so the drawing and the words agree on what is stale), a closed pane that a show brings back refused `pane_closed` with how to bring it back, nothing reopened |
| `ConversationPanes+Packet.swift` | A pane's packet as JSON: setters for its controls and forms that have none, the values the user moves written in, the face titled, and its values read as words |
| `ConversationPanes+Restore.swift` | Panes kept until closed come back: each one's own ask (the title only when the agent gave one, face or code, reads and keys as given, its glass, and the place and size the agent last gave its window; never the published face, whose file grants stay off disk) written beside the app's data whenever it is shown or placed (a place or size merged with the remembered one axis by axis), kept marked closed when it closes (the newest 12 closed, listed per conversation, never one whose id is now a kept page) and forgotten when its conversation is archived, Keep makes it a page or it settles with its turn, each open one shown again through the same show when the HUD comes up (read under the app's own read authority, with no turn step, published only while its ask is still kept), its window opened quietly behind the others where the user last left it (else where the agent asked), a stopped restore keeping every ask, and one that will not show dropped with one line pane.room reads |
| `ConversationPanes+Sources.swift` | A pane's sources admitted where its face is published, never in the view: a file through the same fence attachments keep, reaching the Face as a read-only bookmark held per path; an http(s) address only where the door's own preview of browser.open_url, through the turn that showed the pane, says it would open with no card and no refusal, asked once per address per show (a pane restored with the HUD has no turn's door, so its addresses stay refused until it is shown again); a Make piece at its newest or named version (a picture past 64 MB refused), admitted again when the Make shelf's metadata moves; each refused source kept with its plain reason for the drawing and the agent's reading, and the live pages and movies held to their budget in this pane and across panes; a file refused in a pane view's own words |
| `ConversationPanes+Until.swift` | A pane's `until`, checked once at admission: closed, turn or a deadline for this showing alone (duration or ISO time, settled through the same HUD hold check, cancelled on replacement or retirement), else the pane's closed or turn on a re-show, else the user's standing choice (`hud.set {pane_until}`, closed by default); turn settles the pane when the newest turn that showed it ends: its `turn.record` reads read once more and drawn, its interval reads stop, its signal-driven reads stay heard, and that presentation is published as leaving (not when the turn had already ended at the show), which the HUD lets go unless the user has hold of it; every `turn.record` read of a pane, resolved as the door resolves it, is bound to the showing turn (a re-show in a later turn rebinds it) and hears its record's moves, and a read naming another turn is refused |
| `ConversationPanes.swift` | `ConversationPanes`: the live faces a conversation holds as panes before they are kept (a show only tried with dry drawn, its sources admitted and answered, held nowhere and holding no live slot), each by its id under its own page key (a fixed face, whose compositions' binds draw again from its reads' answers, or code whose face(input) is drawn again from the controls the user moves and its reads' answers), read once through the calling turn, Send (drawn only on a face holding a control or an ask), Close (bound to the presentation it was drawn on, and refused, the pane left open, when the pane held then is a newer show), a closed pane kept until closed brought back by a show with its id and no face (until closed unless the call says otherwise, its reads read afresh, a drawn title drawn afresh, its addresses admitted afresh by this turn's previews, its last place handed back), Keep drawn unavailable, saying why in place, while its face fails or its resolved face (binds included) shows a source, by the same one calculation the words and the act use, its own glass look over the HUD's (kept on a re-show that gives none, published with the pane; a show with only id and glass changes the held pane's glass and publishes it, nothing else: no reads rebound, no turn renewed, no quiet pane woken), the sessions answering now (which hold their asks), one pane or every pane closed (a pane not open closes with nothing changed, said already closed), the pane a call names, the closed ones a list names (by id and the title the agent gave), and each published face's sources admitted in one step and settled as the latest read of its own presentation (an older admission never publishes over a newer show), admitted again when another pane's close frees a live slot |
| `DeskFaceItem.swift` | The selected Desk item or execution's canonical details, dependencies, pursuit, notes and references as Desk packet facts |
| `HomeFace+Rows.swift` | Home's sections as keyed facts with the stem's verdict codes; approvals and the night's trials as the user's levers |
| `HomeFace.swift` | Home packet for `native-home`: named owner facts, thoughts, owed, attention and gaps |
| `LiveFaces+Read.swift` | A live face's declared reads (`{action, args?, on?, every?}`, at most 8, every at least 5 seconds) and each read's answer as the face reads it (`{value, at, age, stale}`, `value` what an ability's run returned without its run receipt, and any other action's answer without the door's receipt, the one thing compared to say a read changed, `{error, at, age, stale}`, or a failed re-read's `error` beside the last good `value` and `at`, stale; a stale answer also says `confirmed`, the last time a read gave it; `past` holds its good answers as they changed, `[{at, age, value}]`, every answer merged into it by one bounded merge, at most 120 within the last hour and 256 KB, kept while the face is held, filtered by age when it draws and given only the room the face input has left after the current answers and controls) |
| `LiveFaces.swift` | `LiveFaces`: the one feeder of live faces (a conversation's pane, a kept page whose notebook declares reads, withdrawn when its notebook declares none): while the page is on screen its reads are read again under the app's own read authority by their causes (a signal, the turn record's `turn.step` and `turn.plan` among them and heard only by a `turn.record` read of the turn that moved, a file, a declared interval held on the one clock; a signalled read, or a turn record's read re-checked on sight, runs once at a time with at most one more owed, its slot taken before its work starts; the bus is heard before any read is checked) and each new answer goes to the face's owner, as does a read that stops answering on its interval and goes stale; unseen, nothing reads, and a page back in sight after its answers aged is drawn again so their ages are true |
| `NativeAgentEngine+CognitionFace.swift` | Cognition and memory upkeep packets, held collection reads and canonical user commands |
| `NativeAgentEngine+CollectionPackets.swift` | Dream and graph packets, revision-bound collection demands and canonical selected items |
| `NativeAgentEngine+ConnectorFace.swift` | Assemble the Connectors page and route its verbs |
| `NativeAgentEngine+DeskFace.swift` | The Desk packet `native-desk` draws: its facts, its rows' keys, Reminders levers, Veto key levers, Needs you's answers |
| `NativeAgentEngine+DocumentRead.swift` | Canonical document and structured page reads with held revision-checked phone continuations |
| `NativeAgentEngine+Home.swift` | Home's packet read for `native-home` with the cognition runtime's attention reading; its rows' keys carry their calls |
| `NativeAgentEngine+InboxFace.swift` | Draw waiting requests, failures, grouped decisions and folded Inbox history. Derive permitted answer calls for Inbox, Today and Desk from each matter |
| `NativeAgentEngine+MemoriesFace.swift` | Owner-backed memory facts, row calls, review levers, search and refresh |
| `NativeAgentEngine+Pages.swift` | The pages registered on `engine.pages`: the agent's pages (the part that draws each and its owner's packet read, levers included), the stem's lever pages (their native read), the agent's own pages, and the one way a tap runs a row's call (an ask's to `asked`, the panes told which conversations are answering) |
| `NativeAgentEngine+PersonalityMinds.swift` | Personality's levers: Memory and mind (`personality.mind`, a group transaction) and Reset identity (`personality.reset`, the onboarding reset), and the owner code behind both |
| `NativeAgentEngine+SettingsStatus.swift` | Settings runtime evidence and remedies read cognition, Trust, Mac permissions and memory owners |
| `NativeAgentEngine+TrustFace.swift` | Trust's What I may do card, checked policy, published watch readiness, Mac grants, peers, receipts, privacy and backup controls |
| `NativeAgentEngine+TrustReadings.swift` | Trust's security, what needed the user before the recent log (unconfirmed approval outcomes and task approvals by action, scope and time; asks and blocks read from the kept history only when opened), live macOS grants (the reach and per-app Automation), watches and activity readings with source failures; each action its door call |
| `PersonalityFace+LatelyInMind.swift` | Personality's `lately` facts: what lately arrived in the agent's self or left it, by whom and why |
| `PersonalityFace.swift` | Personality's packet for `native-personality` and its page levers (minds, reset) |
| `ProvidersFace.swift` | Checked provider pages and native group, sign-in and CLI-consent acts |
| `SettingsFace.swift` | Registry, notification policy and search service rows; every control and action calls its owner |
| `SettingsInnerLifeStatus.swift` | Settings inner-life runtime status and its provider, model or reapply remedy |
| `TrialLevers.swift` | `TrialLevers`: the night's trials as the user's levers, one producer for every page that draws them (Home, Today) |
| `TrustFaceGuardrails.swift` | Policy-derived guardrail rows and the lock rows read from `PermissionLaw` and levers for Trust’s shared face |
<!-- END GENERATED BLUEPRINT -->

#### ScheduledWork

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ScheduledWork/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ScheduledWork/ -->
| File | Owns |
|---|---|
| `ClockWork+Cycles.swift` | The dream and REM cards' wording and today's diary entries |
| `ClockWork+ScheduledReads.swift` | Read watch deltas and scheduled scan news |
| `ClockWork.swift` | Settle dream and REM cycles and deliver their matters |
| `IntentionClock.swift` | `IntentionClock`: a MY QUEUE rhythm's occurrences from its own anchors, grace and end |
| `NativeAgentEngine+ScheduledWork.swift` | Attention's night (as many dreams as the day needs, one matter for them all; each dream written reaches the mind through the record, as the owed happening its publication posts; a dream pass asked for by day runs the same way) and the clock's part schedules, watches, scans and helpers |
<!-- END GENERATED BLUEPRINT -->

#### Slack

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/Slack/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/Slack/ -->
| File | Owns |
|---|---|
| `SlackCredentials.swift` | Immutable Keychain grants selected by connectors/slack/auth.json; locked metadata save and revocation |
| `SlackInboundDeliveryJournal.swift` | Durable admission and canonical replies; generation uncertainty never authorizes replay |
| `SlackIngressPolicy.swift` | Slack channel, user and mention gates for incoming events. |
| `SlackPolicy+Membership.swift` | Exact Slack channel-or-requester membership across ingress and delivery. |
| `SlackReplyPreview.swift` | `SlackReplyPreview`: latest-value publication joins admitted sends before final delivery |
| `SlackRuntimeStateFeed.swift` | Public Slack health projection from live ownership and retained diagnostics. |
| `SlackRuntimeStateStore.swift` | Checked Slack runtime diagnostic persistence. |
| `SlackSessionStore.swift` | `SlackSessionStore` struct; `activeSessionId`, `ensureSessionRow` |
| `SlackSocketConnections.swift` | Live Slack socket ownership and connection registration. |
| `SlackSocketModeConfig.swift` | Checked Slack socket configuration and current transport authority. |
| `SlackSocketModeLoop+Answers.swift` | Claimed Slack ingress, prepared answers and durable delivery settlement. |
| `SlackSocketModeLoop+Evidence.swift` | `SlackSocketModeLoop`: bounded, redacted diagnostics and envelope evidence |
| `SlackSocketModeLoop+Ingress.swift` | Configured Slack ingress shares persona selection, profiled chat and allowlist authority |
| `SlackSocketModeLoop+LiveNotices.swift` | Live Slack reply previews and deduplicated turn notices. |
| `SlackSocketModeLoop+Media.swift` | Readable Slack input and named attachment failures reach the same turn |
| `SlackSocketModeLoop+ReplyRecovery.swift` | Saved Slack response recovery, current authorization and retained delivery reconciliation. |
| `SlackSocketModeLoop+SessionClassification.swift` | Protocol disconnect reason owns session closure; elapsed time decides nothing |
| `SlackSocketModeLoop+SessionDelivery.swift` | Journal previews; final recovery joins the preview writer before updating its message |
| `SlackSocketModeLoop+WebAPI.swift` | `SlackSocketModeLoop.slackAPI`: checked reads for accepted-reply reconciliation |
| `SlackSocketModeLoop.swift` | `SlackSocketModeLoop`, `tick`, `tickOutcome`: socket lifetime independent of accepted handlers |
| `SlackSocketModeSupport.swift` | Checked socket errors |
| `SlackTurnContracts.swift` | Slack inbound messages and files, socket replies, progress sinks, helper-event intake and handler contract. |
| `SlackWebAPI+NotificationDelivery.swift` | `SlackWebAPI.notificationOutcome`: checked preflight, API refusal and uncertain dispatch |
| `SlackWebAPI.swift` | Canonical text sends; strict response envelopes and delivery evidence |
<!-- END GENERATED BLUEPRINT -->

#### Helpers

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Helpers/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Helpers/ -->
| File | Owns |
|---|---|
| `BotArtifact.swift` | Helper run artifact references and metadata. |
| `BotAuditRow.swift` | Helper definition change evidence. |
| `BotDefinition+Cadence.swift` | Standing helper cadence and scheduled job timing. |
| `BotDefinition+Notebook.swift` | A helper's notebook: whole dated notes, each with the run and conversation that taught it, the newest kept within 4,000 rendered characters |
| `BotDefinition.swift` | Helper identity, cadence, automatic lifetime and on-demand availability |
| `BotDefinitionStore.swift` | Atomic definition/audit persistence, exact session ownership, typed edits and the helper's notebook beside its audit; a note learned at work is refused once the helper was deleted or its assignment rewritten |
| `BotEventIntake.swift` | `BotEventIntake` enum; `router`, `slackMessage` |
| `BotEventRouter.swift` | Accepted Slack events routed into eligible standing helper runs; an event held by a waiting run is recorded queued under that run |
| `BotEventStore.swift` | Durable last-events.json evidence and event retention. |
| `BotEventTrigger.swift` | Slack helper triggers, incoming event identity and matching. |
| `BotHeadline.swift` | `BotHeadline` enum; `make`, `clipped` preserve whole-word reply headlines |
| `BotMissedRun.swift` | Evidence of a missed scheduled helper run. |
| `BotRunLimits.swift` | Canonical run and model budget limits. |
| `BotRunQueue.swift` | `BotRunQueue`; `enqueue`, `presence`, `refusal`: commit claim/refusal before removal; a waiting event run holds up to 20 events from its sender by event id, once each, after reconciling an abandoned claim, and counts the rest; daily reservations |
| `BotRunStatus.swift` | Standing helper execution and approval states. |
| `BotRunner.swift` | Helper admission, accounting, automatic reporting and shared validation of answer, coverage and verdict |
| `BotRunnerScheduler.swift` | Helper cadence, admission, missed checks and direct handoff of saved private reports |
| `BotsShelfRead.swift` | `BotRunnerScheduler.BotSchedule` drives shared shelf, Desk and phone classification |
| `ShelfEntry.swift` | Durable helper results, scheduled observations, provenance, spend and private brief destination |
| `ShelfStore+ApprovalReconciliation.swift` | `ShelfStore`: all readers project canonical approval decisions after shelf evidence |
| `ShelfStore+ReadValues.swift` | Shelf read pages, cursors and index rows. |
| `ShelfStore.swift` | Indexed history, approvals, last complete unsteered scheduled observation for the current assignment, exact pending briefs and acknowledgement |
| `StandingBotContinuity.swift` | Helper-owned ingress and exact session ownership |
| `StandingBotSchedule.swift` | Helper cadence, calendar durations and absolute end times |
| `StandingBotSession.swift` | Helper admission, steering-aware notebook access, private observations and reply settlement |
| `StandingBotsDisk.swift` | `StandingBotsDisk` struct; `validatePath`, `locked` |
| `StandingBotsError.swift` | Standing helper storage and scheduling errors. |
| `Turn+Bots.swift` | `Turn` part standing bots own: the authenticated event a helper run answers and which helper is working: a standing run, a helper's conversation or a line running as it |
<!-- END GENERATED BLUEPRINT -->

#### TelegramBot

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/Telegram/`

For an explicit Telegram resend, `TelegramAssistantDeliveryDriver` clears
and persists any saved rejection or unknown outcome before checking the
delivery hold.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/Telegram/ -->
| File | Owns |
|---|---|
| `TelegramAPIFailure.swift` | Telegram API failure evidence and known refusal classification. |
| `TelegramAPIResponse.swift` | Telegram Bot API envelopes, method results and structured response parameters. |
| `TelegramApprovalFiler.swift` | Telegram prompt transactions, buttons, answers and delivery receipts. |
| `TelegramApprovalHandling.swift` | `TelegramApprovalHandling`: a card's button or a slash decision names one action of its matter's Inbox row |
| `TelegramAssistantDeliveryDriver.swift` | `TelegramAssistantDeliveryDriver`, `onDelta`, `finalize`: join before final send |
| `TelegramBot+APIHelpers.swift` | `_tgBuildBotURL`: canonical path-segment and query encoding for Telegram Bot API URLs |
| `TelegramBot+CommandPolicy.swift` | Parts author menu/help words; native code owns reserved controls, provenance and writes |
| `TelegramBot+Commands.swift` | Telegram slash commands dispatched into their destination conversation. |
| `TelegramBot+Config.swift` | `voice_max_bytes`, `ownerUserId`, `readConfigurationStatus`: locked grants and revisions |
| `TelegramBot+ModelSelection.swift` | Telegram model menu construction and callback controls. |
| `TelegramBot+PartPolicy.swift` | Parts draw checked choices; native code owns callback admission and routing writes |
| `TelegramBot+Restart.swift` | Telegram restart command admission and reply settlement. |
| `TelegramBot+Settings.swift` | Mobile operation prerequisites delegate saved field validation to `TelegramConfig.validateSavedConfiguration` |
| `TelegramBot.swift` | Telegram bot client, checked configuration and send lanes. |
| `TelegramBotError.swift` | Telegram request and transport failure wording. |
| `TelegramCallbackPayload.swift` | Shared Telegram callback envelope identity and command admission. |
| `TelegramChatHandling.swift` | Sender identity stays separate from chat identity; handlers return reply faces |
| `TelegramCommandMenuStatus.swift` | `TelegramCommandMenuStatus`: command-menu synchronization status contract |
| `TelegramCommandRegistry.swift` | Telegram command identity, registry and slash parsing. |
| `TelegramCommandSender.swift` | Checked Telegram command sends to a selected chat or topic. |
| `TelegramDestination.swift` | Telegram chat and forum-topic destination identity. |
| `TelegramEvidence.swift` | Transport health, checked diagnostics and native receipts |
| `TelegramFacade+Commands.swift` | Checked token/configuration mutations and diagnostic receipts |
| `TelegramFacade.swift` | `TelegramFacade.loadStatus`, `load`, `refresh`; Checked transport and diagnostic reads |
| `TelegramInboxDoor.swift` | Inbox port for Telegram approval prompt receipt and delivery. |
| `TelegramInputRichMessage.swift` | Typed rich Telegram input, blocks, table cells and attachments. |
| `TelegramMediaAttachment.swift` | `TelegramMediaDownloader`: bound declared and actual bytes |
| `TelegramMemoryWriterBridge.swift` | Telegram memory-write bridge through the canonical memory owner |
| `TelegramModelMenu.swift` | Telegram model choices, current route and callback selection mapping. |
| `TelegramModelSelectionHandling.swift` | `TelegramModelSelectionCallback`: checked callback identities |
| `TelegramNotificationDelivery.swift` | `TelegramPollLoop.notificationOutcome`: accept only complete chunked sends; failures after accepted parts remain unknown and cannot authorize whole-message replay |
| `TelegramProgressFace.swift` | Per-card epoch and LatestRead cache over redacted facts; parts author progress words |
| `TelegramProviderRoutingBridge.swift` | Checked provider routing and account catalog for Telegram model selection. |
| `TelegramReplyContext.swift` | Quoted Telegram message identity and preview text. |
| `TelegramReplyPromptRenderer.swift` | Prompt rendering for quoted Telegram replies. |
| `TelegramRestartBridge.swift` | Authorized Telegram restart and deferred termination after reply attempt. |
| `TelegramRichMessageRenderer.swift` | Render Telegram rich messages for destination delivery. |
| `TelegramSessionStore.swift` | `TelegramSessionStore`: locked mint/adoption; shared anchor selects the user's DM |
| `TelegramStatus.swift` | Telegram connection and voice health, with extensible status coding. |
| `TelegramTestResponse.swift` | Telegram reply delivery and result models |
| `TelegramTestResult.swift` | Telegram setup send result and destination decoding. |
| `TelegramTurnCardLedger.swift` | Durable Telegram turn-card state and unchanged-write detection. |
| `TelegramTurnCardRestartRepairer.swift` | Telegram turn-card restart recovery and repair-flight ownership. |
| `TelegramTurnControls.swift` | `TelegramTurnControlCallback`: active-turn control markup and callback decoding retaining forum-topic identity |
| `TelegramTurnPresentation.swift` | `TelegramTurnPresentationPhase`: canonical lifecycle semantics |
| `TelegramTurnProgressCardDriver.swift` | `TelegramTurnProgressCardDriver`: persist terminal identity before release |
| `TelegramTurns.swift` | `TelegramTurns`: retain ownership through receipt and ingress settlement |
| `TelegramVoiceTranscription.swift` | On-device Speech for admitted media files and Telegram voice notes, with system audio conversion for Telegram |
<!-- END GENERATED BLUEPRINT -->

#### Parts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Parts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Parts/ -->
| File | Owns |
|---|---|
| `AppScriptRunner+AnswerForm.swift` | Program answer coverage and same-action continuation |
| `AppScriptRunner.swift` | Gated JavaScript host and live argument contracts |
| `CapabilityLifecycleCommands.swift` | `CapabilityLifecycleCommands`, `ability_manage`, `Parts`, `CapabilityCommandOutcome` |
| `PartDoor.swift` | Hold scoped execution through the admitted app door |
| `PartError.swift` | Part failures and staging evidence |
| `PartFileReads+ByteReaders.swift` | MIME and name reads under the text budget |
| `PartFileReads+SQLite.swift` | Bounded query over a live WAL read or a private snapshot |
| `PartFileReads.swift` | Enforce declared file reach and report file-read failures |
| `PartMIMERead.swift` | `PartMIMERead`: pure saved-message reader behind `files.mime` and the native attachment save |
| `PartThoughtTools.swift` | Part thought shares the originating ToolHost and gate chain; retains uncertain effects; a kept hand no dispatcher has confirmed is drawn afresh |
| `PartWakeCoordinator+Execution.swift` | Admit and run parts and habits, retain receipts and pass on requests for judgment from held wakes |
| `PartWakeCoordinator.swift` | Watch and index sources, deliver wakes and retain held work |
| `Parts+BundledSeed.swift` | Parts bundled seed admission from the shipped current part contract; whether a kept version is that part |
| `Parts+CallValidation.swift` | static call-fit against current declarations |
| `Parts+Execution.swift` | pinned calls and pure faces (a face's compositions bound from the same masked input its code read); exact run admission |
| `Parts+HTTPWire.swift` | HTTP request and bounded response wire conversion for the existing resource broker |
| `Parts+Keeping.swift` | sealed keep decisions and owner-off authority |
| `Parts+Parameters.swift` | Declared input and save schemas |
| `Parts+Provenance.swift` | Author and steering attribution |
| `Parts+Reading.swift` | Resolve part call identities and exact retained reads from the checked inventory |
| `Parts+Rehearsal.swift` | Intercepted rehearsal and declared face input |
| `Parts+Save.swift` | Inherited reviews, staging and trials |
| `Parts+StoreSupport.swift` | Executable part store access and JSON support |
| `Parts+TurnProgram.swift` | The agent's own turn program, revised by ability.save under trial and the save law, the version it replaces kept as turn.prev.js |
| `Parts+UnkeptFace.swift` | A face no part holds yet (a conversation's pane): its source drawn, from input its caller prepared and masked once, as a candidate on the rehearsal's projection host, every primitive, action and notebook call refused |
| `Parts+Validation.swift` | Rehearsal and proof outcomes |
<!-- END GENERATED BLUEPRINT -->

#### BackupRestore

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/BackupRestore/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/BackupRestore/ -->
| File | Owns |
|---|---|
| `BackupRecord.swift` | Persisted Trust backup catalog metadata. |
| `BackupRestoreResult.swift` | Trust backup installation, restart and inspection results. |
| `BackupTrigger.swift` | Backup trigger wire values |
| `JSONDecoder+TrustBackup.swift` | Trust backup timestamp decoding. |
| `OffDiskBackupRunner.swift` | Give cadence the observed identity change and the newest verified capture, and report the settled copy to Doctor |
| `ProductionExport+Archive.swift` | Owner-selected copy scopes, coherent SQLite and credential exclusions. |
| `TrustBackupPersistence+Catalog.swift` | Verified restore points, pins and staged dependencies govern retention; a catalog row whose backup is gone is never read; a snapshot proven invalid is kept and named, one that cannot be read stops reclamation. |
| `TrustBackupPersistence+OffDisk.swift` | Credential-filtered snapshots, checked archive publication and retention, and read-only recognition of existing folder backups |
| `TrustBackupPersistence+OffDiskArchive.swift` | Seal the staged profile and ordered self with a Mac archive and check each member against the snapshot without extracting it |
| `TrustBackupPersistence+Restore.swift` | Validate before intent; keep the safety backup while live data still matches it; check, inspect and read everything while staged; checkpoint each scope just before its first mutation; unknown history stays unknown; go forward, never back. |
| `TrustBackupPersistence+RestoreNotice.swift` | What a restore says: the launch alert's standing and action, withdrawal of an untouched staged restore bound to its transaction, and one settled notice to the agent and one Inbox row per transaction in owner words over known scope names |
| `TrustBackupPersistence+SnapshotValidation.swift` | Complete sealed evidence, canonical persona and contained links; an entry is present, confirmed absent or unreadable, never assumed absent; live data is compared with a snapshot by digest or by membership and modification time. |
| `TrustBackupPersistence.swift` | Locked scope capture and read-only SQLite; canonical live persona. |
| `URL+NativeRelativePath.swift` | Component-wise relative URL paths for backup capture and validation. |
<!-- END GENERATED BLUEPRINT -->

#### AgentJobs

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AgentJobs/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AgentJobs/ -->
| File | Owns |
|---|---|
| `AgentJob+Judgment.swift` | Attribute the act that changed an exact ending without changing its delivery |
| `AgentJob.swift` | Saved commission, Codex pickup evidence, shared progress and the identity of each request or ending. |
| `AgentJobFlights.swift` | Live tasks, cancellation, scoped Codex observations and pickup deadlines, waiters and exclusive reopening. |
| `AgentJobProvenance.swift` | Job artifact provenance and its registration contract. |
| `AgentJobService.swift` | Job store and transport runner selection. |
| `AgentJobStore+Repair.swift` | Recover independently readable job records under the jobs lock |
| `AgentJobStore.swift` | Locked job persistence, report storage, exact return confirmation, reopening and retention. |
| `AgentJobWorktree.swift` | A repo job's own worktree: the cut, its diff captured as the agent's deliverable, the agent's apply and discard |
| `AgentJobs+Await.swift` | Await own lines, reserve each read_with, fit whole answers before next steps and mark only answers kept whole as received |
| `AgentJobs+Continue.swift` | agent.job self with continue: an ended line of the agent's own, started from this conversation, takes its next turn in its own conversation under the same id, keeping what it was born with and narrowed by the continuing turn's file access and peer sources, in one locked write that saves its next words first. |
| `AgentJobs+Request.swift` | Checked job place, request envelope and completion requirements. |
| `AgentJobs+Settlement.swift` | Settle runner events and live sends, verify deliverables and return pickup notices, decision requests and exact endings. |
| `AgentJobs+Shape.swift` | Shape a commissioned line with its helper, notebook access, provider, conversation and answer contract |
| `AgentJobs+Spend.swift` | An own line's turn from its admission record and what it has spent between its start and its end (or now while open), from the same recorded model calls `trace.usage` totals; withheld from a turn untrusted steering reaches; unknown stays absent |
| `AgentJobs.swift` | Commission, read, resume and stop durable jobs and live send watches; show own-line actions in the reader's scope |
| `BuilderWorktreeAllocator.swift` | `BuilderWorktreeAllocator`, `resolve`, `discard`: one worktree per job |
| `ClaudeSessions+Reading.swift` | Read Claude desktop metadata, page transcripts and watch from a saved boundary, distinguishing matched relay activity from verified endings |
| `ClaudeSessions.swift` | Live Claude Code session discovery and bounded cross-session sends through the approved contact |
| `CodexSessions+Reading.swift` | Paged Codex history and exact client matches that can wake the commissioning conversation’s active watch. |
| `CodexSessions.swift` | Approved per-turn session reads, queue receipts and one return watch per send, with bounded file bursts and immediate live events. |
| `DelegationBackgroundWork.swift` | Settle delegation outcomes and file or resolve notices |
| `DelegationBackgroundWorkPort.swift` | Delegation delivery and reconciliation effects |
| `DelegationDeferralState.swift` | Retain retry and notice-check deadlines |
| `DelegationFileCache.swift` | Cache checked delegation reads by source identity |
| `DelegationOutcome.swift` | Owner-proven terminal outcomes; durable cursor progress requires card settlement |
| `DelegationOutcomeCard.swift` | One stable delegated-job inbox card and grounded resident wake text |
| `DelegationOutcomeCursor.swift` | Exact durable handled identities and receipt versions; advances only after corresponding card settlement |
| `DelegationOutcomeEventRunner.swift` | Reconcile delegations and signal due Codex pickup checks from events and deadlines. |
| `DelegationOutcomeLoop.swift` | One delegation reconciliation/settlement runner; dry runs advance without a card or delegation settlement |
| `DelegationReadout.swift` | retain source availability and distinct delivery/execution times |
| `DelegationStatusProjector.swift` | Project retained delegation status from its sources |
| `JobDoorA2A.swift` | `A2AJobDoor`: a job as an A2A task, followed until it ends; its returned artifacts are written into the job's folder |
| `JobDoorACP.swift` | `ACPJobDoor`: one ACP session in the job's folder, with permission requests delegated to `JobDoorBroker` |
| `JobDoorArtifacts.swift` | Changed-file discovery and inventory for a job deliverable. |
| `JobDoorBroker.swift` | Job permission requests resolved through checked envelopes, agent Trust and user approval |
| `JobDoorClaude.swift` | `ClaudeCodeJobDoor`: stream-json jobs and brokered stdio permission replies |
| `JobDoorCodex.swift` | Start or resume an exact Codex thread under the job envelope and match its answer to the admitted turn |
| `JobDoorLive.swift` | Live registry and release of active job runs. |
| `JobDoorOut.swift` | Job event publication, terminal output and permission failures. |
| `JobDoorRun.swift` | In-flight job work, cancellation and outstanding permission asks. |
| `JobDoors.swift` | Shared job process launch, stop, terminal settlement and recipe checks. |
| `JobPermissionRequest.swift` | Job permission request identity, title and subject. |
| `JobRunner.swift` | Job runner contract with start inputs, events, deliverables, outcomes, a restart that leaves the job open, and refusal. |
| `OwnLineDoor.swift` | Run a commissioned line with the current helper assignment, notebook access and saved model choice |
| `RefusingJobRunner.swift` | Default job runner that refuses before an external process starts. |
<!-- END GENERATED BLUEPRINT -->

#### AgentWorkspace/AgentScreen

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/AgentScreen/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/AgentScreen/ -->
| File | Owns |
|---|---|
| `AgentScreen+BuildRooms.swift` | Render source and file rooms and bind their actions |
| `AgentScreen+CommsRooms.swift` | Render communication rooms and bind reads and actions |
| `AgentScreen+ContactRooms.swift` | Render contact and helper rooms and conversation tails |
| `AgentScreen+ConversationDoorLines.swift` | Read indexed transcript doors and group exact exchanges |
| `AgentScreen+DeskRooms.swift` | Render Desk items and continue scoped work sections by their remaining owner identities |
| `AgentScreen+Home.swift` | Render Home and acknowledge the readings it shows |
| `AgentScreen+Jobs.swift` | Read and render owner job progress |
| `AgentScreen+LifeRooms.swift` | Render Life rooms and bind their named actions |
| `AgentScreen+MacRoom.swift` | Read and render the Mac body room |
| `AgentScreen+Names.swift` | Persist workspace slugs and stable numbers, resolving item aliases once per page and retaining titles with their numbers |
| `AgentScreen+NamesRepair.swift` | Recover readable workspace names under the name book's lock |
| `AgentScreen+People.swift` | Read contact and helper state and render their delivery failures |
| `AgentScreen+Queue.swift` | Gather queue evidence and bind named workspace actions |
| `AgentScreen+RecentLife.swift` | Read recent thoughts, resolve recorded act effects to their causes and show owed events |
| `AgentScreen+Rooms.swift` | Route named rooms and resolve their bound actions |
| `AgentScreen+Senses.swift` | Read sensory coverage and recent evidence |
| `AgentScreen+Text.swift` | Shape shared room text and failure evidence |
| `AgentScreen+TextRooms.swift` | Render generic room text and bind stable action names for the visible page |
| `AgentScreen+Today.swift` | Read and render today's conversations: doors, lines each way and a read for each |
| `AgentScreen+WebRooms.swift` | Render browser rooms and bind tab actions |
| `AgentScreen+Work.swift` | Scope and rank next moves and distinguish confirmed contact delivery from an awaited answer |
| `AgentScreen+WorkDelivery.swift` | Acknowledge exact work rows that reached model input |
| `AgentScreen+WorkEvidence.swift` | Check work owners, held receipts and admitted catalogs for the requested work page |
| `AgentScreen+WorldChanges.swift` | Mark, compare and acknowledge world evidence, excluding Desk and full Home marks from both sides of the automatic glance |
| `AgentScreen+WorldGlance.swift` | Show Desk through ongoing work, compare other Home news and acknowledge work only on delivery |
| `AgentScreen+WorldRead.swift` | Read checked retained world projections and freshness |
| `AgentScreen.swift` | Resolve workspace targets to pages and bound actions |
| `AgentScreenPreview.swift` | Bind the workspace preview invocation and compose its glance and room text |
| `AgentScreenRooms+Agents.swift` | `AgentScreen`, `agentsTarget`, `delegationsRoom`: exact owner liveness; crews are the agent's lines |
| `AgentScreenRooms+Core.swift` | `AgentScreen`: `familyRoom`, `coreAction`, `coreProjection` |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Admission

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Admission/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Admission/ -->
| File | Owns |
|---|---|
| `AdmittingDoor.swift` | Invocation key for the admitting DoorPipeline |
| `AppActionEnvironment.swift` | App effects and program-host binding for an admitted call |
| `AppActionExecution.swift` | Bound effects, execution context and notes |
| `AppDoorReentry.swift` | Gated app re-entry port |
| `AppDoorRoute.swift` | Held routing state for an admitted app call |
| `ApprovedChatToolReplay+Matching.swift` | Match approved replay to the admitted call |
| `BoundDoorAction.swift` | Bound action evidence held on an invocation |
| `CanonicalToolNameDispatcher.swift` | Canonical tool names and their folded app action IDs |
| `DoorAdmissionError.swift` | Argument admission failure evidence |
| `DoorBoundCall.swift` | Held evidence from app action binding through settlement |
| `DoorOperations.swift` | Live action outcomes for the next result event and review pages held only for this turn |
| `DoorPipeline+Approval.swift` | Call settlement, approval filing and replay resolution |
| `DoorPipeline+CanonicalDispatch.swift` | Route normalized calls through the originating door and distinguish unbound job requests from contact lookups |
| `DoorPipeline+Execution.swift` | Execution of the admitted effect and its outcome |
| `DoorPipeline+Judgment.swift` | Trust judgments, replay identity and the owner of a decision |
| `DoorPipeline+PeerTaint.swift` | Apply peer provenance at dispatch |
| `DoorPipeline.swift` | File ceiling, Trust, exact replay and approval settlement for each call |
| `PeerDataTaintDispatcher.swift` | Classify and preserve peer provenance |
| `SecurityOriginContext+Turn.swift` | `SecurityOriginContext.currentTurn`: ingress-bound origin proof |
| `ToolCausalBoundary.swift` | `ToolCausalBoundary` enum; `hasCanonicalMotorOwner`, `motorReference` |
| `ToolDispatcher+AppEnvironment.swift` | Dispatcher binding to app-owned effects |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Arguments

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Arguments/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Arguments/ -->
| File | Owns |
|---|---|
| `DoorActionArguments.swift` | Registered action argument shapes, declared example forms and their identity |
| `DoorArgs.swift` | Typed input decoded against its declared fields |
| `DoorArgsContract.swift` | Typed decoding and schema for an action’s arguments |
| `DoorDecodeError.swift` | Argument decoding failure evidence |
| `DoorDecoder.swift` | Decode and admit typed action arguments |
| `DoorFieldDescriptor.swift` | Declared argument field and its schema |
| `DoorNumberLiteral.swift` | Exact numeric literal accepted at the door |
| `DoorObjectDecoder.swift` | Read declared fields and nested values from a door object |
| `DoorObjectSchema.swift` | Declared fields and constraints of a typed object |
| `DoorSchemaBuilder.swift` | Generate a checked schema from declared fields |
| `DoorStringOrBool.swift` | String-or-boolean argument wire form |
| `DoorStringOrInteger.swift` | String-or-integer argument wire form |
| `DoorStringOrList.swift` | String-or-list argument wire form |
| `DoorStringOrObject.swift` | String-or-object argument wire form |
| `MemoryRootArguments.swift` | Declared arguments shared by memory-root actions |
| `NonEmptyFields.swift` | A nonempty list of declared fields |
| `ReadOrder.swift` | The one ordering vocabulary of collection reads: in a field whose every choice is an ordering, each natural spelling of newest or oldest first reads as the field's own word for that direction |
| `ToolArguments.swift` | Admit and normalize tool arguments against their declared schemas |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Catalog

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Catalog/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Catalog/ -->
| File | Owns |
|---|---|
| `ActionAnswers.swift` | Action lines combine declarations and successful field names from `chat/answers.json`. Script observations and `answered` put declared keys first only when present in this answer's safe names |
| `ActionCatalog.swift` | Checked executor names, descriptors and schemas |
| `ActionDescriptor.swift` | Bind checked argument shapes, descriptions and executors |
| `AppAction+Preview.swift` | Action-owned preview eligibility |
| `AppAction.swift` | Action declarations, folded gates, argument policy and effect receipts |
| `AppActions+AbilityGroup.swift` | Ability action declarations |
| `AppActions+AgentGroup.swift` | Agent action declarations |
| `AppActions+AgentPageVerbs.swift` | Owner page commands for Desk, memory, Graph, identity and helpers |
| `AppActions+BotGroup.swift` | Bot action declarations |
| `AppActions+BrowserGroup.swift` | Browser action declarations |
| `AppActions+CanvasCraft.swift` | The canvas craft guide pane.show's guide carries: motion and drift, paint, curves, groups, the stretch line, text that fits its box or runs as a paragraph, an image item, the kit (its pieces, its list, progress, tile and hero blocks, numbers, freshness, loading), chart stacks, sectors and cells, chart references, callouts, x ranges, uncertainty bands, picked inks, a highlighted series, small multiples and a linked cursor, the canvas's family colour words, and what makes a drawing and a chart look finished |
| `AppActions+ChatGroup.swift` | Chat action declarations |
| `AppActions+ChatHistoryGroup.swift` | ChatHistory action declarations |
| `AppActions+ComesToMind.swift` | The ask's nearest reads among the agent's own parts, ranked as find ranks, for the turn's context |
| `AppActions+CompositionCraft.swift` | The compositions guide pane.show's guide carries first: stat (with its tone and better way), gauge (its forms, zones' names and target), status table and timeline (its tones, spans and newest) blocks the agent fills with data, the kit calls that return them, binding their fields by name into the view's reads (a read's past among them, for a stat's trace or a chart's line), how a stale or unresolved bind shows, one whole example, where charts and the kit's ready blocks take over, and the view block that shows any source of pixels (its src, frame, admission, live page session, sound and limits) |
| `AppActions+Contracts.swift` | Argument shapes, dependency flags and canonical live contracts |
| `AppActions+Declarations.swift` | Seed actions, owner schemas, fixed input and hot-action vocabulary |
| `AppActions+DeskGroup.swift` | Desk action declarations |
| `AppActions+Discovery.swift` | Guides, schema constraints, examples and scalar-list discovery |
| `AppActions+FaceAuthority.swift` | Whether a page's call carries authority, answered from this catalog for the marks `PartFaces` puts on what it sends a renderer: an action the catalog does not know, an irreversible one, one the user owns or reaches, one that takes or writes a secret, stages an approval or moves money, and a `setting.set` on a setting the registry decides for the user (owner-only, on Trust, or carrying a decision check that is not the mind's own) or does not know; nothing when the catalog or the settings cannot be read |
| `AppActions+FilesGroup.swift` | Files action declarations |
| `AppActions+HomeGroup.swift` | Home action declarations |
| `AppActions+KeptParts.swift` | The turn's matched abilities and run evidence, or a bounded preview ordered by failure and recent use |
| `AppActions+MacGroup.swift` | Mac action declarations |
| `AppActions+MemoryGroup.swift` | Memory action declarations |
| `AppActions+MindGroup.swift` | Register app actions for the mind group |
| `AppActions+PersonalAppsGroup.swift` | PersonalApps action declarations |
| `AppActions+PersonalityGroup.swift` | Personality action declarations |
| `AppActions+ProvidersConnectorsCapabilitiesVerbs.swift` | The verbs the rows of Providers, Connectors (Telegram, iPhone, agents) and Capabilities call that no other verb runs; each is a `connections` host verb running the code its row ran |
| `AppActions+QueueGroup.swift` | Queue action declarations |
| `AppActions+Ranking.swift` | One action and page ranking. Contact names follow their own session capabilities. Automatic suggestions need direct support or a standout match |
| `AppActions+SenseVerbs.swift` | Sense actions and their offered declarations |
| `AppActions+SettingsGroup.swift` | Settings action declarations |
| `AppActions+StudioGroup.swift` | Studio action declarations |
| `AppActions+TraceGroup.swift` | Trace action declarations including conversation and cutoff for kept calls |
| `AppActions+TrustSettingsVerbs.swift` | The verbs Trust's and Settings' rows call beyond `setting.set` and the existing backup, history and grant verbs: the Mac's own buttons, each the user's lever where it needs the user at the Mac |
| `AppActions.swift` | One native/authored/sense inventory and policy bindings |
| `NativeActionRoutes.swift` | `NativeActionRoutes`, `runNativeAction`, `swiftNativeActionRecords`; canonical native receipts |
| `NativeSkillRegistryActions.swift` | user-facing enable through `Parts`; `enableSkill` |
| `PartFaces+AuthoredPageDescriptions.swift` | Declared authored pages for discovery |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/ -->
| File | Owns |
|---|---|
| `ActionContext.swift` | Admitted action context and dispatch ports |
| `ActionRuntime.swift` | Dispatcher dependencies and root-bound memory |
| `AnswerRoom.swift` | Turn answer budget and its turn part |
| `BodyDecidedRow.swift` | Present a decision and its count |
| `BodyDecisionRollups.swift` | File rolling decisions on one row per key, folding every active record of the key into it, and give settled rollups a new identity |
| `ChatToolDispatchTracer+ActAccount.swift` | Account for declared reads, effects and nested steps at completion |
| `ChatToolDispatchTracer+Called.swift` | A landed call of one action kept whole as a value (`called`): its own arguments exactly, only when no redactor would alter them, its action takes and writes no secret, and they fit 16 KiB |
| `ChatToolDispatchTracer+MacActVerdict.swift` | `macActVerdict`: a Mac act's compact receipt verdict, read from its final result, with what was seen after it and how its declared expectation was judged |
| `ChatToolDispatchTracer.swift` | Preserve redacted failures and match direct and nested repairs to their own ability runs |
| `ChatToolInvocation+ToolParts.swift` | Typed invocation values for dispatcher, program and observation calls |
| `ChatToolJSONRedaction.swift` | `ChatToolJSONRedaction`, `redactedResultJSON`: Redact before preview bounds. |
| `ChatToolOutcome+DispatchSettlement.swift` | `ChatToolOutcome`: Share exact classification; preserve effect and repair evidence. |
| `ChatToolSessionInjection.swift` | `ChatToolSessionInjection`: Caller input cannot verify identity. |
| `ProviderToolResultPage.swift` | Redact, retain and project provider results |
| `ProviderToolResultRecoveryStore+Paging.swift` | Checked paging, search, selection and continuation with a receipt lookup for unavailable output |
| `ProviderToolResultRecoveryStore.swift` | Retained provider results, cache ownership and experience detail horizon |
| `RequestInteractionArgs.swift` | Declared arguments for `RequestInteractionArgs` |
| `TimeNowArgs.swift` | Declared arguments for `TimeNowArgs` |
| `ToolDispatchClient+Approval.swift` | Forward approval decisions through the dispatch client |
| `ToolDispatchClient+Invocation.swift` | Dispatch with an explicit invocation |
| `ToolDispatcher+ActionDispatch.swift` | Normalized execution, results and part-write receipts |
| `ToolDispatcher+ActionValidation.swift` | Write-free action validation |
| `ToolDispatcher+Approval.swift` | Resolve checked tool admission and approval; a native action's arguments are decoded as its run decodes them before any preflight, so a preview and an approval refuse what the run would |
| `ToolDispatcher+ArgumentCoercion.swift` | `ToolDispatcher`: Boolean flag coercion |
| `ToolDispatcher+HostRoutes.swift` | Grok, host-contact and desktop routes |
| `ToolDispatcher+InlineInteraction.swift` | `ToolDispatcher`: `impl_request_interaction`, `requestedInteraction` with its permission and secret card stages |
| `ToolDispatcher+ResultPage.swift` | Read retained results, distinguish script-only observations and flush pending receipts before offering an exact trace lookup |
| `ToolDispatcher+SenseAdmin.swift` | `ToolDispatcher`: sense corner resolution and authorized raw material adapters |
| `ToolDispatcher+ToolCatalog.swift` | Built-in inventory, visibility and order |
| `ToolDispatcher+ToolManifest.swift` | Manifest projection from the catalog and Trust |
| `ToolDispatcher.swift` | Dispatcher construction, checked registry and schemas. Bundled seeds set the class, irreversibility and app switch floors for revisions. |
| `ToolResultPageArgs.swift` | Declared arguments for `ToolResultPageArgs` |
| `ToolResultSections.swift` | Structured result sections, head and tail previews, and search. Oversized locations point to raw recovery. |
| `Turn+ChatTools.swift` | `Turn` holds approved model override, image-generation admission and Make evidence |
| `TurnBodyAccess.swift` | Session and peer gates shared by turn reach and explicit body expansion |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Browser

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Browser/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Browser/ -->
| File | Owns |
|---|---|
| `BrowserActions.swift` | Register maps, web search and page reading actions |
| `MapsRouteArgs.swift` | Declared arguments for `MapsRouteArgs` |
| `MapsSearchArgs.swift` | Declared arguments for `MapsSearchArgs` |
| `ReadPageArgs.swift` | Declared arguments for `ReadPageArgs` |
| `WebSearchArgs.swift` | Declared arguments for `WebSearchArgs` |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/ChatHistory

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/ChatHistory/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/ChatHistory/ -->
| File | Owns |
|---|---|
| `ChatActions+Turn.swift` | Register turn reads, interaction and image actions |
| `ChatActions.swift` | Register workspace and chat history actions |
| `ConversationReader.swift` | Choose the human or agent conversation reader |
| `HumanConversationReader.swift` | Checked human transcript reads and opened views |
| `HumanConversationSnapshot.swift` | Transcript extent and delivery provenance |
| `ReadChatMessageArgs.swift` | Declared arguments for `ReadChatMessageArgs` |
| `SearchChatHistoryArgs+Attribution.swift` | Match recorded speakers, delivery details and absent attribution |
| `SearchChatHistoryArgs.swift` | Declared arguments for `SearchChatHistoryArgs` |
| `ToolDispatcher+ChatHistoryMessage.swift` | Keep selected-transcript gaps explicit. |
| `ToolDispatcher+ChatHistoryMetadata.swift` | Session metadata and receipt coverage |
| `ToolDispatcher+ChatHistoryProjection.swift` | Project persisted messages and explicit receipts |
| `ToolDispatcher+ChatHistoryReadout.swift` | Page transcript hits with trust and coverage |
| `ToolDispatcher+ChatHistorySearch.swift` | Track row precedence only for conversations spanning files and filter before ranking |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Contacts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Contacts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Contacts/ -->
| File | Owns |
|---|---|
| `AgentCancelArgs.swift` | Declared arguments for `AgentCancelArgs` |
| `AgentCommsActions.swift` | Register contact and agent communication actions |
| `AgentConnectArgs.swift` | Declared arguments for `AgentConnectArgs` |
| `AgentContactsArgs.swift` | Declared arguments for `AgentContactsArgs` |
| `AgentIntrospectArgs.swift` | Declared arguments for `AgentIntrospectArgs` |
| `AgentMessageArgs.swift` | Declared arguments for `AgentMessageArgs` |
| `AgentReadArgs.swift` | Declared arguments for `AgentReadArgs` |
| `DelegationStatusArgs.swift` | Declared arguments for `DelegationStatusArgs` |
| `DrivenAgentLaunch.swift` | Driven-agent launch admission: authorized program or refusal receipt |
| `PeerConversationArgs.swift` | Common message and read arguments |
| `RemoteNodeExecuteArgs.swift` | Declared remote-node execution arguments |
| `ToolDispatcher+AgentBridge.swift` | Execute driven-agent launches through admitted routes |
| `ToolDispatcher+AgentContacts.swift` | Discover and configure contacts, reading each displayed contact's last answer and exchange from one merged history |
| `ToolDispatcher+AgentReach.swift` | `performReach`: `programReach`, a part program's shell access check and launch plan |
| `ToolDispatcher+ChatGPTDot.swift` | `ToolDispatcher`: `chatGPTDotReadiness`, `chatGPTDotMessage` |
| `ToolDispatcher+ContactACP.swift` | Checked ACP sends retain sessions before prompting; session reads replay without a prompt. |
| `ToolDispatcher+ContactCancellation.swift` | Contact transport cancellation and unknown outcomes |
| `ToolDispatcher+ContactCommand.swift` | Launch, reply collection and delivery evidence for host commands |
| `ToolDispatcher+ContactConnection.swift` | Read one checked peer snapshot; preserve committed setup evidence. |
| `ToolDispatcher+ContactLocalChat.swift` | A host's local chat server: its loaded model answers the conversation's history, streamed live. |
| `ToolDispatcher+ContactPresentation.swift` | Project contact availability and thread limits, including individual doors in detailed lists |
| `ToolDispatcher+DelegationStatus.swift` | `ToolDispatcher` `impl_delegation_status` |
| `ToolDispatcher+PeerExchange.swift` | A2A and NativeAgent exchange, delivery evidence and settlement |
| `ToolDispatcher+PeerRouting.swift` | Message and read admission and transport selection |
| `ToolDispatcher+RemoteNodes.swift` | Discover nodes and execute admitted remote-node requests |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Desk

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Desk/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Desk/ -->
| File | Owns |
|---|---|
| `DeskActions+Desk.swift` | Register Desk work and board actions |
| `DeskActions.swift` | Register delegation status actions |
| `DeskAddItemArgs.swift` | Declared arguments for `DeskAddItemArgs` |
| `DeskAddRefArgs.swift` | Declared arguments for `DeskAddRefArgs` |
| `DeskBlockedOnArgs.swift` | Declared arguments for `DeskBlockedOnArgs` |
| `DeskCloseArgs.swift` | Declared arguments for `DeskCloseArgs` |
| `DeskDeferArgs.swift` | Declared arguments for `DeskDeferArgs` |
| `DeskNagControlArgs.swift` | Declared arguments for `DeskNagControlArgs` |
| `DeskNoteArgs.swift` | A note and its optional acknowledgment of a page reviewed this turn |
| `DeskProgressFields.swift` | Declared arguments for `DeskProgressFields` |
| `DeskReadArgs.swift` | Declared arguments for `DeskReadArgs` |
| `DeskReadOffset.swift` | Declared arguments for `DeskReadOffset` |
| `DeskRepairAction.swift` | Desk storage repair receipts, recovery calls and debt settlement |
| `DeskSetCadenceArgs.swift` | Declared arguments for `DeskSetCadenceArgs` |
| `DeskSetNotifyArgs.swift` | Declared arguments for `DeskSetNotifyArgs` |
| `DeskSetStatusArgs.swift` | Declared arguments for `DeskSetStatusArgs` |
| `DeskUpdateItemArgs.swift` | Declared arguments for `DeskUpdateItemArgs` |
| `DeskWaitArgs.swift` | Declared arguments for `DeskWaitArgs` |
| `DeskWorkLogArgs.swift` | Declared arguments for `DeskWorkLogArgs` |
| `ScheduleActions.swift` | Register scheduler actions and their private input shapes |
| `ToolDispatcher+DeskMutations.swift` | `ToolDispatcher`; raw mutation admission; checked waits and close |
| `ToolDispatcher+DeskNotifications.swift` | `ToolDispatcher`; stable scopes, mute windows, nag settlement |
| `ToolDispatcher+DeskRead.swift` | Canonical Desk paging with demand-driven text search and peer names |
| `ToolDispatcher+TableChange.swift` | Checked board edits and placement |
| `ToolDispatcher+TableRead.swift` | Table and piece reads with live facts |
| `ToolDispatcher+WorkspaceDesk.swift` | Page Desk records, children, notes and links without duplicating their previews |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Files

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Files/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Files/ -->
| File | Owns |
|---|---|
| `BashArgs.swift` | Declared arguments for `BashArgs` |
| `FileActions+FileContracts.swift` | Declared file read, metadata and mutation forms |
| `GitArgs.swift` | Declared arguments for `GitArgs` |
| `ShellArgs.swift` | Declared arguments for `ShellArgs` |
| `ShellCommandArgs.swift` | Declared arguments for `ShellCommandArgs` |
| `SwiftBuildArgs.swift` | Declared arguments for `SwiftBuildArgs` |
| `SwiftPackageArgs.swift` | Common SwiftPM command argument contract |
| `SwiftTestArgs.swift` | Declared arguments for `SwiftTestArgs` |
| `ToolDispatcher+BuilderAudit.swift` | Redacted builder audits and bounded retention |
| `ToolDispatcher+BuilderInstaller.swift` | Installer launch, helper lifetime and settlement |
| `ToolDispatcher+BuilderPatchExecution.swift` | Patch admission and native execution through the dispatcher |
| `ToolDispatcher+BuilderPatchGrammar.swift` | Patch grammar, path authority and range-less application |
| `ToolDispatcher+BuilderProcess.swift` | Checked workspace and required SwiftPM shim admission before process launch; environment (the user's login PATH, as their terminal finds programs) and confinement |
| `ToolDispatcher+BuilderTools.swift` | Shell, Git and SwiftPM entry points. Builder launch and installer settlement live in `ToolDispatcher+BuilderProcess.swift` and `ToolDispatcher+BuilderInstaller.swift`. |
| `ToolDispatcher+FileAdmission.swift` | `ToolDispatcher`; file admission; call-scoped connectors |
| `ToolDispatcher+FileMutations.swift` | Checked writes, copies, moves and Trash |
| `ToolDispatcher+FileReads.swift` | Admitted file and metadata results and preview |
| `ToolDispatcher+SubprocessWork.swift` | `SubprocessWork`, `settle`; one process owner; output/audit settlement |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Helpers

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Helpers/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Helpers/ -->
| File | Owns |
|---|---|
| `BotActions.swift` | Register standing helper and shelf actions |
| `BotAskArgs.swift` | Declared arguments for `BotAskArgs` |
| `BotBudgetFields.swift` | Declared arguments for `BotBudgetFields` |
| `BotCadenceFields.swift` | Declared arguments for `BotCadenceFields` |
| `BotChatContract.swift` | Helper instructions reflect notebook access and note limits. Resolve Chat routing or the pinned model |
| `BotCreateArgs.swift` | Declared arguments for `BotCreateArgs` |
| `BotCronFields.swift` | Declared arguments for `BotCronFields` |
| `BotDeleteArgs.swift` | Declared arguments for `BotDeleteArgs` |
| `BotEventFields.swift` | Declared arguments for `BotEventFields` |
| `BotIntervalFields.swift` | Declared arguments for `BotIntervalFields` |
| `BotLearnArgs.swift` | Helper learning action with its enforced note length |
| `BotListArgs.swift` | Declared arguments for `BotListArgs` |
| `BotPauseArgs.swift` | Declared arguments for `BotPauseArgs` |
| `BotRunConversation.swift` | Preserve the initiating turn’s steering and recognize a requested check returned whole in its asking turn |
| `BotRunOnceArgs.swift` | Declared arguments for `BotRunOnceArgs` |
| `BotSettingsFields.swift` | Helper settings with the notebook limits used when saving |
| `BotUpdateArgs.swift` | Declared arguments for `BotUpdateArgs` |
| `ShelfEntryArgs.swift` | Declared arguments for `ShelfEntryArgs` |
| `ShelfReadArgs.swift` | Declared arguments for `ShelfReadArgs` |
| `StandingBotArgs.swift` | Common argument contract for standing helper actions |
| `StandingBotCall.swift` | Typed helper operation |
| `ToolDispatcher+BotAsk.swift` | Held helper conversation and progress |
| `ToolDispatcher+BotContracts.swift` | Helper admission, reporting audience and assignment timing |
| `ToolDispatcher+BotNotebook.swift` | Determine notebook writing access for helper instructions and check it again when writing |
| `ToolDispatcher+BotShelf.swift` | Read and export retained helper work |
| `ToolDispatcher+StandingBots.swift` | Helper definitions and status, including check counts and latest coverage apart from conversation replies |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Images

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Images/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Images/ -->
| File | Owns |
|---|---|
| `CodexFinalReply.swift` | Read the final-message file as reply evidence |
| `CodexImageGenerationHelp.swift` | `CodexImageGenerationHelp` enum |
| `CodexImageGenerationInvocation.swift` | Codex image runner arguments and output paths |
| `CodexImageGenerationProcessResult.swift` | Codex process outcome and reply evidence |
| `CodexImageGenerationRequest+Controls.swift` | Normalize supported Codex image controls |
| `CodexImageGenerationRequest.swift` | Codex image-generation request and inputs |
| `CodexImageGenerationResult.swift` | Generated image files and Codex reply evidence |
| `CodexImageRaster.swift` | Raster validation and type detection |
| `CodexImageReference.swift` | Validated image reference for a Codex request |
| `ImageGenerateArgs.swift` | Declared arguments for `ImageGenerateArgs` |
| `ImageGenerationAdmission.swift` | Image-generation policy admission and prompt bounds |
| `ImageGenerationOutputFormat.swift` | Resolve image output formats |
| `ImageGenerationToolError.swift` | Typed image generation failures |
| `OpenAIImageGenerationRequest.swift` | OpenAI image-generation request options |
| `OpenAIImageGenerationResult.swift` | OpenAI image bytes and revised prompt |
| `SwiftCodexImageGenerationClient.swift` | Isolate Codex image execution and retain produced images through Stop |
| `SwiftOpenAIImageGenerationClient.swift` | Admit declared OpenAI image routes and report per-item failures |
| `ToolDispatcher+ImageGeneration.swift` | Work-owned image generation and per-file settlement |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Mac

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mac/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Mac/ -->
| File | Owns |
|---|---|
| `ChatMacIntegrationToolBridge.swift` | Bind Mac integrations to the originating turn |
| `FourVerbPixelAttachment.swift` | Crop before deduplication; bounded JPEGs retain capture provenance; a requested picture ends in one `Verdict`: attached, unchanged or unavailable with its reason; an act's comparable pictures say where the picture changed (its nearest clear change from the act's point), or that it differs only faintly or not at all at the sampled resolution, and crop the picture to a clear change, as evidence, never verification |
| `MacActions+Act.swift` | One admitted Mac act and compound steps; a named act may name one of the app's windows by title |
| `MacActions+Builder.swift` | File, Git, shell, SwiftPM, install, restart and remote nodes |
| `MacActions+Controls.swift` | Clipboard, menus and Mac navigation |
| `MacActions+Perception.swift` | Screen capture, Mac reads (a look may name one of the app's windows by title), pointing, wait and activity |
| `MacActions+System.swift` | Location, volume and system information |
| `MacActions.swift` | Assemble Mac descriptors in their declared order |
| `MacCallScene.swift` | Invocation key for a held Mac scene |
| `MacNoArgs.swift` | Empty arguments for location and remote node listing |
| `MacWireArgs.swift` | Shared dispatch adapters for checked Mac arguments |
| `SwiftToolDispatcherFourVerbLiveScene.swift` | Hold bounded visual motion and occlusion |
| `SwiftToolDispatcherFourVerbPerceptionSource.swift` | `SwiftToolDispatcherFourVerbPerceptionSource`; masked capture; visual recognition; live preview |
| `ToolDispatcher+ActivityQuery.swift` | `ToolDispatcher`: Bound reads by capture and origin gates. |
| `ToolDispatcher+DesktopPixels.swift` | `ToolDispatcher`, `desktopPixelsRequested` (an app, part or window asks for that window, not the desktop), `desktopPixels`; masked capture, where a window drawn shrunken (a Mission Control thumbnail) shows when the picture holds under 0.3 pixels per point of its content, too few to read, or when none of its app's windows of that shape holds a secret field; settled saves |
| `ToolDispatcher+MacControlNeed.swift` | `ToolDispatcher`: `macControlCategoryNeedEnvelope`, `builderFullMacRequired`, `fileOpsNeedEnvelope` |
| `ToolDispatcher+MacIntegration.swift` | `ToolDispatcher`; declared integration admission; checked routes and maps |
| `ToolDispatcher+MacPoint.swift` | `mac.point`: in a turn the user began, ring one control or spot a look found, or one of the app's own controls by name, with a one-line label; nothing is clicked |
| `ToolDispatcher+MacVerbs.swift` | Execute the four admitted Mac verbs; an act's after is admitted as before, plus a plain text one judged on the act's window and quoted as the typed text when it holds text the call types; a step's until and within are admitted only together and a wait step is verb wait only; an act's deadline grows by the waits its steps declare; effects occurred only when input left the hand; a look or one named act may name one of the app's windows by title |
| `VisionLiveSceneSnapshot.swift` | Dispatcher-local visual continuity snapshot |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/PersonalApps

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/PersonalApps/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/PersonalApps/ -->
| File | Owns |
|---|---|
| `EmptyPersonalIntegrationArgs.swift` | Empty connector argument shape |
| `MailAttachmentRead.swift` | `MailAttachmentRead`: one local Mail attachment's bytes for mail.save_attachment |
| `PersonalAppActions+Calendar.swift` | Calendar schemas and dispatch bindings |
| `PersonalAppActions+Contacts.swift` | Contacts schemas and dispatch bindings |
| `PersonalAppActions+Mail.swift` | Mail attachment schema and dispatch binding |
| `PersonalAppActions+Notifications.swift` | Mac and phone notification schemas and bindings |
| `PersonalAppActions+Reminders.swift` | Reminders schemas and dispatch bindings |
| `PersonalAppActions+Spotlight.swift` | Spotlight schema and dispatch binding |
| `PersonalAppActions.swift` | Assemble personal app descriptors in their declared order |
| `PersonalIntegrationArgs.swift` | Common connector argument contract |
<!-- END GENERATED BLUEPRINT -->

#### AppDoor/Dispatch/Studio

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Studio/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Dispatch/Studio/ -->
| File | Owns |
|---|---|
| `StudioActions+Studio.swift` | Register canon, journal, recall and shelf actions |
| `StudioActions.swift` | Register the Studio dream diary action |
| `StudioCanonArgs.swift` | Declared arguments for `StudioCanonArgs` |
| `StudioCanonProposal.swift` | `StudioCanonProposal`: Stage independently; only a trusted live seat decides canon. |
| `StudioCanonResolveArgs.swift` | Declared arguments for `StudioCanonResolveArgs` |
| `StudioCanonSeatGate.swift` | `StudioCanonSeatGate`: Bind canon authority to the live trusted turn. |
| `StudioCanonTending.swift` | Settle Studio canon cards independently |
| `StudioCanonTendingReport.swift` | Studio canon decisions and retained evidence |
| `StudioConsultArgs.swift` | Declared arguments for `StudioConsultArgs` |
| `StudioConsultReadArgs.swift` | Declared arguments for `StudioConsultReadArgs` |
| `StudioJournalAmendArgs.swift` | Declared arguments for `StudioJournalAmendArgs` |
| `StudioJournalArgs.swift` | Declared arguments for `StudioJournalArgs` |
| `StudioOriginFields.swift` | Declared arguments for `StudioOriginFields` |
| `StudioRecallArgs.swift` | Declared arguments for `StudioRecallArgs` |
| `StudioReceptionFields.swift` | Declared arguments for `StudioReceptionFields` |
| `StudioRelationFields.swift` | Declared arguments for `StudioRelationFields` |
| `StudioShelfReadArgs.swift` | Declared arguments for `StudioShelfReadArgs` |
| `StudioShelfSetArgs.swift` | Declared arguments for `StudioShelfSetArgs` |
| `StudioShelfSlotFields.swift` | Declared arguments for `StudioShelfSlotFields` |
| `StudioStanceFields.swift` | Declared arguments for `StudioStanceFields` |
| `StudioWorkFields.swift` | Declared arguments for `StudioWorkFields` |
| `ToolDispatcher+Studio.swift` | `ToolDispatcher`; durable journal; derived failures |
| `ToolDispatcher+StudioCanon.swift` | `ToolDispatcher`, `impl_studio_canon`, `impl_studio_canon_resolve`; live-turn resolution |
<!-- END GENERATED BLUEPRINT -->

#### Cognition/Attention

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/Attention/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/Attention/ -->
| File | Owns |
|---|---|
| `Attended.swift` | Carry the evidence admitted into a thought |
| `AttentionNotebook.swift` | Read the attention notebook and merge changes under lock |
| `AttentionState.swift` | Retain attention batches, crossings and returns |
| `AttentionStream.swift` | Deliver cognitive thoughts, returns and rest through the attention stream |
| `MindStream+Night.swift` | Night and rest admission, cognition settlement and handoff; every night runs on the mind's own turn, whoever asked for it; its dreams reach the mind through the record, as the owed happenings their publication posts, never handed over in memory. |
| `MindStream+ReturnProgress.swift` | Recover verified actions and dated observations for the same interrupted personal Desk return without settling the answer |
| `MindStream+Returns.swift` | Return conversations under their access ceiling, settle whole inline answers and preserve causal moments, waits and endings |
| `MindStream+Settlement.swift` | Thought claims and checked completion from live, steered and recovered turns. Only source words from an unsteered thought's successful reads reach open questions. |
| `MindStream+Thought.swift` | Thought admission, opening material, scheduled recall subjects and causal offer spending. A dream is owed first and alone. Its thought opens only on its dreams, with no part offered, and asks what stays so the answer carries the dream into the lineage unsteered. |
| `MindStream.swift` | Attention-stream admission, held work, lifecycle and close settlement. |
| `ResidentAttention.swift` | Hold the resident attention projection and its checked updates |
<!-- END GENERATED BLUEPRINT -->

#### Contacts/Hosts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/Hosts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/Hosts/ -->
| File | Owns |
|---|---|
| `AgentBridgeRuntime.swift` | `AgentBridgeRuntime` |
| `AgentHostConfigWriter+Environment.swift` | Host environment-file creation, ownership checks and removal. |
| `AgentHostConfigWriter+Goose.swift` | `AgentHostConfigWriter`: `writeGooseEntry`, `removeGooseEntry` |
| `AgentHostConfigWriter+Messaging.swift` | Messaging-permission grants and removal through checked host config splices. |
| `AgentHostConfigWriter.swift` | Checked host file edits, staged replacement and owned backup transactions. |
| `AgentHostConnection.swift` | `AgentHostConnection`, `builderWorkspaceRoot`, `isNamedConnect`, `verifySetup` |
| `AgentHostDirectory.swift` | `AgentHostDirectory`, `bridgeDiscoveryDirectory`, `peerDescriptorDirectory`, `installation.evidence`, `executables`, `discoveryWords`, `searchPaths`, `messagingPermissionsPath`, `messagingPermissionSyntax` |
| `AgentHostRow+Codex.swift` | Discover the signed Codex client inside the registered Desktop app |
| `AgentHostRow+SignedRelease.swift` | Keep an approved contact's program current across updates signed by the same vendor |
| `AgentRecipeStore+Schema.swift` | Writes require the exact Codable recipe shape. |
| `AgentRecipeStore.swift` | `AgentRecipeStore`, `Resources/agent-hosts.json`, `Resources/grok-routine.json`, `AgentHostDirectory.rows`, `AgentHostRow.A2A`, `recipe(for:)`, `load`, `recipe`, `launch`, `read`, `write`, `learn`; dry-run mode belongs to the explicit conversation operation |
| `JSONEntrySplice.swift` |  |
| `MacOperationContext+AgentDriver.swift` | Driver binding and explicit Mac context for agent operations. |
| `TOMLEntrySplice.swift` | `TOMLEntrySplice` enum; byte-preserving TOML table splicing and ownership fields |
<!-- END GENERATED BLUEPRINT -->

#### Contacts/Peers

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/Peers/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/Peers/ -->
| File | Owns |
|---|---|
| `AgentA2ACard.swift` | `AgentPeerDiscovery`, `authenticatedInterface`, `a2aCheck`, `listTasks`, `resolve` |
| `AgentConnectionProbe.swift` | Bounded connection challenge and observed return evidence. |
| `AgentContactHealth.swift` | Read presence and check-in routes together, keep reply health tied to exchange evidence, verify and repair contacts |
| `AgentContactIdentity+PeerStore.swift` | Peer identity and handles projected from the checked contact store. |
| `AgentContactRow.swift` | Shared contact health and per-door grants |
| `AgentDiscoveryOffer.swift` | Retain and update checked peer discovery offers |
| `AgentDiscoverySession.swift` | `AgentDiscoveryCandidate`, `AgentDiscoverySession`, `app.installed` |
| `AgentLocalHealth.swift` | Keep exact local contact-health evidence and checked updates |
| `AgentPeerContact.swift` | Saved contact identity, routes, session capabilities, Trust switches and connection evidence |
| `AgentPeerContactState.swift` | Contact connection state and its user-facing meaning. |
| `AgentPeerCredentials.swift` | Checked peer credential lookup, readiness and dedicated credential binding. |
| `AgentPeerDiscovery.swift` | `AgentPeerDiscovery`, `probe`, `Launch`, `agentProgramLaunch` |
| `AgentPeerPolicy.swift` | `AgentPeerPolicy`, `peerFailure`, `peerAuthorizeInterface` |
| `AgentPeerStore+ConnectionEvidence.swift` | Connection challenge, round-trip proof, availability and evidence repair writes. |
| `AgentPeerStore+Relinks.swift` | Ordered contact identity relinking and retired conversation links. |
| `AgentPeerStore.swift` | Checked contact persistence, route edits, Table and Trust switches, and turn summaries using the recipes that validated the contacts |
| `AgentPeerStoreError.swift` | Checked contact-store failures and repair instructions. |
| `AgentRoundTripProof.swift` | Round-trip route identity, versions and credential evidence. |
| `PeerTrust.swift` | `PeerTrust` |
<!-- END GENERATED BLUEPRINT -->

#### Contacts/Transports

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/Transports/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Contacts/Transports/ -->
| File | Owns |
|---|---|
| `ChatGPTDotConversation.swift` | `ChatGPTDotConversation`, `refresh`, `conversation`, `TurnAdmission` |
| `ChatGPTDotIPCTransport.swift` | `ChatGPTDotIPCTransport`, `listen`, `reconnect`, `stop`, `readiness` |
| `DesktopAgentConversationRoute.swift` | Desktop courier turn admission, constrained dispatch and retained send settlement. |
| `DesktopChatRoute+ThreadMemory.swift` | Opening-message identity retained per desktop contact and thread. |
| `DesktopChatRoute+Window.swift` | Active AX window, thread, composer, input and reply observation. |
| `DesktopChatRoute.swift` | Desktop send and read admission with exact-return certainty and settlement. |
| `DesktopComposer.swift` | The compiled desktop routes' shared step failure and exact composer read. |
| `DesktopConversationTools.swift` | Verified desktop courier tool dispatch and send evidence. |
| `DesktopLane.swift` | Desktop ticket ownership, user priority and safe keyboard handover. |
| `DesktopRouteObservation.swift` | Sendable observation owns locked wake state; AX and workspace events wake cancellable desktop waits. |
| `GrokBotConnection.swift` | `Resources/abilities/grok-bot-setup.js`, `Parts.call`; Uncertain setup never authorizes resend. |
| `GrokBotRoute.swift` | Grok send route and retained waiter handoff with cancellation and uncertain-send settlement. |
| `GrokInboundReply.swift` | `TurnAdmission.admittedRun`, `settle`; Claim and retain handovers through actual exit. |
| `GrokRequestStore.swift` | Durable Grok request admission, reply retention, recovery and pruning. |
<!-- END GENERATED BLUEPRINT -->

#### Conversations/Transcripts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Conversations/Transcripts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Conversations/Transcripts/ -->
| File | Owns |
|---|---|
| `ChatExport.swift` | Render conversation and message Markdown exports |
| `ChatMessage.swift` | Checked transcript codec and shared chat protocol conformances |
| `ChatMessageMetadata+Tags.swift` | Stored tags for setup, transcript and turn failure |
| `ChatSecretRedactor.swift` | `ChatSecretRedactor` typealias |
| `ChatSessionDirective.swift` | `ChatSessionDirective.recordURL`. |
| `ChatSessionIndexReconciler.swift` | `ChatSessionIndexReconciler` actor; `reconcile` selects repairs and commits through ChatSessionIndexFile |
| `ChatShellConversationRow.swift` | Project conversation titles, previews, sorting and room classification |
| `ChatShellEnvelope.swift` | Project message provenance and bridge routing metadata |
| `ChatShellOpeningLine.swift` | Read and cache revision-keyed opening speech and last turns |
| `ChatStreamingTailBox.swift` | Live streaming tail and its settled content |
| `ChatTranscriptCache.swift` | Revision-checked saved rows and backward JSONL paging for transcript readers |
| `ChatTranscriptDidChange.swift` | Typed transcript invalidation notification |
| `ChatTranscriptEvidenceRendering.swift` | Persisted receipt evidence for history; a script's calls read as metadata, never raw results |
| `ChatTranscriptLineCountCache.swift` | Validate line counts under the transcript lock and carry a known count across a verified single-row metadata edit |
| `ChatTranscriptToolMessageKind.swift` | `ChatTranscriptToolMessageKind` enum; `pendingApprovalID`, `pendingApprovalReason` |
| `ChatTurnCompleted.swift` | Typed terminal-turn notification |
| `TranscriptAttachmentPreview+Path.swift` | Read preview metadata from saved attachment paths |
| `TranscriptAttachmentPreviews.swift` | Prepare and cache attachment thumbnails |
| `TranscriptReadout+Attachments.swift` | Attach prepared previews to transcript groups and cards |
| `TranscriptReadout.swift` | Transcript/card structures, page-bounded inline mounts and structural message grouping |
| `TranscriptRowFace+Mac.swift` | Mac and phone transcript row faces; unreadable tool input names its cause. |
| `TranscriptsFacade+Reading.swift` | Read Chat counts, folds and saved cards together without publishing a display or decoding thumbnails for text |
| `TranscriptsFacade+SessionMutations.swift` | Canonical session creation, archive and generation-checked clearing |
| `TranscriptsFacade.swift` | Share live row merging between the display and independent Chat reads while keeping reader extents and publication in the window |
<!-- END GENERATED BLUEPRINT -->

#### Engine

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Engine/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Engine/ -->
| File | Owns |
|---|---|
| `AgentVoice.swift` | Agent name grammar and lock-protected live voice shared across presentation surfaces |
| `AppRelaunch.swift` | Wait for exit before relaunch; request quit when the originating turn settles or stalls. |
| `BodyField+Rooms.swift` | Room-facing console and application snapshot and the body's four-hour window history |
| `BodyField.swift` | Gated body joints, turn-free room readings, structural wakes and daily front-app and place happenings |
| `BodyNerve.swift` | `BodyNerve`: each beat re-reads the body; a newly felt deviation becomes a somatic signal and a fault owes repair, kept with why it is owed (a failure settles only by a pass) |
| `ChatUpdateNote.swift` | Version note selection and launch transaction with supplied bundle resource/version inputs |
| `EngineCarriedHabits.swift` | Join terminal and dispatch evidence off-turn to record carried-work trials from the agent's thoughts |
| `EngineDaySense.swift` | Clock-driven day perception with authorized calendar titles, posted once per local day as a world happening |
| `HostVerbEffect.swift` | Host action effect prepared by its owner |
| `MacAssistantParts.swift` | Admit local assistant parts |
| `MindLifetime.swift` | `MindLifetime`: the body's one mind, absent until setup; one serial owner of start, reset and close |
| `NativeAgentEngine+Composition.swift` | Root-bound ports route typed matters and hold automatic Doctor admission through the snapshot save |
| `NativeAgentEngine+Launch.swift` | Ordered process admission, resident startup and launch reconciliation |
| `NativeAgentEngine+LaunchSeeds.swift` | Install, follow and retire bundled ability seeds |
| `NativeAgentEngine+Quit.swift` | Close admission and drain turn, producer and resident settlement, naming each owner it waits on |
| `NativeAgentEngine+ResidentRefresh.swift` | `NativeAgentEngine`; Defer mind/context reload until admitted turns settle |
| `NativeAgentEngine+Tools.swift` | Construct and serve scoped engine app doors |
| `NativeAgentEngine.swift` | Root composition, including the helper scheduler’s access to the resident attention router |
| `NativeAgentEnginePorts.swift` | Mac app ports supplied at engine construction |
| `UserFacingError+EngineRoute.swift` | Plain failure remedies and full-width POSIX error interpretation |
| `WakeResetThrottle.swift` | Throttle and reset URLSession.shared on wake |
<!-- END GENERATED BLUEPRINT -->

#### Face/Acts

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Face/Acts/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Face/Acts/ -->
| File | Owns |
|---|---|
| `DeskActionOutcome.swift` | Success and wording for a Desk action |
| `DeskActionResultReader.swift` | Interpret tool receipts for Desk actions |
| `DeskFaceActions.swift` | Desk's Mac-only places (editors, palette, clipboard, the item shown) as links its rows open, and the owner code behind desk.refresh, desk.remind and desk.veto |
| `DeskQuickAction+Presentation.swift` | Pending wording for Desk actions |
| `DeskTaskStart.swift` | Started Desk item and its carrying job |
| `DeskToolDispatchRouter.swift` | Dispatch a user Desk click through gated admission and report its outcome |
| `FaceActRouter+Capture.swift` | Finite native capture reads and checked Diagnostics run presentations |
| `FaceActRouter+Cognition.swift` | Copied Observatory commands use the resident mind's checked outcomes and configuration |
| `FaceActRouter+CredentialReads.swift` | Credential reconciliation reads owners without repeating saves or provider requests |
| `FaceActRouter+Owners.swift` | Body onboarding and research acts return their owner's checked outcomes |
| `FaceActRouter+SettingsConnectors.swift` | Connector settings use credential and allowlist owners, then reconcile their live transport |
| `FaceActRouter+SettingsPrivacy.swift` | Typed credential redaction for body failures and probe replies before either face transport |
| `FaceActRouter+SettingsProviders.swift` | Provider acts use checked routing transactions, credential owners and committed account readbacks |
| `FaceActRouter+SettingsTrust.swift` | Trust revision reads and preset acts with locked edit admission and committed policy readback |
| `FaceActRouter.swift` | Body act dispatch, explicit Trust watch refresh, renderer-call attachment and connection-owned observation lifetimes |
| `HandSense.swift` | `HandSense`: what the user changed by hand at the door reaches the agent's attention as a `world` line on the door `hand`, in the words a card would use; an answered card is not one, since its answer returns to the agent |
| `NativeAgentEngine+Asks.swift` | The user's tap on an ask: Send's one hidden card-answer ingress with the tap's identity added (`{pane or page, asked, tell, controls}` and one plain sentence), in the pane's conversation or, from a kept page, the conversation the tapping window has open; refused while a turn runs there |
| `NativeAgentEngine+Desk.swift` | Admit new user Desk tasks and start their carrying jobs |
| `NativeAgentEngine+PageVerbs.swift` | Packet key calls and page-owned verbs through the user's app door |
| `PursuitVeto.swift` | Settle user vetoes through the Desk store |
<!-- END GENERATED BLUEPRINT -->

#### Face/Facades

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Face/Facades/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Face/Facades/ -->
| File | Owns |
|---|---|
| `BrowserRuntimeStatus.swift` | Browser recovery availability |
| `ChatToolCatalogSnapshot+Status.swift` | Read checked tool availability from a catalog snapshot |
| `CodexAccountModelCatalog.swift` | `CodexAccountModelCatalog.modelCatalogItems`: the Codex models a person can select |
| `DeskFacade+LoadFailure.swift` | `DeskFacade.loadFailure` |
| `DeskFacade.swift` | Publish checked Desk board revisions, live updates and waiting counts |
| `InboxFacade.swift` | Publish settled ForPerson inbox changes, the newest open question and read failures while retaining disclosed rows |
| `MacIntegrationFacade.swift` | Publish checked grants and refresh watch readiness when local access or the authored catalog changes |
| `MemoryFacade.swift` | Canonical memory projections; committed column-region observations and checked graph reads through LatestRead |
| `NativeAgentEngine+ProviderSettings.swift` | Save a provider group's selection or a provider's key and republish routing to sessions, cognition and the phone |
| `PersonaFacade.swift` | Checked profile and document publication with independent save/read outcomes; the documents are read from and saved to mind |
| `ProviderChoices.swift` | Provider catalogs and shared descriptor, auth and reasoning conversion |
| `ProvidersFacade+Accounts.swift` | Checked account contracts, inheritance and committed routing publication |
| `ProvidersFacade+Adoption.swift` | Transactional Chat adoption preserving intentional overrides and pending edits |
| `ProvidersFacade+Probe.swift` | `ProvidersFacade`, `clearProvider`; Native probes and matched credential verification |
| `ProvidersFacade.swift` | Publish checked session controls and observed usage when routing, helper settings or the provider receipt changes |
| `SensesFacade.swift` | `SensesFacade`: the work pane's sense view, current against the senses as last read, refreshed by their owners |
| `ToolCatalogStatus.swift` | Tool availability and status words |
| `ToolReceipts.swift` | Frozen tool facts, shared status and exact successful persona-write receipts |
| `ToolsFacade+CapabilityActions.swift` | Mac actions and browser previews use canonical routes and publish their cached state |
| `ToolsFacade.swift` | Read and publish tool catalogs, authored tools and action receipts |
| `TrustFacade.swift` | Checked policy, audit and capability publication through canonical mutation owners |
<!-- END GENERATED BLUEPRINT -->

#### Face/Projections

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Face/Projections/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Face/Projections/ -->
| File | Owns |
|---|---|
| `ClockFeedState.swift` | Current clock rows or clock-read failure |
| `ContextReceiptProjection.swift` | Context receipt from turn evidence and the checked session selection, independent of composer refresh |
| `CountsFeedProjection.swift` | `CountsFeedProjection`: off-main counts and availability assembly, comparison and feed publication |
| `CountsStatusProjection.swift` | `CountsStatusProjection`: ordered off-main health, capture, download and toast values, plus phone page invalidation |
| `DeskActivityPresentation.swift` | Desk availability, movement and expiry; a job carrying an item is its movement |
| `DeskBoardRead.swift` | Checked Desk snapshot and independent source failures |
| `DeskPagePresentation.swift` | Desk page snapshots, measured activity, parking and next state deadline; stuck-reason and chat-draft words |
| `EngineFaceCognitionProjection.swift` | Frozen Observatory detail becomes finished controls, sections, body signals and provenance rows |
| `EngineFaceContextProjection.swift` | Connection-held context summary rows; saved disclosure belongs to the document demand |
| `EngineFaceMacControlProjection.swift` | Driver and Trust events publish the canonical Mac-control presentation |
| `EngineFaceMindProjection.swift` | Independently held memory, cognition and event-driven context health presentations |
| `EngineFaceProjection.swift` | Body owner observations assemble finished Shared presentations off main, without consulting face slots |
| `EngineFaceThreadProjection.swift` | Finished contact rooms, helper history and record-bound Stop/resend commands |
| `EngineFaceWorkProjection.swift` | Finished Desk search/details, Make grants and version-bound Sense presentations from body owners |
| `NamedRow.swift` | Look up exact or named rows and report stale selections |
| `OtherRunningChats.swift` | Read concurrent work in other conversation rooms |
| `PanelFreshnessOwner.swift` | `PanelFreshnessOwner`: canonical panel receipts, ordered refresh admission and off-main face publication |
| `PresentationFaces.swift` | Root-scoped authored copy from frozen inputs; each copy key posts its finished snapshot to the face feed |
| `PresentationValues.swift` | Shared health and capability presentation values and display-string truncation |
| `ProviderFaceProjection.swift` | Publish prepared composer controls in order, rebuilding off main only for changed provider or catalog inputs |
| `RuntimeReadError.swift` | `RuntimeReadError`: unreadable feed detail shared by checked runtime readers |
| `RuntimeReadProjection.swift` | Checked activity and the selected route's last observed input against its verified model window |
| `RuntimeReadouts+Configuration.swift` | `RuntimeReadouts.Configuration`; Checked search and routing configuration reads |
| `RuntimeReadouts+Feeds.swift` | Run history, browser status and bounded evidence tails |
| `RuntimeSummaryModels.swift` | `KernelGuardrail`, `AutonomyKernelSummary`; Policy-only summaries |
| `SessionFaceProjection.swift` | Publish changed rows, ordered session lists, navigation and active searches together from each session snapshot |
| `SettingsFeedProjection.swift` | Ordered settings-group admission, off-main projection and equal-value suppression |
| `TodayConversations.swift` | Read revision-aware Today transcript and contact evidence |
| `TodayDreamDigest.swift` | Read the latest dream title and mood |
| `TodayReadout.swift` | Observe, coalesce and publish Today source changes |
| `TodaySource.swift` | Read Today sources with their gaps and destinations, taking notes and their answers from one Inbox snapshot |
| `TodayWords.swift` | Today text formatting |
| `TurnCardReadout.swift` | `TurnCardReadout`; Off-main lifecycle and canonical approval projection |
| `TurnFaceProjection+Record.swift` | Each posted turn face folded into its turn's `TurnRecord` with the lifecycle owner's clock (each conversation's shown turn and the newest 32 turns kept), a turn's record settled at its canonical settlement (its terminal trace persisted), when its conversation's lifecycle leaves or moves to another turn, or when the conversation goes, and each move told once as `TurnRecord.Moved` with the signals of the parts that moved; a settlement with no record is still told as an end |
| `TurnFaceProjection.swift` | `TurnFaceProjection`: off-main finished turn faces, ordered from canonical owners and deduplicated before posting, each posted face also folded into its turn's record |
| `TurnRecord.swift` | `TurnRecord`: one turn's record as a view reads it (its declared plan as `turn.plan` holds it, its steps gathered by their stable ids across every face of the turn, each with the agent's own title when it named the step, with the outcomes their receipts gave and when each was first seen finished, the newest 50 kept and at least as many earlier as it saw counted, the ids it let go bounded to as many as it keeps, what is answering, its clock from the lifecycle owner, when the record last moved), settled when the turn ends, and the one message (`Moved`) that says which of its parts moved (`turn.step`, `turn.plan`) and whether it ended |
| `WorkOverviewRead+Today.swift` | Select Today approvals, Desk counts and conversations |
| `WorkOverviewRead.swift` | `WorkOverviewRead`, `project`, `row`, `text`; items needing the user's attention and the agent's jobs at work |
<!-- END GENERATED BLUEPRINT -->

#### Interactions

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Interactions/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Interactions/ -->
| File | Owns |
|---|---|
| `InlineCardModel.swift` | Inline card state, choices and control values. |
| `InlineCards.swift` | Inline card projection from canonical state, controls and outcomes. |
| `InlineInteractionCoordinator+ChatLifecycle.swift` | `InlineInteractionCoordinator`; Verify control effects. |
| `InlineInteractionCoordinator+Continuation.swift` | Claim before replay; settle after Stop; a continuation the app closed during is left waiting with its retry, never run again by itself. |
| `InlineInteractionCoordinator+MissingProvider.swift` | `InlineInteractionCoordinator.raiseMissingChatProvider`; Text-only resume. |
| `InlineInteractionCoordinator+Persistence.swift` | Checked same-row persistence and originating envelopes |
| `InlineInteractionCoordinator+Replay.swift` | Resume approved turns and replay the admitted tool call |
| `InlineInteractionCoordinator+Verification.swift` | Canonical owners alone confirm completion. |
| `InlineInteractionCoordinator.swift` | Transcript CAS owns answers; asks are matters born with origin doors and verified answers settle decide; an answered card whose continuation failed reads as went wrong until it continues |
| `InlineInteractionDelivery.swift` | Transcript-owned asks file one matter with origin doors; inbox pointers read ForPerson |
| `InlineInteractionModelOverride.swift` | `InlineInteractionModelOverride` enum; `binding` |
| `InlineInteractionNeed.swift` | `InlineInteractionNeed` enum; `blocksTurn`, `envelope` |
| `InlineInteractionPlatformPort.swift` | `InlineInteractionPlatformPort`; Platform effects, resolver authority. |
| `InlineInteractionRegistry.swift` | Checked inline interaction descriptors for connector, provider, permission and capability owners |
| `InlineInteractionSignatureWitness.swift` | MAC-bound immutable continuation witness; persisted claims grant no signing authority |
<!-- END GENERATED BLUEPRINT -->

#### LivingStatus

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/LivingStatus/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/LivingStatus/ -->
| File | Owns |
|---|---|
| `EngineCognitionModels.swift` | `LivingStatusSnapshot` and `DreamReport` completion and status interpretation |
| `LivingStatusFileWatch.swift` | Observe organism state, dream memory and the policy governing its reading |
| `LivingStatusOwner.swift` | Coalesce living readings and skip repeated Desk counts and failures |
| `LivingStatusRefreshCoalescer.swift` | `LivingStatusRefreshCoalescer` struct; `requestRefresh`, `completePass` |
| `NativeAgentEngine+DiagnosticsLivingStatus.swift` | Refresh diagnostics from published Desk revisions, cognition and file changes |
| `NativeAgentWidgetSnapshot.swift` | Shared widget wire and stale-activity interpretation; compiled directly into the widget extension |
| `WorkStatusPublication.swift` | Coalesced board publication for attention and widget; unknown identity withholds its name |
<!-- END GENERATED BLUEPRINT -->

#### Memory

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Memory/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Memory/ -->
| File | Owns |
|---|---|
| `GraphUpkeepOwner.swift` | One owner holds reviewed orphan identities and consumes their Apply token exactly once |
| `MemorySearchReading.swift` | One memory search's checked reply, independent of later snapshot publication |
| `MindMemoryJudgment+DigestEvidence.swift` | Redact, shape and budget the bounded judgment evidence packet |
| `MindMemoryJudgment+Interpretation.swift` | Run the selected after-turn digest and retain its checked answer |
| `MindMemoryJudgment+Promises.swift` | Group promises against checked open Desk items |
| `MindMemoryJudgment+Recall.swift` | Pack compact recall windows into one judgment, page longer evidence and cache checked relevance |
| `MindMemoryJudgment+Validation.swift` | Check each returned after-turn part against its evidence |
| `MindMemoryJudgment.swift` | Resolve judgment routes, invoke the provider and map failures |
<!-- END GENERATED BLUEPRINT -->

#### Parts/HostBindings

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Parts/HostBindings/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Parts/HostBindings/ -->
| File | Owns |
|---|---|
| `OwnedProgramExecution+MacOperation.swift` | Mac operation context from the held execution |
| `SecretRedactor.swift` | Insert and redact known secret forms in complete values |
| `SecretStream.swift` | Preserve redaction and UTF-8 boundaries across transport chunks |
| `ToolHost.swift` | Admitted primitive and nested app-call host |
| `ToolPrimitiveBroker+AX.swift` | Authorized accessibility reads |
| `ToolPrimitiveBroker+Arrivals.swift` | Held input and waiters |
| `ToolPrimitiveBroker+Connections.swift` | Socket and listener lifecycle |
| `ToolPrimitiveBroker+Fetch.swift` | Fetch transport and receipts |
| `ToolPrimitiveBroker+HTTPWire.swift` | HTTP, upgrade and event framing |
| `ToolPrimitiveBroker+Model.swift` | Nested model calls and their effects |
| `ToolPrimitiveBroker+Programs.swift` | Owned subprocess lifecycle |
| `ToolPrimitiveBroker+Reach.swift` | Destination and secret admission |
| `ToolPrimitiveBroker+Streams.swift` | WebSocket and SSE lifecycle |
| `ToolPrimitiveBroker.swift` | Primitive dispatch and resource settlement |
<!-- END GENERATED BLUEPRINT -->

#### PhoneSync/iCloud

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/iCloud/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/PhoneSync/iCloud/ -->
| File | Owns |
|---|---|
| `CloudKitAccountProbe.swift` | Opt-in CloudKit account status protected by the entitlement preflight. |
| `ICloudChatReplacementIntent.swift` | Decoded signed phone assistant-message replacement intent. |
| `ICloudConflatedSender.swift` | Phone progress mailbox and awaited sender closure. |
| `ICloudIncomingTurnForwarder+Delivery.swift` | Signed phone reply progress, terminal publication and retained delivery. |
| `ICloudIncomingTurnForwarder.swift` | Signed phone turn admission, handoff control, session and attachment preparation. |
| `ICloudIncomingTurnPort.swift` | Incoming phone turn engine port: resident chat, helper execution, presentation and control handoff |
| `ICloudIncomingVerifier+Disposition.swift` | Signed phone-message disposition and timestamp classification. |
| `ICloudIncomingVerifier.swift` | Checked pairing-secret and signed inbound control verification. |
| `ICloudPhoneCall.swift` | Signed bridge message and admitted phone route identity. |
| `ICloudPhoneRoute.swift` | Admitted signed phone route and exact reply destination. |
| `ICloudSeenIDDefaultsStore.swift` | Checked defaults-backed bounds for signed message replay IDs. |
| `ICloudTextDeltaCoalescer.swift` | Immediate full snapshots; clock sequences outrank prior runs. |
| `iCloudBridge+ChatAdmission.swift` | Signed phone chat admission, reply bindings, recovery and settlement. |
| `iCloudBridge+Connection.swift` | Checked CloudKit/account setup; push and lifecycle events own drains. |
| `iCloudBridge+DeliveryReceipts.swift` | Signed phone receipts accept their matter's phone obligation at arrival; transport evidence journal |
| `iCloudBridge+Pairing.swift` | Exact-item reconciliation gates signing; account claims and phone connection facts. |
| `iCloudBridge+Publication.swift` | Pairing-bound canonical status/catalog groups, presence and progress. |
| `iCloudBridge+Receiving.swift` | Authenticated phone receipt, retained drains and signed inbound delivery. |
| `iCloudBridge+ReplyDelivery.swift` | Observed acceptance, retained signed recovery and stable control and reply identities. |
| `iCloudBridge+SessionDelivery.swift` | Bound device route owns its run's phone movement; conflated progress joins before terminal recovery or a wordless ending. |
| `iCloudBridge.swift` | Canonical chat ledger, regular receive beat and timed bell-first reader while the phone is open. |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Settings/ -->
| File | Owns |
|---|---|
| `ChatSessionCommands.swift` | Resolve and execute mounted chat-session commands |
| `MobileTrustAction+PresetAction.swift` | trust preset action receipts |
| `MobileTrustAction+PresetPolicy.swift` | Plan the policy changes for a mobile Trust preset |
| `MoodTintPreference.swift` | Persisted mood tint preference |
| `NotificationDefaults+ToolInput.swift` | `NotificationDefaults`: `parseInput` |
| `QuietAdminActions.swift` | Register persona and introspection actions |
| `QuietArgumentRefusal.swift` | Typed argument refusal from an app-owned operation |
| `QuietBackupRestoreFailure.swift` | Typed backup restore failure and effect evidence |
| `QuietChatSessionCommandPort.swift` | Mounted chat-session command interface |
| `QuietChatSessionScope.swift` | Conversation scope for a mounted chat command |
| `QuietChatTranscriptPort.swift` | Mounted chat transcript reads |
| `QuietCognitionLane+Settings.swift` | Cognition-lane fields for Settings |
| `QuietCognitionLane.swift` | Settings identity of a cognition lane |
| `QuietComposerCommandPort.swift` | Mounted chat composer command interface |
| `QuietComposerCommands.swift` | Inspect and act on a mounted chat composer |
| `QuietComposerEffort.swift` | Effort selection interface for a mounted composer |
| `QuietComposerModel.swift` | Model selection interface for a mounted composer |
| `QuietComposerOutcome.swift` | Composer command result |
| `QuietInboxHost+Commands.swift` | Inbox command targeting, authority and receipts |
| `QuietInboxHost.swift` | Mounted Inbox interface for checked reads and actions |
| `QuietLowerOnlySettingsHost.swift` | Settings operations, lower-only rows and checked Slack policy |
| `QuietProviderAccount+Settings.swift` | Provider account fields for Settings |
| `QuietProviderAccount.swift` | Provider account facts used in Settings |
| `QuietProviderModel.swift` | Provider model facts used in Settings |
| `QuietSetting.swift` | Checked setting declaration, read and write |
| `QuietSettingError.swift` | Typed Settings command failures |
| `QuietSettingWrite.swift` | Settings write effect and detail |
| `QuietSettingsHostProvider.swift` | Resolve the mounted Settings host |
| `QuietToolHost.swift` | UI-backed app actions |
| `QuietToolPresentationPort.swift` | Page presentation interface |
| `QuietTrustPresetOutcome.swift` | Receipt for applying a Trust preset |
| `QuietWriteDetail.swift` | Owned readback detail after a Settings write |
| `SettingsActions+Authority.swift` | Decision checks, direction rules and value decoding |
| `SettingsActions+AuthorityRows.swift` | Trust, posture and Mac control settings |
| `SettingsActions+BotSchedules.swift` | Bot cadence rows; mutation rereads canonical definitions |
| `SettingsActions+Models.swift` | Group model/account/effort transactions retain inheritance |
| `SettingsActions+Navigation.swift` | Settings navigation labels from the canonical registry with off-main discovery |
| `SettingsActions+Personality.swift` | Profile-owned name and checked-Trust dream controls |
| `SettingsActions+PlatformRows.swift` | Platform, cognition and research settings |
| `SettingsActions+RowBuilders.swift` | Checked setting constructors and write operations |
| `SettingsActions.swift` | Ordered catalog assembly and lookup |
| `SettingsHost.swift` | Mounted Settings interface for checked reads and writes |
| `ShotgunPreference.swift` | Persisted Shotgun preference |
| `SimpleViewMode+Preferences.swift` | Stored key and app settings for simple view mode |
| `TrustPolicyPresetPlan.swift` | Changes and evidence from a checked Trust preset plan |
<!-- END GENERATED BLUEPRINT -->

#### Surfaces

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/ -->
| File | Owns |
|---|---|
| `ChatSurfaceBackgroundWork.swift` | `ChatSurfaceBackgroundWork`, `makeTelegramChatHandler`, `fileSystemPermissionNotice`; chat delivery |
| `NativeAgentAppChatSurfaceProfile.swift` | Production chat surface defaults and approval filing |
| `NativeAgentEngine+ChatSurfaces.swift` | Slack and Telegram ingress; speech permission episodes use the body attention port |
<!-- END GENERATED BLUEPRINT -->

#### Surfaces/Telegram/PollLoop

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/Telegram/PollLoop/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Surfaces/Telegram/PollLoop/ -->
| File | Owns |
|---|---|
| `TelegramLongPollSession.swift` | Per-session offset and health checkpoint state for Telegram long polling. |
| `TelegramOffsetCursor.swift` | `TelegramOffsetCursor`: monotonic; only missing state bootstraps |
| `TelegramPollBackoff.swift` | `TelegramExponentialBackoff`, `TelegramErrorLog`: bounded locked rotation |
| `TelegramPollLoop+Approvals.swift` | `TelegramPollLoop`: an allowlisted sender's card answers go to the card's matter's Inbox row |
| `TelegramPollLoop+Chat.swift` | Telegram chat turn execution, evidence and terminal outcome. |
| `TelegramPollLoop+ChatProgress.swift` | `TelegramPollLoop`, `makeTurnProgressCard`, `makeAssistantDelivery`, `makeProgressSink` |
| `TelegramPollLoop+Commands.swift` | Verified Telegram slash admission and checked command dispatch. |
| `TelegramPollLoop+Media.swift` | `TelegramPollLoop`: `chatAttachment`, `caption`, `unsupportedAttachmentKind` |
| `TelegramPollLoop+ModelCommands.swift` | Verified model menu commands, callback admission and model selection. |
| `TelegramPollLoop+Retry.swift` | Telegram retry continues proven-interrupted work, resends a kept answer or repeats finished work, bound to the conversation, message and requester |
| `TelegramPollLoop+SessionDelivery.swift` | Resolve bound destinations and join previews before journal recovery |
| `TelegramPollLoop+StateReceipts.swift` | `TelegramPollLoop`: sole checked state.json reader and mutation owner (`readState`, `mutateState`) for polling and status consumers; only missing state is empty, and unreadable/non-object state fails with a dedicated telegram/state.json error and is never overwritten; bot ingress validates its current identity without global-storage migration; `inferDataRoot`, `writeStatePatch`, `botTokenFingerprint`, `discoverSenders`; bounded setup pages persist in the canonical inbox before the bot cursor advances |
| `TelegramPollLoop+Status.swift` | Telegram command status and bounded turn previews. |
| `TelegramPollLoop+Transport.swift` | Checked Bot API calls; one send per admission; server-prescribed pacing and per-chat serialization |
| `TelegramPollLoop+TurnControls.swift` | `TelegramPollLoop`: `handleTurnControlCallback`, `refreshLiveTurnCard`, `requestLiveTurnStop` |
| `TelegramPollLoop+Updates.swift` | `TelegramPollLoop`: one claimed update's stages from durable claim to settlement: `processUpdate` (claim, offset, processing, completion), `routeUpdate` (card buttons, then the message), `readIncomingMessage` (sender, mention and attachment admission), `routeCommand`, `startChatTurn` (pinned session, Stop, tracked turn) |
| `TelegramPollLoop+Voice.swift` | `TelegramPollLoop`: `recordVoiceTranscription`, `voiceTranscriptionNotice`, `voiceAttachment` |
| `TelegramPollLoop.swift` | Durable admission; complete media preparation; admitted generation never replays from missing output; `tickOutcome` reconciles and processes durable claims before polling and processing new updates |
| `TelegramUpdate+Wire.swift` | Telegram message, update and poll decoding with exact numeric identity. |
| `TelegramUpdateClaim.swift` | Durable Telegram claim state, reply evidence and exact wire decoding. |
| `TelegramUpdateInbox+Pruning.swift` | Bounded pruning of terminal claims with revision and index checks. |
| `TelegramUpdateInbox+Repair.swift` | Preserve damaged claims and rebuild admission without replaying uncertain updates |
| `TelegramUpdateInbox.swift` | Checked Telegram update admission, mutation and indexed claim storage; a claim is found through its index by conversation, run and chat, and an unreadable one is set aside alone. |
<!-- END GENERATED BLUEPRINT -->

#### Turns/Admission

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Admission/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Admission/ -->
| File | Owns |
|---|---|
| `ChatTurnSteering.swift` | Open turns and waiting arrivals; joined-message evidence prevents guessed approval attribution |
| `FirstRunWelcomeTransaction.swift` | Claimed public welcome; checked receipt settlement |
| `GlobalHotkeyVoiceTurn.swift` | `GlobalHotkeyVoiceTurn`; Once-only push-to-talk through Mac send |
| `MessageAttribution+Admission.swift` | Bind verified senders and answering doors to incoming words |
| `NativeAgentEngine+IntentChat.swift` | `NativeAgentEngine.replyToIntent`; Capture location before queue admission |
| `OtherDoorTurns.swift` | Watch and settle other-session activity, one step per call the agent made: a call traced inside another (an `app` call's action, a batch's steps, a pane's first reads) folds into the call that ran it, which carries the worst outcome of what it ran and, as a batch, is named by the steps that ran |
| `TurnAdmission+AdmittedRun.swift` | Hold one Stop registration on the ingress Turn through producer settlement. |
| `TurnAdmission.swift` | Order per-session turns and release or hand off their waiting arrivals |
| `TurnArrival.swift` | Carry a door's words, attachments and row disposition |
| `TurnRequest.swift` | Build the held turn with explicit ingress facts |
| `UserTurnStamp.swift` | Verified-user turn stamps with checked locked writes |
| `VoiceInputCapture.swift` | Consent-driven capture with terminal quality and audio attachments |
<!-- END GENERATED BLUEPRINT -->

#### Turns/Outcomes

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Outcomes/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Outcomes/ -->
| File | Owns |
|---|---|
| `OutcomeDimensionStateAudit.swift` | Audit outcome evidence and dimension distributions |
| `OutcomeDimensionStatePopulationReader.swift` | Read bounded transcript and reaction-evidence populations |
| `OutcomeFeedbackStore.swift` | `OutcomeFeedbackStore`, `recordConversationContinuation`, `reactionEvidenceKeys`. |
| `OutcomeTraceIdentity.swift` | `OutcomeTraceIdentity` enum; `normalized` |
| `ResponseOutcomeObservationV2+Turn.swift` | `ResponseOutcomeObservationV2`: `make` |
| `ResponseOutcomeObservationV2.swift` | Versioned outcome evidence and tool and motor references |
<!-- END GENERATED BLUEPRINT -->

#### Turns/Presentation

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Presentation/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Presentation/ -->
| File | Owns |
|---|---|
| `BodyChatCommands.swift` | Body-owned Mac admission, selection, commands and turn presentation without a mounted window |
| `MacChatMessageProvenance.swift` | Fixed provenance labels |
| `MacChatPersistedTurnLifecycle.swift` | Encode durable lifecycle state and restore proved terminal evidence |
| `MacChatRetrySnapshot.swift` | `MacChatRetrySnapshot` struct; `capture`, `stillMatchesLocal` |
| `MacChatSessionTransactions.swift` | `LatestRead`; `write`; Transactional selection and rename |
| `MacChatTurnActivity.swift` | Classify native chat movement and unstarted results at its activity boundary |
| `MacChatTurnExecution.swift` | `NativeAgentEngine`, `TurnsFacade.runtime`, `MacChatTurnPresentationPort`; Ordered stream settlement |
| `MacChatTurnLifecycleReducer.swift` | Reduce checked lifecycle facts into native presentation state |
| `MacChatTurnLifecycleRestartRepair.swift` | Reconcile persisted lifecycle state with exact transcript proof |
| `MacChatTurnLifecycleState.swift` | Hold payload-free lifecycle state and accepted evidence |
| `MacChatTurnLifecycleStore.swift` | `MacChatTurnLifecycleStore`; Exact-turn durable lifecycle |
| `MacChatTurnPresentationPort+Admission.swift` | Accept native chat turns, name the turn that received each when the sender waits for it, save a continuation only onto the tail it was checked against, and publish start evidence |
| `MacChatTurnPresentationPort+LifecycleIntake.swift` | Accept and apply native presentation evidence |
| `MacChatTurnPresentationPort+Retry.swift` | Retry a native chat turn with its retained evidence; its Stop is registered before its lifecycle is published |
| `MacChatTurnPresentationPort.swift` | `MacChatTurnPresentationPort` protocol; `chatHasConversationRows`, `captureMacWorkContinuation` |
| `MacChatTurnRuntime+Commands.swift` | Bind native chat turn commands to the runtime |
| `MacChatTurnRuntime.swift` | Canonical Mac admission, lifecycle and preview state |
| `MacChatTurnStreamSettlement.swift` | Joined Mac/helper stream settlement |
| `MacChatTurnTranscriptProofReader.swift` | Read bounded exact terminal proof from a transcript |
| `MacChatUnreadSessions.swift` | `MacChatUnreadSessions`; Phone activity remains unread until its chat opens |
| `TurnPresentationReducer+Stream.swift` | `TurnPresentationReducer`: a turn's stream events folded into its one presentation, for every door that renders it |
| `TurnsFacade+ScreenPreview.swift` | `TurnsFacade.receiveScreenPreview`: off-main encoded masked preview, scoped to its exact active turn |
| `TurnsFacade.swift` | Operational turn facade, off-main face publication and independent read-only panes |
<!-- END GENERATED BLUEPRINT -->

#### Turns/Recovery

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Recovery/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Recovery/ -->
| File | Owns |
|---|---|
| `TurnCheckpointWriter.swift` | Serialize continuation checkpoint writes and advance retained receipts |
| `TurnContinuationRuntime.swift` | Resume interrupted turns, return Desk waits and settle replies |
<!-- END GENERATED BLUEPRINT -->

#### Turns/Runner

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/ -->
| File | Owns |
|---|---|
| `AfterReply.swift` | Release and settle private work after a saved reply or abandonment |
| `ChatAttachmentTypeResolver.swift` | `ChatAttachmentTypeResolver`; Bounded off-main attachment admission |
| `ChatGeneratedImageArtifacts.swift` | `ChatGeneratedImageArtifacts`; Receipt-backed reply images |
| `ChatLiveTap.swift` | DeviceSync's live relay for its root's turn events and saved answers |
| `ChatOrchestrationClient+Factories.swift` | `makeChatOrchestrationClient`; `makeGatedToolDispatchClient`; Shared canonical gated construction |
| `ChatOrchestrationClient+Types.swift` | Chat response, orchestration errors, sink aliases and enqueue receipt |
| `ChatStreamAccumulator.swift` | Coalesce stream deltas and publish final output |
| `ChatStreamErrorText.swift` | `ChatStreamErrorText` enum; `normalize` |
| `ChatTurnFailure.swift` | `ChatTurnFailure`; Retry from exact dispatch/effect evidence |
| `ChatWrittenFileArtifacts.swift` | `ChatWrittenFileArtifacts`: whole-file receipt selection and canonical recovery references |
| `CodexCompletionTranscriptEvidence.swift` | Read exact completion, attachment and saved-input evidence |
| `FirstConversationPersonaProgression.swift` | `FirstConversationPersonaProgression`; One-shot session/title progression |
| `NativeAgentEngine+SessionDelivery.swift` | Bound-route reply delivery through canonical transcript and transport journals |
| `ProactiveAssistantSpeech.swift` | `speakProactively`; Locked deduplicated speech and destination reconciliation |
| `ProducedChatTurn.swift` | Result and delivery evidence held for settlement |
| `SessionTurnDelivery.swift` | Session-owned live delivery and exact-run repair debt |
| `StructuredChatExecution.swift` | Pair a chat response with its typed execution outcome |
| `TurnRunner+AttachmentPersistence.swift` | Persist attachment bytes and apply exact speech corrections |
| `TurnRunner+Attachments.swift` | Trust-gated images and bounded document excerpts; audio stays attached |
| `TurnRunner+CognitiveProjection.swift` | Prepare, deliver and commit the turn's cognitive projection |
| `TurnRunner+Continuation.swift` | Recover saved replies and reconstruct checked continuation input |
| `TurnRunner+EphemeralToolTurn.swift` | Part and ephemeral turns stamp heard and answer births through success and failure |
| `TurnRunner+HumanConversationReply.swift` | `TurnRunner`; `appendHumanConversationReply` |
| `TurnRunner+InteractionTranscript.swift` | `TurnRunner`; Locked card deduplication and redacted receipts (a turn.record receipt saved without its declared plan) |
| `TurnRunner+LivedObservations.swift` | `TurnRunner`; Explicit provenance and bounded cognitive events |
| `TurnRunner+OfferedTools.swift` | Filter offered tool schemas in canonical order |
| `TurnRunner+RuntimeHelpers.swift` | Hash recalled-memory identities for response context comparison |
| `TurnRunner+SessionIndex.swift` | Publish session titles, counts and transcript generations |
| `TurnRunner+SessionMeasurement.swift` | `TurnRunner.withSessionContextMeasurement`: Bind request tail fitting to its turn |
| `TurnRunner+SpeakerEvidence.swift` | Read verified speakers, joined asks and exact quoted requests |
| `TurnRunner+StandingBotModel.swift` | Helper rounds, budget and stop boundaries, validated reports and action-free correction |
| `TurnRunner+StreamFacade.swift` | `TurnRunner`,`chatStreamExecution`,`ChatStreamExecution` |
| `TurnRunner+StructuredChat.swift` | Execute and settle structured chat with current helper notebook access |
| `TurnRunner+ToolDispatching.swift` | `TurnRunner`: `makeTracedGatedDispatcher` |
| `TurnRunner+ToolReceipts.swift` | `ToolReceipt`, `ToolProgress`; `TurnRunner.persistToolReceipt` |
| `TurnRunner+TranscriptAppend.swift` | Compose transcript rows, stamp provenance, commit under lock and publish |
| `TurnRunner+TranscriptFailures.swift` | Record visible transcript failures and find completed runs |
| `TurnRunner+TranscriptIngress.swift` | Save arrivals, clear queue markers, reconcile ambiguous writes and identify hidden inputs without a user row at the checked revision |
| `TurnRunner+TurnExecution.swift` | Execute turns through admitted routes with resolved budget and provenance |
| `TurnRunner+TurnSettlement.swift` | Record saved answers and inline helper returns, stamp answer births including silence and preserve terminal evidence |
| `TurnRunner.swift` | Construct the chat client, bind admitted provider and model, and enter chat |
| `TurnSettle.swift` | `TurnSettle` enum; `recordDispatch`, `requestedResultIntent`, `takeStreamSuffix`, `transcriptRow` |
<!-- END GENERATED BLUEPRINT -->

## Shared Source Map

### Package

Directory: `Modules/NativeAgentShared/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentShared/ Modules/NativeAgentShared/FaceApp/ -->
| File | Owns |
|---|---|
| `Package.swift` | Shared package manifest: Mac/iPhone library target, platform floors and shared source dependencies |
<!-- END GENERATED BLUEPRINT -->

### NativeAgentShared

Directory: `Modules/NativeAgentShared/Sources/NativeAgentShared/`

`LatestRead` owns snapshot publication order within an owner. A read
returns its own result and may publish unless a later-started operation already
published or the reader was cancelled. If a conditional publisher declines
publication, earlier reads stay eligible. A committed writer publishes through
`write`, clearing earlier reads' publication rights. Keep caller-owned
publication counters out of this path.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentShared/Sources/NativeAgentShared/Chat/ Modules/NativeAgentShared/Sources/NativeAgentShared/DeviceSync/ Modules/NativeAgentShared/Sources/NativeAgentShared/Experience/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceLink/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceLink/Acts/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceLink/Faces/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceViews/ Modules/NativeAgentShared/Sources/NativeAgentShared/Faces/ Modules/NativeAgentShared/Sources/NativeAgentShared/MobileSnapshots/ Modules/NativeAgentShared/Sources/NativeAgentShared/PartFace/ Modules/NativeAgentShared/Sources/NativeAgentShared/Primitives/ Modules/NativeAgentShared/Sources/NativeAgentShared/Transcript/ -->
| File | Owns |
|---|---|
| `ChatAttachmentTypeResolver.swift` | Chat file types and byte limits, speech correction in attachments, and voice-draft joining |
| `ChatComposerModelGroup.swift` | Finished provider/model menu groups and their vendor sections |
| `ChatMessageMetadata.swift` | Persisted attachment, attribution and turn metadata |
| `ChatMessageOriginMetadata.swift` | Message provenance and recorded user identity |
| `ChatMessageRecord.swift` | Persisted transcript row, metadata and card references |
| `ChatSession.swift` | Saved chat session identity and thread metadata |
| `ChatSessionNavigation.swift` | Session selection, sidebar order and reading anchors |
| `ChatSlashCommands.swift` | `ChatSlashCommandRegistry`, `ChatSlashCommandRouting`: one immutable command vocabulary and recognition |
| `ChatThreadKind.swift` | Chat thread classification and surface routing |
| `ChatTranscriptSnapshot.swift` | Published conversation, generation and paging |
| `ConversationAnchorPin.swift` | Saved transcript anchor session ID, source and update timestamp |
| `MessageAttribution.swift` | Recorded author, delivery evidence and reported sender thread for one message |
| `MultimodalAttachment.swift` | Live attachment identity, media and speech |
| `NAChatDirection.swift` | Signed message delivery directions |
| `NAChatMessageCodec.swift` | CloudKit chat record encoding and decoding |
| `NAChatMessageFields.swift` | Shared CloudKit chat field values |
| `PersistedAttachment.swift` | Saved attachment reference and preview |
| `SessionContextStatus.swift` | Observed provider input, turn deltas and share of the selected model's window |
| `ToolEvent.swift` | Tool invocation and result metadata for a transcript |
| `UserMessageIntentSignals.swift` | `UserMessageIntentSignals`: lexical signals grant no effect authority; the window and the body read one control-phrase match |
| `BridgeError.swift` | iCloud container and pairing failures |
| `BridgeMessage.swift` | Signed device envelope, exact reply correlation and inner HMAC |
| `CloudKitDeviceTransport+Messages.swift` | Signed sends and serialized two-family drains |
| `CloudKitDeviceTransport+PairingStatus.swift` | Account-slot claims, pairing, presence and serialized status delivery |
| `CloudKitDeviceTransport+Pull.swift` | Paginated record pulls with call-local traversal cursors up to the durable server-date watermark |
| `CloudKitDeviceTransport+Retention.swift` | Bounded oldest-page record retention; subsequent sweeps advance through confirmed deletions |
| `CloudKitDeviceTransport+Subscriptions.swift` | Visible alerts, silent chat and exact registration proof |
| `CloudKitDeviceTransport.swift` | Checked CloudKit account, push and cursor ownership |
| `DeviceApprovalSignature.swift` | `DeviceApprovalSignature`: device identity and approval verification; outer HMAC required |
| `DeviceCloudKitPreflight.swift` | `DeviceCloudKitPreflight`: entitlement/container admission before constructing CKContainer |
| `DeviceEventIdentity.swift` | Stable cross-device notification/collapse identity and shared authenticated notification category construction |
| `DeviceSyncAccountFailure.swift` | CloudKit account refusal and retry eligibility |
| `DeviceSyncDrainResult.swift` | Checked device-sync receive outcome |
| `DeviceSyncError.swift` | Device-sync error vocabulary and user-facing detail |
| `DeviceSyncRecovery.swift` | Recovery cancellation and applied-data observation |
| `DeviceSyncSendOutcomeUnknown.swift` | Signed send with unresolved delivery |
| `DeviceSyncTransportConstructionFailure.swift` | Transport configuration and entitlement failures |
| `DeviceSyncTransportResolver+CloudKit.swift` | Entitlement and container checks for CloudKit transport construction |
| `DeviceSyncTransportResolver.swift` | Checked device-sync transport configuration |
| `ICloudBridgeConstants.swift` | Bundle-owned iCloud identity and shared wire/storage namespaces |
| `ICloudChatFileAccessPolicy.swift` | `ICloudChatFileAccessPolicy.Mode`, `normalized`: invalid modes stay refused |
| `ICloudTransactionRecord.swift` | Durable request and response identity and state |
| `NADeviceRole.swift` | Mac and phone sync roles and inbound direction |
| `NADeviceSyncRecordType.swift` | CloudKit device-sync record families |
| `NAMacPresence.swift` | Mac presence renewal and phone contact window |
| `NAPhoneForegroundPresence.swift` | Signed phone activity and verification window |
| `PhoneConnection.swift` | `NAPhoneConnection`: pairing/transport/exchange assessment; `NAPhoneStanding`: connected and can-approve |
| `PhoneMacControlAction.swift` | Phone Mac-control routes with native executors; Trust admission stays separate |
| `PhonePlaceEvent.swift` | `PhonePlaceEvent`: authenticated cross-device place observations |
| `PhoneRequest.swift` | `PhoneRequest` and `PhoneRequestResult`: typed signed request/result bodies over the existing device chat lane |
| `PhoneSenseEvent.swift` | Authenticated phone observations and setup evidence; confidence never proves absence |
| `SecretActionEnvelope.swift` | `SecretActionEnvelope`: shared wire field and decryption for authenticated secret actions |
| `Experience.swift` | Canonical experiences with birth steering stamps and obligation lifecycle contracts |
| `Happening.swift` | `Happening` and `Thought`: the one form of every change the agent's attention takes in, with a short preview and the admitted queue text |
| `RunDocument.swift` | One saved run's complete read-only document, shared by every door |
| `RunKindVocabulary.swift` | Safe display names for extensible run kinds |
| `RunRecord.swift` | RunRecord: shared Codable run-history fields |
| `ArtifactGrant.swift` | Granted artifact bytes or resource reference |
| `AttachmentTransfer.swift` | Attachment identity and payload submitted for intake |
| `CardAnswer.swift` | Exact card revision and submitted fields |
| `ChatChoiceEdit.swift` | Chat provider field being edited |
| `ChatChoiceWrite.swift` | Submitted composer provider choice |
| `ChosenExclusion.swift` | Application exclusion bundle ID and deletion confirmation returned by the chooser |
| `ChosenFolder.swift` | Folder selection and granted resource |
| `CommittedResult.swift` | Committed operation receipt with failure evidence |
| `ComposerAcceptedEdit.swift` | Accepted draft revision and identity |
| `ComposerEditDisposition.swift` | Composer edit acceptance or conflict |
| `ComposerEditRequest.swift` | Draft and compare-and-set identity |
| `ComposerEditResult.swift` | Composer edit disposition and readback |
| `ConnectorCredentialWrite.swift` | Credential input for a connected account |
| `ContactSendRequest.swift` | Contact target and outgoing message |
| `ConversationExportRequest.swift` | Conversation identity and export destination |
| `DeskCommandRequest.swift` | Desk command and work item identity |
| `DocumentRequest.swift` | Session or document subject and requested presentation |
| `FaceContactThreadCommand.swift` | Contact thread action and target |
| `FaceDemand.swift` | Typed on-demand renderer reading |
| `FaceEffectDisposition.swift` | Completion or skip of a renderer effect |
| `FaceEffectReceipt.swift` | Scoped renderer-effect settlement |
| `FaceEffects.swift` | Evidence of effects from an attempted action |
| `FaceNavigationDisposition.swift` | Navigation mount, queue or unavailability |
| `FaceNavigationRequest.swift` | Destination and presentation policy |
| `FaceSendOptions.swift` | Chat send bubble presentation, waiting for the turn that receives the send, and legacy option validation |
| `GrokCredentialWrite.swift` | Submitted Grok credential fields |
| `MacControlRequest.swift` | Named Mac control and supplied arguments |
| `MakeExportChoice.swift` | Make export destination choice and label |
| `MakeExportDestination.swift` | Typed destination for a Make export |
| `MakeExportRequest.swift` | Make reference, version and export destination |
| `NavigationReceipt.swift` | Navigation disposition and failure |
| `NotificationResponse.swift` | Notification response identity and selected action |
| `OAuthPresentationRequest.swift` | Authorization URL and presentation identity |
| `PageActRequest.swift` | Page control, submitted values and operation identity |
| `PageRenderRequest.swift` | Page raster request, dimensions and barrier |
| `PageRenderResult.swift` | Raster and barrier acknowledgment |
| `PaneDrawRequest.swift` | The agent's ask to see its own pane or kept page: the face and levers to draw, which pane of the conversation it is, the surface whose look it takes, its width (`PaneRoom.widths`), the pane's own glass look and the turn that asks, so the window can say the user closed the Work pane in it |
| `PresentationChoice.swift` | Optional window and Screen alternatives, their durable owners and the Face's pending answers |
| `ProviderConnectionWrite.swift` | Provider connection credential request |
| `ProviderTestReply.swift` | Provider connection test outcome |
| `ProviderTestRequest.swift` | Provider test connection and model selection |
| `ResourceGrant.swift` | Named resource grant, access mode and checked bookmark resolution |
| `SendRequest.swift` | Session-bound draft send, its options, the message id the face drew it under and when the user submitted it |
| `TranscriptReaderRequest.swift` | Transcript reader operation and geometry |
| `TrustPresetRequest.swift` | Requested Trust preset and confirmation |
| `UpdateInteraction.swift` | Requested update interaction |
| `UpdatePresentationEvent.swift` | Update prompt, progress and result payload |
| `UpdatePresentationRequest.swift` | Update operation and presentation event |
| `VisibleReplyReceipt.swift` | Rendered reply identity and visibility |
| `FaceClient.swift` | `FaceClient`, `FaceActHandler`: the one way a window view acts on the agent over the pipe |
| `FaceEnvelope.swift` | Complete typed act/call vocabulary and correlated replies on the body–face pipe |
| `FaceLink+Pipe.swift` | Ordered binary framing and parent/child pipe I/O |
| `FaceLink.swift` | Typed destinations for chat, pages, cards, dreams and web links |
| `FaceLinkLog.swift` | Body and face link record of the recent past, turned over at 32 MiB; identities and redacted failures, no payloads; lines built off main and the window's last main-thread work note |
| `FaceValueRegistry.swift` | Stable wire names for every Shared face value; unknown or ambiguous names fail decoding |
| `AgentScreenFace.swift` | Selected Agent room, scope, reading text and read state |
| `CardIdentity.swift` | Card identity and exact revision |
| `CognitionFace.swift` | Resident cognition controls and readback |
| `ComposerControlsSnapshot.swift` | Composer control state used for a send |
| `ComposerSnapshot.swift` | Draft text, revision, edit time and attachments |
| `ContactThreadFace.swift` | Contact thread lines, pending flight and commands |
| `ContactsFace.swift` | Contact inventory and reading state |
| `ContextFlowHealthFace.swift` | Context-flow health and its detail |
| `ContextReceiptFace.swift` | Context budget, included layers and read status |
| `ConversationFace.swift` | Selected conversation, reply target and startup state |
| `DeskDiagnosticsFace.swift` | Desk diagnostic rows and reading state |
| `DeskPaletteFace.swift` | Desk search rows, commands and readback |
| `DocumentSubject.swift` | Typed identity of a requested document |
| `DriverIdentity.swift` | Identity for pointer or keyboard control |
| `FaceAttachment.swift` | Attachment identity, bytes or granted resource, and the transcript type its kind is saved as |
| `FaceContact.swift` | Contact identity, portrait and availability |
| `FaceContactFlight.swift` | Pending contact message and delivery state |
| `FaceContextFlowHealth.swift` | Context-flow health states |
| `FaceDestination.swift` | Destination identity, target item and notification page routes |
| `FaceGraphEdge.swift` | Graph edge endpoints, label and weight |
| `FaceGraphEntity.swift` | Graph entity identity, detail, weight and last observation |
| `FaceMakeVersion.swift` | Make version identity, title and source |
| `FacePaletteTarget.swift` | Typed destination for a palette search result |
| `FacePresentationPolicy.swift` | Foreground or quiet presentation policy |
| `FaceReadState.swift` | Waiting, ready and unavailable feed states |
| `FaceRect.swift` | Codable rectangle for renderer geometry |
| `FaceRefreshScope.swift` | Scope for a renderer feed refresh |
| `FaceResolvedAttachment.swift` | Display source and media kind for an attachment |
| `FaceThreadLine.swift` | Contact thread line identity, speaker, text and date |
| `FaceVoicePhase.swift` | Voice operation phases |
| `GlassLook.swift` | `GlassLook`: the look of the HUD's glass the agent tunes, a tint (`#RRGGBB` or a tone token) and a clearness (how much desktop shows through, 0 solid to 0.7 clear), HUD-wide as the standing preference (`nativeagent.hudGlass`, none meaning today's black at 0.33) or one pane's own over it, field by field; the words' own dark edge (`edge`: today's halo up to today's clearness, deepening and widening with it past that); and the ground drawn from it (`Drawn`), kept legible by construction: over a white desktop under the whole stack words can sit on (the pane's ground and brightest sheen, a nested surface's ground and sheen, the hover wash), the ink judged against its own edge over it, the clearness capped and then the tint darkened, its hue kept, until the white words and the secondary words both read at 4.5:1, the floor for text up to 17 points, with the bare stack's contrasts, the edged ones and the solid ground's under Reduce Transparency measured and said, as the window drew it or as saved |
| `HelperRunsFace.swift` | Helper run results and reading state |
| `HelpersFace.swift` | Helper inventory and reading state |
| `KnowledgeGraphFace.swift` | Graph entities, relations and reading state |
| `LayoutFace.swift` | Checked shell layout and active profile |
| `MacControlFace.swift` | Mac control allowance, handoff evidence and read state |
| `MakePreviewFace.swift` | Selected Make version and preview data |
| `MakeShelfFace.swift` | Make versions and inventory reading state |
| `MarkPresentation.swift` | One ring the agent points with: screen rect, label, the app it marks and the agent's name, or one of the app's own controls by name for the window process to find |
| `MemoryDiagnosticsFace.swift` | Memory diagnostic values and reading state |
| `MessageActionFace.swift` | Message identity and retry and remember availability |
| `MoodFace.swift` | Current mood warmth and read state |
| `OnboardingFace.swift` | Onboarding guidance and available steps |
| `OwnControlName.swift` | `OwnControlName`: the spoken names of the app's own controls the agent may ring by name, matched without case |
| `PaletteFace.swift` | Global search ranks, destinations and readback |
| `PaneDrawing.swift` | The window's drawing of the agent's pane: its PNG at 2x, the surface and width it was drawn at and where that width came from, where the pane shows now and, for a live pane, the window's presentation of it, and whether its height was cut |
| `PaneRoom.swift` | The agent's pane windows as the window process places them: what the agent asks of one (open it, close it or all of a conversation's, a named place, a point, a size, the presentation revision a show published, and whether it comes back quietly) with the accepted values, and the room it answers with: each display's visible frame, the HUD's own panes, the agent's panes (each with its own glass look, when it has one, and what keeps it from drawing, when something does) and the frontmost app's windows (app name and frame; nil when unreadable), in points from the main display's top-left, y down, with the HUD's glass as the window resolved it, whether Reduce Transparency draws it solid, and why a show's height is not settled when it is not, and where the window presents each pane asked about (the shown pane, or every pane a room read names; `Presentation`, from the presentation the window has mounted: visible, drawing, held, held for another conversation, waiting for Advanced, closed by the user, closed or unable to draw, in the window's words) |
| `PaneViewSight.swift` | What a pane's live page shows as the window process holds it, for the agent's pane.read: its view's key, the admitted address it was given, the address it is on now, its title, its visible text (bounded) and why it could not be read |
| `PartFace+CardRow.swift` | Card row projection from a published page |
| `PointerPresentation.swift` | Pointer position and current presentation |
| `ProtectedWindow.swift` | Native window identity and bounds |
| `ProtectedWindowsReport.swift` | Renderer-protected window inventory |
| `RendererInspectorReport.swift` | Renderer Inspector subscription and observation state |
| `RunFace.swift` | Checked run record and read state |
| `SceneReport.swift` | Renderer scene identity, destination, sessions and mount state |
| `SecureCardFace.swift` | Protected card entry fields and controls projected by the interaction owner without secret values |
| `SenseViewFace.swift` | Selected sense reading, resource grants and read state |
| `TranscriptReaderGeometry.swift` | Reader viewport dimensions and content position |
| `VisibleReplyTarget.swift` | Message and turn identity for a visible reply |
| `VoiceFace.swift` | Voice operation, transcript and phase |
| `WorkDetailFace.swift` | Work item detail and source reading |
| `WorkPaneSnapshot.swift` | Work pane page and presentation state |
| `WireFailure.swift` | Structured face failure and localized detail |
| `BoardDocument.swift` | A board kept as a `.board` Make piece: one JSON document of elements, read, changed and written whole |
| `BoardGeometry.swift` | Shared board frames, hit testing, spatial reading order, containment, anchors and camera transforms |
| `BoardPainter.swift` | Shared SwiftUI painting of a board in board points, using a host palette |
| `Color+Hex.swift` | Fixed and appearance-aware SwiftUI hex colors |
| `ContextFillPresentation.swift` | `ContextFillPresentation`: context usage share of a session's window; missing measurements remain unavailable |
| `FaceActionButtonStyle.swift` | SwiftUI action button appearance and press state: a filled one, the plain chip a row's lead action wears, or a quiet word (secondary ink, the door's hover wash on hover and the chip's wash on press) for the rest, all one height; an unfilled one takes the style's `lever` look when the door supplies one; `faceQuietButton()` gives a face's own quiet control that look on the Mac and leaves the phone's automatic button, so a tap on its List row still fires it |
| `FaceBesideOrBeneath.swift` | Placement of a row title beside or above its inline group: each part's own width measured once, its plan for a proposed width (beside or beneath, each part's offer and size) made once and held until the parts change, and each part placed by the plan of the proposal it is placed with, so the offer it was measured with |
| `FaceCanvasAsks.swift` | A canvas's asking items as tap targets over its drawing: each item's drawn bounds (a path's own curve, a text's measured lines, its groups' place, turn and scale and the spin or drift the painter samples at the same moment applied, one faded out asking nothing) widened to at least 28 points, the topmost winning, a pointing hand on hover, each an accessibility button named by its label, held while the agent answers |
| `FaceCanvasPainter.swift` | Paints a canvas scene at its drawn size with no scaled context, so text and symbols resolve at the size they show, its primary, secondary and tertiary the surface's own foreground levels (secondary and tertiary the door's quiet ink where it names one, so the HUD's third level is never fainter than its second; a colour the paint needs as a colour, for a glow, shadow or gradient stop, the door's lead ink for primary), a picture drawn upright through Core Graphics with its rows set top down, `good`, `warn` and `bad` the door's calm, trouble and bad inks; at a small scale no drawn stroke thinner than 1 point, no dot-sized shape (both sides above 0 and under 3 points) smaller than 3 points across (grown about its centre, a zero-width or zero-height shape left as it is) and no symbol under 8 points, the family's named inks (`grid`, `rule`, `track`, `calm`, `attention`, `series1` to `series12`) the same inks the drawn primitives wear, raised under Increase Contrast, and `accent` the primary ink: groups placed, rotated, scaled and clipped (a clip may fade along a line), a text kept to its width by truncating or shrinking (that fit kept in a store the painter is handed, for the words, font and size it was found at, so a settled moving text finds its fit once per scene and size, not each frame; a gradient text still measures its bounds each time it draws) and its broken lines one pitch apart, a path's lines, quadratic and cubic curves or a smooth curve through its points, each item's shape, paint or gradient, glow, shadow, blur, blend, dash and motion (a drift moving, scaling, turning and fading it between its drawn state and another, the spin and drift sampled once and shared with the asking targets) at one moment, and an image drawn from the still it was handed (contain or cover, clipped to its corners; a quiet named box in the quiet ink while it loads, and one saying why when it is refused or failed to load); under Increase Contrast its words draw whole and nothing drawn is fainter than a quarter |
| `FaceCanvasScene.swift` | A canvas redrawn with a new packet glides: items matched by id, or by index and kind, spring from their old state to the new, a changed number in a text rolls, other paint and text cross-fade, new items fade in and removed ones out; a settled scene splits into runs in drawing order, each still or moving (an item moves when it or anything in it has a motion that moves; one that blends moves with everything under it when anything there moves, so a blend always sees its whole backdrop in one drawing) |
| `FaceCanvasText.swift` | A canvas text measured in its own font (size, weight, design, steady digits, tracking) in canvas units: the lines a text with lines above 1 breaks into within its width (its own line breaks kept, each line at the last space that fits, else mid-word, the last line holding the rest of its own paragraph, marked with an ellipsis when later paragraphs do not fit, to be cut where it is drawn) and the pitch between them (its font's line times its leading), measured once where the canvas is laid out at the width it is drawn, and its widest line, which bounds the target of a text that asks |
| `FaceCanvasView.swift` | A canvas block drawn with SwiftUI Canvas, scaled down only to fit its width, never for its height, on its section's leading edge (one with a stretch line widened to the room it is given instead of sitting short of it), its texts with lines broken into the room they take, gliding to each new packet (the whole scene redrawn each frame of the glide), then drawn in its scene's runs one over another: a still run drawn once for its scene, size and look, a moving run redrawn on a timeline that runs only while something moves and the block is seen (its window shown and uncovered, its page shown, and the block scrolled into view), outside a glide a moving text's width fit found once for its scene and size and found again when the scene, size, Bold Text or text size changes, read as one element with each paragraph its own element in full, drawn under Increase Contrast with its words whole and nothing fainter than a quarter, settled at once when Reduce Motion comes on mid-glide, its asking items tap targets over it that follow its motion on the same timeline schedule as its moving runs, its images' stills held while it shows and handed to the painter as they load, fail or arrive, and the door's inks and quiet ink handed to the painter |
| `FaceCellGrid.swift` | `FaceCellGrid`: a chart's `cell` mark drawn by the face itself: square cells on one pitch fitted in the same layout pass to the width it is offered (10 to 44 points, scrolling sideways when even 10 runs past it), on even 1.5-point gutters with the family's corner (smaller on small cells), each an opaque step of `FaceTone`'s lightness ramp from near the door's label plate to the inks' first series hue at full (each value's place found after scaling by the largest magnitude, so huge values never overflow, and every cell full when all values are equal), a missing value an empty cell outlined in a faint rule rather than filled, each row's name on the leading edge beside its row in the caption type and quiet ink (read with its row's values), the column names beneath every column or every few as their widths allow, and beneath them, held to the grid's own width, the ramp from the lowest value to the highest with the y's name and the x's name at the trailing end, on two lines when one would not fit |
| `FaceChartBands.swift` | A chart's uncertainty bands, drawn behind its marks inside the plot: each series' points that carry a band, in their given order, joined into runs that break wherever a point carries none, so a band never bridges a stretch with no declared low and high; a run of two or more points a faint wash of its series' ink between its highs and lows, a lone banded point a whisker from its low to its high with short caps in that ink; positions read from the chart's own scales, held inside the plot, hidden from assistive tools since each mark speaks its own band |
| `FaceChartEnds.swift` | A chart's direct labels: each series named at the end of its own line, the name in medium caption type (cut at the end past 40% of the plot's width, the line itself speaking the whole name) on the label plate behind a short stroke of its own ink and dash, its trailing edge at the line's last point and its foot a small step above it, or its head a small step below it when above would leave the plot's top (so a name never rises into the axis title); each label measured as drawn at the current type size and shown only when every series has a drawable end and every label lies wholly inside the plot clear of every other, else none shown and the chart told so, so it draws its key beneath instead; hidden from assistive tools |
| `FaceChartKey.swift` | A chart's key, drawn by the face rather than Swift Charts: one entry per series or part, each its swatch drawn as its mark (a symbol for a point series of several, a line on its dash for a line or area, an area's wash under that line, a dot for a sector's part, a block for a bar) in its own ink beside its name in caption type and the quiet ink and, for a ring's parts, its share with steady digits; across in one line where it fits, else down; an entry with words of its own (a part worth 0, which has no slice to speak) one accessibility element saying them, every other entry hidden from assistive tools, since its mark already speaks |
| `FaceChartLinks.swift` | `FaceChartLinks`: one face's shared inspection cursor, held by the face and handed to its charts: the one x pointed at under each link name (a number on a numeric axis, resolved once by the chart pointed at to the nearest x it holds; a label on a labelled one), so every chart in that face naming the same link draws its rule and reading at that x while the pointer is on any of them, and none once it leaves; a chart with no link, or drawn where no face holds one, keeps its own |
| `FaceChartMultiples.swift` | A line or point chart's small multiples (`multiples:true`): each series its own small chart in rows of equal cells, each cell at least 132 points wide after the row's measured scale column and the gaps (columns: the most that fit, at most 4; a count that divides the series evenly when one fits, so 2, 3, 4 and 6 fill whole rows; else one column for 3 or fewer; else the fewest rows that fit, the series spread over them as evenly as can be, the longer rows first, so 7 in rows of 3 read 3, 2, 2 and in rows of 4 read 4, 3; a shorter row keeps the cells' width), every one on the same y scale (every series' values and bands and the references' heights) and the same x scale (on a numeric x one extent over every series and reference, a single x widened so it keeps its place; on a labelled x every label of every series in first-seen order, so the same label lines up in every cell); the x kind read from the points, else from the references' x, so a labelled reference on empty bound series still draws; each headed by its name in the family's label (cut at its end) and, at its trailing end in the door's value type, semibold and primary and never cut, its value at the pointed x, or "none" in quiet caption when it has no point at that exact x, else its latest value (at the greatest x on a numeric x, the last given on a labelled one); drawn as a line in its ink (the lead ink, its picked hue, or grey beside a highlighted one) with a point where the series has one point, or as points, its uncertainty bands drawn by `FaceChartBands`; the chart's reference lines, bands, x lines and x ranges drawn in every cell, the labels the agent gave them set by `FaceChartNotes` so none sits on another; faint gridlines at the shared scale's ends unless the chart says grid:false, and the scale's two ends once per row beside its last cell in quiet caption, each stated exactly as a reading is and centred on its gridline, the pair spoken as the shared scale from one to the other; no x axis; the pointed x (the nearest x any series holds, shared with the chart's link) a rule in every cell; each mark speaking its series, x, y and band |
| `FaceChartNotes.swift` | A chart's reference labels, placed by the face rather than Swift Charts so none sits on another: each reference's label (its words, else its value or ends; in small multiples only the words given) in medium caption type in its tone's ink (quiet when it names none or `secondary`) on the label plate, cut at the plot's width, a callout's above its dot (else below it), a line across's above it at the plot's leading edge (else below), a band's inside its top trailing corner, a line up's and an x range's at the plot's top over its x; each measured as drawn and set at its first spot inside the plot clear of every label already set (callouts first), else on the next free row of the plot, else at its own spot; all hidden while a chart's pointer rests so its reading plate stands alone; hidden from assistive tools, the marks themselves speaking |
| `FaceChartScale.swift` | `FaceChartScale`: the chart family's numbers that never overflow: an extent over the finite values given (halved gaps before subtracting, so a bar's half-step padding stays finite; a single value widened by a hundredth of its size or by 1, whichever is larger, every end held to the largest finite number), x ticks at a round step chosen so the labels drawn (the last x among them) never number more than asked, and the nearest of a chart's x values to a pointer, so a cursor rests on an x the data holds |
| `FaceChartView.swift` | A chart block drawn with Swift Charts in the family's inks on the door's caption type: smooth round-capped lines, each series after the first on its own dash (eight patterns, none repeated), rounded bars stacked, grouped or normalized on a zero baseline in the rule ink (stacked segments on one width parted by a thin seam in the label plate), areas fading down under their line (several stacked at a weight whose every boundary carries its series' line on its dash, grouped ones as a wash under each line), points each series in its own symbol, a series' uncertainty bands drawn behind its marks by `FaceChartBands` on a line, point, single or grouped area chart, a series' last point marked and a lone series' last value labelled on the label plate (the y scale padded to hold it inside the plot, so it never meets the axis name above), a sector ring of parts with its total on the door's figure type over its words in caption type, the pair centred in the ring and scaled down together by one factor when it would not fit inside the hole, its key beside the ring, or beneath it when the block is under 320 points wide so the ring keeps the width, a part worth 0 kept in the legend and the domain without a slice, a cell grid handed to `FaceCellGrid` and a line or point chart's small multiples to `FaceChartMultiples`; one series in the lead ink and several, or a ring's parts, in the inks' series palette, a series' picked ink (1 to 12) its palette place, a highlighted series keeping its hue on the full stroke while every other steps back to the muted greys (alternating two strengths, each 3:1 or more) on the fine stroke, its own dash and seams, drawn last only where nothing stacks, so stacked and grouped data keep their order; `accent` drawing in the lead ink and only good, warn and bad in their status inks; only horizontal gridlines, in the faint grid ink, and the zero line in the rule ink when the values cross it; tick labels with steady digits held off the plot, each given one place finer than the smallest step its axis can take (large numbers in short form only while that keeps them apart, years plain), a numeric x labelled at a round step chosen so its labels (the last x among them) never number more than asked or than one per 56 points of the block's width, a labelled x asking Swift Charts for about that many, each axis's name at its own end of its axis, every secondary word in the quiet ink; several lines (or grouped areas) named at their own ends (`FaceChartEnds`) while every name fits, else, or where the legend is asked, the key (`FaceChartKey`) beneath the plot; a numeric x spanning the data's and its references' extent through `FaceChartScale` (never overflowing) with its last x labelled, reference lines, bands, x ranges and callouts (a dot at the point), their labels set by `FaceChartNotes` so none sits on another and all step aside while the pointer rests; the pointer resting on the nearest x the chart holds, that one x shared through the face's `FaceChartLinks` with every chart naming the same link, each showing a rule there with each series' value and band at that exact x on the plate at the plot's top inside it (or "no reading here"), a chart with no point at that x saying so on the plate; every value a reader asks for the exact value, a ring's parts spoken with their share and a part worth 0 spoken from its legend row; non-finite values left out, and when nothing remains "Nothing to draw yet", inside the plot under the chart's own reference lines and bands when it declares them; changes easing on the door's glide (still under Reduce Motion), one stale note beneath when a bound read is stale; set from the block's top when a levelled row of columns makes the card taller |
| `FaceCollectionView.swift` | Session-held collection continuations, nested item reads and adaptive selection |
| `FaceControlLook.swift` | The look of a face's own controls: on a page drawn in the house hand (`facePageKit`, the Mac only) a typed field on the hover wash with a grid-ink rim and a rail-ink focus ring, a switch in the primary ink (solid with its knob cut through when on, hollow with a rim and a lit knob when off, so on and off part without colour; spoken and worked as the system's switch), a required choice of four or fewer flat options (on a row whose call stays put, `faceStaysPut`, the system's segments instead, so a press sends exactly the system's one call) as words on a quiet track with the chosen one on the rail ink (3:1 or more on the track, raised under Increase Contrast) and its word cut through, one keyboard stop whose arrows move the choice the way the track reads (the first arrow on an unset choice picks the near or far end) and a tap on the chosen one sends nothing, the chip menu instead where the track is wider than its room only for a plain local choice (`narrows`: its call is plain, so a person-owned choice or one with authority keeps its segments), and any longer or nested choice the face's chip menu; elsewhere the system's field, switch, segments and menu as before, the phone's switch on the door's `on` track ink when on rather than the inherited tint |
| `FaceDetailLines.swift` | A row's detail on its own full-width lines in the door's detail type and quiet ink: whole as written, never folded or cut, unless the row may be rearranged (`folds`); then to two lines (its lines joined into one run, or kept as they are when the row is whole) and truncated at the tail; only when words are hidden a quiet chevron beside the last line opens the whole detail as written and folds it again, held open by the page's session under the row's item so it stays open when the row is built again, measured at the width it is given; the row's spoken label already carries every word, so the chevron is not spoken |
| `FaceDocumentView.swift` | Held document reads and the shared read-only TextKit view, its text on the same left edge as the rows around it (no side inset, no line padding), as tall as its text up to 480 points, markdown with its headings, lists, quotes and code blocks drawn, selection, Find and Copy |
| `FaceFence.swift` | The two gates on the house hand (`facePageKit`). `keepsMain`: what keeps main's drawing exactly, untouched by the house look: Trust, the Inbox, a single item's sheet and the approvals list; Capabilities' review, a protected form or a secret field's section, and any section holding such a row; a row that, under it or in its cells, opens an approval or carries an approve or reject answer (by its id, its call's verb or an interaction card's answer). `staysPut`: what the house look may restyle but never rearrange, a row (or a section with such a row, or a form submit) carrying a destructive action, an action that neither calls nor opens, a control without a call, or an action's or control's call the body did not mark `plain` from its catalog (an unmarked call, the default, carries authority; a row's ask is the user's word to the agent and never counts) |
| `FaceFoldRow.swift` | `FaceFoldRow`: the one fold row every folded section and any page's own fold draw: its title in the door's row title type at the row's height and insets, a chevron that turns as it opens, the door's hover wash outside a list, the toggle on a snappy spring (none under Reduce Motion), and its state spoken as open or folded; the card around it is the caller's |
| `FaceFormView.swift` | Shared public and protected field drawing (each field's control drawn by `FaceControlLook`, a protected form always in the system's look; a protected form whose host draws its actions draws its secret field as the sheet's hero, full width and 36 pt tall with a visible focus ring, puts focus in it, leaves Return to the host's default button, and draws nothing while it has no field and nothing to report), validation and retained form settlement (main's drawing where the form is not in the house look: a protected or secret form, the phone, and every section `FaceFence.keepsMain` keeps; in the house look, `look`, the outcome said once as a row's is (`FaceActOutcome.said`), its words only when they say something else, a reason a field error already gives drawn only at the field, and refusals, field errors and an unresolved act in the trouble ink), and whether a form holds edits not yet submitted |
| `FaceGaugeBar.swift` | A gauge's `bar` form, a bullet bar across the block's width: its label in the family's label and, on the same line at the trailing edge, its figure and unit (steady digits, rolling on change) over its state word in the state's ink; a 12-point track in the family's track ink with each zone a stronger band of it (critical stronger than warn) and, beneath the track, the zone itself drawn as warn a dashed 3-point line (from its line to the critical line, or to the worse end) and critical a solid 4-point line (from its line to the worse end) in the trouble and bad inks, a rule in the rule ink down through the track to that line where each zone begins, so the zones part by weight, pattern and place as well as hue; the value a 4-point round-capped bar along the track's middle in its state's ink (a dot above 0, nothing at 0); the target a 2-point primary rule across the whole track with "target" and its exact value beneath it, measured and centred on the marker but held inside the bar's width, wrapping on its own line rather than ever being cut when it is wider than the bar; the range's ends beneath at the two ends unless it is the plain 0 to 100 percent; the outside note and stale note as the dial has them |
| `FaceGaugeView.swift` | A gauge block, a drawn instrument in its form: `bar` handed to `FaceGaugeBar`; otherwise its label in the family's label above a dial (as wide as it is given up to 176 points; a three-quarter ring open at the bottom, or with `ring` a full ring from the top): a round-capped track in the family's track ink, on the dial eleven one-point ticks inside it (the two ends and the middle longer, in the rule ink; the rest shorter, in the faint grid ink), its warn and critical zones told apart from each other and from the track without hue (outside the track, warn a dashed 3-point arc from its line to the critical line, or to the worse end when there is none, critical a solid 4-point arc from its line to the worse end, toward the start with low_is_bad, in the trouble and bad inks; the track itself stronger inside each zone, more in critical; and a rule across the track where each zone begins), its target a 2-point primary marker across the track and out past it, with "target" and its exact value in medium caption type printed in the centre under the state word when that line, measured, fits the hole and the type is not an accessibility size, else on its own line beneath the dial, wrapping rather than ever being cut, the shown, rounded value's share as the gauge reports it (each place found after scaling the range by its largest magnitude, so a range whose width overflows still places it) as a round-capped arc in its state's ink (the lead ink while normal, the trouble ink when its exact value is at or past its warn line, the bad ink at or past its critical line; a dot above 0, the arc hidden at 0, never past the end), its figure and unit centred in the ring on the door's figure type with steady digits over its state word (its zone's name, Normal, Warning or Critical by default, in the state's ink, medium caption) when it has a line or named zones, both fitted to the hole, the range's ends under the dial's two ends (under the ring as one line) unless it is the plain 0 to 100 percent, a plain note when the value is outside its range, the arc easing and the figure rolling on the door's glide (still under Reduce Motion), its track and ticks stronger under Increase Contrast through the family's inks, the figure, arc and word in the quiet ink when stale unless contrast is raised, and one spoken line with its state and its target said exactly; set from the block's top when a levelled row of columns makes the card taller |
| `FaceGroupCells.swift` | Adaptive inline group layout and width-only marker |
| `FaceInk.swift` | `FaceInk`: the one hand every drawn primitive shares, resolved from the door's inks, its named quiet ink and the contrast setting: the lead ink, the quiet ink every label, tick and secondary word wears at its full strength (the door's named quiet ink, else the secondary level), strokes drawn from the door's named quiet ink, else the primary ink, at fixed strengths raised under Increase Contrast (the rule a baseline, axis tick and reference line draws in at 45%, 75% raised; the rail a timeline runs on at 60%, 85% raised; the grid behind data at 13%, 30% raised; the track a meter or gauge runs in at 16%, 34% raised; the muted inks the series step back to beside a highlighted one, alternating 50% and 70% (62% and 82% raised) so neighbouring muted series part from each other and each keeps 3:1 or more on the light and dark card), the label plate, the status inks, the series hue by palette place, and the canvas's named family tokens (grid, rule, track, calm, attention, bad and series1 to series12) as those same inks; the family's measures (a 2-point data stroke, a 1.5-point fine stroke for rings, a half-point hairline, a 1-point rule, a 7-point dot, a 3-point mark corner and a 4-point label chip corner); and the two words it sets: a block's label (caption type, medium, quiet ink) and its plain words for nothing to show (detail type, quiet ink) |
| `FaceMeterBar.swift` | Visual share-of-whole meter in a row: a round-capped run in the row's ink on the family's track (the quiet ink, stronger under Increase Contrast), at least a dot above 0, nothing at 0 or when the share is not a number, starting where its start says, every share clamped to the whole so nothing undefined reaches a frame |
| `FaceProtectedForm.swift` | Transient secret fields use named native receivers outside page edits and retained operations; a host may draw the form's actions and its close through a `FaceProtectedFormHandle` while the secret still travels only through the form, and that close waits while a write is in flight or unconfirmed |
| `FaceRowLine.swift` | A row's line laid out in one pass the way a stack with fixed spacing lays it out when one part fills: every other part, in order, is offered an equal share of the room still left and keeps what it takes, and the filling part (the first, or the last when `fillsLast`) takes the rest; each part is measured once per proposal and placed with the very proposal it was measured with, its offers and sizes held until the parts change, so a row never measures a part at nothing and at infinity to rank it and a nested line is never fitted again to be placed; centred across, or top-aligned when `top` |
| `FaceRowView+Act.swift` | `FaceRowAct`: what a `FaceRowView`'s parts do, read live when they do it: open, focus and activate the row, perform an action (a destructive one, or a control whose call asks to confirm, only through the user's confirmation), set and step a control, drag a slider live, submit, cancel and copy the row's words; record its trailing control's measured width in the page's drawing; and the action and Cancel buttons its parts draw |
| `FaceRowView+Actions.swift` | A `FaceRowView`'s actions: the strip (`FaceRowStrip`: every action in main's order and emphasis on a wrapping line for a row held in place, the answers and More for a whole row, else as many answers as fit and the rest in More, the lead in the door's answer ink only where it answers what the row asks), the More menu (`FaceRowMore`), the slot in the status (`FaceRowSlot`: the strip while shown or an act waits, else its More menu held invisibly for its width) and the wait with its Cancel (`FaceRowPending`) |
| `FaceRowView+Fields.swift` | A `FaceRowView`'s fields outside a pill (`FaceRowFields`): a title beside or above its inline group, or the row's words (`FaceRowSpoken`), the action strip or slot beneath when the row keeps it there, and a timeline's connecting rule; the row's words in either look in one structure, so the status and a control in it keep their identity when the section's look changes: the title (`FaceRowKitTitle` in the house look, else `FaceRowHeading`) and its status on one line, or in a narrow row the status beneath; in the house look the detail on its own full-width lines (`FaceDetailLines`, folded only for a row that `moves`, whole for one that stays put), a typed field on a line of its own, measured there, and a wait with its Cancel wherever the row has room for it, beneath when it has none; and the title with its marks and detail that a tap focuses and opens (`FaceRowHeading`) |
| `FaceRowView+Item.swift` | A `FaceRowView` line as one focusable item (`FaceRowItem`: its context menu, unless its words are selectable text, its spoken actions and its keys: arrows move and disclose, Return acts, Space flips a switch, Command-C copies; a swipe on the phone), its surface over its settled act (`FaceRowContent`), the surface itself (`FaceRowSurface`: a flow's pill, or the framed fields with the hover band and, on the Mac, the floating wait or hover actions in one overlay that is always there, so the fields keep their identity whichever shows), the floating chip (`FaceRowFloat`), the fields or selectable words (`FaceRowBody`) and a flow's plain pill (`FaceRowPill`) |
| `FaceRowView+Kit.swift` | `FaceRowView`'s house-look parts, for a row `FaceFence.keepsMain` does not keep on a page that draws it (`look`): the title with its marks that a tap focuses and opens (`FaceRowKitTitle`), and a tool strip's pill (`FaceRowKitPill`) as the lead chip or a quiet word with its wait and Cancel beside it |
| `FaceRowView+Outcome.swift` | `FaceRowOutcome`, a `FaceRowView`'s settled act beneath a row and each of its group cells: where the row is not in the house look (`look` false: the phone, and every row `FaceFence.keepsMain` keeps) a refusal or failure in the door's bad ink with its field errors and an unresolved act said plainly with a Check button; in the house look each thing said once (`FaceActOutcome.said`): the failure's own reason unless a field error already gives it, else for an unresolved act "Not sure that went through. Check before trying again." or "Not finished yet. Check before trying again.", in the trouble ink for a refusal or an unresolved act and the `bad` ink for a failure after known effects, its words only when they say something else (a second "Not sure that went through." never), every field error, and Check while unresolved; an Undo while the act can be undone, a pill's reason it is unavailable, and on the phone the wait for an act in flight |
| `FaceRowView+Plan.swift` | `FaceRowPlan`: what a `FaceRowView` draws and where, as plain values its parts take (the row, its look, width and fit, which slot its actions take, whether an act waits, its measured control width), equal when nothing drawn changed so a part is skipped; and the leaf parts that take only the words they draw: the title (`FaceRowTitle`), the detail on the title's line (`FaceRowDetail`), the two beside one another when they fit (`FaceRowBeside`) and the marks before the title (`FaceRowMarks`: a timeline dot, the disclosure chevron, a wait, the glyph) |
| `FaceRowView+Trailing.swift` | A `FaceRowView`'s trailing side (`FaceRowTrailing`): its action slot beside a row with nothing else trailing, its status giving way to its actions on hover, or else its status with, in the house look, a wait and its Cancel before it, one structure either way so a control in it keeps its state when the wait comes and goes, the status's width measured in every look into the page's drawing whenever it holds the row's control (a field drawn apart is measured where it is drawn), so a control coming to the row is measured even at the status's old width; the status itself (`FaceRowStatus`: the inline group, a control, a meter and value, a time or the open chevron; in the house look a value that is done in the quiet ink), the inline group's cells (`FaceRowGroup`, each a `FaceRowView` cell, a column the row lacks held unseen), a cell (`FaceRowCell`) and the control (`FaceRowControl`: a field, slider, stepper, date, switch or choice) |
| `FaceRowView.swift` | Native row drawing, inline controls and local action settlement, owned here and drawn by small parts that take values (`FaceRowPlan`, what the row draws and where) and the row's acts (`FaceRowAct`), so each part's type is short and a part whose inputs did not change is skipped; a status whose actions show on hover holds only its own width at rest, so the title takes the room there is, and the actions take their room while shown; `look`, whether the row wears the house look (`FaceRowView+Kit`), is the page's `facePageKit` unless `FaceFence.keepsMain` keeps the row, and the row hands it on to its controls; `moves`, whether the look may also rearrange it (its actions in the status slot, one lead and the rest quiet, a destructive action in More), holds unless the row is asking the user to decide now (its tone is attention and `FaceFence.staysPut` holds it), and a row held so shows its whole detail and every action in main's order and emphasis on a line of its own, none in a menu, and tells its controls (`faceStaysPut`); its trailing control's width is measured in every look into the page's drawing and read only where a row lays its detail or hover actions by it, so a change of look reads the width already measured and a house row is never redrawn by it; a row built takes the focus a keyboard move holds for it in the session, and lets go of its pending confirmation only when it leaves or its control does |
| `FaceSectionView.swift` | Shared face sections in native lists or door-supplied cards (a protected form whose host draws its actions draws bare, on the host's own ground), a folded section's header the shared `FaceFoldRow`, a heading and footer stepped in by the door's heading inset and set apart from their content by its heading gap and, where the door sets one section gap, padded by its row insets when a section opens or closes on them; its rows in a lazy stack where the scroll that holds the page reveals a row by its item (`faceScroll`), so a row off screen is neither built nor measured; a canvas's asks tap through only at the Mac, an ask's failure in the door's outcome ink (`Inks.outcome`) in the house look and its bad ink elsewhere; a view, like a leaf, is drawn by the door that can draw it; on a page drawn in the house look a section `FaceFence.keepsMain` keeps is drawn as before, and otherwise a glyph every row of a named group shares, none of them carrying state, is left out (the heading already says it) and a list's headings and a flow sit on the heading inset (`look`), and only a section `FaceFence.staysPut` does not hold hands a flow of single-action rows to `FaceToolStrip` (`moves`) |
| `FaceSlider.swift` | A bounded number drawn as a slider that holds the drag and settles once when it ends, on its step, or hands each new step to its row while dragging when the row takes it; tick marks only for 10 steps or fewer |
| `FaceSourceStills.swift` | `FaceSourceStills`: the pictures a view or canvas image shows, loaded once per admitted source and version off the main actor, four at a time (a granted file read through its bookmark, an http(s) picture fetched with no cookies, cache or credentials, each stopped as it reads past 64 MB) and decoded by ImageIO as a thumbnail no longer than 2048 pixels (an animated picture keeps its bytes to play only within 16 MB, 600 frames and 2048 pixels, else its first frame), held while a view shows it, the newest 64 kept, an abandoned load cancelled, a failure kept as its words |
| `FaceStaleNote.swift` | The one word a composition says when a bound read has gone stale: "Stale, as of" its oldest last good answer as a short time, in the trouble ink inside the door's status well, and nothing while every source is fresh |
| `FaceStatView.swift` | A stat block: its label in the family's label (caption, medium, quiet) above one leading figure on the door's figure type (steady digits for a number, proportional for words; in its tone's status ink when it names one) and its unit beside it in the quiet ink, the signed change beneath (in the good ink when it moves the way `better` names, the bad ink the other way, else quiet), a trace under it of the stat's own trace once it holds three finite numbers (the numbers the agent gave or bound, or the past its bound value's read remembers; drawn only while the value is a number): a round-capped line on the family's data stroke in the lead ink (its tone's ink when it names one) over one fill of the area under the line only, a gradient of that ink from under a fifth of it at the line's highest point, easing, to nothing at the baseline (each point's height worked out once per trace, the area drawn as one path), scaled to the trace's own lowest and highest (each point placed after scaling by the trace's largest magnitude so huge numbers never overflow; a flat trace drawn level through the middle), its last point a dot in that ink inside a quiet ring, 36 points tall, and inside a levelled row of columns (`faceFillsRow`) growing to fill the height the row gives the card, so the card holds what it shows with no empty floor; a plain "No value" while nothing is there, the value rolling to a new number on the door's glide (still under Reduce Motion), dimmed when its source is stale unless contrast is raised, and one spoken line |
| `FaceStatusTableView.swift` | A status table block on one grid: its column headers in the family's label (caption, medium, quiet ink) on the rows' own columns when it has them, then rows of a label in the quiet ink, a magnitude bar in its own column between them when the values are numbers (the labels at their own width and the bar column taking the rest of the row, from 64 to 320 points, so label, bar and value read as one row and the bars as a chart; narrowing to 36 and then left out where the block is too narrow, so the bar yields before a label or value would be cut), and a value on the trailing column (a file path in either drawn as its name, the whole path its tooltip, long words cut in the middle); a numeric column in steady digits at one precision (the most decimals any cell has, at most one), each row's bar a 6-point round-capped run in the quiet ink exactly as long as its magnitude's share of the column's largest (at least one point when it is not zero, nothing for zero), growing from the column's leading edge when every value is 0 or more, from its trailing edge when every value is 0 or less, and when signs are mixed diverging from a zero rule at the column's middle (a negative running left, a positive right), none for zero; a calm row in neutral ink and a trouble or needsYou row's value in its status ink with the status's word before it in the same ink, said in words where there is no value, no chip or well behind it; the rows set from the block's top when a levelled row makes it taller, a plain "No rows" when empty, a value dimmed (a status ink to its own secondary level) when its row or the whole list is stale, unless contrast is raised, and one stale note for the table, changes easing on the door's glide (still under Reduce Motion), and the table spoken row by row |
| `FaceStyle.swift` | Door-supplied card and group surfaces, the look of a quiet action button (`lever`; the face's own filled button when nil), the folded-run gap, the one gap between a face's sections the door may set (`gap`, the space seen between them at every boundary, folded runs included: the stack and its columns take off what each section's edges carry in the insets, a section that opens on its heading or closes on its words padding them by the same insets, and a heading sits a small step over its content; unset, the window's section spacing and the folded-run gap), how far a section's heading steps in to meet its content where the card draws no plate, row density, insets, type (a composition's leading figure and caption among it, and the page title and the line under it a face draws itself, the system's large title and title 3 until the door names its own), the inks a drawing wears (`Inks`: calm, trouble and needsYou, a `bad` red at 4.5:1 or more on the light and dark card and the phone, the ink the house look says an act's outcome in (`outcome`: `bad` when its effects are known, else trouble), the track a switch shows when on (`on`, by default a green that keeps 3:1 or more against the system's white knob and against the light and dark row ground), `glass` the status inks pale enough to read 4.5:1 on clear glass's worst ground by `GlassLook`'s contrast model, its label plate the default glass look's shade (#121D22 at 94% in dark) unless the door builds it with its live look's own shade, the `lead` ink a lone series and a gauge's value draw in, the door's own `live` ink or none so live wears the foreground's full level, the near-opaque `plate` a label over marks sits on, and `series`, the public twelve-colour `palette` by default: blue, wheat, orchid, lilac, violet and rose, then each again at the other lightness, a dark and a light variant apiece, alternating light and deep so neighbours part in greyscale and for colour-blind readers, none on a status hue or the teal), the glide a composition's value eases by, the well that keeps status words legible, the Reduce Motion animation gate, the one hover wash a row or fold fades by, and the quiet ink a door may name for a drawing's secondary words (`faceSecondaryInk`, the HUD's glass ink there, so a chart's or canvas's captions never fall to a dimmer system level), and `facePageKit`, the house look, set by a page `FaceFence.keepsMain` does not keep and narrowed again by each section and row it keeps (those are drawn exactly as before): on the Mac a row's name and status on one line with its detail full width beneath, a typed field on its own line, actions never over its words, switches, choices and fields in the house look, a status in one type with colour only for trouble, a glyph every row of a named group shares, carrying no state, left out, and the page's summary, headings and unplated rows on the heading inset; what may also be rearranged (the detail folded to two lines behind a chevron, actions in the status slot, one lead and the rest quiet, a destructive action or a flow's overflow in More) is only a row `FaceFence.staysPut` does not hold; `faceStaysPut`, set by such a row on its own controls, so a choice it sends at once keeps the system's segments; `facePageName`, the page a face is drawn for, which the fence reads; `facePageStage` and `chatStage`, the one `FaceStage` a kept page or a chat holds (`faceStage`, set once and never replaced, so showing or hiding it changes no environment value; elsewhere the standing one, always shown) saying whether the page or chat a view sits in is shown, which its readers, self-running motion and presentations follow, a face's confirmation never presented while its page is hidden and closed when the page is left, and a text input or shortcut under a hidden one disabled at the input (`faceInput`); and `faceAsksMarkWaiting`, set by a page whose face marks what waits on the user with an ask, so only an ask wears the door's answer ink there, every other page keeping the answer ink on an attention row's lead |
| `FaceTimelineView.swift` | A timeline block: events in their given order on one grid: a mark for each on a rail in the family's rail ink drawn behind the rows between the marks (broken evenly, the same whole-point gap above and below each mark, and easing with the rows on the door's glide), each mark a ring in the full quiet ink (a calm ring for a good event, a heavier trouble ring for a warn one, a dot filled in the bad ink for a bad one), the newest event's mark filled (in its tone's ink, else the lead ink) inside a quiet halo whenever there are two or more events and every time is an instant, or every time a clock time such as 09:30 (read as `PartFace.Timeline` reads them; otherwise no event is named newest and the given order stands alone), then each time in caption type with steady digits in the quiet ink in the grid's time column (an ISO instant as a short time, seconds on every time when two neighbours fall in the same minute, the day added when it is not today, other words as written; a span's start and end joined by a dash) beside what happened in primary ink, under which a span (an event whose end is the same kind as its time and not before it, every span of the timeline's first span's kind) draws in its own row 3 points under its own words as a 4-point round-capped bar in its tone's ink, else the lead ink, on a hairline track every span of the timeline shares (one leading edge and one width: as wide as the widest spanned event's words, at least 96 points, but never wider than the words column, so equal spans draw equal and equal times line up) standing for the timeline's whole window (every start and end of that kind), at its place in that window, an event whose span cannot be drawn keeping its words and leaving the others' spans as they are; a plain "Nothing yet" when empty, one stale note, changes easing on the door's glide (still under Reduce Motion), and the events spoken in order with their ends, tones and the newest named; set from the block's top when a levelled row of columns makes the card taller |
| `FaceTone.swift` | `FaceTone`: the shared drawing's one palette read through the door's inks: a row tone's ink (quiet ones the secondary level, attention the trouble ink, done the calm ink, failed the `bad` ink, live the door's live ink or else the foreground's full level, lit rather than coloured, never the accent or the teal), the status colour a drawing token wears (`good`, `warn` and `bad` only, so `accent` and every other token draws in the primary ink), the series hues (the inks' series, the public palette by default, repeating past its twelve) and the sequential ramp a cell grid shades by (the first series hue stepped in lightness from near the door's label plate (the ground it reads on) to full, mixed in a perceptual space so neighbouring values part by lightness rather than by see-through) |
| `FaceToolStrip.swift` | A flow of single-action rows in a section the house look may rearrange (no row `FaceFence.staysPut` holds), on one line: the row whose action the face marks primary drawn as the chip and every other a quiet word, in the face's order as many as fit the width, the rest under a quiet More menu that stands where the first hidden row would, takes that row's keyboard place and moves on with the arrows as a row does, and holds each hidden row's link and action (unavailable or held ones disabled); a tool in flight always stays on the line with its wait and Cancel, and when a tool has an outcome, refusal or reason to show and not every tool fits, or the tools in flight do not fit, the flow wraps as it did before so nothing is hidden; the rows it hides are handed up (`FaceStripHidden`) so arrow keys skip them |
| `FaceView.swift` | Shared page renderer, adaptive sections, the face's columns and folded runs on the door's one section gap (across and down alike as seen), the face's one shared chart cursor (`FaceChartLinks`) handed to its charts, its sections drawn once per posted value (`FaceDrawing`, by equal sections; a paged collection drawn from what the session holds), the page's drawing (its drawn sections and its controls' widths, a control's width let go when its row no longer holds one) held by the page's sessions across visits so a page shown again reuses what it drew, the width its sessions last measured (`FaceColumn`) the one a page starts from, columns measured once per width, and keyboard row navigation over the rows drawn (a tool strip's hidden rows skipped; where the scroll that holds the page reveals a row by its item (`faceScroll`), a move or a moved selection to a row not built yet asks it to reveal the row and holds the focus in the session until the row is built); the page's own title and line on the door's page type, a line with no title above it in the door's detail type; in a list it is the list's own rows, its title, filter and sections handed to the list with nothing around them (no scroll reader, no stack), so the list lays out and scrolls each row |
| `FaceWaitingLine.swift` | The one line a face shows while it waits on a read, a document or an act: a small spinner, the words in the door's detail type and the quiet ink, and a Cancel when the wait can be stopped (held while cancelling), its spinner still while its page is hidden (`facePageStage`), all on one line where they fit and otherwise the words wrapping with Cancel beneath them, its words never cut; on the Mac Cancel is the face's quiet button, on the phone the automatic button at least 44 points tall, fired by a tap on its List row unless the row keeps its own taps |
| `FaceWindowWatch.swift` | `FaceWindowWatch`: tells a face block whether its window is shown and uncovered, read when the block joins a window and each time the window's occlusion changes, never polled |
| `FaceWordTitle.swift` | Bounded one-line titles and full accessibility labels |
| `HazeColor.swift` | Saved haze palette and shade projection |
| `HazeMood.swift` | Room haze opacity and speed by activity |
| `HazeView.swift` | `HazeView`: shared radial haze rig, overlap cap, weight and tempo; native geometry, lifecycle and phone tab clock |
| `NativeAgentRadius.swift` | Shared control and card corner radii |
| `NativeAgentSpacing.swift` | Shared spacing and page inset dimensions |
| `NativePanelPresentation.swift` | macOS shared-folder picker, bookmark grants and cancellable save and confirmation sheets |
| `ProviderAuthModePicker.swift` | Canonical advertised authentication choices; a saved mode the account no longer offers selects nothing |
| `SelectableFaceRowText.swift` | macOS row text selection and copy |
| `SharedBoardCanvasView.swift` | Shared board gestures, field edits, spatial accessibility and keyboard navigation |
| `ShotgunShortcut.swift` | Shared Shotgun keyboard shortcut choices, default, storage key and display titles |
| `SidebarItem+Rail.swift` | Ordered rail rows and app items from a surface layout |
| `SidebarItem.swift` | Shell places, destinations, tab homes, door names, labels, symbols, rail rows and ordered page tabs |
| `SimpleViewMode.swift` | Canonical view preference key and offered window modes |
| `SkillBuildRequestPresentation.swift` | `SkillBuildRequestPresentation`: typed outcome of the Face's skill-build draft request |
| `SystemToast.swift` | `SystemToast`, `SystemToastCenter`: replace-by-ID notices and owned dismissal timers |
| `ToolActivityPresentation.swift` | `ToolActivityPresentation`: bounded display copy; execution stays unchanged |
| `UserDisplayFormatters.swift` | Shared timestamp, path and compact duration display; timestamp parsing is cached |
| `View+FaceHelp.swift` | A face view's tooltip on the Mac, always attached so its words can change without changing the view's identity; nothing on the phone |
| `View+Message.swift` | Synchronous main-actor notification delivery for mounted views |
| `AppDoorNames.swift` | Page and item aliases and authored-page identity |
| `ApprovalsFace.swift` | Finished waiting approval count and read error for the face feed |
| `CountStatusValues.swift` | `CountStatusValues`: health, capture, download and notice facts drawn through the counts slot |
| `CountsFace.swift` | `CountsFace`, `CountReading`, `InboxCountsFace`: finished attention, availability and status values for the Mac face |
| `DisplayFrame.swift` | `DisplayFrame`: the Mac window's display rhythm (macOS only); the face feed applies what arrived once per frame |
| `FaceDeliveryReceipt.swift` | Event-settled pipeline delivery with cancellation and owner-close settlement |
| `FaceDoor.swift` | Drawn acts, held document reads and navigation shared by native page doors |
| `FaceFeed.swift` | Publish finished slots together, report slots removed or omitted by a full replacement to `removed`, replay to connection sinks and honor remote applied-frame barriers |
| `FacePageSession.swift` | Door-held edits, document demands and subject-owned operations above disposable rows; on a conversation pane (its host hands the session the presentation it draws: version, page revision, face), an act that hands the face's values onward (an ask, Send or Keep) first sets each edit still pending in the pane's own setters, found under the section identity the face draws them with (`FaceView.drawnID`) (text fields, folded or filtered or not, and pane forms, through the form's own validation), one at a time, each from the revision the last one published, checking before each step that the same presentation still holds that control, then acts at the newest revision; any other setter's draft waits for the user's own submission, protected entry is never touched, and an edit not taken keeps every draft and sends nothing; and a `pane.set` slider's moves sent while dragging at the Mac: one in flight, the next only after it was accepted and the page's revision moved, the release by the same rule, a failure settled as the release's; and the page's drawing (`FaceDrawing`: its drawn sections and each control's measured width, observed per control so only a row that reads its control's width is redrawn by it), which `FacePageSessions` hands to every session it makes for that page and keeps for the dozen pages shown last, so what the page drew outlives an idle session's release, with the width its pages last measured (`FaceColumn`) shared by all of them; the rows built now, and the row a keyboard move waits on to take the focus when it is built; and which rows' details are open (`Fold.detail`) |
| `FaceReadPage.swift` | Revision-bound document chunks for the signed phone read door |
| `InspectorFace.swift` | Inspector membership, redacted cards and pure shared collection/document projection |
| `MemoriesFaceTarget.swift` | `MemoriesFaceTarget`: the exact places a Memories row leads (graph, upkeep, a memory, a rejected proposal) |
| `NativeCollectionPages.swift` | Shared graph collection and item projections from canonical device or body readings |
| `NativePersonInput.swift` | Shared user-input provenance for body input and renderer hand-back controls |
| `OwnControls.swift` | `OwnControls`: each named control of the app's own while it is mounted, and where it shows on screen now when the agent rings it by name |
| `PageCatalogPublished.swift` | Notification announcing publication of the page catalog |
| `PageFacePublished.swift` | Notification carrying the published page identity |
| `PanelFreshnessFace.swift` | Shared panel refresh receipts and selected panel reading state |
| `ProviderCatalogFaceValues.swift` | Shared provider catalog display values |
| `ProviderRoutingFaceValues.swift` | Checked routing and preference values shared by execution and faces |
| `ProviderSettingsFaceValues.swift` | Finished provider settings, conversation controls and catalog values for the face feed |
| `QuietToolPage.swift` | Shared page definitions and authored-page descriptions |
| `SessionListFace.swift` | Conversation column rows and reading state |
| `SessionNavigationFace.swift` | Session index readiness and navigation issue readback |
| `SessionRowFace.swift` | Conversation list row title, preview and unread state |
| `SessionSearchFace.swift` | Conversation search results and reading state |
| `SettingsFace.swift` | Finished settings groups, preference scalars and permission-dock words at the settings feed key |
| `SurfaceLayout.swift` | Saved layout vocabulary, seed and projection to surfaces |
| `SurfaceLayoutAvailability.swift` | Checked layout readback and shipped content names |
| `SurfaceLayoutFailure.swift` | Layout repair location, detail and action |
| `TurnFace.swift` | `TurnFace`, `TurnSessionsFace`, `TurnElsewhereLine`: turn values and quiet cross-conversation movement drawing |
| `WorkPaneFace.swift` | Shared Work pages: Steps, Screen, version-bound Make controls and owner-resolved preview leaves |
| `ApprovalRequest.swift` | Mac-owned consent, execution evidence and exact chat provenance |
| `ConnectorSetup.swift` | Canonical connector identity, entry routes and Slack allowlist text parsing |
| `InboxAction.swift` | Shared signed iPhone-to-Mac inbox envelope; Codable wire schema for both transports and platforms |
| `InboxWireModels.swift` | Inbox rows and `InboxActionVocabulary`: signed actions; `view` stays phone-local |
| `InspectorModels.swift` | Shared checked content-free Inspector turn summaries and mobile tool catalog rows |
| `KnowledgeGraphEdgeWireSnapshot.swift` | `KnowledgeGraphEdgeWireSnapshot`: checked edge decoding; platforms own UI identity |
| `MacControlPolicyWireSnapshot.swift` | `MacControlPolicyWireSnapshot`: policy projection; TrustCenter owns authority |
| `MacControlWorkbenchAction.swift` | Workbench action routes and category-policy availability shared by body and renderer |
| `MacVolumeRequest.swift` | Absolute Mac output volume percentage bounds and range text |
| `MemoryModels.swift` | Memory/proposal values preserve absence and source timestamps |
| `MobileAppSettings.swift` | `MobileAppSetting`: owner-projected settings; unavailable rows retain read failures |
| `MobileConnectorSnapshot.swift` | MobileConnectorSnapshot: credential-free connector state and available phone controls |
| `MobileDeskSnapshot.swift` | `DeskKind`, `DeskStatus`, `WorkOverview`: bounded Desk copies; no decision authority |
| `MobileHelpers.swift` | Revisioned helper edits and reading copies; explicit Fast intent |
| `MobileSnapshotStatus.swift` | `NAMobileSnapshotGroup`, `groups`: live phone snapshot input declarations |
| `MobileTelegramSnapshot.swift` | Credential-free Telegram settings, model and poll-loop readback |
| `MobileTrustAction.swift` | Trust preset identifiers, labels and Full Mac disclosure shared by the Mac composer and phone Trust page |
| `MobileVoicePreference.swift` | Read-only Mac voice preference carried by the core mobile snapshot |
| `MobileWorkActivity.swift` | Bounded mobile experience projection, activity DTOs and revisioned experience snapshot |
| `OrganismLivingStatus.swift` | `OrganismLivingStatusFile`: read-only body status; unavailable stays explicit |
| `PersonaDocument.swift` | Shared finished personality document used by the editor and agent pages |
| `PersonaModels.swift` | Shared persona values and name validation; PersonaEngine owns identity |
| `ProviderAuthStatus.swift` | `ProviderAuthStatus`: credential-proof display; providers own dispatch eligibility |
| `ProviderCatalogStatus.swift` | `NAProviderCatalogStatusCodec`: credential-free metadata over device status |
| `ProviderCatalogWireModels.swift` | Shared provider/model values and group vocabulary; callers own reasoning policy |
| `ProviderInfo+ShownName.swift` | `ProviderInfo.shownName`: the name the user reads for an account on the Providers page and its sheet (Claude subscription, ChatGPT, Anthropic API, OpenAI API, xAI Grok, Google Gemini, DeepSeek, else the runtime's `display_name`); routing, sorting, Telegram, the phone snapshot and the agent's account list keep `display_name` |
| `RuntimeHealth.swift` | RuntimeHealth: Doctor verdict, independent runtime reachability and report availability |
| `TrustPolicy.swift` | Shared checked policy presentation and its typed surface values |
| `PartFace+Ask.swift` | `PartFace.Ask`: a thing on a face (a row's button, a canvas item) whose tap is the user's word to the agent, its bound `page.ask` call, its hold while the agent answers, its button, and where a face's asks are found |
| `PartFace+Binding.swift` | Binding by name: a composition field's path into its view's reads (`reads.<name>.<key>…`, one `[]` taking each element of a list) bounded before it is split and refused with its shape (a refusal never echoes the path; a miss echoes it clipped to 60 UTF-8 bytes), resolved to the value there or to why it is not there, a list's fields all taken from one list (its first rows only, each element's missing key or wrong kind named with its row), each bound field marked stale with the last time its read confirmed its answer, and a bound field that does not resolve left empty, never guessed |
| `PartFace+Canvas.swift` | A canvas block's logical space and the items drawn on it in order (rect, ellipse, line, path of lines and curves, arc, text, symbol, image, group), its colours (the surface's levels, the status words, the drawn family's named inks grid, rule, track, calm, attention and series1 to series12, or hex), limits, its stretch line (given more room than its width, each top-level item's x at or right of it moves with the trailing edge, so a box that crosses it widens), its flow (a text with lines above 1 broken into the lines it takes at any depth, every top-level item below a top-level one moving down by the lines it added and the canvas growing by them) and its reading: one entry per item, a group's words within its entry, then each paragraph's text in full |
| `PartFace+CanvasCraft.swift` | A canvas item's craft: a paint that is a colour or a linear, radial or angular gradient, its glow, shadow, clip (which may fade) and motion (a named one or a drift between its drawn state and another), the fields each kind takes, and the flat order its reading follows, an asking item read as one that asks |
| `PartFace+Chart.swift` | A chart block's mark (line, bar, area, point, a sector's parts of a whole or a cell grid's rows), axis labels, series of points (given, or bound to one list of its reads, x counting the elements only when it is not bound, a bound point whose x misses or is not the chart's one axis kind (the given points' kind, else its references' x kind) left out and named with its row; its x numeric when every point's x is a number, or with no points every reference's x), how several bar or area series stack, its grid, legend and tick hints, its reference lines and bands, the stale freshness its binds took, and its reading as a compact table, a sector's parts with their shares and total, with each reference named and its staleness said; what newer renderers draw and older ones ignore as unknown keys: a point's uncertainty band (`[x, y, low, high]`, both or neither, low at most high, bindable as low and high, a bound row whose low lies above its high drawing no band there and named among the misses, one whose low or high misses (named by the bind) none either), a series' palette ink (1 to 12), the one highlighted series, a link name shared by charts whose pointed x moves together, small multiples (line and point charts only, since an older renderer stacks bar and area series it would draw together), a callout at a point (`at`) and a shaded x range (`span`) among its references |
| `PartFace+Composition.swift` | Compositions as one family: the block kinds that are finished parts the agent fills with data (stat, gauge, status table, timeline), a face's binds (theirs, a chart series' and a view's src) resolved against its reads with what did not resolve kept on its block, a stat with no trace of its own tracing its drawn values from the face last drawn, the reads its binds name, a composition's reading (with those binds named, the first six and how many more), and the number and change words they share |
| `PartFace+Gauge.swift` | A gauge composition: a bounded value with its label, unit and range (its min 0 only when neither given nor bound, so a min that does not resolve leaves no range), its share of the range held to 0 through 1 and said plainly when the value falls outside it, its figures whole except one decimal under 10 when it carries one ("58%"), that one rounded figure also giving its share (found after scaling the range by its largest magnitude, so a range whose width overflows still places it), its optional warn and critical lines (lower is worse with low_is_bad; one outside a range its bound ends give is ignored and named among the binds that missed) and the level its exact value has passed (against the exact lines, so the state never comes from the rounding), the state word a gauge with a line or named zones says (its zone's given name, else Normal, Warning or Critical), its optional target within its range (a bound one outside it ignored and named), said exactly as given, its form (dial, ring or bar; an older renderer ignores it with zones and target and draws its dial), the fields it binds (value, min, max, target) and which are stale, and its reading |
| `PartFace+Stat.swift` | A stat composition: one number or short value with its label, unit and optional signed change (a data size read in its largest sensible unit to three significant figures, its change kept in the unit and precision it was given), its tone (good, warn or bad, for the figure) and which way its change is better (up or down, judging the change good or bad), both ignored by an older renderer, its trace (given, bound to a list, or a bound value's own read's past), the fields it binds (value, delta, trace) and which of them are stale, and its reading |
| `PartFace+StatusTable.swift` | A status table composition: optional column headers, rows of a label, a value and an optional status (a file path kept whole to 1024 characters, bound or given) (calm, trouble, or needsYou only while the row waits on the user), each row binding its own fields or the table taking its rows from one list in its reads (every field from that list, an element's missing key or wrong kind named with its row, a status that is not one of the three reported as a row's own is), which fields are stale, and its reading |
| `PartFace+Text.swift` | Page prose, committed form values and Table boundary readings |
| `PartFace+Timeline.swift` | A timeline composition: events in the order given, each a time (an ISO 8601 instant drawn as a short time, or the agent's own words) and what happened, with an optional end that makes it a span (the same kind as its time, both ISO 8601 instants or both clock times such as 09:30, never before it, every span in one timeline of one kind; a bound end that breaks this dropped from its own event alone and named among the misses) and a tone (good, warn or bad), both ignored by an older renderer, the clock-time and instant reading the view shares, given or taken from one list in the view's reads (an element's missing key or wrong kind named with its row), which fields are stale, and its reading |
| `PartFace+View.swift` | A view: one source of pixels the agent names with `src` (a file on this Mac, an http(s) address, a Make piece, or the path or address a read gives through bind), drawn at its section's full width or as a canvas image; its grammar, its medium decided by what it names (a picture, a movie, a document Quick Look shows, a live page, a piece; an address with no telling extension is a page, a picture where a picture is asked for), its frame from aspect or height before any pixel arrives, what the core admitted for each source or why not, the live budget a pane and all panes keep, and its reading |
| `PartFace.swift` | Shared page values, documents, typed forms, charts, canvases, compositions, views, columns and installed-phone notes; feed keys and catalog; a call's `plain`, the body's mark that its catalog finds no authority in it, which call equality ignores |
| `PartFaceSnapshot+Text.swift` | Snapshot prose and native levers for the agent door and Telegram |
| `Base64URL.swift` | `Data.base64URLEncodedString`: unpadded base64url (RFC 4648 §5) for tokens and credentials |
| `ContinuationOnce.swift` | `ContinuationOnce`: first outcome wins; typed Stop/deadline waits preserve writes |
| `JSONByteScanner.swift` | JSON byte spans; callers own validation and duplicate keys |
| `LatestRead.swift` | `LatestRead`: owner-isolated reads return their result; publication advances only |
| `MacClipboard.swift` | Checked main-actor replacement of the Mac pasteboard with plain text |
| `ModuleLog.swift` | Module diagnostic formatting and credential scrubbing |
| `NativeTimestampFormat.swift` | Per-thread wire timestamp formats and Foundation parsers; explicit precision, UTC suffixes and calendar-day zones |
| `NotificationCenter+Synchronous.swift` | Synchronous delivery of typed messages on the posting thread or requested queue |
| `OperationWaitBudget.swift` | Wait ceiling while the producer retains settlement |
| `SHA256Hex.swift` | `SHA256Hex`: lowercase hexadecimal SHA-256 of bytes or UTF-8 text, and full or prefix rendering of an existing digest |
| `ScopedWaiter.swift` | `ScopedWaiter`: one-shot parking; cancellation and deadlines release only their parker |
| `SpeechUtterance.swift` | `SpeechUtterance`: original recognition evidence and compact uncertainty |
| `StableHash.swift` | SHA-256 identity UUIDs over exact UTF-8, full hex over sorted JSONEncoder output, and FNV-1a-64 |
| `StoreReloadDebouncer.swift` | `StoreReloadDebouncer`, `Timer`: one reload in flight until actual exit |
| `TextClipping.swift` | Character prefixes with required nonnegative limits or negative limits meaning unlimited |
| `TextNormalization.swift` | Trimmed lowercase, collapsed whitespace and lowercase word keys shared across surfaces |
| `TrimmedText.swift` | `trimmedNonEmpty` on `String` and `String?`: whitespace and newlines trimmed, nil when nothing is left |
| `TurnSecretRedactor.swift` | `TurnSecretRedactor`: shared credential recognition; callers own size bounds |
| `VolumeIO.swift` | Serial off-pool filesystem work, with whole-archive hashing on its own lane; issued writes own physical completion |
| `ChatContentBlock.swift` | Literal code fences and rendered prose blocks |
| `ChatContentCache.swift` | Process-local bounded FIFO storage for parsed chat |
| `ChatLinkPolicy.swift` | Allowed link schemes and stripping untrusted links |
| `ChatMarkdownTable.swift` | `ChatMarkdownTableParser`: pure prose segmentation and alignment/cell parsing of transcript tables |
| `ChatRichContentParser.swift` | Checked fenced-code and inline Markdown grammar |
| `ChatStreamPacer.swift` | Shared timing, reveal and settlement of streaming paragraphs |
| `SheetTable.swift` | A table kept as a CSV or TSV file, read and written by the standard quoting rules |
| `StreamingParagraphText.swift` | Visible streaming paragraph words and incomplete markup edges |
| `TranscriptAttachmentHosts.swift` | `TranscriptAttachmentHosts`, `TranscriptAttachmentFrame`: one retained hosted view per attachment block, measured at the column width and placed over its paragraph, and the self-measuring root it draws in |
| `TranscriptAttachmentPreview.swift` | Embedded PNG preview for a transcript attachment |
| `TranscriptAttributes.swift` | Codable transcript attributes preserved by the press and TextKit's native bridge |
| `TranscriptBlock+MessageActions.swift` | Structural admission for transcript message actions |
| `TranscriptBuild.swift` | Content-keyed conversation blocks for the press and phone, and the blocks of a message the window drew before the body saved it |
| `TranscriptDocument.swift` | The conversation as one document on Mac and iPhone: blocks, attachment references, the block ids both sides derive |
| `TranscriptLayout.swift` | `TranscriptParagraph`, `TranscriptFragment`, `TranscriptFoldFragment`, `TranscriptLayoutDelegate`, `TranscriptAttachment`, `TranscriptShapes`: paragraph kinds and gaps, fragment and bubble geometry, inline code's ground, the fold chevron in its headline's ink, fold hiding, attachment room and decoration shapes for Mac and phone |
| `TranscriptLiveMarkdown.swift` | Incremental complete markdown blocks, one reparsed open tail and source-to-glyph reveal cuts |
| `TranscriptMarkdown.swift` | A message's markdown as document pieces (paragraphs, lists, headings, quotes, code, tables), stamped as blocks |
| `TranscriptPress.swift` | Actor-owned transcript blocks, rendered paragraphs and acknowledged per-reader edit scripts |
| `TranscriptReaderCore+Copy.swift` | Visible selection and Markdown copy projection |
| `TranscriptReaderCore.swift` | TextKit document edits, the reader's place held by line while the document lays out in timed slices, paced reveal, folds and hosted views; paragraphs fitted to the reader's own width and, on the Mac, given the window's own inks; the user's sent messages drawn after the document's end until it carries them |
| `TranscriptReaderReceipt.swift` | Press script and reveal acknowledgments |
| `TranscriptReaderRules.swift` | Platform policy inputs for transcript readers |
| `TranscriptRenderer.swift` | `TranscriptRenderer`, `TranscriptLook`, `TranscriptFoldLink`: one block as one styled paragraph on the press, shared header and provenance heights, and each platform's look, the Mac's whole look here so the body's press and the window draw a paragraph alike |
| `TranscriptRevealMapping.swift` | Parser-position glyph cuts shared by Mac and phone transcript renderers |
| `TranscriptRow.swift` | The row a conversation's face is built from, the same on the Mac and the iPhone, and its groups: tool runs, mirrored cards, replies, quiet gaps, the reply that hosts a run's cards, and the window of latest rows a reader holds |
| `TranscriptRowFace.swift` | Mac-owned transcript presentation carried to the phone |
| `VoiceNoteBubble.swift` | Mac/phone voice-note face; original audio, playback and expandable transcript |
<!-- END GENERATED BLUEPRINT -->

## Parts

Directory: `Resources/abilities/`

`NativeAgentEngine` installs the bundled seeds through `AbilityStore`.
BodyRuntime's `TurnProgram` reads the selected turn program. `turn.js` supplies
`step`, `hear` and `weigh`. See [the manifest contract](skill_manifest_spec.md)
for their call shapes and lifecycle.

<!-- BEGIN GENERATED BLUEPRINT: Resources/abilities/ -->
| File | Owns |
|---|---|
| `backup-cadence.js` | ability `backup-cadence`: Choose off-disk backup freshness and identity-change cadence from native timestamps. |
| `desk-notify.js` | ability `desk-notify`: My Desk interruption policy: changed work, earned nudges, quiet-window drift and exact deadlines. |
| `desktop-courier.js` | ability `desktop-courier`: Prepare the desktop courier's reply address and constrained tool-turn procedure. |
| `due-reminders.js` | ability `due-reminders`: The day split behind reminders.due_today: one native reminders query cut at the local day's start into today and overdue parts. |
| `grok-bot-setup.js` | ability `grok-bot-setup`: Grok Bot's setup and disconnect words: the message the agent types into Grok Bot's chat and its steps. |
| `growth-week.js` | ability `growth-week`: My seven-day growth readout, from frozen native REM timeline evidence. |
| `mac-watch-catalog.js` | ability `mac-watch-catalog`: Return inactive Mail, Calendar and Reminders watch recipes and the words for each Mac access row. |
| `make-generated.js` | ability `make-generated`: Compose raw generated images with make.add, preserving their prompt, model and requested ref, and report each registration failure. |
| `make-title.js` | ability `make-title`: The title of a Make preview, from its decoded HTML title, prompt or filename. |
| `music-library.js` | ability `music-library`: Read Music playback state and observed timing; page typed playlists and sorted, filtered library/search results with totals, without opening Music. |
| `music.js` | ability `music`: Play, pause, stop or skip Music; bound play with seconds through the native player call, resolve an exact library track, and read playback through music-library. |
| `native-chrome-history.js` | ability `native-chrome-history`: Read Chrome's Default profile history from a private snapshot: recent pages, title/URL search, or the most visited domains since a time. |
| `native-cognition.js` | ability `native-cognition`: Draw my cognition reading, controls and evidence from the resident mind's packet. |
| `native-desk.js` | ability `native-desk`: Draw the Desk from its packet: what is on the table, the selection, the board by what each waits on, other work, lines, timers and gaps. |
| `native-diagnostics.js` | ability `native-diagnostics`: My Diagnostics page from Doctor's measured verdicts, and my words for Desk and Activity checks, Doctor asks, storage and speech cards. |
| `native-document.js` | ability `native-document`: My passive document page from its owner's title and frozen reading, with selection, Find and Copy at every door. |
| `native-dream-cycle.js` | ability `native-dream-cycle`: Shape a dream or weekly REM reading from redacted evidence and propose judgments for the stem to verify. |
| `native-dreams.js` | ability `native-dreams`: My dream diary from the diary owner's bounded reading, with selection and the person's cycle levers. |
| `native-field-repair.js` | ability `native-field-repair`: Choose bounded dream and residual field repairs from the organism's captured numeric evidence. |
| `native-graph.js` | ability `native-graph`: My knowledge graph from the canonical graph owner's bounded reading, with each selected entity and a reviewed upkeep. |
| `native-home.js` | ability `native-home`: Draw Home's mind, owner facts and named rooms from its packet in layout order. |
| `native-mail.js` | ability `native-mail`: Apple Mail through the door: list, search and read mail from Mail's local index and message files, rank senders, triage, mark read, archive, move to Trash, send, reply and save drafts through Mail's own Apple Events. |
| `native-memories.js` | ability `native-memories`: Draw the Memories page from the memory owner's packet: what I keep, what my hands learned, what is waiting, what search found, what I let go, and every gap by name. |
| `native-memory-upkeep.js` | ability `native-memory-upkeep`: Draw memory upkeep, its checked diagnostics and each unavailable reading from the memory owner's packet. |
| `native-messages.js` | ability `native-messages`: Read Messages conversations and history from chat.db and send texts through Messages, with the recovery words for each failure reason. |
| `native-morning-brief.js` | ability `native-morning-brief`: Compose the morning brief and propose its inbox card from checked native source packets. |
| `native-notes.js` | ability `native-notes`: Apple Notes: find, read, create, update and delete notes, and make folders, through the app's own scripting, with named read gaps and recovery wording for every refusal. |
| `native-personality.js` | ability `native-personality`: Draw the Personality page from the persona owner's packet: who I am, my persona documents, what lately came into mind or left it, how I am becoming, and my dreams. |
| `native-turn-digest.js` | ability `native-turn-digest`: Digest pre-redacted turn evidence through the Memory route and propose a judgment for the stem to verify. |
| `notice.js` | ability `notice`: Notice a scriptable app arriving; offer once per bundle and version. |
| `presentation-copy.js` | ability `presentation-copy`: My page subtitles, activity phrases and automated conversation titles, over sanitized native presentation facts. |
| `studio-canon.js` | ability `studio-canon`: Propose canon tending from neutral recurrence, production-pull and membership facts, with reasons and the next silence deadline. |
| `studio-intake.js` | ability `studio-intake`: Order unanswered artifact consults from complete corrected history, and phrase invitations to work already in reach. |
| `telegram-commands.js` | ability `telegram-commands`: My Telegram command menu, help, and memory-command reply words. |
| `telegram-model-picker.js` | ability `telegram-model-picker`: Interpret Telegram model requests and draw checked model menus. |
| `telegram-progress.js` | ability `telegram-progress`: My Telegram progress and status voice over sanitized native lifecycle facts. |
| `today-readout.js` | ability `today-readout`: Draw Today as a timed timeline, upcoming intentions, earlier notes and named source gaps. |
| `turn.js` | turn `turn`: My last clean thought, body, inner cues and private working memory lead every turn; I think, act and stream the answer. |
| `weather.js` | ability `weather`: Read current weather and daily temperature high/low, rain chance, wind, sunrise and sunset from Open-Meteo. |
| `workspace-readout.js` | ability `workspace-readout`: Compose Today, Music and helper workspace faces from native read facts, selecting only bound item and action keys. |
<!-- END GENERATED BLUEPRINT -->

## iOS Companion Map

### Companion

Directory: `iOS/NativeAgentMobile/Sources/`

`ContentView` mounts the phone's places from `iCloudSyncEngine`.
`MobileTranscriptPress` owns the phone's Shared `TranscriptPress` and its
display-driven feed. `MobileTranscriptController` prepares input off main
through `MobileTranscriptPreparation` and submits it by reader ID.
`TranscriptPress` publishes reader packets. `TranscriptReaderCore` selects
the mounted reader's packet, checks its base and acknowledges the applied
TextKit edits. The press releases older paragraphs after the opening script
is both applied and drawn. The controller joins the cancelled input drain
before removing the reader. See [Mobile companion](mobile_companion.md).

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Chat/ -->
| File | Owns |
|---|---|
| `ChatModels.swift` | Chat values, runtime controls and Mac transcript projection onto ChatMessage |
| `ChatPresentation.swift` | Chat controls and picker presentation; model controls read the shared `iCloudSyncEngine.surfaceModels` projection |
| `ChatStore+ICloudReplies.swift` | Signed delivery evidence before early exits; shared terminal/snapshot settlement preserves partial words |
| `ChatStore+PendingExchanges.swift` | Durable reply observation; unknown delivery retains its exact request and late replies; each own message's sending state |
| `ChatStore+Refresh.swift` | Pairing-checked transcript refresh and current conversation adoption |
| `ChatStore+ReplyObservation.swift` | Shared signed reply, rejection and pairing-resync receiver |
| `ChatStore+Sending.swift` | Queued chat requests, send, retry, steer and Stop |
| `ChatStore+Sessions.swift` | Phone conversation selection, session loading and navigation |
| `ChatStore+SharedInbox.swift` | Shared attachment handoff into the persistent chat queue |
| `ChatStore+SnapshotMerge.swift` | Reconciliation of local chat with Mac-published rows |
| `ChatStore.swift` | Local conversations, disk-backed chat state and retained outbound queue |
| `ChatView+Choices.swift` | Shared Chat option forms over the Mac-owned model tuple and local file-access choice |
| `ChatView+Composer.swift` | Session-bound drafts, voice entry and attachment orchestration |
| `ChatView+ConversationEvents.swift` | Store-owned reply receiver; foreground refresh and session-bound dictation callbacks |
| `ChatView+Notices.swift` | The chat's notices under its header (offline, sync, chat, voice and spoken reply), newest first in the phone's notice lane; the store's shared-item notice said in the user's words when this install has no shared storage, its cause kept for Diagnostics |
| `ChatView+Thread.swift` | Conversation document, Inbox cards and actions, composer, Latest and shared options sheet |
| `ChatView.swift` | Conversation state, session navigation and anchor reconciliation; composes thread, composer, choices and notices |
| `ComposerUITextView.swift` | UIKit editor width and intrinsic size invalidation |
| `MobileAgentThreadView.swift` | Shared contact conversation rows and retained message form over the signed Mac owner |
| `MobileAttachmentMenu.swift` | Phone photo and file attachment menu |
| `MobileChatComposerField.swift` | Composer draft field, layout and focus binding |
| `MobileChatDraft.swift` | Observable phone composer draft |
| `MobileComposerTextView.swift` | UIKit text and focus bridging for the SwiftUI composer |
| `PhoneCamera.swift` | Native camera picker and image selection delivery |
<!-- END GENERATED BLUEPRINT -->

### Diagnostics

The companion source map above locates `DiagnosticsView`.

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Diagnostics/ -->
| File | Owns |
|---|---|
<!-- END GENERATED BLUEPRINT -->

#### Advanced

Directory: `iOS/NativeAgentMobile/Sources/Advanced/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Advanced/ -->
| File | Owns |
|---|---|
| `AdvancedView.swift` | Agent and Advanced indexes over shared faces, local destinations and native pairing |
| `DiagnosticsView.swift` | Mac diagnostics face and phone push, verification, refusal and connection evidence, and the developer cause behind the notices that record one (direct wake setup, the Mac announcement, an incomplete alert record, sharing from other apps, an unfinished pairing, the Mac pairing key's last failed read) |
| `KnowledgeGraphView.swift` | Device-local graph pages, held queries and revision-bound collection/item reads |
| `PhoneNoticeCauses.swift` | A notice in the user's words beside the developer cause it was translated from, for the callers that record one; the last twenty, held in memory and read in Diagnostics |
| `TurnInspectorView.swift` | Device-local summary faces, bounded continuations and demanded count evidence |
<!-- END GENERATED BLUEPRINT -->

#### Design

Directory: `iOS/NativeAgentMobile/Sources/Design/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Design/ -->
| File | Owns |
|---|---|
| `AdvancedPresentation.swift` | Shared mobile presentation and design samples |
| `AliveCards.swift` | Native card surfaces, sections, pairing-row insets and footnotes |
| `AliveConnection.swift` | Shared Mac connection wording, the connection fact's dot (calm holds, quiet waits, trouble broken), pairing guidance and snapshot freshness |
| `AliveControls.swift` | The presence dot, the prominent button (text fill, room ink, the Mac's law), search, status notes and their worded action, the glass plate and the page's control tint (the text ink, never the haze), and the haze setting |
| `AliveNotice.swift` | The phone's one notice: a quiet glass plate pinned under a header or in the flow (words in the text and secondary inks, the trouble ink only on its glyph when it needs attention, never a painted strip; pinned, its words are height-bounded and scroll inside it), its worded actions wrapping under the words, dismissal and "more" fold; the notice lane that shows one of several (newest or most actionable first) and folds the rest; the Mac sync notice drawn on it, and `macSyncErrorBanner()`, which holds one dismissal for a whole stack whose pages pin that notice under their header |
| `AlivePage.swift` | The one header law (a tab's root: one row pinned at the top, its title, its line beside it when it fits and under it when not, its controls trailing, the sync notice under it, the list starting a small step below; a pushed page: its title in the list under the navigation bar, the sync notice pinned under the bar), the native list page, its list environment, the shared faces' insets, inks (a failure in the trouble ink) and answer fill, and scroll-edge fades |
| `AlivePalette.swift` | The haze's own light (the room glow, the presence dot and the thinking shimmer, never a control's tint) and the phone page metrics, the tab header's insets and every list row's insets among them; the palette itself is `AlivePalette` in `NativeAgentMobileTheme.swift` |
| `AliveRoom.swift` | Phone room and chat-driven mood presenting the shared `HazeView` |
| `AliveWords.swift` | Count and identifier wording for phone screens |
| `Haptics.swift` | Phone interaction and reply haptics scoped to capture state |
| `NativeAgentDesign.swift` | `NativeAgentAppearance` (the phone's color-scheme control), `AppFont` and `AppMotion` tokens |
| `NativeAgentMobileTheme.swift` | The phone's one palette `AlivePalette` (the Mac's `NativeAgentShell` ink names where the meaning is the same: room, text, secondary, tertiary, needsYou, trouble, calm, fills and hairline; the one accent's fill and the ink drawn on it, white at 4.5:1 or better in both modes; then the phone's plate fill, highlight, rim and solid surface), plate glass, spacing, radius and layout, and the card presentation; compiled into the Share extension too, whose four `Colors` names read the palette |
| `SystemToastBar.swift` | Phone toast presentation and dismissal, and the Mac connection chip with its detail popover |
<!-- END GENERATED BLUEPRINT -->

#### Inbox

Directory: `iOS/NativeAgentMobile/Sources/Inbox/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Inbox/ -->
| File | Owns |
|---|---|
| `ActivityView.swift` | Phone Activity and Inbox review, signed decisions and navigation |
| `InboxAction+Phone.swift` | Signed phone Inbox action identity and stamping |
| `InboxStore.swift` | Inbox; the Mac's routed alert is the phone's only inbox alert |
<!-- END GENERATED BLUEPRINT -->

#### Launch

Directory: `iOS/NativeAgentMobile/Sources/Launch/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Launch/ -->
| File | Owns |
|---|---|
| `ContentView.swift` | Phone shell, primary navigation (the tab bar in the text ink, its selected tab read by glass and weight; the Table's count of what waits on the user in the one accent) and pending notification destinations |
| `NativeAgentDeepLinkSendHook.swift` | One-shot staging and delivery of launch text |
| `NativeAgentLaunchArgumentPresentation.swift` | Launch argument decoding for pairing and local alerts |
| `NativeAgentMobileApp.swift` | App scene, service bootstrap and process launch hooks |
<!-- END GENERATED BLUEPRINT -->

#### MacTools

Directory: `iOS/NativeAgentMobile/Sources/MacTools/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/MacTools/ -->
| File | Owns |
|---|---|
| `MacActionReceipts.swift` | Mac Tools receipt identities, original retry values and approval reconciliation |
| `MacToolsPresentation.swift` | Mac policy remedies, requested volume and off-main Spotlight result decoding |
| `MacToolsView.swift` | Shared forms and receipt rows over policy-gated signed Mac controls |
<!-- END GENERATED BLUEPRINT -->

#### Pages

Directory: `iOS/NativeAgentMobile/Sources/Pages/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Pages/ -->
| File | Owns |
|---|---|
| `FaceActOutcome+Phone.swift` | Phone action failure with dispatch effect evidence |
| `FaceRouter.swift` | Shell link handling for faced pages |
| `MobileDemandFacePage.swift` | On-demand page item and its navigation |
| `MobileDeskBoard.swift` | Table board drawing, note edits and settlement |
| `MobileDocumentPage.swift` | Signed document demand and native reader mounting |
| `MobileFaceDestination.swift` | Typed destination and navigation within the phone page stack |
| `MobileFacePage.swift` | Mounted phone page shell and page stack |
| `MobileFaceRow.swift` | Phone row rendering and link handling |
| `MobileFaceRows.swift` | Remote page rows and leaf rendering |
| `MobileLocalFaceOwner.swift` | Local phone page and document reading contract |
| `MobileLocalFaceRows.swift` | Read-only rows using the local phone owner |
| `MobileRemoteFaceDoor.swift` | Phone page reading, release and action dispatch |
| `MobileTablePage.swift` | Phone Table page and slice navigation |
| `MobileTableSlice.swift` | Canvas preview of a Table slice |
| `RunDetailView.swift` | Saved run detail uses the signed document door and shared TextKit renderer |
<!-- END GENERATED BLUEPRINT -->

#### Pairing

Directory: `iOS/NativeAgentMobile/Sources/Pairing/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Pairing/ -->
| File | Owns |
|---|---|
| `AgentNameCache.swift` | Pairing-bound lookup and storage of the display name |
| `PairingStore.swift` | Sole phone identity/Keychain transaction owner; checked pairing evidence governs sense/delivery retention |
| `PairingView.swift` | Phone pairing entry: one sentence of what this is, the steps with the key's state in words, the one action, this phone's code while the Mac decides, and every live trouble (this iPhone's saved pairing, the last check, the last connect) in the notice lane, most actionable first, the rest folded, each cleared by its own cause; a cause the pairing flow reports in developer terms goes to Diagnostics |
<!-- END GENERATED BLUEPRINT -->

#### PhoneRequests

Directory: `iOS/NativeAgentMobile/Sources/PhoneRequests/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/PhoneRequests/ -->
| File | Owns |
|---|---|
| `PhoneRequestSheet.swift` | Consent and input presentation for phone requests |
| `PhoneRequests.swift` | Signed phone request lifecycle, persistence and device effects |
<!-- END GENERATED BLUEPRINT -->

#### PhoneSenses

Directory: `iOS/NativeAgentMobile/Sources/PhoneSenses/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/PhoneSenses/ -->
| File | Owns |
|---|---|
| `PhoneBodyReadings.swift` | Wake-only body readings; network and photo callbacks own pending queries |
| `PhonePlaces.swift` | Opt-in places and pairing-bound outbox; per-observation admission errors and receipt-driven delivery |
| `PhoneSenses.swift` | Opt-in sense outbox; callback-owned wake readings and pairing-bound durable delivery |
<!-- END GENERATED BLUEPRINT -->

#### Push

Directory: `iOS/NativeAgentMobile/Sources/Push/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Push/ -->
| File | Owns |
|---|---|
| `ChatReplyNotificationKeys.swift` | Sendable pairing and session keys for a reply alert |
| `ChatReplyNotificationPresentation.swift` | Whether the foreground conversation owns a reply alert |
| `MobileNotificationActions.swift` | Verified notification approvals, replies and navigation |
| `NativeAgentAPNSEnvironment.swift` | Development and production APNs environments |
| `NativeAgentAPNSEnvironmentResolver.swift` | APNs environment from the provisioning profile |
| `NativeAgentBridgeNotificationScheduler.swift` | Signed bridge alert admission and receipt; CloudKit renders every alert |
| `NativeAgentMobilePushDelegate.swift` | APNs registration and remote transport recovery |
| `NativeAgentNotificationDelegate.swift` | Foreground notification presentation and response handling |
| `NativeAgentNotificationDelegatePresentation.swift` | Foreground interruption and response routing policy |
| `NativeAgentNotificationEventGate.swift` | Event identity of a received alert |
| `NativeAgentNotificationLaunchIntent.swift` | Durable notification destination and one-shot navigation |
| `NativeAgentPushRecovery.swift` | Background execution, push recovery and settlement |
| `NativeAgentPushTokenSyncCache.swift` | Pairing-scoped push token registration receipt |
| `NativeAgentRemotePushCompletionGate.swift` | Once-only remote push completion and applied data |
| `PushReceiptLedger.swift` | On-device APNs delivery receipt recording |
<!-- END GENERATED BLUEPRINT -->

#### Settings

Directory: `iOS/NativeAgentMobile/Sources/Settings/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Settings/ -->
| File | Owns |
|---|---|
| `PhoneLocalSettings.swift` | Owner-declared local controls; signed requests read current owners and use consent sheets for raises |
| `SettingsViewFull.swift` | Device settings, appearance and release version; shared refresh/availability; push diagnostics in Status; a phone setting whose write throws while its readback still shows the earlier value is answered as a refusal, said once |
| `TrustPolicy.swift` | Aggregate phone Trust readback and file access |
| `TrustTrainingPolicy.swift` | Received training consent and activity policy |
<!-- END GENERATED BLUEPRINT -->

#### Shortcuts

Directory: `iOS/NativeAgentMobile/Sources/Shortcuts/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Shortcuts/ -->
| File | Owns |
|---|---|
| `MobileAppIntents.swift` | Named-agent Siri/Shortcuts actions, including authenticated foreground talk entry and ordinary Ask replies |
| `MobileIntentRuntime.swift` | Paired Shortcuts agent validation, chat replies and approval settlement |
<!-- END GENERATED BLUEPRINT -->

#### Sync

Directory: `iOS/NativeAgentMobile/Sources/Sync/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Sync/ -->
| File | Owns |
|---|---|
| `AdvancedSnapshotRefreshOutcome.swift` | Checked diagnostics snapshot refresh result |
| `FailingMacRecord.swift` | Durable Mac record refusal and reason |
| `MacSnapshotFreshnessBadge.swift` | Group rebuild failure and phone snapshot freshness display |
| `MacSnapshotRead.swift` | Mac capture revision and decoded payload |
| `NetworkPathObserver.swift` | Phone network path reachability and change publication |
| `ProviderControlsRefreshOutcome.swift` | Checked provider controls refresh and its feedback |
| `SettingsSnapshotRefreshOutcome.swift` | Per-field settings snapshot refresh result |
| `SyncError.swift` | Phone syncing, delivery and persistence failures |
| `iCloudSyncEngine+Actions.swift` | Signed submissions, verified response settlement and event-held action waits |
| `iCloudSyncEngine+Commands.swift` | Signed phone commands for Mac controls, contact threads, settings and provider selection |
| `iCloudSyncEngine+FaceReads.swift` | Signed document and structured page demands, revision-checked cursors and owner release |
| `iCloudSyncEngine+ProviderSnapshots.swift` | Provider catalog, model group and controls refresh |
| `iCloudSyncEngine+SettingsSnapshots.swift` | Settings and Trust snapshot refresh |
| `iCloudSyncEngine+Setup.swift` | Paired snapshot directories, observers and delivery setup |
| `iCloudSyncEngine+SnapshotReading.swift` | Local CloudKit cache reads, strict document decoding and per-file read health |
| `iCloudSyncEngine+Snapshots.swift` | Revision-checked bundle and per-file snapshot adoption |
| `iCloudSyncEngine+Transactions.swift` | Signed envelope retention, pairing reconciliation, mailbox recovery and completion-held persistence |
| `iCloudSyncEngine+Transcripts.swift` | Versioned transcripts, history and paired Other Rooms eligibility across session and chat publications |
| `iCloudSyncEngine.swift` | Published phone snapshots, pairing lifecycle and delivery clocks |
<!-- END GENERATED BLUEPRINT -->

#### Sync/iCloud

Directory: `iOS/NativeAgentMobile/Sources/Sync/iCloud/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Sync/iCloud/ -->
| File | Owns |
|---|---|
| `ActionResponseWaiters.swift` | Signed action-response wait, arrival and settlement |
| `ICloudBridgeRejectedMessage.swift` | Rejected message identity and its expected reply |
| `ICloudUnverifiedRecord.swift` | Retained unverified signed transport record |
| `PairedMacClient.swift` | Signed iCloud chat transport, pairing and connection observation |
| `iCloudBridge+CloudKit.swift` | Pairing-bound reads while the phone is open, presence beat and lifecycle-fenced recovery |
| `iCloudBridge+Observers.swift` | Consumer attachment and retained receive wakeup |
| `iCloudBridge+Sending.swift` | Signed send and unresolved delivery tracking |
| `iCloudBridge.swift` | Authenticated receive admission, consumer dispatch and durable settlement |
<!-- END GENERATED BLUEPRINT -->

#### Transcript

Directory: `iOS/NativeAgentMobile/Sources/Transcript/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Transcript/ -->
| File | Owns |
|---|---|
| `MobileTranscriptAttachments.swift` | The phone's hosted attachment views on the Shared hosts: message and Inbox data, box, host, model and what each attachment draws |
| `MobileTranscriptBuilder.swift` | Off-main phone rows, the window of them a reader holds, and door inputs; which own bubbles name their device, each own message's sending state as its own line; Shared press and display feed |
| `MobileTranscriptController+EditMenu.swift` | The phone transcript's edit menu: copy code, copy a message as text or Markdown, read aloud and answer again |
| `MobileTranscriptController.swift` | The phone's glass on the Shared reader core: text view and scroll, press calls, the window of latest rows it holds and grows as the reader nears the top, earlier rows laid out with the reader's place held, and action links; own-message state changes spoken to VoiceOver |
| `MobileTranscriptFragments.swift` | The phone's user bubble (with its provenance line, as on the Mac) and code fragments; the shared delegate picks them |
| `MobileTranscriptStyle.swift` | The phone's transcript look (UIKit tokens at the reader's text size) for the press's Shared renderer, and action links |
| `MobileTranscriptView.swift` | The phone's conversation as one selectable document: the text view, its host handle and actions |
<!-- END GENERATED BLUEPRINT -->

#### TurnActivity

Directory: `iOS/NativeAgentMobile/Sources/TurnActivity/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/TurnActivity/ -->
| File | Owns |
|---|---|
| `PhoneThinkingLight.swift` | Mac-published turn activity indicator and animation |
| `PhoneTurnActivity+Work.swift` | `PhoneTurnActivity`: `setEnabled`, `receive`, `resumeWorkActivities`; shared projected activity |
| `PhoneTurnActivity.swift` | Phone Live Activity lifecycle and Mac work readback |
<!-- END GENERATED BLUEPRINT -->

#### Voice

Directory: `iOS/NativeAgentMobile/Sources/Voice/`

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Voice/ -->
| File | Owns |
|---|---|
| `ComposerVoiceMicrophone.swift` | Mic gestures and accessible dictation, voice-note recording, cancel and lock |
| `DictationComposer.swift` | Capped full-width dictation and live waveform; redraw independently of chat |
| `MobileSpeechAnalyzer.swift` | On-device timed recognition, name context and PCM conversion; detector events retain capture |
| `MobileTalkAudio.swift` | Full-duplex voice capture, timed on-device recognition and quiet acknowledgment |
| `TalkModeController.swift` | Session-bound hands-free talk; detector endpoints, final recognition, speech and explicit End |
| `TalkModeView.swift` | Haze call face, latest words and mute/end; accessible motion/transparency and speaking presence |
| `VoiceInputController.swift` | Session-bound capture; recognition completion or cancellation settles the draft |
| `VoiceOutputController.swift` | Phone speech playback and interruption |
<!-- END GENERATED BLUEPRINT -->

## Executable Architecture Policy

`script/generate_architecture_blueprint.swift --check` checks source row
coverage, generated table equality and the file, marker and import rules in
this block. `blueprintRoots` selects sources and bundled parts for the tables.
`sourceRoots` supplies the production scope for `script/check_timer_inventory.swift`.
The block uses repository-relative paths.

```json architecture-policy
{
  "sourceRoots": ["Sources", "Modules/NativeAgentCore/Sources", "Modules/NativeAgentShared/Sources", "iOS/NativeAgentMobile/Sources"],
  "blueprintRoots": ["Modules", "Sources", "Resources/abilities", "iOS/NativeAgentMobile/Sources"],
  "forbiddenFiles": [
    "Modules/NativeAgentCore/Sources/PersistenceCore/PersistenceCore/OperationalTransitionShadowModel.swift",
    "Modules/NativeAgentCore/Sources/MacNerves/ApprovalInbox/ApprovalInbox+TransitionShadowAuthorization.swift",
    "Modules/NativeAgentCore/Sources/MacNerves/ApprovalInbox/ApprovalInbox+AdaptiveReasoningEffort.swift",
    "Modules/NativeAgentCore/Sources/ChatOrchestration/ChatOrchestrationClient+AdaptiveReasoningEffort.swift",
    "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/ChatOrchestrationClient+AdaptiveReasoningEffort.swift",
    "Modules/NativeAgentCore/Sources/PersistenceCore/PersistenceCore/AdaptiveReasoningEffortStore.swift"
  ],
  "rules": [
    {"id": "retired-identity", "files": ["README.md", "AGENTS.md", "SECURITY.md", "PROJECT_STATUS.md", "docs/ARCHITECTURE_BLUEPRINT.md", "docs/PROJECT_DIRECTION.md", "docs/data-bounds.md", "docs/mobile_companion.md", "docs/approval-schema.md", "docs/threat-model.md", "docs/apns-push.md"], "optionalFiles": ["docs/HANDOFF_CURRENT.md"], "forbiddenPatterns": ["\\bJen(?:na)\\b"], "caseInsensitive": true},
    {"id": "retired-daemon-http", "files": ["AGENTS.md"], "forbiddenPatterns": ["127\\.0\\.0\\.1:8765|/v1/consolidation/audit"], "caseInsensitive": true, "message": "agent instructions must not call retired daemon HTTP endpoints"},
    {"id": "retired-smoke-runtime", "files": ["script/smoke_all.sh"], "forbiddenPatterns": ["127\\.0\\.0\\.1:8765|native_agentd\\.py|daemon HTTP"], "caseInsensitive": true, "message": "the active smoke workflow must not direct operators to the retired daemon runtime"},
    {"id": "retired-codex-environment", "files": [".codex/environments/environment.toml"], "forbiddenPatterns": ["\\bdaemon\\b"], "caseInsensitive": true, "message": "Codex environment actions must describe the Swift-native app"},
    {"id": "retired-security-model", "files": ["SECURITY.md"], "forbiddenPatterns": ["daemon port|LAN with pairing token|LAN[^`]*daemon"], "caseInsensitive": true, "message": "security policy must describe the current Swift/iCloud trust model"},
    {"id": "retired-prune-owner", "files": ["docs/data-bounds.md"], "forbiddenPatterns": ["native_agentd\\.py|_prune_unbounded_state\\(\\)|Same prune pass"], "caseInsensitive": true, "message": "data bounds must attribute live retention to Swift app-owned paths"},
    {"id": "retired-mobile-transport", "files": ["docs/mobile_companion.md"], "forbiddenPatterns": ["daemon forwarding|from daemon|daemon HTTP|/v1/missions` from daemon"], "caseInsensitive": true, "message": "mobile companion docs must stay iCloud/Swift-runtime oriented"},
    {"id": "retired-approval-runtime", "files": ["docs/approval-schema.md"], "forbiddenPatterns": ["Mac daemon|running daemon|native_agentd\\.py|_internal_approval_token|daemon's live process|local loopback HTTP path"], "caseInsensitive": true, "message": "approval docs must describe durable Swift-owned approval execution"},
    {"id": "retired-ios-project-comment", "files": ["iOS/NativeAgentMobile/project.yml"], "forbiddenPatterns": ["LAN daemon|Tailscale.*server URL"], "caseInsensitive": true, "message": "iOS project comments must not describe retired LAN daemon setup"},
    {"id": "retired-ios-action-routing", "files": ["iOS/NativeAgentMobile/Sources/Sync/iCloudSyncEngine.swift", "iOS/NativeAgentMobile/Sources/Sync/iCloudSyncEngine+Actions.swift", "iOS/NativeAgentMobile/Sources/Sync/iCloudSyncEngine+Transactions.swift", "iOS/NativeAgentMobile/Sources/Sync/iCloudSyncEngine+Setup.swift", "iOS/NativeAgentMobile/Sources/Sync/iCloudSyncEngine+Snapshots.swift"], "forbiddenPatterns": ["dispatches to daemon|daemon endpoint"], "caseInsensitive": true, "message": "iOS comments must route to MacSyncEngine and Swift runtime"},
    {"id": "retired-ios-pairing-comment", "files": ["iOS/NativeAgentMobile/Sources/Pairing/PairingStore.swift"], "forbiddenPatterns": ["<lan-ip>:8765|LAN daemon"], "caseInsensitive": true, "message": "iOS pairing comments must not document retired LAN pairing as current setup"},
    {"id": "retired-ios-kg-comment", "files": ["iOS/NativeAgentMobile/Sources/Advanced/KnowledgeGraphView.swift"], "forbiddenPatterns": ["Mac daemon|old daemon /v1"], "caseInsensitive": true, "message": "iOS knowledge graph comments must describe iCloud snapshots and retired envelopes accurately"},
    {"id": "retired-ios-onboarding-comment", "files": ["iOS/NativeAgentMobile/Sources/Launch/NativeAgentMobileApp.swift"], "forbiddenPatterns": ["/v1/onboarding/start|now-dead daemon|post-wave-20 daemon"], "caseInsensitive": true, "message": "iOS onboarding comments must not point to retired onboarding HTTP routes"},
    {"id": "retired-ios-http-runtime", "files": ["iOS/NativeAgentMobile/Sources/Sync/iCloud/PairedMacClient.swift"], "forbiddenPatterns": ["daemon HTTP server|Mac daemon returned HTTP"], "caseInsensitive": true, "message": "iOS bridge facade must not describe a live daemon HTTP runtime"},
    {"id": "retired-skill-manifest-runtime", "files": ["docs/skill_manifest_spec.md"], "forbiddenPatterns": ["(?i)\\bdaemon\\b|native_agentd\\.py|daemon's venv Python|Daemon-Side"], "caseInsensitive": true, "message": "skill manifest spec must describe the Swift runtime rather than daemon-owned skills"},
    {"id": "retired-release-migration-instructions", "files": ["docs/release-migration.md"], "forbiddenPatterns": ["127\\.0\\.0\\.1:8765|native_agentd\\.py|Verify daemon started|Bundled Python hash verification"], "caseInsensitive": true, "message": "release migration docs must not prescribe retired daemon/Python runtime checks"},
    {"id": "retired-example-oauth-callback", "files": ["docs/example_manifests/slack.json", "docs/example_manifests/gmail.json", "docs/example_manifests/google_calendar.json", "docs/example_manifests/notion.json"], "forbiddenPatterns": ["127\\.0\\.0\\.1:8765"], "caseInsensitive": true, "message": "example OAuth manifests must use current nativeagent:// callback URIs"},
    {"id": "retired-core-machinery", "roots": ["Modules/NativeAgentCore/Sources"], "forbidden": ["OperationalTransitionShadow", "personal_trace_shadow", "WorkshopTerminalOutcomeInterpreter"]},
    {"id": "retired-adaptive-effort", "files": ["Modules/NativeAgentCore/Sources/MacNerves/ApprovalInbox/ApprovalInbox.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/StructuredChatExecution.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/TurnEngine+ToolLoop.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/ChatOrchestrationClient+Factories.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+TranscriptIngress.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+TranscriptAppend.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+TranscriptFailures.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+SessionIndex.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner+StructuredChat.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Admission/AppActionEnvironment.swift", "Sources/NativeAgentApp/AppModel/AppModel.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Presentation/TurnsFacade.swift", "Sources/NativeAgentApp/Platform/AppApprovalTransactionEffects.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/Approvals/ApprovalExecution.swift"], "forbiddenPatterns": ["adaptiveReasoningEffort"], "caseInsensitive": true},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Runner/TurnRunner.swift"], "required": ["checkedRouteAdmission"], "forbidden": []},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/BodyRuntime/Turns/Execution/TurnEngine+ContextPreparation.swift"], "required": ["provider.admissionReused"], "forbidden": []},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/CognitiveSubstrate+Maintenance.swift"], "required": ["persistMaintenanceTransition"], "forbidden": ["try await persistSnapshot(", "try await persistThoughtSeedFamily(", "try await recordReceiptChecked("]},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/SenseCore/TurnTrace/TurnTraceBus.swift"], "required": ["_FIFO<TrackedEvent>", "persistLane", "capacity: 4096", "func flush(turnId:"], "forbidden": []},
    {"id": "core-does-not-import-app", "roots": ["Modules/NativeAgentCore/Sources"], "forbiddenImports": ["NativeAgentApp"]}
  ]
}
```

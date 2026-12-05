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

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/NativeAgentCore/ProcessPipeDrain.swift -->
| Location | Responsibility |
|---|---|
| `Sources/NativeAgentApp/` | SwiftUI app, Mac platform adapters and live engine assembly |
| `Sources/NativeAgentFace/` | Independent window process, Shared feed client and window-call routing |
| `Sources/NativeAgentSenseHost/` | Shared isolated JavaScriptCore executor for senses, tools, skills and ad hoc scripts; app supplies source/material and owns supervision |
| `Modules/NativeAgentCore/Sources/` | Engine, turn execution, domain stores, tools and policy |
| `Modules/NativeAgentCore/Sources/NativeAgentCore/NativeAgentCore/ProcessPipeDrain.swift` | Nonblocking pipe reads and EOF settlement |
| `Modules/NativeAgentShared/Sources/NativeAgentShared/` | Shared Mac/iPhone declarations |
| `iOS/NativeAgentMobile/Sources/` | iPhone UI and sync adapters |
<!-- END GENERATED BLUEPRINT -->

## High-Level Flow

| Behavior | Follow the owners |
|---|---|
| A message arrives | `MacChatTurnRuntime` on Mac, `ICloudIncomingTurnForwarder` for the phone, `TelegramPollLoop`, `SlackSocketModeLoop` and `ClaudeBridgeMessageRuntime` connect their surfaces to the resident chat path. `TurnAdmission` holds admission and arrivals. `SwiftNativeChatOrchestrationClient` carries the admitted `Turn` through request assembly, tool rounds and settlement. See [Anatomy of a Turn](ANATOMY_OF_A_TURN.md) for state keyed by `NativeAgentCore.TurnPart` and [Stop](STOP.md) for settlement. |
| The agent acts | `SwiftToolDispatcher` exposes `app` to the model. `AppToolExecutor` routes Home, page and item reads and uses `AppActions` for discovery and action binding. `AppActionEnvironment` carries admission to execution through the Trust and domain owners. See [One Door](ONE_DOOR.md) for discovery, authority, cards and receipts. |
| A part runs | `AbilityStore` owns part files and run state. `Parts` owns authored publication and execution, `AppScriptRunner` binds ad hoc scripts to the door, and BodyRuntime's `TurnProgram` runs the selected turn program. They reach `OwnedProgramRunner` for JavaScript execution. See [the part contract](skill_manifest_spec.md#the-one-form). |
| Something happens | Sources post a `Happening` through `Attention`. The intake commits it in `ExperienceStore` before handing it to `NativeCognitionRuntime`. The selected turn program supplies `weigh` for attention. `OrganismKernel` folds the body's share of lived moments. See [Experience](EXPERIENCE.md), [Attention](SUBCONSCIOUS.md#attention) and [Organism](ORGANISM.md). |
| Time or a watched source is due | `OneClock` holds declared deliveries for each data root, including Calendar's next window entry. `NativeAgentEngine.registerClockOwners` connects scheduled work, `ConnectorReadiness` coalesces EventKit changes for the Calendar and Reminders catalog watches, and `EnginePartWake` routes matching signals to parts. See [Intentions](INTENTIONS.md#what-stays-a-rhythm). |
| The user reads or answers | `FaceFeedSource` carries typed slots and `EngineFaceActs` returns commands to body owners. `BodyFaceConnection` serves the Mac Face. `MacSyncEngine` publishes phone snapshots that `iCloudSyncEngine` reads. `ForPerson` holds experience-backed matters and `AttentionRouter` owns delivery. See [Face Link](../Modules/NativeAgentCore/FACE_LINK.md), [Mobile companion](mobile_companion.md#transport-architecture) and [Experience](EXPERIENCE.md#delivery-and-face). |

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

`BodyFaceTranscripts` feeds the window from `TranscriptsFacade` through
Shared's `TranscriptPress`, which owns per-reader scripts. For a cold
transcript, `TranscriptsFacade` requests the last 64 message rows, or the
opening viewport's paragraph count if larger. `SessionHistoryReader` reads
backward through JSONL and discards a leading row cut by the byte boundary.
The facade exposes the displayed extent through `isComplete`. An explicit
complete read removes the row limit and keeps that demand on later refreshes.
`ChatTranscriptCache` caches untruncated reads. `TranscriptsFacade` memoizes
decoded rows by path, selection limit and file stamp and prepares cards and
attachment previews for each projection.
`TranscriptsFacade` accepts a missing message file only for a session indexed
with zero messages.

`TranscriptDocumentController` requests completeness near the loaded
beginning, when the applied tail fits in the viewport, or for commands such
as Find, Select All, message Copy, Remember and revealing older messages.
`BodyFaceTranscripts` sets `waitingForPerson` to `true` for a visible pending
approval or inline card needing attention. With neither visible, a partial
read yields `nil` and a complete read yields `false`. See
[Face Link](../Modules/NativeAgentCore/FACE_LINK.md) for the reader lifecycle.

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/ -->
| File | Owns |
|---|---|
| `ActivityWatchController.swift` | `ActivityWatchController`: Capture watch binding and privacy-safe issue notifications |
| `AppApprovalTransactionEffects.swift` | Approval factory and live effect bindings; canonical browser outcomes |
| `AppConnectorPlatform.swift` | Voice, notification, Mac control, EventKit and device-sync platform bindings |
| `AppDelegate+BackgroundTasks.swift` | `AppDoctorPort`: Doctor platform, the renderer's Inspector and discovery-admitted browser health |
| `AppDelegate+Launch.swift` | `AppDelegate`: Launch, turn-safe quit, ingress retirement and shared sleep settlement |
| `AppDelegate+ProcessLifecycle.swift` | `AppDelegate`: Single-instance checks, launch alerts and login registration |
| `AppInlineInteractionControlPort.swift` | Control resolution and checked credential and capability requests |
| `AppInlineInteractionPlatformPort.swift` | Mac permission and native service port for inline interactions |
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
| `AppQuietLowerOnly.swift` | `AppQuietSettingsHost`, `AppQuietToolHost`: Connector commands; Full Mac ownership |
| `AppQuietSettingsHost.swift` | Owner-declared settings; phone rows use signed requests, with no Mac copies |
| `AppQuietToolHost+Mind.swift` | `AppQuietToolHost`: Separate real and inert dream calls; part management |
| `AppQuietToolHost.swift` | `AppQuietToolHost`: `inboxFence`, `inbox`, `provider` |
| `AppSettingsFace.swift` | Settings face platform rows and their Mac verbs: the updater, data reference, clipboard and live app status |
| `AppShellMenuPresentation.swift` | `MenuBarStatusPresentation`: Body reachability words and checked rail selection |
| `AppToolExecutor+MacPlatform.swift` | Native browser, notification, away and Doctor bindings |
| `AppTrustFaceActions.swift` | Mac hosts for Trust, Settings, contact and capability face actions |
| `AppearanceController.swift` | Body-owned appearance preference name; appearance is applied by the window |
| `BodyCardActions.swift` | Body-owned inline interaction answers and verified-control settlement |
| `BodyFaceConnection.swift` | Body pipe endpoint: attach, feed receipts, act dispatch and correlated window calls |
| `BodyFaceDoctor.swift` | Doctor reads the only Inspector and binds subscription repair to its connection and view |
| `BodyFaceMotor.swift` | Connection-held motor acknowledgments and driving feedback for the separate face |
| `BodyFaceNotifications.swift` | Native notification effects retain their originating renderer and canonical body action owner |
| `BodyFacePalette.swift` | Connection-owned global search using the canonical inventory, ranking and saved-result owners |
| `BodyFacePresentation.swift` | Connection-bound tool presentations and applied-frame page screenshots |
| `BodyFaceProcess.swift` | Body-owned child process, inherited pipes and explicit window reopening; process exit owns retirement; orphans end |
| `BodyFaceServices.swift` | Body-owned contact, Desk, graph and resource acts for the separate window |
| `BodyFaceTranscripts.swift` | Connection-owned press readers, live conversation projections and checked transcript resource grants |
| `BodyFaceVoice.swift` | Body microphone, speech and attachment reads publish operation-bound values to the window |
| `BodyFollowHistory.swift` | Last eight follow outcomes per origin and the pages the window leaves in place |
| `BodyInboxCardActions.swift` | Copied Inbox effects return through its pipe; draft receipts confirm the applied renderer edit |
| `BodyOAuthPlatform.swift` | Body OAuth protocol adapter; only authentication-session presentation crosses the pipe |
| `BodyQuietChatCommands.swift` | Connection-held quiet composer snapshots, CAS edits and canonical session commands |
| `BodySettingsActHandler.swift` | Body platform acts, mounted presentation demands and pipe-owned reverse calls |
| `BodySettingsPreferences.swift` | Body dispatcher preference projection and declaration reads |
| `BodyUpdateUserDriver.swift` | Sparkle user-driver events and user replies held by their originating renderer |
| `BrowserWindow.swift` | MainActor WebKit event waits; interruptions retire exact views, preserving unknown outcomes |
| `ChromeExtensionFolder.swift` | App-bound `ChromeExtensionFolder.setUp`, `setupMessage` |
| `CommandPaletteInventory.swift` | Saved palette destinations, shared inventory and deterministic ranking |
| `InboxCardActions.swift` | `AppInboxCardActionEffects`: native navigation for core inbox transactions |
| `InlinePreviewCards.swift` | Notification approval resolution, approval refresh and durable-decision toasts |
| `MemoryAppIntents.swift` | `QueryMemoryIntent` struct; `perform`; pending proposals use the engine's review-eligible reader |
| `MemoryView.swift` | Canonical Spotlight reindex operation and checked outcome words |
| `MenuBarController.swift` | `GlobalHotkey`: Carbon summon registration and tap/hold push-to-talk state with cancellable voice lifecycle |
| `MenuBarOpenButton.swift` | Body menu-bar action that opens the main window |
| `NativeAgentApp.swift` | App lifecycle, runtime composition and clean system delivery-repair births |
| `NativeAgentAppCoordinator.swift` | `ApplicationLifetime`: bootstrap and scene navigation; delivery proves acceptance only |
| `NativeAgentDesign.swift` | AppKit transcript preparation tokens shared with the window's typography and geometry |
| `NativeAgentIntents.swift` | Named resident-agent Shortcuts; NativeAgentDoctorIntent admits and settles runs through the live DoctorFacade |
| `NativeAgentNotificationActions.swift` | Native response mapping and mounted dispatch; EngineNotificationActions owns effects |
| `QuietComposerCommands+Presentation.swift` | Quiet composer command port, checked routing projection and mounted-page effects |
| `QuietSelfAdminRender.swift` | Body page-owner text reads, card facts, catalog and renderer-bound screenshots |
| `SensesAssembly.swift` | `SensesAssembly`: gated hub bindings; scoped readiness and repair; quiet reads borrow no authority |
| `SettingsDock.swift` | Body-owned permission guidance readings; the window draws and closes the native card |
| `SettingsNavigation.swift` | Body navigation requests opening the renderer's canonical Settings pages |
| `Shotgun.swift` | Body-owned global Shotgun shortcut and actual motor-event forwarding to the only window |
| `SystemPermissionPreflight.swift` | Shared consent; scoped failures, activation and Bluetooth event waits, checked cleanup |
| `TodayView.swift` | Activity section names for body navigation requests |
| `TranscriptStyle.swift` | The Mac's transcript look (AppKit tokens at the reader's text scale) for the press's Shared renderer |
| `TrustActions.swift` | Shared Trust preset commands and action outcomes; Trust draws its core face |
| `UpdateController.swift` | Body Sparkle lifecycle, probes and update requests |
| `VoiceInputCapture+Chat.swift` | Mac chat voice capture and consent |
| `WorkPane.swift` | Preference names for body-owned Work pane settings; window owns visibility and selection |
<!-- END GENERATED BLUEPRINT -->

### Face

Directory: `Sources/NativeAgentFace/`

`NativeAgentFaceApp` mounts the window from `FaceSession`.
`TranscriptDocumentController` applies the mounted reader's paragraph
scripts. See [Face Link](../Modules/NativeAgentCore/FACE_LINK.md).

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentFace/ -->
| File | Owns |
|---|---|
| `AdvancedPageComponents.swift` | Inline page-read status and checked display words for item status |
| `AgentPresence.swift` | Agent presence card and Core Animation breathing orb reflect shared turn state and motion preferences |
| `AgentScreenView.swift` | Read-only Home and room slots with live navigation |
| `AlivePageKit.swift` | Shared page style, native header and accessibility-aware card surface |
| `AnthropicSetupTokenInput.swift` | A protected shared form sends transient setup-token bytes to the Anthropic owner |
| `AppConnectorPlatform.swift` | Protected account windows requested by the body |
| `AppModel+ChatActions.swift` | Chat acts and typed admission receipts; the body owns execution and settlement |
| `AppModel+ChatSessions.swift` | Local drafts, body session acts and composer compare-and-set calls |
| `AppModel+ChatState.swift` | Drawing selections and explicit body refreshes; mounted views hold observations |
| `AppModel+CountsFace.swift` | Per-control selections of the agent's finished counts and panel freshness |
| `AppModel+GraphCapabilityActions.swift` | Research commands consume typed body replies |
| `AppModel+MacChatTurnPort.swift` | Renderer Stop requests; execution, continuations and turn settlement belong to the body |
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
| `AppModel.swift` | Renderer selections, shared edit drafts, each page's ask bar record and the pipe client's finished face values |
| `AppShellMenuPresentation.swift` | Renderer rail shortcuts and profile selection |
| `AppTrustFaceActions.swift` | Native Trust workbench and confirmed app-exclusion picker |
| `AppearanceController.swift` | `AppearanceController`: one explicit light/dark answer applied consistently to SwiftUI and AppKit |
| `ApplicationLifetime.swift` | Scene mounting and navigation; the window follows attention and learns which pages the user takes back |
| `BoardGeometry.swift` | The Mac board editor's system font at the current camera scale |
| `BoardPainter.swift` | `BoardPalette`: the Mac board's native appearance colours |
| `CardChrome.swift` | Shared protected card forms retain nonsecret edits and route secret bytes to the card's own control |
| `CardControls.swift` | Native card presentations and checked verification; mounted hosts own return work and feedback |
| `ChatClipboardAndAttachmentSupport.swift` | Picker, paste and drop transfers; body attachment validation, capture and voice acts |
| `ChatComposerChrome.swift` | `ComposerKeys`: editor-scoped Tab, slash, Shift-Return and attachment paste interception; shared composer chrome |
| `ChatComposerDraft.swift` | `ChatComposerDraft`: Session-owned draft shared by composers |
| `ChatComposerInput.swift` | `ChatComposerInput`: draft-local text entry, slash menu, recipient chip and command-key handling |
| `ChatComposerSettings.swift` | Native composer menus, context receipt and view-held control requests with checked feedback |
| `ChatContextFillBar.swift` | `ContextFillPresentation` window and percent words over the Shared usage; missing measurements remain unavailable |
| `ChatFaceCalls.swift` | Mounted conversation, detached-window, composer and acknowledged chat-draft reverse calls |
| `ChatFocusedCommands.swift` | `ChatFocusedCommands`: Visible-window commands |
| `ChatInboxStrip.swift` | `InboxStripContainer`: Inbox projection; reads do not resolve |
| `ChatMarkdownTable.swift` | `ChatMarkdownTableView`: a parsed transcript table (`ChatMarkdownTable`, NativeAgentShared) as a Grid |
| `ChatPlatformAdapters.swift` | Chat platform adapters: attachment drops with mounted-page visibility |
| `ChatShellPresentation.swift` | `ChatShellStatus`, `ChatShellCopy`; waiting/failure status and composer/greeting copy |
| `ChatShellViews.swift` | Shared header, conversation slot rows, title selections and row-local relative age |
| `ChatView+Attachments.swift` | `ChatView`: `endDictation`, `toggleVoice`, `captureScreen` |
| `ChatView+Conversation.swift` | Conversation, read availability, composer and cross-surface observation |
| `ChatView+DetachedSessionMenu.swift` | `DetachedSessionMenu`: conversation window commands |
| `ChatView+PinnedSessions.swift` | `ChatView`: feed pin presentation, body pin acts and local drop intake |
| `ChatView+SessionActions.swift` | Session rename and export acts; saved transcript and speech remain body-owned |
| `ChatView+ShellColumn.swift` | `ChatView`: identity-only conversation sections, archive and row commands |
| `ChatView+SlashCommands.swift` | Draft-preserving sends and slash acts; execution and route validation belong to the body |
| `ChatView.swift` | `ChatView`: local composer state, feed demands and mounted lifecycle; stale-panel notice leaves |
| `ChatViewStateCoordinators.swift` | Card clearance, one-shot clear and occurrence-preserving toasts |
| `CognitionObservatoryView.swift` | Shared cognition page, context and Desk evidence with retained user commands |
| `CognitionProposalsView.swift` | Canonical proposal lineage uses the shared page rows and its held cognition read |
| `CommandPalette.swift` | Finished global and Desk search results; mounted keyboard navigation |
| `CommandPaletteInventory.swift` | Local saved navigation and mounted Desk palette callbacks |
| `ComposerContextReceipt.swift` | Shared receipt rows and demand-read context disclosure from the body |
| `ComposerControlCommand.swift` | Checked native composer requests retain their conversation and real body result |
| `ComposerShellState.swift` | Mounted menus, context receipt, Trust confirmation and ordered composer control requests |
| `ConnectorWizardView.swift` | Protected shared Slack setup retains public edits and sends token bytes only to its native owner |
| `ContactPortraits.swift` | Finished portrait bytes and local initial tints; Clawd and helper tile drawing |
| `ContentView.swift` | `ContentView`: shell, scene navigation, first-run and window navigation |
| `ContextFlowObservatoryPanel.swift` | Shared context rows retain the separately held context health owner |
| `DeskDebugPanels.swift` | Finished body Desk diagnostics |
| `DeskFaceEditors.swift` | Mounted Desk editors await chat draft receipts; notes commit through the body owner |
| `DetachedChatPanel.swift` | `DetachedChatWindowController`: session windows, pins, frames, focus and teardown |
| `DetachedChatPanelView.swift` | `DetachedChatPanelView`: session transcript/composer through shared owners |
| `DreamsView.swift` | Shared diary selection, owner-held entry demands and the diary's checked cycle levers |
| `EmbeddingModelDownloadRow.swift` | Embedding-model download progress and checked pause and resume |
| `FaceCallRouter.swift` | Renderer reverse-call dispatch and the applied-frame page capture callback |
| `FaceComposerFocus.swift` | Accessibility identifiers for mounted native composers |
| `FaceDictationObservation.swift` | Mounted dictation feed and delivery to the active input |
| `FacePageView.swift` | Page slots, answering doors and document demands; MacFaceLinks owns destinations |
| `FacePreference.swift` | Preference leaf selections and explicit read availability; user edits reach the settings owner |
| `FaceReports.swift` | Ordered scene and Inspector reports from renderer lifecycle events |
| `FaceVoiceInput.swift` | Operation-scoped renderer dictation actions and readback |
| `FaceWindowAction.swift` | Window commands and shared preference edits retain ordered, checked requests through their mounted scene |
| `GrokSecureSetupCard.swift` | Shared protected routine entry sends transient credentials to the native Grok owner |
| `InboxItemDetailSheet.swift` | Shared capsule-note rows/documents and retained actions; the typed Inbox owner settles every outcome |
| `InboxNotesCapsule.swift` | Shared unread-note capsule/list, bounded continuations and checked batch read outcomes |
| `InspectorView.swift` | Selected Inspector faces, held view/subscription identities and checked source-health replies |
| `KGGraphCanvas.swift` | Graph drawing, selection and hit testing |
| `KGGraphCanvasLayout.swift` | Checked graph admission, label placement and geometry |
| `KnowledgeGraphPresentation.swift` | Local graph view and recency choices; canvas edge drawing identity |
| `KnowledgeGraphRows.swift` | Graph canvas colors for the shared entity-kind vocabulary |
| `KnowledgeGraphView.swift` | Shared graph collection and selected item demands; the native canvas is a page leaf |
| `MacChatOtherSessionsBanner.swift` | Shared cross-conversation movement with existing navigation and Stop owners |
| `MacChatTurnCard.swift` | `MacChatTurnCard`: main/detached display of the shared turn face |
| `MacControlWorkbenchView.swift` | Shared Mac control forms, policy availability and retained owner outcomes |
| `MacWorkOverviewDetail.swift` | Shared work facts and document body; approvals and Inbox draw the Inbox page |
| `MainWindowContent.swift` | Renderer main-window content and opening |
| `MakeBoardView.swift` | Mac board host: inline editor and wheel navigation, element-scoped Table writes, versioned Make saves |
| `MakeSheetView.swift` | A Make table version drawn as a native table; a changed cell is laid as the next version by the user's tap |
| `MemoriesFaceNavigation.swift` | Memory and helper document demands; existing correction/Forget controls and local graph/upkeep destinations |
| `MemoryView.swift` | Memory upkeep acts, full text, feed read status and scoped face observations |
| `MessageAttachments.swift` | Granted transcript resources: image previews, file chips and off-main bookmark resolution |
| `MessageBubbleActions.swift` | Bubble hover controls and canonical message JSON sheet |
| `MindFaceCalls.swift` | Inspector reverse calls read and rearm the mounted renderer subscription |
| `MoodTint.swift` | Feed warmth drives local display damping; window visibility owns the animation timer |
| `NativeAgentDesign.swift` | Centered shell layout and shared surfaces |
| `NativeAgentDesignTokens.swift` | Mac fonts, layout, status colours and brand palette; geometry lives in Shared |
| `NativeAgentFaceApp.swift` | Copied window bootstrap; its only agent owner is the inherited pipe client; it ends with its body's process |
| `NativeAgentMotion.swift` | `NativeAgentMotion`: shared transitions; Reduce Motion stops layout, retains fades |
| `NativeOAuthPlatform+SessionRunner.swift` | Authentication callbacks, explicit cancellation and one session settlement |
| `NativeOAuthPlatform.swift` | Authentication-session presentation scoped to the body's operation |
| `NativeSearchField.swift` | `NativeSearchField`: NSSearchField bridge that publishes text edits |
| `NewDeskTaskSheet.swift` | Shared task form with retained drafts, field validation and owner settlement |
| `OAuthSignInButton.swift` | `OAuthSignInButton`: sign-in, CLI consent and persisted credential presentation |
| `OnboardingProfileRepair.swift` | Profile-only repair and completion; preserves persona and skips fresh-install work |
| `OnboardingRecovery.swift` | Recovery uses the durable disposition returned by an act, never the drawing feed |
| `OnboardingTourOverlay.swift` | Stable rail-stop identity from the layout face; local overlay progress |
| `OnboardingWizard.swift` | Shared onboarding pages with native identity commands, recovery and OAuth leaves |
| `OnboardingWizardState.swift` | Local name/progress drafts; the Providers face supplies Chat readiness |
| `PageSheetHost.swift` | Shared page sheet framing and the focused Desk research sheet |
| `PersonalityEditor.swift` | Shared starter and identity forms, field settlement and document conflicts; memory owns USER |
| `PersonalityFaceDestinations.swift` | Personality face links open its existing identity editor and Dreams |
| `PipeFaceClient.swift` | Renderer act correlation, frame application and body-call dispatch over the inherited pipes |
| `ProtectedFaceEntry.swift` | Credential-sheet content appears only after its actual window is excluded by the body |
| `ProviderConfigSheet.swift` | Protected provider drafts and committed account readbacks |
| `QuietCaptureSession.swift` | Read-only capture assets, native preview completion receipts and scoped resource settlement |
| `QuietComposerCommands+Presentation.swift` | Feed-only composer labels and body-owned routing transactions; window card call endpoints |
| `QuietSelfAdminRender.swift` | Offscreen bitmap drawing, local page routing and composer presentation |
| `RendererProtection.swift` | Whole-renderer protected windows, lifecycle notifications and ordered acknowledged publication |
| `ResearchView.swift` | Shared research form and result rows over the existing search owner |
| `RunDetailSheet.swift` | Saved run detail uses the shared document demand and TextKit renderer |
| `SessionDragSourceView.swift` | `SessionDragSource`: AppKit desktop-detach bridge and monitor teardown |
| `SessionRow.swift` | `SessionRenameRow`, `ChatRenameStateMachine`: exactly-once rename settlement |
| `SettingsDock.swift` | Permission guidance from body slots, with the grant-holding body bundle as its drag source |
| `SettingsFaceCalls.swift` | Mounted settings presentations, bundle-root references, native pickers and disconnect cancellation |
| `SettingsNavigation.swift` | SettingsLink routes to canonical pages; ShellPageFrame supplies shared page layout |
| `ShellAskBar.swift` | `ShellAskBar`: the line under every page but Chat that sends the user's words about it, then follows that turn |
| `ShellFaceCalls.swift` | Scene, Desk, Work pane and clipboard reverse presentations |
| `ShellPageContent.swift` | Page drawing for shell destinations |
| `ShellRailPages.swift` | Checked layout display, tab matching and saved selection, Diagnostics page |
| `ShellSidebarRail.swift` | The rail; place rows shared with Simple, the Desk row's waiting mark, selection bar and focus ring |
| `ShellSurface.swift` | Mac place layout and last tab; `ShellSurfaceTabs` and `ShellPlacePage` draw the tabs, page and ask bar |
| `ShellTabs.swift` | Shell page/tab components: shared scroll gutter and tabbed page layout |
| `ShellWindowChrome.swift` | `ShellWindowChrome`, `ShellFrame`, `WindowFrame`: chrome, kept frames, split layout, keyboard order |
| `Shotgun.swift` | `ShotgunController`: user-only driving chat; scoped Stop/Resume, placement and fade settlement |
| `ShotgunController+FaceCalls.swift` | Reverse calls for step-aside, driving feedback and pointer passage |
| `ShotgunPointer.swift` | `AgentPointerOverlay`: noninteractive pointer and fades; excluded from agent captures |
| `ShotgunView.swift` | `ShotgunView`: driving-session transcript/composer, live step and Stop/Resume/Watch controls through existing owners |
| `SimpleContactThread.swift` | Finished contact-thread lines, links, pending rows and body-owned action receipts |
| `SimpleHelperThread.swift` | Helper run rows, full documents and helper-contact messages use body DTOs and acts |
| `SimpleSetupPanel.swift` | Setup hosts hold conversation-bound return verification, cancellation and dismissible feedback |
| `SimpleShellView.swift` | Simple's local selection draws contact and helper slots beside chat; every other page shows in place |
| `SimpleSidebar.swift` | The agent's card, the places, and the folded Agents and Helpers lists in the layout's order |
| `SimpleThreadComposer.swift` | Thread-bound drafts clear only on acceptance; shared send and accessibility |
| `SimpleThreadPresentation.swift` | Thread typography, line formatting and local geometry |
| `SimpleViewMode.swift` | `ViewModeSwitch`: Simple/Advanced/Agent selection and shared top chrome placement |
| `SlashCommandMenu.swift` | Filtered selection from the shared slash command registry |
| `SystemToastBar.swift` | Platform notice rendering; values, queue and timers belong to NativeAgentShared |
| `TableBoardTools.swift` | The standing table's named tools, element actions and live card picker |
| `ThinkingGlow.swift` | `ThinkingGlow`: leaf-layer working shimmer and composer rim driven by turn state, fading when reply text begins |
| `TodayView.swift` | Today's posted face and Activity destinations; opening the page starts no source reads |
| `TranscriptAttachmentViews.swift` | Resolved conversation attachments, Inbox acts and contact-thread feed presentation |
| `TranscriptAttachments.swift` | The Mac's hosted attachment views on the Shared hosts: conversation data, box, host and model |
| `TranscriptDocumentController+Interactions.swift` | Hit testing, hover, reveal, find and message actions |
| `TranscriptDocumentController.swift` | Mac transcript geometry, layout, painting, and reader receipts |
| `TranscriptDocumentView.swift` | `TranscriptDocumentView`: any run of a conversation as one document; hover bar, sheets, host handle |
| `TranscriptFragments.swift` | The Mac's user bubble (with its provenance line) and code fragments; the shared delegate picks them |
| `TranscriptStyle.swift` | Layout tokens and text scale |
| `TranscriptTextView.swift` | The one NSTextView (TextKit 2) and its scroll view: menu, pasteboard, keys, hover, folds and the soft edges |
| `TurnFace+View.swift` | Session-keyed turn slot reads and rendering of encoded preview images |
| `UpdateController.swift` | Sparkle's native user driver; the body owns checking, download and installation |
| `WindowHaze.swift` | Mac window haze palette, controls and shared `HazeView` presentation |
| `WorkPane.swift` | Pane state and native Make/Sense hosts; shared Steps, Screen facts and read documents |
| `WorkPaneMakeView.swift` | Shared Make page, retained version-bound actions, granted native leaves and checked exports |
| `WorkPaneSenseView.swift` | Shared Sense page and sealed revision-bound WebKit event leaf |
<!-- END GENERATED BLUEPRINT -->

### Models

See [App](#app) for the body-side `AppModel`.

<!-- BEGIN GENERATED BLUEPRINT: Sources/NativeAgentApp/Models/ -->
| File | Owns |
|---|---|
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

Directory: `Modules/NativeAgentCore/Sources/NativeAgentCore/NativeAgentCore/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/NativeAgentCore/NativeAgentCore/ -->
| File | Owns |
|---|---|
| `AgentBridgeCompletionRoute.swift` | Persist completion routes, map surfaces to route kinds and distinguish redelivery from durable acceptance |
| `AgentHostACP.swift` | `AgentHostACP`: stdio contracts and version admission |
| `AgentHostCommandLines.swift` | `AgentHostCommandLines`: CLI contracts and scrubbed launches |
| `AgentPeerTransport.swift` | Canonical contact transport vocabulary shared by contact storage and checked security effect profiling |
| `BridgeCore.swift` | Shared HTTP framing, bearer comparison, loopback/authentication admission and response transport |
| `BridgeRoutingPrefix.swift` | `BridgeRoutingPrefix`: bounded stored-prefix parsing/stripping; caller retains provenance admission |
| `CallLife.swift` | Describe call liveness and assess URLSession task state |
| `CapabilityLifecycle.swift` | `CapabilityLifecycle`: shared lifecycle and keep authority |
| `CausalTransitionEvidence.swift` | `CausalTransitionEvidence.opaqueIdentity`: SHA-256 identities for outcome evidence |
| `ChatToolInvocation.swift` | `ChatToolInvocation`: explicit tool-operation state with owner-declared parts |
| `ContactCaller.swift` | `ContactCaller`: who calls through a contact's door, its own conversation id, its name and whether it still runs |
| `ContextSecretContentPolicy.swift` | Shared credential redaction and nested URL decoding |
| `DerivedStateInvalidation.swift` | `DerivedStateInvalidationCenter`: writes wake derived readers |
| `Expectation.swift` | `Expectation`: confidence and measured-cost admission |
| `HeldHandle.swift` | `HeldHandle`: a Core Foundation or AppKit handle held under a Mutex by the thread that owns it |
| `LLMCall.swift` | `LLMCall`: explicit call identity and request shape shared by all `LLMClient` methods |
| `LLMClient.swift` | Provider completion, streaming and measured routing contract |
| `LLMCompatibilityPrompt.swift` | `llmCompatibilityPrompt` |
| `LLMMessage.swift` | Structured messages and content blocks |
| `LLMMessageStreamEvent.swift` | Provider stream events and tool boundary reasons |
| `LLMStreamCallInput.swift` | Input for a structured model stream |
| `LLMStreamToolCall.swift` | Streamed tool call shape |
| `LLMToolSchema.swift` | Tool schema and declared local effects |
| `LifecyclePrimitives.swift` | `ScopedWaiter`, `BoundedWait`: parking and bounded waits |
| `MacIntegrationAccess.swift` | `MacIntegrationAccess`, `MacIntegrationPermissionMode`: a tool's declared integration and axis |
| `ManagedProcess.swift` | Launch, observe and settle a managed process |
| `MemoryDisplayText.swift` | `MemoryDisplayText`: prompt rendering and coverage keys |
| `MemoryPressureSense.swift` | One OS pressure source; ContextFlow and retained ACP conversations subscribe to observed levels |
| `MemoryStrength.swift` | Five-minute feedback buckets and checked ACT-R use reachability |
| `MotorActionReadModel.swift` | `MotorActionReadModel`: progress projection; domain authority stays native |
| `NativeActionRecord.swift` | Native action identity, kind, risk and dry-run support |
| `NativeAgentBuildIdentity.swift` | checked process-cached current app stamps; incomplete identity unavailable; `writeLaunchStamp` refuses it |
| `NativeAgentChatSessionID.swift` | `NativeAgentChatSessionID`: colon IDs without traversal |
| `NativeLoopbackListener.swift` | Bind, cancel, drain and diagnose the fixed loopback listener |
| `NativeLoopbackListenerParameters.swift` | Fixed IPv4 loopback parameters and address-in-use classification |
| `NativeTimestampFormat.swift` | Core alias to Shared's wire timestamp owner |
| `NetworkAddress.swift` | Shared loopback and private-network address classification |
| `NetworkSense.swift` | One path monitor; network-return waits, body wakes and attention follow dated path edges |
| `OperationDeadlines.swift` | Hold enclosing deadlines and pause them for user waits |
| `OrganBody.swift` | `OrganBody`: the one body projection (each organ's line, deviation and last completed pass), the felt-memory rule, told faults a pass cleared, and the body read hook |
| `OrganPulse.swift` | `OrganPulse` beats and recording hook; `OrganRecord` derives deviation from the record's newest beats |
| `OwnedFD.swift` | Own and close a file descriptor |
| `OwnedProcessGroup.swift` | Hold, terminate and reap an owned process group |
| `PersonOnlyWindows.swift` | `PersonOnlyWindows`: capture exclusion and input coordination |
| `ProcessTreeReaper.swift` | `ProcessTreeReaper`, `OwnedProcessGroup`: identity-bound process evidence |
| `ProviderCallEvidence.swift` | Payload-free provider lifecycle evidence |
| `ProviderFamilyIdentity.swift` | `ProviderFamilyIdentity` enum; `normalize` |
| `ProviderRequestLifetime.swift` | Provider request activity receipts |
| `ProviderStreamContext.swift` | Trace-only provider stream capture |
| `REMReplacement.swift` | Source-bound displaced REM content and shared review wording; missing history is not recorded |
| `RecallLexicalNormalization.swift` | `characterEditDistance`, `RecallLexicalNormalization`, and Core forwarding to Shared's `fnv1a64` |
| `SSEEvent.swift` | Framed server-sent event |
| `SSEEventParser.swift` | Decode server-sent event bytes into frames |
| `SSEEventStream.swift` | Iterate async server-sent event frames |
| `Settle.swift` | `settle`, `WorkDrain`: the Stop law's settlement primitive and lock-held joinable task drain (docs/STOP.md) |
| `SystemPromptSegments.swift` | Stable and volatile system prompt segments |
| `ToolFailureAndEffects.swift` | Owner-supplied failures, remedies and declared effects |
| `Turn+CallLife.swift` | Attach the enclosing call watch to a turn |
| `Turn.swift` | `Turn`: one identity handed to everything serving it; `TurnPart` keys each owner's state |
| `TurnBodyLifetime.swift` | Retain an admitted body through shutdown and settlement |
| `TurnDeadline.swift` | Watch call silence, renewal and settlement |
| `TurnPresentation.swift` | `TurnPresentationReducer`: bounded lifecycle evidence without payloads; only the agent's acts are steps, each one identity from start to end |
| `TurnTokenBudget.swift` | `TurnTokenBudget` class; `take`, `beginRequest` |
| `URLSession+CallLife.swift` | Attach request tasks and byte progress to a call watch |
| `UserMDAutogenMarkers.swift` | `UserMDAutogenMarkers`, `promptByteCap`: markers and picture bound |
| `VectorMath.swift` | `requireUsable`, `cosine`, `standout`, `chanceBar`: vector gates and attention thresholds |
| `VectorMatrix.swift` | `VectorMatrix`: snapshot vectors, batched cosines and eligible population pull |
| `WorkshopWireVocabulary.swift` | The `workshop` surface spelling and trimmed event-kind matching |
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

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/PersistenceCore/ -->
| File | Owns |
|---|---|
| `CallBound.swift` | Call liveness, enclosing and default door deadlines, and interruption receipts |
| `CallLedger.swift` | `CallLedger`: the metadata a receipt's nested call keeps, its result's measured identity and its artifacts |
| `CapabilityLifecycle+FileAdmission.swift` | CapabilityLifecycle file-write admission, peer-content protection, user off-switch reconciliation |
| `CheckedFixedSizeSecretFile.swift` | `CheckedFixedSizeSecretFile`; Missing-only creation; invalid bytes preserved. |
| `CodexHandoff.swift` | `CodexHandoff.path`; One explicit handoff identity. |
| `ConnectorActionReceipt.swift` | Sole capped receipt writer; health projects outcomes. |
| `ConnectorInputValue.swift` | Checked transport scalars and allowlists; damaged authority throws. |
| `ConnectorOAuthRegistry.swift` | `writeRegistry`, `connectionDecision`; Only user actions record consent. |
| `CredentialFileLock.swift` | Own synchronous credential locking and shared sidecar acquisition |
| `DataRootLife+Stamp.swift` | Resolve data root life from its stored stamp |
| `DataRootLife.swift` | `DataRootLife`, `first`, `life(of:)`; Stamp work at birth; restore stops cross-life work. |
| `DataRootPaths.swift` | Build canonical chat and memory paths beneath a data root |
| `DeviceSecretKeychain.swift` | Device-only writes retain unverified outcomes for exact-item repair. |
| `DiskStorageOwner.swift` | `DiskStorageOwner`; Contained retention moves preserve history in Trash. |
| `FeedPolicy.swift` | `JSONLLineCaps`, `JSONLPathOwnedCapPolicy`; Path-owned retention budgets. |
| `FileChangeEvents.swift` | `FileChangeEvents`: bounded cancellable async vnode event bridge with one initial edge only after successful arming |
| `FileChangeWatcher.swift` | `FileChangeWatcher`, `Entry`; Shared vnode, independent cancellation. |
| `FileLockError.swift` | Report checked file lock sidecar failures |
| `FileLockScope.swift` | Track exact held file locks along a call stack |
| `GrokLinkCredential.swift` | `GrokLinkCredential`, `GrokReplyInput` |
| `InlineInteraction.swift` | Check durable card and continuation state and decoding |
| `InlineInteractionDescriptor.swift` | A card's control binding and `InlineCardField` vocabulary, beside the record its owners keep; no executable descriptors |
| `InlineInteractionWire.swift` | Encode and decode the inline-card transcript vocabulary |
| `InstallPaths.swift` | Install-owned ports, bridge paths and Chrome relay identity. |
| `JSONLReadReport.swift` | Report physical-line damage and JSONL selection coverage |
| `JSONLRetention.swift` | Path-owned envelope, capped append and retention cadence. |
| `JSONRow.swift` | `JSONRow` checked stored-object reads; required/optional typed fields and named malformed-row errors |
| `JSONValue+Accessors.swift` | Typed JSON extraction, explicit defaults and coercion, and unknown-field handling. |
| `JSONValue+Document.swift` | Decode exact stored documents and describe differences |
| `JSONValue+Schema.swift` | Validate JSON schemas and values |
| `JSONValue+Serialization.swift` | Encode canonical JSON bytes, escaping and serialized digests |
| `JSONValue.swift` | Parse exact JSON bytes and project JSON values and Codable shapes |
| `Keyring.swift` | `Keyring`, `kept`, `{{secret:<name>}}`; Secret storage and grant identity only. |
| `MemoryRoot.swift` | `MemoryRoot`: a telling, its attested teller and steering principals; codec, union, lines and short lead form |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for PersistenceCore diagnostics |
| `NativeActionWire+RouteSupport.swift` | `NativeActionWire` enum; `jsonValueBody`, `notImplemented` |
| `NativeAgentWorkspaceRoot.swift` | Byte-exact containment and entry identity; callers own admission. |
| `NativePrivateFile.swift` | `NativePrivateFile.write`: atomic private-file replacement with 0600 at creation, without a chmod exposure window |
| `NotificationChannelPreference.swift` | Shared delivery-admission preferences. |
| `NotificationDeliveryOutcome.swift` | One door's delivery or quiet-hours deferral; recorded intent is not transport acceptance |
| `OncePerPeriodReservation.swift` | `OncePerPeriodReservation`; Locked durable periodic admission. |
| `PersistenceCoreError.swift` | Checked persistence failures and error wording |
| `PersistenceDataRoot.swift` | Resolve process data roots, checkout stamps and required conversation folders |
| `PhonePlaceHistory.swift` | Read and retain bounded phone place history |
| `PhoneSenseHistory.swift` | Bounded phone evidence preserves each source and first movement. |
| `PhysiologySelfWriteRegistry.swift` | `PhysiologySelfWriteRegistry`: loop snapshots and bounded, descriptor-verified file mutation generations |
| `RegistryTimestampSortKey.swift` | Absent dates stay undated; malformed dates throw. |
| `Repair.swift` | Owner-issued remedies, reconciliation and honest terminal outcomes. |
| `SnapshotTailOpLog.swift` | `SnapshotTailOpLog`: shared base-plus-tail replay, feed integrity and bounded compaction bookkeeping |
| `StoreChangeBus.swift` | `StoreChangeBus`: process-local multicast store invalidations; files remain authoritative |
| `SwiftNativePersistenceCore+FileLock.swift` | Acquire and release asynchronous sidecar locks with cancellation |
| `SwiftNativePersistenceCore+JSONL.swift` | Append, decode and read checked JSONL and transcript tails |
| `SwiftNativePersistenceCore.swift` | Read and write checked JSON and settle durable byte writes |
| `ToolSchema.swift` | Check tool schema requirements |
| `VerifiedPath.swift` | VerifiedPath owns symlink-refusing descriptor-relative path walks, opens and file transfers |
<!-- END GENERATED BLUEPRINT -->

#### DeviceSyncState

Directory: `Modules/NativeAgentCore/Sources/PersistenceCore/DeviceSyncState/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/PersistenceCore/DeviceSyncState/ -->
| File | Owns |
|---|---|
| `ICloudSyncStatePaths.swift` | `ICloudSyncStatePaths`; Local bookkeeping and read-only bridge health. |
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

### SenseCore

#### AuthoredCapabilities

Directory: `Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/ -->
| File | Owns |
|---|---|
| `AbilityRounds.swift` | Turn-local tracking of in-flight and completed ability rounds |
| `AbilityStore+Accounting.swift` | Ability accounting, durable run evidence and learned input projection |
| `AbilityStore+Catalog.swift` | Checked inventory and redacted identity-matched accounting projections |
| `AbilityStore+File.swift` | Sealed ability file reads, hashing and filesystem validation |
| `AbilityStore+Notebook.swift` | Keyed notebook state, default part entry, TTL, revision and change notices |
| `AbilityStore+Seed.swift` | `AbilityStore.seedFunction`: one function of a shipped seed, as its source shows it |
| `AbilityStore+Storage.swift` | Checked identity-matched file/state encoding and recovery validation |
| `AbilityStore.swift` | Sealed ability files, lifecycle, selection and state publication |
| `CardCause.swift` | Reason a request drew an approval card |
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
| `OwnedProgramRunner+Journal.swift` | Ordered replay with unknown notebook effects, retained evidence, bounded receipt and one-time journal retrieval |
| `OwnedProgramRunner+JournalDispatch.swift` | Fresh call admission, execution and notebook effects |
| `OwnedProgramRunner+Prelude.swift` | Host primitive namespaces, file primitives and named host door actions |
| `OwnedProgramRunner+ReadContent.swift` | Owner-declared read projections and replay dependency digests |
| `OwnedProgramRunner+Residents.swift` | Warm helper pool, selected resident lifetimes and held process leases |
| `OwnedProgramRunner.swift` | Authored program analysis, execution and resident lease use |
| `OwnedProgramRunning.swift` | Authored program execution port |
| `OwnedProgramStore.swift` | Sealed program candidates, selection proofs and rehearsal lifecycle |
| `OwnedProgramThought.swift` | Authored program thought output and retained notebook effects |
| `OwnedProgramToolHost.swift` | Tool host admission, execution and nested thought port |
| `PartFace+Call.swift` | Face call input projection |
| `PartFace+PacketValidation.swift` | Face packet validation and argument checks |
| `PartFace+SecretStatus.swift` | Projects protected field status from the keyring |
| `PartFace+Value.swift` | Face value projection from authored content |
| `PartFaces+Acts.swift` | Drawn-call admission, protected entry, inverse receipts and effect reconciliation |
| `PartFaces+Demands.swift` | Held item and body demands, request-scoped reads and document projection |
| `PartFaces.swift` | Face page registration, catalog and snapshot publication, with actor-held sources and demands |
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
| `LoopStatusEvidence.swift` | WatchdogStatus wire encoding, scheduler LoopState, LoopStatus and event-listener health evidence |
| `LoopTickAccounting.swift` | Per-tick accounting for progress, beats and failure |
| `LoopTickOutcome.swift` | Loop results, pending work and failure receipts |
| `ManagedLoopExecution.swift` | Held managed loop execution and accounting |
| `ManagedLoopRunner.swift` | Runs admitted managed-loop ticks and reports their outcome |
| `OrganWake.swift` | Wake inputs and their observed reason |
| `SwiftNativeLoopScheduler+History.swift` | SwiftNativeLoopScheduler durable run/completion history, first-seen stamps, organ pulses and ordered checkpoints |
| `SwiftNativeLoopScheduler.swift` | Loop registration, timer lifecycle and tick scheduling |
<!-- END GENERATED BLUEPRINT -->

#### Experiences

Directory: `Modules/NativeAgentCore/Sources/SenseCore/Experiences/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/SenseCore/Experiences/ -->
| File | Owns |
|---|---|
| `Attention.swift` | Intake, posting and settlement of happenings, batches and thoughts |
| `AttentionIntake.swift` | Port that receives written happenings and arrivals |
| `Door.swift` | Conversation delivery destination and route identity |
| `ExperienceStore+Attention.swift` | Committed happenings, causal moment writes and weighing evidence |
| `ExperienceStore+Circulation.swift` | Cached circulation projections over committed experience and obligations |
| `ExperienceStore+ConversationLife.swift` | Conversation life, birth queries, spoken evidence and delivery acceptance |
| `ExperienceStore+Detail.swift` | `ExperienceStore`: ordered detail writes, checked durable flush and retained attention provenance |
| `ExperienceStore+Fold.swift` | Validates experience births and folds checked changes into readable rows |
| `ExperienceStore+Obligations.swift` | Open obligations, repair work and unweighed happenings |
| `ExperienceStore.swift` | Experience actor, committed writes and delivery, observation and database setup |
| `Flow.swift` | Records and reopens unfinished work by scope, preserves landed positions and settles completion or abandonment |
| `ForPerson.swift` | Delivery queue, acceptance and destination-bound settlement |
| `Matter.swift` | Inbox matter projection and its available delivery routes |
| `Owed.swift` | Nonperson obligation births preserve supplied steering; existing debt settles independently |
| `RepairDebt.swift` | `RepairDebt`: typed repair owed by an experience, with one codec to persisted claim lines |
| `RepairOwed.swift` | Repair births preserve supplied steering and settle on owner evidence |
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
| `StudioWorkingShelf.swift` | Shelf quotes preserve corrections and read gaps |
| `SwiftNativeStudioStore+Canon.swift` | Studio canon store, proposal transactions and recall counts |
| `SwiftNativeStudioStore.swift` | `encounterIntakePage`, `namedEncounterIntake`, `Resources/abilities/studio-intake.js`: Append-only checked intake |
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
| `ChatCancelFlag.swift` | `ChatCancelFlag`: Run-tagged Stop survives later acceptance |
| `ChatExportError.swift` | Transcript export failures |
| `ChatExportResult.swift` | Transcript export location and counts |
| `ChatSessionIndexFile.swift` | `recordContinuityParticipant`, `recordConversationChange`: Durable index and continuity transactions |
| `ChatSessionRetention+ArchiveHistory.swift` | Checked archive restoration under index → transcript locks |
| `ChatSessionRetention+PinnedChats.swift` | Durable pins protect navigation and retention |
| `ChatSessionRetention+StateExpiry.swift` | Bounded orphan state expiry preserves history |
| `ChatSessionRetention.swift` | Locked archival preserves acknowledged transcript bytes |
| `ChatSessionScratch.swift` | Locked conversation scratch and one private working-memory slot; off-disk backup only |
| `ContactThread.swift` | Locked contact transcript storage, lookup and append operations |
| `ConversationAnchor.swift` | `ConversationAnchor`, `mayAnchor`: Direct-user anchor; unknown protection holds retention |
| `ConversationHistory.swift` | Exchange pairing, transcript provenance and dream consumption marks |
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
| `SessionIdentityLedger.swift` | Retained session identity evidence, source flapping and diagnostics |
| `SessionIdentityTrace.swift` | Session identity events, mint sites and trace attribution |
| `Turn+Trace.swift` | `Turn` parts TurnTrace owns: the reply row the surface already draws and a reader of the envelope's trace route |
| `TurnCheckpoint.swift` | Persisted checkpoint, turn identity and terminal trace for interrupted work |
| `TurnFirstRenderRegistry.swift` | Bounded single-claim first-render correlation and publication |
| `TurnInspectorFeed.swift` | Actor-owned checked evidence, grouping, selection-keyed faces and phone summaries through LatestRead |
| `TurnInspectorGrouping.swift` | Inspector grouping and bounded redacted row preparation from persisted evidence |
| `TurnSummaryComputer.swift` | Content-free phone summary projection and transport budgets |
| `TurnSummarySource.swift` | Reads the retained turn summary source and proof availability |
| `TurnTraceBus.swift` | Bounded live/disk queues; durable terminals and scoped flush |
| `TurnTraceContext.swift` | Trace-only correlation; reply-row identity is held on `Turn.replyRow` |
| `TurnTraceEvent.swift` | Canonical events; bounded envelopes retain receipt evidence |
| `TurnTraceGrouping.swift` | Stable grouping and exact metrics with coverage gaps |
| `TurnTracePersistLane.swift` | The one trace writer and reader of the record's details; terminal and dispatch notices; the agent's done verbs (`Deed`) |
| `TurnTraceRecentReader.swift` | Recent trace queries and bounded session summaries |
| `TurnTraceRedactor.swift` | Redacts trace text and structured fields for retained evidence |
| `TurnTraceReplayReader.swift` | Record queries and positive terminal evidence |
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
| `DeskJournal.swift` | Locked multi-op `commitUnlocked`, ordered stamps, feed integrity and compaction |
| `DeskLiveStateMemo.swift` | Replay memo keyed by the canonical feed stamp |
| `DeskModels.swift` | Shared Desk enum vocabulary and JSON scalar interpretation |
| `DeskNagConfig.swift` | `DeskNagLane`, `DeskNagPanelModel`; canonical nag scope interpretation |
| `DeskNonTerminalRecord.swift` | Decode and retain persisted live Desk rows |
| `DeskNotify.swift` | `DeskNotificationRead`, `DeskNotificationProposal`: native consent and locked settlement |
| `DeskOperations.swift` | `DeskOpBody`: complete ops and explicit clears; `updateTitle` commits refs atomically |
| `DeskPage+Text.swift` | `DeskPage`: compact board and exact-record text, sequencing segments and duration presentation |
| `DeskPalette.swift` | `DeskPaletteRow`, `DeskFuzzy`, `DeskPaletteQuery`, `DeskPaletteCommandApplication`: revision-bound matching |
| `DeskParking.swift` | `DeskDeferPreset`; deferred-work interpretation |
| `DeskPursuitChoice.swift` | `PursuitChoiceScore`, `DeskPursuitChoice`: pure pursuit scoring and the Desk-day window key |
| `DeskQuickAction.swift` | `DeskQuickAction`: Desk tool names and dispatch arguments |
| `DeskRef.swift` | Stable Desk references and their persisted tagged-union identity |
| `DeskRefActions.swift` | `DeskRefAction`, `DeskRefAffordance`: reference open destinations and copy text |
| `DeskSequencing.swift` | `DeskSequencing.compute`: blockedness derives from edges without unblocking writes |
| `DeskState.swift` | Append-only archive records and materialized Desk state formats; `matching`: the one reading of an item's name |
| `DeskStep.swift` | Check step provenance, occurrence and stored identity |
| `MyQueue+Changes.swift` | Commit queue capture, release, updates and closure |
| `MyQueue+Waiting.swift` | Interpret queue conditions, card evidence and readiness |
| `MyQueue.swift` | Read the queue and retain causal and Desk result identity |
| `MyQueueCarried.swift` | MY QUEUE's per-moment run reservations and owed Desk settlements. |
| `NotifyPolicy.swift` | Decode and encode checked notification policy |
| `OwnerAttentionPolicy.swift` | One owner-attention policy from approvals, Desk waits and inbox choices |
| `PartRunStore.swift` | Sealed bounded checkpoints; rename claims bytes until explicit settlement |
| `PromotionDossier.swift` | Desk notes and typed evidence dossiers for self-authored pursuits |
| `Pursuit.swift` | Durable work attempts and pursuit accounting values |
| `SwiftNativeDeskStore+ArchiveQueries.swift` | Locked hierarchy queries and archive reads; carried settlement can update an existing archive receipt. |
| `SwiftNativeDeskStore+DependencyTransitions.swift` | Dependencies, hierarchy settlement and locked revalidation |
| `SwiftNativeDeskStore+Reduction.swift` | `SwiftNativeDeskStore`: `compact`, `aliasSeq`, `orderByAlias` |
| `SwiftNativeDeskStore+WorkTransitions.swift` | Locked work creation, bounded reservations and idempotent receipts |
| `SwiftNativeDeskStore.swift` | `SwiftNativeDeskStore`, `currentRevision`, `continuation`, `setContinuation`, `updateTitle` |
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
| `InstalledSkillInventory.swift` | Find and match installed skills against the catalog |
| `NativeAgentPublicSafety.swift` | Resolve public-safe mode, completed onboarding and neutral-organism admission |
| `PersonaCompiler+Normalization.swift` | `PersonaCompiler.decodeProfile`. |
| `PersonaCompiler.swift` | Read and compile canonical persona documents and profile |
| `PersonaContextDocumentSource.swift` | Persona document identity and source generation |
| `PersonaContextSourceSnapshot.swift` | Checked persona source snapshot |
| `PersonaTemplates.swift` | One genesis template owner shared by onboarding and compilation's named missing-only document creation |
| `PersonaWriteError.swift` | Checked persona write refusals |
| `PersonalityPacket.swift` | Compiled persona packet and effective identity words |
| `SkillRecord.swift` | `SkillRecord`: built-in guidance carried directly through discovery, reads, Mac and phone |
| `SwiftNativePersonaEngine+GrowthVoiceWrites.swift` | Read, replace and append protected persona documents with backups |
| `SwiftNativePersonaEngine+Writes.swift` | Write checked genesis, profiles and persona documents under their locks |
| `SwiftNativePersonaEngine.swift` | `SwiftNativePersonaEngine`, `PersonaSelection`. |
<!-- END GENERATED BLUEPRINT -->

#### SystemOps

Directory: `Modules/NativeAgentCore/Sources/DeskCore/SystemOps/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/SystemOps/ -->
| File | Owns |
|---|---|
| `ProductionExport.swift` | `ProductionExport`: Checked newest-first export registry and archives |
| `SoftwareUpdateState.swift` | checked update-notice persistence: absent, available, stale or byte-preserved unreadable evidence |
| `SystemGitActions.swift` | `SystemGitActions` enum; `processDetail` |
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

#### TriggerScheduler

Directory: `Modules/NativeAgentCore/Sources/DeskCore/TriggerScheduler/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/DeskCore/TriggerScheduler/ -->
| File | Owns |
|---|---|
| `ClockRestoreFence.swift` | Restore preserves timed consumption and keeps source bindings out of occurrence comparisons |
| `MorningBriefSources.swift` | Checked brief sources; unread notes read ForPerson's in-memory inbox |
| `OneClock+ZoneMove.swift` | Remember the zone the Mac's clock was last read in, and where and when it moved from, for half a day |
| `OneClock.swift` | Held deadlines, timed occurrences with durable consumption, and serialized delivery for saved source watches |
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
| `CapabilityTrust.swift` | `SwiftNativeCapabilityTrust`: checked capability trust/catalog values, scoring, evaluation and display projections |
| `ConnectorActionDescriptor.swift` | `ConnectorActionDescriptor`, `connectorActionDescriptors`; Static schemas. |
| `ConversationSurfaceProfile.swift` | `ConversationSurfaceProfile`; One security-relevant surface identity. |
| `DrivenAgentLaunchPermission.swift` | Checked driven-agent launch permission |
| `FeatureSurfaceRecord.swift` | `FeatureSurfaceRecord`, `featureSurfaceRecords`; Manifest reach. |
| `FullMacYoloAuthorityAssessment.swift` | Typed Full Mac admission state and reasons |
| `MacControlGate.swift` | `MacControlGate`; Origin-aware Full Mac and resolved-path policy. |
| `MacInjectionArgRedaction.swift` | Detect and replace secret injection arguments |
| `MacInjectionResultRedaction.swift` | Mask returned secret values recursively |
| `MacInjectionToolNames.swift` | Classify tool names for injection and replay |
| `PairedPhoneAuthority.swift` | Read and check stored phone pairing authority |
| `PeerTurnEffectPolicy.swift` | Untrusted peer effects ask; memory retains provenance. |
| `SecurityCenter+ReceiptJSON.swift` | `SecurityToolEnvelope`: `toJSONValue` |
| `SecurityCenterStatus.swift` | Security policy status and flags |
| `SecurityOriginContext.swift` | Record origin and steering evidence |
| `SecurityReason.swift` | Typed security refusal reasons |
| `SecurityReceiptSummary.swift` | Summarize a security receipt |
| `SecurityToolAdmission.swift` | Exact-call consent carried from the approval membrane to the app dispatcher |
| `SecurityToolDecision.swift` | Allow, ask and block decision values |
| `SecurityToolEnvelope.swift` | Record effect-time trust and security evidence |
| `SwiftNativeManifestSigner.swift` | `SwiftNativeManifestSigner`, `canonicalBytes`, `existingSigningKey`; Exact signing authority. |
| `SwiftNativeSecurityCenter+FullMacPolicy.swift` | Origin-aware Full Mac admission and driven-agent launch permission |
| `SwiftNativeSecurityCenter+InputScanning.swift` | `SwiftNativeSecurityCenter`: audit `redactValue`, using Privacy's canonical detection predicates |
| `SwiftNativeSecurityCenter+JSONUtilities.swift` | Resolved workspace containment shares execution spelling. |
| `SwiftNativeSecurityCenter+PathPolicy.swift` | `capabilityWritesOutsideAppData`, `pathIsInsideRoots`, `pathLikeStrings`; Byte-exact path reach. |
| `SwiftNativeSecurityCenter+RegistryReceipts.swift` | `SwiftNativeSecurityCenter`: `receiptSummary` |
| `SwiftNativeSecurityCenter+ToolProfiles.swift` | Read checked security profiles for native and authored tools |
| `SwiftNativeSecurityCenter.swift` | Origin-aware checked decisions and retained audit evidence. |
| `SwiftNativeTrustCenter+Defaults.swift` | Canonical scalar defaults shared with typed and phone reads. |
| `SwiftNativeTrustCenter.swift` | `getTrust`, `applyPolicyPatchChecked`; Locked exact-generation writes preserve damaged authority. |
| `TrustAccessModeCapabilityCatalog+Read.swift` | Effective grants preserve saved restricted settings. |
| `TrustAccessModeCapabilityCatalog.swift` | `TrustAccessModeCapabilityCatalog`, `normalizedMode`, `macControlPolicy`; Canonical presets. |
| `TrustCenter+Autonomy.swift` | `PermissionLaw`: one posture, class, reach and level for authorization and scheduling; `verdict` by act kind |
| `TrustCenter+ChromeControl.swift` | `SwiftNativeTrustCenter.authorizeChromeControlEffect`; Fresh authority per effect. |
| `TrustCenter+PolicyLoading.swift` | One checked generation; only proven fresh policy bootstraps. |
| `TrustCenter+PolicyModels.swift` | `TrustCenterDefaultWorkspaceRoots`, `TrustCenterError` |
| `TrustPolicy.swift` | Typed checked policy decoding and effect-time Mac control serialization |
| `TrustPolicyActions.swift` | `TrustPolicyActions`, `saveMacIntegrationPreset`, `saveMacControlPolicy` |
| `TrustPolicyToolWriter.swift` | `TrustPolicyToolWriter` enum; `applyTrustPolicyPatch` |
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
| `ApprovalInboxApprovedReplayVerifier.swift` | `ApprovalInboxApprovedReplayVerifier`; Match grant, spend and effect. |
| `ApprovalLifecycleBus.swift` | `ApprovalLifecycleBus`; Post-commit fan-out, no decision authority. |
| `ApprovalRecord+SkillScriptInstall.swift` | Project whether an approval needs executable review |
| `ApprovalRecord.swift` | Checked approval record and its stored fields, matter and receipt projections |
| `ApprovalResolutionProvenance.swift` | Verified approval decision origin and checked provenance coding |
| `ApprovalWords.swift` | `ApprovalWords.call`: a tool call in the user's words, the act and what it does, for the card that asks them |
| `Door+ApprovalReach.swift` | Resolve the user's conversation and verified transport doors for an approval |
| `SwiftNativeApprovalInbox+ChatReceipt.swift` | Approval receipt rows and healing order; transcript bytes are written through ContactThread |
| `SwiftNativeApprovalInbox+Continuations.swift` | SwiftNativeApprovalInbox continuation claims, recovery and settlement |
| `SwiftNativeApprovalInbox+EffectSpend.swift` | `SwiftNativeApprovalInbox`; Durable spend fences replay, not outcome. |
| `SwiftNativeApprovalInbox+InjectionSpend.swift` | `SwiftNativeApprovalInbox`: `consumeInjectionApproval`, `loadSpends` |
| `SwiftNativeApprovalInbox+RestoreFences.swift` | `SwiftNativeApprovalInbox.mergeRestoreFences`; Monotonic restore merge. |
| `SwiftNativeApprovalInbox+SkillScriptInstall.swift` | Review and bind executable skill script installation |
| `SwiftNativeApprovalInbox+Storage.swift` | SwiftNativeApprovalInbox checked approval row storage and decision writes |
| `SwiftNativeApprovalInbox.swift` | Checked approval authority; its decision experience is born as a matter with its doors, then only appended |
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
| `SwiftNativeBrowserClient+MotorReadModel.swift` | `SwiftNativeBrowserClient.motorActionReadModel`: canonical payload-free projection |
| `SwiftNativeBrowserClient+OperationStore.swift` | Browser run transition admission, commit and stranded-run recovery |
| `SwiftNativeBrowserClient+ReceiptOutbox.swift` | Stage, deliver and acknowledge browser transition receipts |
| `SwiftNativeBrowserClient+RunStorage.swift` | Checked browser rows reject retired projection fields; terminal reads, byte preservation and pruning share the run lock |
| `SwiftNativeBrowserClient.swift` | Owner recovery and damaged-run status; capture paths; WebKit owns website data |
<!-- END GENERATED BLUEPRINT -->

#### ChatToolParsing

Directory: `Modules/NativeAgentCore/Sources/MacNerves/ChatToolParsing/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/ChatToolParsing/ -->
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
| `DispatchClockMonotonic.swift` | Monotonic elapsed time for native dispatch |
| `DispatchContext.swift` | In-process connector dispatch authority, roots and read options |
| `DispatchError.swift` | Structured connector dispatch error |
| `DispatchResult.swift` | Connector dispatch result, verification and timing |
| `DispatcherError.swift` | Connector dispatch admission and ledger failures |
| `LocalToolImage.swift` | `LocalToolImage`: explicitly supplied image sinks and bounded thumbnails; pixels never enter durable receipts |
| `NativeActionDispatch.swift` | `NativeActionDispatch` enum; `dispatchNativeAction` uses `LocalConnectorActions.nativeReadOnly` |
| `SwiftNativeDispatcher.swift` | Read-only connector dispatch admission, argument identity, execution and audit |
<!-- END GENERATED BLUEPRINT -->

#### Dispatcher/Actions

Directory: `Modules/NativeAgentCore/Sources/MacNerves/Dispatcher/Actions/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/Dispatcher/Actions/ -->
| File | Owns |
|---|---|
| `ClockReply.swift` | Clock response, time zone and UTC offset projection |
| `ConnectorActionContext.swift` | Resolved connector dispatch roots and sensitive data scope |
| `FileReadOptions.swift` | Connector file-read mode, limits and admitted image output |
| `FileReadSourceMaterial+ShellLaunch.swift` | Prepare source-material shell launches with the Git read fence |
| `FileReadSourceMaterial.swift` | Classify readable native source material and binary descriptors |
| `FileSystemActions+DirectoryInventory.swift` | File metadata and bounded directory inventory |
| `FileSystemActions+GitReads.swift` | Read-only Git commands, sandbox policy and checked receipts |
| `FileSystemActions+Grep.swift` | Descriptor-confined repository search and bounded match framing |
| `FileSystemActions+MachineFacts.swift` | `FileSystemActions.systemInfo`: OS memory/power and bounded processes; per-field gaps |
| `FileSystemActions+Mutation.swift` | Guarded write, transfer and Trash operations |
| `FileSystemActions+Reading.swift` | Descriptor-bound UTF-8 windows and exact bytes; only ENOENT proves absence; metadata-only watches |
| `FileSystemActions.swift` | Resolve connector paths, scope allowed roots, fence sensitive stores and shape shared results |
| `LocalConnectorActions.swift` | File/system handlers; `nativeReadOnly` selects seven native/slash tools |
| `PersonaSystemActions.swift` | Descriptor-fenced persona, skill and workspace reads |
| `ProcessCapture.swift` | `runProcess`: `ManagedProcess` lifetime/group settlement; strict UTF-8 or caller-owned bytes |
| `SwiftNativeSecurityCenter+Attachments.swift` | Trust-fenced outgoing attachment admission and descriptor reads |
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
| `AppleScriptExecution.swift` | Native OSA: per-event target/Write checks, bounded replies, held calls and their settle, volume recipe |
| `BodyFieldMicrophone.swift` | CoreAudio observations of default microphone use and processes running audio output |
| `CoreGraphicsMacScreenImageRenderer.swift` | `CoreGraphicsMacScreenImageRenderer` struct; `renderPNG` masks secret frames before encoding; `encodePNG` |
| `JointObserver.swift` | Foreground Accessibility subscription, refresh and run-loop shutdown |
| `MacAXActSource.swift` | AX targets retain stage, cause and remedy; window identity and URL evidence stay exact |
| `MacAXAttributeRead.swift` | Checked AX reads isolate node gaps, retain sibling evidence and share ordering |
| `MacAXEffectObservation.swift` | `MacAXEffectObserverSource`: Payload-free signals; bounded waits and lane-owned cleanup |
| `MacAXElementSource.swift` | Read-only AX contracts preserve gaps and observation-bound focus |
| `MacAXExecutionLane.swift` | Dedicated Accessibility execution thread, run loop and result crossing |
| `MacAXQuery.swift` | Passive, bounded part AX query over the shared strict walk and redacted legend |
| `MacAXRead.swift` | One AX read epoch with root, focus and observed window identity |
| `MacAXTargets.swift` | Own AX process wait targets and renderer readiness |
| `MacAXValues.swift` | AX identity, geometry, bounded read evidence and shared window inventory |
| `MacAccessibilityActuator.swift` | Requested AX mutation only; unsupported outcomes stop without substitution |
| `MacAccessibilityReader.swift` | MacAccessibilityReader strict bounded AX tree walk, traversal limits and cut evidence |
| `MacActClosedLoop+EffectDifferences.swift` | `MacActClosedLoop`, `diff`: Redacted diff and target-owned press evidence |
| `MacActClosedLoop+EffectVerification.swift` | Compare intended effects and adjudicate checked action evidence |
| `MacActClosedLoop+SecureInput.swift` | Secure field and active secure-input refusals |
| `MacActClosedLoop.swift` | Closed-loop Mac read identity, focus gates, wait evidence and modal targeting |
| `MacActReceiptRendering.swift` | `MacActReceiptRendering` enum; `actedReadout`, `actedElementJSON` |
| `MacActScrollDirection.swift` | Closed-loop Mac scroll direction vocabulary |
| `MacActSerial.swift` | `MacActSerial`: FIFO acts/watch hands; release held input on transfer and pass raced slots |
| `MacActVerb.swift` | Closed-loop Mac action verb vocabulary |
| `MacAppActGate.swift` | Saved Write switches govern all acts; retain target/authority failures without cold-index waits |
| `MacAppAnatomy+AppIntents.swift` | Read checked App Intents metadata and localization |
| `MacAppAnatomy+Scripting.swift` | Read and render a bounded app scripting dictionary |
| `MacAppAnatomy.swift` | Select an installed app and inspect its checked bundle metadata without launching |
| `MacAppIndex.swift` | Resident Spotlight snapshots retain row/directory gaps; initial reads await gather, failure or shutdown |
| `MacAppMaps.swift` | `MacAppMapStore`: Verified control maps; scoped press evidence; checked reads/flushes |
| `MacAppSourceEvents.swift` | Descendant AX notifications and coalesced reads retain coverage gaps; bounded content-stall signals |
| `MacAppWindowText.swift` | `MacAppWindowText`: On-device window OCR; retain only redacted text/positions |
| `MacAppWord.swift` | Event-paced effect settlement, off-lane app admission and payload-free mac.settled receipts |
| `MacApplications.swift` | Checked Mac application launch, activation, quit and installed app lookup |
| `MacAttentionActionPermission.swift` | Mac attention authority verdict for an action |
| `MacAttentionEvents.swift` | Passive input/scene events retain provenance; coalescing never delays synchronous takeover |
| `MacAttentionSessionStore.swift` | Mac driver and attention session authority, observation and takeover |
| `MacAttentionSnapshot.swift` | Bounded Mac attention session readout |
| `MacBackgroundSight.swift` | `MacBackgroundSight.resolve`: Exact identities precede partial names; preserve ambiguity and source failures |
| `MacBodyNerve.swift` | Shared Mac workspace edges, foreground focus and intervention attribution |
| `MacChromiumAccessibility.swift` | Renderer identity and activation; descendant events wake async content judging; synchronous reads never sleep |
| `MacClipboard.swift` | Permission-bound pasteboard reads and writes, bounded redacted text and metadata-only copy observations |
| `MacControlActionRoutes+PlatformPolicy.swift` | checked Trust policy provider |
| `MacControlActionRoutes.swift` | Canonical MacControlResult dispatch receipts and bridge action paths |
| `MacControlContracts.swift` | `MacControlResult`, `MacControlClient`, `MacMotorCount`: Dispatch receipts and policy categories |
| `MacControlInFlightExecution.swift` | One stored Mac execution's response signal, cancellation and actual exit |
| `MacControlInFlightRegistry.swift` | Keyed ownership of in-flight stored Mac executions |
| `MacControlOperationStore.swift` | `MacControlOperationStore`: Payload-free lifecycle, recovery admission and cancellation |
| `MacControlReceiptOutcome.swift` | Project operation and verification status into a Mac receipt outcome |
| `MacControlSensitivePathFence.swift` | `MacControlSensitivePathFence`: Protect data, OS/store mutation and parent paths without widening read fences |
| `MacCrossAppDrag.swift` | Match drag destinations and project release and obstruction evidence |
| `MacDocumentRead.swift` | `MacDocumentRead`: Bounded extraction, accumulation and observed scroll restoration |
| `MacDocumentReadTakeover.swift` | `MacDocumentReadTakeover.mark`: Physical takeover blocks later read-scroll emissions |
| `MacDriverBinding.swift` | Mac driver binding, revocation and held input settlement |
| `MacFileAccess.swift` | `FileBytes`, `MacFileText`: Checked regular-file IO and lossless bounded text windows |
| `MacFourVerbs+Act.swift` | `MacFourVerbs`, `act`, `actHoldingSerial`, `addAttention`: Deadline-bound named acts, repetition and effect receipts; the act held under the act serial is its own stage |
| `MacFourVerbs+AppMap.swift` | `MacFourVerbs`: Verified chrome maps and control-scoped pointer evidence; fresh identity remains required |
| `MacFourVerbs+Batches.swift` | `MacFourVerbs`: Live ordered selections, complete step digests and stop settlement |
| `MacFourVerbs+CrossAppDrag.swift` | Settle a drag against two checked application anchors |
| `MacFourVerbs+Foreground.swift` | `MacFourVerbs`, `FrontExpectation`, `actBroughtForward`, `settlementDispatch`, `missBeforeRaise` |
| `MacFourVerbs+MenuCommands.swift` | `MacFourVerbs`: Menu/popup actions retain ambiguity, effect verification and read failures |
| `MacFourVerbs+Navigation.swift` | `MacFourVerbs`: Launch Services recipient landing; event-judged sight when arrival is unconfirmed |
| `MacFourVerbs+Observation.swift` | `MacFourVerbs`, `screen`, `observedReply`, `visible`, `appBehindMe` |
| `MacFourVerbs+PerceptionSupport.swift` | `MacFourVerbs`: shared rendering/targeting `partition` and `supplementalDuplicateIndex` |
| `MacFourVerbs+PhysicalActions.swift` | `MacFourVerbs`: Shared name/image gestures retain focus and capture identity |
| `MacFourVerbs+ScreenFusion.swift` | Call-local AX/pixel fusion binds window identity, targets and read gaps; empty looks grant no act window; `sight` runs in stages over one call's `SightState` |
| `MacFourVerbs+ScreenPresentation.swift` | `MacFourVerbs`: supplemental AX native-page merge, `zoom`, `parseVerb`, `isRightClick` |
| `MacFourVerbs+ScreenWatch.swift` | Open a watch from the exact window admitted by sight |
| `MacFourVerbs+SemanticAct.swift` | `MacFourVerbs.actOnce`, `ActOnce`, `admitActOnce`: Fresh-name transactions preserve key intent, focus typing and current-content scroll; the act's outline over its admission, sight (`MacSemanticAct+Resolve.swift`) and hit (`MacSemanticAct+Hit.swift`) stages, and the state they share |
| `MacFourVerbs+SemanticExecution.swift` | Shared semantic/physical execution; uncertain delivered text remains unverified with a pixel-look remedy |
| `MacFourVerbs+SemanticHit.swift` | `MacFourVerbs`: `actOnHit`, `hitRefusal`, `hitRoute`, `dispatchHit`, `hitFailed`, `hitLanded` (one resolved candidate: admission, pointer/wheel/supplemental/popup routes, the closed-loop dispatch with one same-window second look, and the receipt naming what was actually acted on) |
| `MacFourVerbs+SemanticResolution.swift` | `MacFourVerbs`: `typeWithoutTarget`, `sightAndResolve`, `noMatchReply`, `ambiguousReply` (a named act's sight: targetless typing at focus, the fresh read held to its window, name resolution with motion samples, live-checked memory and bare fields; no match and ambiguity answer without acting) |
| `MacFourVerbs+TargetResolution.swift` | `MacFourVerbs`: Exact names, ordinals and visible main-content scroll targets |
| `MacFourVerbs+Wait.swift` | `MacFourVerbs.wait`: Required AX/app signals, bounded text rechecks and settling within one deadline |
| `MacFourVerbs+WorkspaceControl.swift` | `MacFourVerbs`: One verb vocabulary and exact frame/handle admission with canonical effects |
| `MacFourVerbs.swift` | MacFourVerbs host, observation binding and four-verb contracts |
| `MacFourVerbsContracts.swift` | `MacFourVerbsSupplementalTarget`, `MacFourVerbsSupplement`, `MacFourVerbsSupplementalPerceptionSource`; four verbs dispatch through `MacControlClient`; permissionRemedy is the shared macOS grant remedy builder consumed by SystemPermissionPreflight and lower-level MacControl producers |
| `MacHandRepertoire.swift` | `MacHandRepertoire`: Bounded gestures with interpolated drags, balanced holds and residual releases |
| `MacImageCapture+Provenance.swift` | Build image provenance and check captured target identity |
| `MacImageCapture.swift` | Immutable captured image provenance and point targets |
| `MacImageFrames.swift` | Hold image geometry by image and session identity |
| `MacInjectionApprovalDigest.swift` | Digest the redacted Mac operation shown for approval |
| `MacInjectionCapability.swift` | Expiring, body-bound single-use Mac injection authority |
| `MacInjectionCapabilityLedger.swift` | Consume an expiring Mac injection capability at most once |
| `MacInjectionSecretVault.swift` | Short-lived secret storage for approved Mac operations |
| `MacInputEvents.swift` | Per-event driver and target Write checks; reading and held-input release remain available |
| `MacInputRouting.swift` | Epoch-bound face input identity; posts once through the windows that stepped aside |
| `MacIntegrationPermissionStore.swift` | Checked, flocked consent; complete supported axes; explicit OFF fences Full Mac |
| `MacIntegrationPermissions.swift` | Integration identity, consent values and mutation provenance; persisted integration IDs are stable |
| `MacKeyboard.swift` | `MacKeyModifiers`, `MacKeyChord`, `MacKeySyntax`, `MacKeyEvent`, `MacSecureEventInput`: Layout and secure-input rules |
| `MacLookCompileCaps.swift` | AX walk and perception compile bounds |
| `MacLookFrame.swift` | Retained percept, screen context and identity evidence |
| `MacLookFrameEntry.swift` | Retained AX control identity and redacted pre-action evidence |
| `MacLookFrameStore.swift` | Publish, resolve and expire Mac look frames by source |
| `MacLookPercept.swift` | Immutable semantic percept, handle and readout vocabulary |
| `MacLookReadoutRecord.swift` | Retained screen readout identity and redacted text |
| `MacLookScope.swift` | Mac look scope and parser |
| `MacMenuBar.swift` | Scoped AX gaps; exact-branch press discovery retains siblings; normalized paths and choices share identity |
| `MacNativeActionFailure.swift` | Typed native Accessibility action failure and refusal |
| `MacNotificationDelivery.swift` | `NotificationPostReceipt`, `NotificationPosting`: Acceptance evidence never proves observed delivery |
| `MacObservationMode.swift` | Interactive and passive Mac observation modes |
| `MacOperationContext.swift` | Stack-local Mac operation context and scoped refinements |
| `MacPerceptionCompiler+Frames.swift` | Compile redacted snapshot text by AX path |
| `MacPerceptionCompiler.swift` | `MacPerceptionCompiler`: One AX snapshot supplies graded, redacted perception and stable target handles; its compile runs in stages over one `PerceptCompilation` |
| `MacPersonInput.swift` | `MacPersonInput`, `observeReturn`, `NativeAgentMacEventIdentity`, `ScriptedInputSources` |
| `MacPointer.swift` | `MacMouseEvent`, `MacScrollEvent`, `AgentPointerHold`: Input-owned pointer holds restore the user's cursor |
| `MacPointerObservation.swift` | `MacPointerPosition`, `MacRegionAim`: Actual cursor and clear-region aim; unknown never invents origin |
| `MacSavePanelPlacement.swift` | Event-ordered Go-to-folder sheet, focused-field delivery and native directory URL proof |
| `MacScreenCaptureDisplaySelection.swift` | Select a display against logical capture bounds |
| `MacScreenCaptureSource.swift` | Mac screen capture scope, image and failure contracts |
| `MacScreenCaptureWindowSelection.swift` | Exact captured window identity selection |
| `MacScreenImageRenderer.swift` | Screen image renderer port and image-pixel marker placement |
| `MacScreenPageCompiler.swift` | Structural AX reading order, scoped alias folding, whole sentences, secret redaction and exact related actions; one `PageCompilation` holds a compile's indexes and output across its stages |
| `MacScreenReadiness.swift` | Session readiness; event-judged automatic screen wake and caller-requested explicit settling |
| `MacScreenRender.swift` | `MacScreenText`, `MacScreenRender`: Shared semantic/pixel formatting retains compiler redaction |
| `MacScreenViewBuilder.swift` | View and mark construction from captured geometry and accessibility |
| `MacScreenViewGeometry.swift` | Translate between logical screen and captured pixel coordinates |
| `MacScreenViewMark.swift` | Captured AX mark identity, geometry and redacted output |
| `MacScreenViewResultRedaction.swift` | Persisted result previews omit image payloads |
| `MacScreenViewSnapshot.swift` | One fused view's captured marks, text and image geometry |
| `MacScreenViewStore.swift` | Publish and resolve the latest fused Mac screen view |
| `MacScreenViewTextRedaction+Masks.swift` | Inspect native AX fields and establish checked secret-mask coverage |
| `MacScreenViewTextRedaction+SecretShapes.swift` | Recognize opaque tokens, verification codes, cards and secret phrases |
| `MacScreenViewTextRedaction.swift` | Shared AX field, legend and caption redaction decisions |
| `MacScreenWatch+Capture.swift` | `MacScreenWatch`: Exact capture with complete secret masks; inspect the newest pending frame even when static |
| `MacScreenWatch+FrameQueries.swift` | `MacScreenWatch.read`: Exact-frame pixel/text queries require current watch and secret verdicts |
| `MacScreenWatch+Hands.swift` | `MacScreenWatch.hand`: Watch-owned input, per-event authority, exact-window and secret drag checks |
| `MacScreenWatch.swift` | Window watch capture, checked frame delivery and held-turn settlement |
| `MacSnapshotUnavailable.swift` | Return an unavailable screen snapshot's receipt without publishing |
| `MacTextRestore.swift` | Retained text and target handle for closed-loop restoration |
| `MacTransientMenus.swift` | Bounded near-focus menu reads retain scoped AX gaps and structure without widening window capture |
| `MacVisionTextGeometry.swift` | `VisionRect`, `VisionSize`, `VisionTextBox`; shared image-pixel OCR geometry |
| `MacVisionTextRedaction.swift` | `VisionTextRedaction`, `VisionRedactedText`: Shared OCR caption/proximity and overlap redaction |
| `MacVisualWindowRecord.swift` | Native window stacking, bounds and obstruction evidence |
| `MacWaitSignals.swift` | `MacWaitSignals`: Cancellable AX/app signal waits with owned observer lifetimes |
| `MacWorkContinuation.swift` | One request's bounded native takeover continuation |
| `OpenTarget.swift` | Open a resolved URL and retain its workspace receipt |
| `PersonPresence.swift` | One Mac/phone presence; phone departure arms physical return, missing evidence stays unknown |
| `ProcessExecution.swift` | `ProcessExecution`, `ProcessRunResult`, `ProcessRunCancellation`, `ProcessRunIOFailure`: Process lifecycle |
| `SwiftNativeMacControl+AXObservation.swift` | Anchored AX search retains optional-attribute and action-name gaps |
| `SwiftNativeMacControl+ActionTimeout.swift` | Mac control action response budgets |
| `SwiftNativeMacControl+Admission.swift` | Canonical desktop policy and input admission; passive observation carries no motor authority |
| `SwiftNativeMacControl+AnchoredAXSnapshot.swift` | Anchored AX snapshots and renderer-ready observation |
| `SwiftNativeMacControl+AppNavigation.swift` | Mac application and resolved URL navigation receipts |
| `SwiftNativeMacControl+AppleScript.swift` | Authorized AppleScript execution and effect receipts |
| `SwiftNativeMacControl+AttentionObservation.swift` | Bounded attention readout and observation continuity |
| `SwiftNativeMacControl+ClosedLoopAction.swift` | Run a Mac action through same-window admission and effect verification |
| `SwiftNativeMacControl+ClosedLoopAdmission.swift` | `SwiftNativeMacControl`: `parseActRequest`, `anchorActFrame`, `matchActWindow`, `readActIdentity`, `resolveActTarget`, `refreshActEntry` (the act's admission gates, in order: its fields, its recorded frame and process, the same window by persistent identity, a fresh identity read, the live target and its current rendered entry; each refuses before anything is touched) |
| `SwiftNativeMacControl+ClosedLoopEffect.swift` | `SwiftNativeMacControl`: `actEffectBaseline`, `installActObserver`, `actuateAct`, `settleActEffect`, `cleanupActText`, `composeActReceipt`, `reportActWithoutFrame`, `reportActFreshFrame` (baseline, observer, one forward actuation, event-paced verdict, and a text restore through ordinary act dispatch and receipt settlement) |
| `SwiftNativeMacControl+DirectInput.swift` | `SwiftNativeMacControl`: `handleKeystroke`, `handleClick` |
| `SwiftNativeMacControl+DocumentObservation.swift` | Document reading and screen text extraction within the existing observation; `MacScreenDocumentRead` carries one screen read from its first frame through the scroll to the report |
| `SwiftNativeMacControl+Factory.swift` | Assemble the native Mac control adapters and stores |
| `SwiftNativeMacControl+Files.swift` | Fenced Mac file reads, writes, listing, moves and trash |
| `SwiftNativeMacControl+FusedView.swift` | Anchor and capture a fused view and publish its exact-window evidence |
| `SwiftNativeMacControl+FusedViewRendering.swift` | Fuse image masks, retained text and encoded screen output |
| `SwiftNativeMacControl+HandEmission.swift` | Deliver hand events under driver and watched-window checks |
| `SwiftNativeMacControl+HandGestures.swift` | Plan, admit, emit and adjudicate a requested hand gesture |
| `SwiftNativeMacControl+MenusAndClipboard.swift` | `SwiftNativeMacControl`, `handleMenu`, `handleMenuPress` (stages `menuPressCommand`, `menuPressValidated` over one `MenuPressState`), `handleClipboardRead` |
| `SwiftNativeMacControl+NativeAction.swift` | `SwiftNativeMacControl.performAct`, `NativeActLedger`: Native actions share text/hand owners, exact resolved targets, per-event focus checks and effect verification; one act's ledger is read by its verb stages (pointer, dismiss, scroll) |
| `SwiftNativeMacControl+Notification.swift` | Notification posting through the app's injected banner exit with truthful unverified acceptance |
| `SwiftNativeMacControl+OperationReceipts.swift` | Stored Mac operation settlement, replay, timeout and cancellation receipts |
| `SwiftNativeMacControl+Perception.swift` | Checked shallow menus retain availability/coverage for native pages and windowless apps |
| `SwiftNativeMacControl+SemanticLook.swift` | Admit a semantic look and carry its anchored window through perception and rendering |
| `SwiftNativeMacControl+Settlement.swift` | Settlement retains output and unknown effects; refusal audit failures never invent acknowledgement |
| `SwiftNativeMacControl+Shell.swift` | Mac shell operation execution and bounded output receipt |
| `SwiftNativeMacControl+Spotlight.swift` | Bounded Spotlight file search and partial-result receipts |
| `SwiftNativeMacControl+TextAcknowledgment.swift` | Wait for focus and editable text delivery evidence |
| `SwiftNativeMacControl+TextEditing.swift` | `SwiftNativeMacControl.typeText` and its stages `typeTextAppending`, `typeTextContinuing`, `typeTextWithAXOrBackgroundKeys`, `typeTextWithKeys`: One writer; event-judged focus and selection acknowledgement |
| `SwiftNativeMacControl+Volume.swift` | Mac output volume changes and readback |
| `SwiftNativeMacControl.swift` | Mac control dispatch, admission, operation ownership and settlement |
| `SystemMacAXActSource+WindowActivation.swift` | `SystemMacAXActSource`: Window raise and activation observation off the AX lane |
| `SystemMacAXActSource.swift` | Scoped AX mutation handles, checked target resolution and native effect gates |
| `SystemMacAXElementSource+Attributes.swift` | Checked AX attributes, topology, masking and disclosure protection |
| `SystemMacAXElementSource.swift` | AX element identities, application and window selection, and child traversal |
| `SystemMacScreenCaptureSource.swift` | Bounded ScreenCaptureKit capture and callback settlement |
| `SystemMacVisualObstructionProbe.swift` | Window stacking, obstruction and hit evidence |
| `TrustedRemoteEffectNodes.swift` | Provisioned SSH nodes retain bounded settlement evidence without claiming remote cancellation |
| `Turn+Mac.swift` | Per-turn Mac continuation, authority and operation context projection |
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

#### MacIntegration

Directory: `Modules/NativeAgentCore/Sources/MacNerves/MacIntegration/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/MacIntegration/ -->
| File | Owns |
|---|---|
| `MacAppleScriptBridge+Runtime.swift` | `MacAppleScriptBridge.clampedInt`: shared integer argument bounds |
| `MacAppleScriptBridge.swift` | integration executor namespace; OSA remains in AppleScriptExecution |
| `MacAssistantStatus.swift` | MacAssistantStatusClient readiness composition, access and watch readouts from the Mac watch catalog |
| `MacContactsExecutor.swift` | `CNContactStore`: checked Contacts reads and labeled mutations |
| `MacLocationReader.swift` | Held fixes; requests settle on CoreLocation callbacks or cancellation; Location Services answers a waiting call |
| `MailReadLocator.swift` | `MailReadLocator` |
| `SystemPermissionPreflight.swift` | Observed OS grants, request admission and one capability vocabulary for permission cards |
<!-- END GENERATED BLUEPRINT -->

#### Research

Directory: `Modules/NativeAgentCore/Sources/MacNerves/Research/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/Research/ -->
| File | Owns |
|---|---|
| `BoundedResearchDownload.swift` | `BoundedResearchDownload`: bound bytes before appending |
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
| `SwiftNativeResearchClient+Autodetect.swift` | Checked setup discovery; candidate gaps stay local |
| `SwiftNativeResearchClient+ReceiptRetention.swift` | Checked receipt retention preserves completed fetches |
| `SwiftNativeResearchClient+SearchFetch.swift` | Checked web search, HTTP fetch and document extraction |
| `SwiftNativeResearchClient.swift` | Research transports, configuration root and retained-read state |
| `SystemDockerPSExecutor.swift` | Local Docker inventory, startup and SearXNG service setup |
| `URLSessionResearchHTTPClient.swift` | Bounded research HTTP downloads and cancellation |
| `WebSearchRoutes.swift` | `WebSearchRoutes`: checked SearXNG results and setup failures |
<!-- END GENERATED BLUEPRINT -->

#### ScreenVision

Directory: `Modules/NativeAgentCore/Sources/MacNerves/ScreenVision/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MacNerves/ScreenVision/ -->
| File | Owns |
|---|---|
| `NativeScreenCapture.swift` | Screen vision owner; NativeScreenCapture encoding and capture error mapping |
<!-- END GENERATED BLUEPRINT -->

### ProviderRouting

Directories: `Modules/NativeAgentCore/Sources/ProviderRouting/ProviderRouting/`
and `Modules/NativeAgentCore/Sources/ProviderRouting/ToolWire/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/ProviderRouting/ProviderRouting/ Modules/NativeAgentCore/Sources/ProviderRouting/ToolWire/ -->
| File | Owns |
|---|---|
| `AmazonBedrockTransport.swift` | `AmazonBedrockTransport`: bearer-key Chat Completions and native streamed tools for Amazon Ergo |
| `AnthropicMessagesWire+Decoding.swift` | Anthropic native and marker message stream consumption |
| `AnthropicMessagesWire.swift` | Anthropic Messages request and native or marker payload |
| `AnthropicOAuthTransport+RequestBody.swift` | `AnthropicOAuthTransport`, `ephemeralCacheControl`, `currentTurnUserIndex` |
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
| `ChatGPTAccountModelRefresh.swift` | `ChatGPTAccountModelRefresh`: account discovery outside dispatch; says when it cannot ask |
| `ChatGPTTransport+CredentialRenewal.swift` | ChatGPT credential discovery, CLI-owned sessions and account-bound renewal |
| `ChatGPTTransport+CredentialStorage.swift` | ChatGPTTransport pinned auth source, sign-in consent, checked auth storage, child mirroring and account evidence |
| `ChatGPTTransport+ResponsesBody.swift` | ChatGPTTransport Responses wire body, structured input roles and native tool encoding |
| `ChatGPTTransport+ResponsesDecoding.swift` | `ChatGPTTransport`: `consumeResponsesStream`, `incompleteReasonText`, `incompleteNote` |
| `ChatGPTTransport.swift` | ChatGPT OAuth request/stream/error execution with conversation or stable workshop-surface cache routing |
| `ChatReasoningReplay.swift` | Admitted reasoning profile and call-bound reasoning replay |
| `CodexAccountModelCatalog.swift` | `CodexAccountModelCatalog`, `load`, `matchingModels`, `codex.model_catalog:<file path>` |
| `CodexExecutable.swift` | `CodexExecutable`: shared executable selection |
| `CodexOAuthAccessContext.swift` | Checked Codex OAuth access identity and stable re-sign-in-required exhaustion marker |
| `ConversationPrefixTelemetrySink.swift` | Call-owned prefix measurement and tool weight publication |
| `ConversationPrefixTelemetrySnapshot.swift` | Bounded conversation-prefix receipt with digests and redacted previews |
| `FirstPartyModelCatalog.swift` | `FirstPartyModelCatalog`: shipped floor rows, route contracts, effective lookups and one output allowance |
| `FirstPartyModelDiscovery+Contracts.swift` | Exact first-party model descriptors, date normalization and sibling rules |
| `FirstPartyModelDiscovery+Fetching.swift` | First-party model endpoint requests, checked decoding and offered-list ordering |
| `FirstPartyModelDiscovery.swift` | Credential-bound first-party model list publication, freshness and cache decoding |
| `GoogleTransport.swift` | `GoogleTransport`: Gemini API-key Chat Completions with tool-call signatures carried across tool loops |
| `HTTPProviderProfile.swift` | Provider HTTP profile and connection failure mapping |
| `HTTPStreamTransport.swift` | Shared provider HTTP request, bounded diagnostics and stream settlement |
| `Keyring+Grants.swift` | Destination-bound secret grants, invalidation, renewal and revocation |
| `LLMCacheMarker.swift` | Provider prompt cache marker facts |
| `LLMCall+PrefixTelemetry.swift` | Call slots for prefix telemetry and Anthropic cache reuse |
| `LLMCall+SentCredential.swift` | Call-owned slot for credential evidence |
| `LLMCallTelemetry.swift` | `LLMCallTraceRecorder`, `spent`: one receipt per request; partial output settles |
| `LLMClient+CodexAdapter.swift` | `CodexProcess`: one process lifecycle; strict UTF-8 pipes |
| `LLMCredentialResolver.swift` | Checked provider API-key configuration and Keychain references |
| `LLMError.swift` | Provider routing, credential and stream failures |
| `LLMMessageStreamEvent+Collection.swift` | Whole-reply collection and stream settlement |
| `LLMMessagesStreamKind.swift` | Call-scoped message delivery kind |
| `LLMProviderStatusFeed.swift` | checked, credential-bound observation |
| `LLMToolSchema+WireEncoding.swift` | Checked provider tool schema parameters |
| `LLMTransport.swift` | Checked provider transport request and message-stream contract |
| `LLMUsage.swift` | Provider usage parsing, counter semantics, streaming accumulation and saturating logical input totals |
| `ModelCatalogCache.swift` | Credential-bound catalog reads, route-supplied credentials and explicitly refreshed, ordered publication |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for ProviderRouting diagnostics |
| `MoonshotModelCatalog.swift` | `MoonshotModelCatalog`: authenticated model discovery |
| `MoonshotTransport.swift` | `MoonshotTransport`: structured Chat Completions, vision/SSE and Kimi reasoning state across tool loops |
| `NativeOAuthCallbackPolicy.swift` | NativeOAuthFlow callback query parsing, provider errors and exact state validation |
| `NativeOAuthFlow+Configs.swift` | ProviderOAuthConfig owns provider client identities and token endpoints; buildAuthURL, exchangeCode |
| `NativeOAuthFlow+InlineSetupFeedback.swift` | Redacted OAuth inline setup outcome and failure feedback |
| `NativeOAuthFlow+Loopback.swift` | `NativeOAuthFlow`: `startOpenAILoopbackFlow`, `callbackPageMessage` |
| `NativeOAuthFlow+SecretGrants.swift` | Pasted-secret grants and interactive Keyring sign-in |
| `NativeOAuthFlow+TokenStatus.swift` | Adapter-owned sign-in verdicts and off-UI credential deletion, CLI consent and confirmed repair |
| `NativeOAuthFlow+XAI.swift` | `NativeOAuthFlow`: `startXAIOAuthFlow` |
| `NativeOAuthFlow.swift` | Checked sign-in ownership and setup-token persistence off the UI actor; browser presentation uses its platform port |
| `NativeOAuthLoopbackCallbackServer.swift` | callback-owned wait; cancellation closes blocking socket I/O on Dispatch |
| `NativeOAuthPlatformPort.swift` | `NativeOAuthPlatformPort`, `runAuthSession`, `isCanceledLogin`, `makeLoopbackSession`, `openBrowser`, `runLoopbackAuthSession` |
| `OAuthCredentialDecoding.swift` | Shared JWT payload and OAuth expiry decoding; `OAuthRefreshBinding`: account identity and refresh continuity |
| `OAuthCredentialHealth.swift` | Secret-free maintenance projection of adapter-owned expiry, refresh binding and readiness verdicts |
| `OAuthGrantOperations.swift` | Redirect-refusing grants, checked token replies and server-paced device authorization |
| `OAuthLoopbackCallbackPolicy.swift` | `OAuthLoopbackCallbackPolicy` enum; `callbackMatchesState`, `validCallbackURL` |
| `OAuthTokenManager.swift` | Credential-scoped renewal, account-bound exchange and compare-and-save |
| `OpenAIExecutionControls.swift` | `OpenAIExecutionControls`: route-owned controls |
| `OpenAITransport.swift` | `OpenAITransport`: checked API transport and message encoding |
| `OpenRouterModelCatalog.swift` | `OpenRouterModelCatalog`: live-backed membership and controls |
| `OpenRouterTransport.swift` | `OpenRouterTransport`: gateway-owned model transport |
| `PKCE.swift` | PKCE verifier and SHA-256 challenge generation |
| `Provider.swift` | Saved provider record and checked coding |
| `ProviderAPIKeyStore.swift` | Provider reference/string validation; byte insertion, readback and deletion delegate to DeviceSecretKeychain |
| `ProviderCatalogSnapshot+ProbeModel.swift` | Choose an available model from a checked probe catalog |
| `ProviderCatalogSnapshot.swift` | Checked provider account catalog and offered models |
| `ProviderErrorBodyDrain.swift` | Error diagnostics settled by body EOF, read error, byte cap or cancellation |
| `ProviderFailure.swift` | Typed provider diagnostics, failure classification and work evidence |
| `ProviderGroupWriteFailure.swift` | Provider group write failure and projection state |
| `ProviderGroupWriteResult.swift` | Committed provider group write receipt |
| `ProviderHTTP.swift` | Shared provider URLSession configuration |
| `ProviderModelChoice.swift` | Provider model, effort and tier admission |
| `ProviderOutputDiagnostics.swift` | Redacted provider-output diagnostics and checked retention |
| `ProviderReasoningSelection.swift` | Preserves an explicit effort or the row's declared default; capability admission belongs to routing |
| `ProviderRecovery.swift` | Turn-owned provider reconnect allowance and server-directed waits |
| `ProviderRecoveryPolicy.swift` | `ProviderRecoveryPolicy`: typed failure classification and descriptions |
| `ProviderRegistry.swift` | Provider transport profiles and root-bound adapter construction |
| `ProviderReplyWork.swift` | ProviderReplyWork and its LLMCall slot own transport cancellation and draining |
| `ProviderRoutingError.swift` | Provider routing and configuration failures |
| `ProviderRoutingSnapshot+Admission.swift` | Admit a turn against one provider routing snapshot |
| `ProviderRoutingSnapshot+UnusablePicks.swift` | Read the refusal for a saved provider selection |
| `ProviderRoutingSurfaceLookup.swift` | Routing surface and preference vocabulary and normalized surface lookup |
| `ProviderStateValidation.swift` | `ProviderStateValidation` enum; `dataIfPresent`, `credential` |
| `ProviderStreamGuard.swift` | Guarded provider stream lifetime and reconnect settlement |
| `ProviderStreamGuardConfig.swift` | Provider recovery and stream limits from the environment |
| `ProviderStreamInput.swift` | Provider message request input and call context |
| `ProviderSurfaceGroups+Lookup.swift` | Find routing groups and member surfaces |
| `ProviderSurfaceRowSet+Matching.swift` | Match stored provider settings to current routing surfaces |
| `ProviderToolCapability+Profile.swift` | Checked provider tool-wire selection |
| `ProviderToolCapability.swift` | `ProviderToolCapability`: adapter-declared wire grammar |
| `ProviderVitalsSensor.swift` | `ProviderVitalsSensor`: passive bounded lifecycle evidence |
| `ProviderWire+JSON.swift` | Checked provider JSON and shared tool-result encoding |
| `ProviderWire.swift` | Provider HTTP byte transfer, request receipts and response lifetime |
| `ProviderWireCodec.swift` | Streaming wire codec, provider events and reply stream |
| `RequestPrefixReceipt.swift` | `RequestPrefixReceipt`: hash exact bytes without retaining prompt text |
| `ResponsesWire.swift` | Responses request and stream decoder binding |
| `SentConversation.swift` | `SentConversation`: the request a whole-request cache holds, sent back as the start of the next one |
| `SentCredential.swift` | Fingerprint evidence for the credential actually sent on a call |
| `SwiftNativeLLMClient+Assembly.swift` | Resident provider assembly and explicit alternate-root refusal |
| `SwiftNativeLLMClient.swift` | Checked provider request admission, dispatch and lifecycle receipts |
| `SwiftNativeProviderRouting+Admission.swift` | Checked turn admission through the provider routing owner |
| `SwiftNativeProviderRouting+Configuration.swift` | Byte-checked provider configuration decode under the writer's lock with fresh credential/readiness facts |
| `SwiftNativeProviderRouting+ConnectionProbe.swift` | Native connection-probe capability, execution and evidence |
| `SwiftNativeProviderRouting+OAuthAdmission.swift` | Observed OAuth credential admission and expiry interpretation |
| `SwiftNativeProviderRouting+Readiness.swift` | SwiftNativeProviderRouting credential readiness, catalog availability and model selection verdicts |
| `SwiftNativeProviderRouting+RouteDerivation.swift` | SwiftNativeProviderRouting effective route derivation, provider accounts and context limits |
| `SwiftNativeProviderRouting+Selection.swift` | SwiftNativeProviderRouting picker inventory, selection writes and projection settlement |
| `SwiftNativeProviderRouting+Values.swift` | checked scalar vocabulary; no inferred controls |
| `SwiftNativeProviderRouting.swift` | SwiftNativeProviderRouting checked picker state, routing snapshots and reconstruction |
| `ToolCallReplayLedger.swift` | Bounded provider replay ledger keyed by tool call ID |
| `ToolContractWeight.swift` | Measure request tool schema bytes |
| `Turn+Provider.swift` | `Turn` part ProviderRouting owns: the per-turn provider/model choice |
| `TurnRouteAdmission.swift` | Admitted model, account, effort and tier for one turn |
| `XAIOAuthCredentialStore.swift` | Locked xAI token storage, immutable Keychain references, refresh reads and sign-out cleanup |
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
| `AgentLineProcess.swift` | `AgentLineProcess`: one approved program speaking line-delimited JSON over stdio, in its own process group |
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
| `ChatTurnExecution.swift` | `ChatTurnExecution` class; `keepCapabilityNote` |
| `ChatTurnRuntimeContext.swift` | The provider route and model held by the active turn |
| `CodexCompletionTranscriptBinding.swift` | Durable delivery, request digest and model binding for a Codex completion |
| `EphemeralToolTurnIncomplete.swift` | Incomplete ephemeral turn outcome with its retained reply |
| `MacIntegrationToolBridge.swift` | Injected Mac port for calendar, reminders, notifications, contacts, Spotlight and scheduling |
| `NonBlockingApprovalFiler.swift` | Approval filing port for transports that keep receiving while a decision is pending |
| `PeerDataTaint.swift` | `PeerDataTaint`; `mark`; `elevate`; `steer` |
| `PreApprovalToolValidating.swift` | Preapproval argument checks and card reason disclosure |
| `PureToolArgumentValidating.swift` | Execution-parser preflight port without I/O |
| `ReplyChoices.swift` | Reply paths selected across a turn and its nested calls |
| `ToolDispatchClient.swift` | Tool dispatch, admitted execution and offered tool catalogs |
| `ToolDispatchRecord.swift` | `ToolDispatchRecord`; Pre-execution call identity |
| `ToolNotRunStatus.swift` | Tool refusal and approval outcomes projected into result status and detail |
| `Turn+Contracts.swift` | `Turn` holds admission, execution, sinks and sticky message-decision call evidence; `TurnRows` owns rows |
| `Turn+ToolNotices.swift` | A turn's explicit notice sink; no ambient notice route |
| `TurnEnvelope.swift` | Turn provenance, transport-bound delivery and persisted attribution |
<!-- END GENERATED BLUEPRINT -->

#### CognitiveSubstrate

Directory: `Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/ -->
| File | Owns |
|---|---|
| `CognitionAtTurn.swift` | Fixed-time cognition, body posture and turn presentation |
| `CognitiveAffectState+Payload.swift` | Checked affect and named-feeling payload codec |
| `CognitiveAffectState.swift` | Affect state and named feelings held across turns |
| `CognitiveArtifactCodec.swift` | Checked encoding and decoding of cognitive artifacts |
| `CognitiveAttentionSignals.swift` | Attention cues, candidate scores and token budgets |
| `CognitiveCapsule.swift` | Prompt capsule, pinned request, felt frame and sleep or dream evidence |
| `CognitiveCare.swift` | Care stance, relationships, depth and bounded story; durable merge links retain movement evidence |
| `CognitiveCareJudgment.swift` | Decodes checked care judgments and grounds them in presented cares |
| `CognitiveCareLine.swift` | Presented care and exact judgment identity |
| `CognitiveCareMigration.swift` | Persisted care seed and import marker fields |
| `CognitiveCareNotSaved.swift` | Care persistence failure and affected identities |
| `CognitiveCareProvenance.swift` | Trusted care speaker evidence and normalized principal keys |
| `CognitiveConfiguration.swift` | `CognitiveConfiguration`: cognition settings, Observatory availability and reflection spend ceilings |
| `CognitiveDevelopmentalTimelineEvent+Payload.swift` | Checked developmental timeline payload codec |
| `CognitiveEpisodeReference+Payload.swift` | Checked episodic reference payload codec |
| `CognitiveEpisodeReplay.swift` | Episode, schema proposal, developmental timeline and dream/REM replay values |
| `CognitiveEvent+Session.swift` | Cognitive event session identity from its metadata |
| `CognitiveEvent.swift` | `CognitiveEvent`: typed observations, turn kinds and mechanical-row metadata |
| `CognitiveLivedMoment.swift` | `CognitiveLivedMoment` journal; `LivedMomentDoor` records before folding |
| `CognitiveMetadataSignals.swift` | `CognitiveMetadataSignals` enum; `stringSignals` |
| `CognitiveModels.swift` | `CognitiveNode`, snapshots and `CognitiveFrozenRead`: bounded state and health |
| `CognitiveNode+Session.swift` | Cognitive node session identity from its metadata |
| `CognitivePreparedCapsule.swift` | Prepared capsule and its presentation commit |
| `CognitiveReflection.swift` | Captured reflection provenance, judgment, request, receipts and observatory values |
| `CognitiveReflectionReceipt+Payload.swift` | Checked reflection receipt payload codec |
| `CognitiveRuntimeProviding.swift` | Runtime port for attention, prepared cognition and turn presentation |
| `CognitiveSQLiteStore+LivedMoments.swift` | `CognitiveSQLiteStore`: checked `lived_moments` journal and settlement |
| `CognitiveSQLiteStore+Reads.swift` | `CognitiveSQLiteStore`: `loadRestoreBundle`, `loadReceiptRecords` |
| `CognitiveSQLiteStore.swift` | `CognitiveSQLiteStore`, `backupForDoctor`, `commitMaintenance`: checked storage |
| `CognitiveSchemaProposal+Payload.swift` | Checked cognitive schema proposal payload codec |
| `CognitiveSelfKnowledge.swift` | Evidence-linked nightly self reading; cached, epoch-checked atomic mind/self.json |
| `CognitiveSubstrate+Affect.swift` | `CognitiveSubstrate`: `canonicalAffectProjection`, `decayAffectInMemory`, `applyAffectFromEvent` |
| `CognitiveSubstrate+Attention.swift` | Checked care identity, atomic worth landing, drive claims and returns |
| `CognitiveSubstrate+AttentionSignals.swift` | `CognitiveSubstrate.makeAttentionSignals`: bounded resident attention |
| `CognitiveSubstrate+Capsule.swift` | `CognitiveSubstrate`: frozen cues, shared presence and presentation commits |
| `CognitiveSubstrate+CapsuleCadence.swift` | `CognitiveSubstrate`: fingerprint cadence and the Since gap cue |
| `CognitiveSubstrate+CapsuleFeltSignals.swift` | `CognitiveSubstrate`: felt contributors, exchange-care objects, and ambivalence |
| `CognitiveSubstrate+CapsuleSoundEcho.swift` | `CognitiveSubstrate`: `soundEchoRegisterScore`, `soundEchoLandingFactor`, `soundEchoShouldSpeak` |
| `CognitiveSubstrate+Cares.swift` | Presented cares, provenance-gated care judgments and durable merges |
| `CognitiveSubstrate+CaresEstablishment.swift` | Establishes initial cares and imports retired standing-view and thought-seed rows |
| `CognitiveSubstrate+CaresMind.swift` | `CognitiveSubstrate`: care pressure, meaning comparisons, the stories attention reads and the hour's wondering |
| `CognitiveSubstrate+CaresNight.swift` | `CognitiveSubstrate`: checked nightly care/self settlement and pure previews |
| `CognitiveSubstrate+CaresSettlement.swift` | Shared care answers, stance and complete-link merge transformations |
| `CognitiveSubstrate+CaringAppraisal.swift` | `CaringAppraisalRequest`: caring judgment and distinctness contracts |
| `CognitiveSubstrate+CaringEvent.swift` | `CognitiveSubstrate`: provenance-gated caring and encounter accounting |
| `CognitiveSubstrate+Continuity.swift` | `CognitiveSubstrate`: dream and gap candidates for the single felt slot |
| `CognitiveSubstrate+ConversationalAppraisal.swift` | `CognitiveSubstrate`: phrase appraisal, provenance and completions |
| `CognitiveSubstrate+DreamResidue.swift` | `CognitiveSubstrate`, `CognitiveDreamResidue`: durable night claims |
| `CognitiveSubstrate+FeltFingerprint.swift` | `CognitiveSubstrate` felt fingerprint: graded live feeling words and capsule line composition |
| `CognitiveSubstrate+FeltOrigins.swift` | `CognitiveSubstrate.feltDayOrigins`: shared felt-day provenance |
| `CognitiveSubstrate+GrowthWeek.swift` | `growthWeek`: frozen evidence for `growth-week.js` |
| `CognitiveSubstrate+Ingest.swift` | `CognitiveSubstrate`: `ingest`, `ingestResident`, `reconsolidateCompletion` |
| `CognitiveSubstrate+InnerState.swift` | `CognitiveSubstrate.innerStateReading`: bounded mind/body introspection |
| `CognitiveSubstrate+Maintenance.swift` | `CognitiveSubstrate`: microcycle settlement, maintenance deadlines and emotional consolidation |
| `CognitiveSubstrate+MindLedger.swift` | `CognitiveSubstrate`: bounded suppressions and disposition undo |
| `CognitiveSubstrate+Mood.swift` | `CognitiveSubstrate` mood: read-time emotional-tag integration, disposition, congruence, felt-day summaries |
| `CognitiveSubstrate+Persistence.swift` | `CognitiveSubstrate`: `persistAffectAndNodes`, checked stage repair |
| `CognitiveSubstrate+Reflection.swift` | `CognitiveSubstrate`: `planReflectionChecked`, frozen causes and receipts |
| `CognitiveSubstrate+RemindedOf.swift` | `CognitiveSubstrate`: cached association, cadence and revalidation |
| `CognitiveSubstrate+Replay.swift` | `CognitiveSubstrate`: `integrateReplayChecked`, proposal-owned REM history |
| `CognitiveSubstrate+Research.swift` | `CognitiveSubstrate`: workspace intervention and frozen Observatory reads |
| `CognitiveSubstrate+Restore.swift` | `CognitiveSubstrate`: `backupPersistentStateForDoctor`, `restorePersistentState` |
| `CognitiveSubstrate+SemanticAppraisal.swift` | `SemanticAppraisal`: meaning, care stakes and grounded belief reactions |
| `CognitiveSubstrate+Session.swift` | Session identity normalization for cognitive records |
| `CognitiveSubstrate+StudioEvents.swift` | Studio journal event and felt projections, ingestion and cognitive delivery bus |
| `CognitiveSubstrate+TopicNaming.swift` | `CognitiveSubstrate`: privacy-filtered comparison terms for non-chat felt ambivalence |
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
| `OrganismKernel.swift` | `OrganismKernel` actor; `configure`, `foldTurn` (the body's whole share of one lived moment, with its watermark) |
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
| `ProviderPathEstimate.swift` | Provider path estimate, belief category and codec |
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
| `ContextAtomID.swift` | Canonical context atom identifier and stable source and atom digests |
| `ContextCandidateScore.swift` | Context eligibility decisions and candidate scoring values with their existing codecs |
| `ContextCompiledSource.swift` | Compiled context source and its health |
| `ContextCorrectionScope.swift` | `ContextCorrectionScope`: canonical scope gates, never authority |
| `ContextExpander.swift` | `ContextExpander.expand`: offered-pointer expansion without mutation or authority |
| `ContextFeedbackReducer.swift` | `ContextFeedbackReducer`: rebuildable utility and use reachability |
| `ContextFlowStoreError.swift` | Context store pruning receipt and checked storage failures |
| `ContextFreshness.swift` | Time bounds and freshness of context atoms |
| `ContextGenerationDraft.swift` | Context generation draft and committed generation record |
| `ContextHealthEvents.swift` | Root-owned context health invalidations; readers subscribe before reading and release on cancellation |
| `ContextInjectionPolicy.swift` | Context privacy, injection policy and content roles |
| `ContextLexicalTokenizer.swift` | Shared lexical normalization and tokenization |
| `ContextMemoryLead.swift` | `ContextMemoryLead`: rendered age at the turn's pinned instant, roots and source |
| `ContextPacket.swift` | Context packet, expandable pointers, safe representation leads and retained memory roots |
| `ContextPersonaSourceNaming.swift` | Canonical context source identity for persona material |
| `ContextPreparation+Feedback.swift` | ordered feedback replay and delivery-backed local rest |
| `ContextPreparation+SourceReconciliation.swift` | source compilation, checked faults and gated generation publication |
| `ContextPreparation+TurnSelection.swift` | turn leases, authorization, precoverage and verified delivery |
| `ContextPreparation.swift` | Context lifecycle, health invalidation, publication admission and shutdown drain |
| `ContextPreparedTurn+CameToMind.swift` | Prepared turn ambient recall, disclosed items and degradation |
| `ContextPreparedTurn.swift` | Prepared context lease, packet, feedback and expansion budget |
| `ContextProjectionSources.swift` | `ContextCompiledProjectionProvider`: derived sources, exclusions and checked publication |
| `ContextQueryEmbeddingTicket.swift` | Turn query embedding request, waiter and publication ticket |
| `ContextSQLiteStore+Codecs.swift` | `ContextSQLiteStore` persisted atom payloads, row decoding, JSON dates and vector bytes |
| `ContextSQLiteStore+Maintenance.swift` | `ContextSQLiteStore`: feedback, health, pruning and vacuum |
| `ContextSQLiteStore+Schema.swift` | checked current Context schema and fresh creation |
| `ContextSQLiteStore.swift` | `ContextSQLiteStore`: derived generations; canonical sources remain truth |
| `ContextSelectionConfiguration.swift` | Context selector limits, ranking weights and named admission errors |
| `ContextSelectionReceipt.swift` | Selection degraded sources, budget, index and explicit current receipt evidence |
| `ContextSelector+Associations.swift` | Verified indirect context pointers and their selection receipt |
| `ContextSelector+Eligibility.swift` | Shared context admission predicates for selection and expansion |
| `ContextSelector+Relevance.swift` | Score features and semantic or lexical relevance for context selection |
| `ContextSelector.swift` | Deterministic direct context packet selection and receipt assembly |
| `ContextSourceDescriptor.swift` | Context source descriptors, entity and range contracts |
| `ContextSourceEventCoalescer.swift` | Coalesces exact source changes under a held refresh |
| `ContextSourceID.swift` | Canonical context source identifier |
| `ContextSourceMonitor.swift` | Filesystem watch lifecycle and source refresh |
| `ContextSourceRegistry.swift` | Source registrations, inventories and health publication |
| `ContextStoredGeneration.swift` | Immutable stored generation, source and atom rows and their indexes |
| `ContextSurface.swift` | Context surface, source and atom kinds and authority ordering |
| `ContextTurnPreparing.swift` | Turn context preparation port and checked failure |
| `ContextTurnRequest.swift` | Admitted context request inputs and query identity |
| `ContextVectorIndex.swift` | Generation-held vector index and similarity lookup |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for Context diagnostics |
| `NeedSignal+CameToMind.swift` | Moment query projection preserving held turn authorization and coverage |
| `NeedSignal.swift` | Context need, admitted origin/authorization, cache identity vocabulary |
| `RequiredDocumentMirror.swift` | Required documents, ordering, coverage and mirror validation |
| `StablePromptKernel.swift` | Stable prompt kernel identity, contents and fingerprint |
| `SwiftNativeContextClient.swift` | `SwiftNativeContextClient`: current feature-surface lookup with one typed query and bounded results |
<!-- END GENERATED BLUEPRINT -->

#### MemoryV2

Directory: `Modules/NativeAgentCore/Sources/MindCore/MemoryV2/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/MemoryV2/ -->
| File | Owns |
|---|---|
| `AdaptiveMemoryPromoter+Interpretation.swift` | shared interpretation with person words, completed acts, reply delivery and open moments; durable fact/fold settlement; `interpretMemoryManager` reads as its stages over one `MemoryInterpretationRun`: settlement evidence, share and context, speaker and policy, standing facts, judgment, recorded meaning, fold and promises, fact staging (`stageDecision`, `resolveUpdateTarget`, `proposeDecision`), lived mark |
| `AdaptiveMemoryPromoter+Promises.swift` | `AdaptiveMemoryPromoter`: which turns are moments and of what share, turn-owned completed acts, promise matching and evidence-backed closure |
| `AdaptiveMemoryPromoter+Recovery.swift` | `AdaptiveMemoryPromoter`: event-owned owed-turn recovery with recorded provenance |
| `AdaptiveMemoryPromoter.swift` | Memory interpretation admission, held records and provenance-bound settlement |
| `AdaptiveMemoryValues.swift` | Adaptive candidates, extraction evidence, observation and shared hygiene vocabulary |
| `AfterTurnInterpretation.swift` | Saved interpretation, claims and evidence codec |
| `AfterTurnMemoryFailure.swift` | Checked after-turn interpretation and storage failure |
| `CoreMLEmbeddingProvider.swift` | Loads checked Core ML assets and serves corpus and query embeddings |
| `EmbeddingError.swift` | Checked embedding setup, loading and inference errors |
| `EmbeddingModelDownload.swift` | `EmbeddingModelDownload`: checked resumable installation and convergence |
| `EmbeddingProvider.swift` | Corpus and query embedding port with per-item and epoch evidence |
| `EmbeddingRuntimeSnapshot.swift` | Serving embedding backend, availability and generation snapshot |
| `JSONValue+GraphInteger.swift` | Exact nonnegative integer projection for graph identities |
| `KnowledgeGraphExtractedEntity.swift` | Entity identity extracted for graph indexing |
| `KnowledgeGraphMaintenanceActions.swift` | `KnowledgeGraphMaintenanceActions`: exact-reviewed-set orphan removal |
| `KnowledgeGraphMemoryDisclosure.swift` | `KnowledgeGraphMemoryDisclosure`: source-backed audience checks |
| `KnowledgeGraphMemoryFact.swift` | Canonical fact text, provenance, time and indexing input |
| `KnowledgeGraphPoolCache.swift` | MemoryStorage pool resolution, missing-file refusal and per-path single-flight |
| `KnowledgeGraphProjectionModels.swift` | `AgentGraphEdge`, `GraphEntity` structs |
| `KnowledgeGraphReadProjection.swift` | `canonicalAgentGraphProjection`, `canonicalKnowledgeGraphSnapshotData`: checked graph projections |
| `KnowledgeGraphStore+SQLite.swift` | checked canonical SQLite reads and strict bounded graph serialization |
| `KnowledgeGraphStore.swift` | Canonical graph candidate ranking, entity search and name matching |
| `KnowledgeGraphTypedRead.swift` | Typed checked projections on `SwiftNativeKnowledgeGraphReader` |
| `ManagedEmbeddingProvider.swift` | Serving backend selection, model attachment and embedding observation |
| `MemoryBringBack.swift` | `MemoryBringBack`: an old store's memories come back through the agent's own write, each rooted in its recorded provenance |
| `MemoryCandidateQuality.swift` | `MemoryCandidateQuality`: source-independent shape gates |
| `MemoryDataProvenance.swift` | `MemoryWriteContext` builds roots from tellings and attested tellers; `MemoryDataProvenance` reads steering and presents each root |
| `MemoryDueDateStamp.swift` | `MemoryDueDateStamp`: writer-named instants |
| `MemoryEmbeddingEpoch.swift` | vector-space identity, item outcomes and owned convergence |
| `MemoryEmbeddingEpochState.swift` | Embedding corpus rows, staged vectors and activation state |
| `MemoryKindStamp.swift` | `MemoryKindStamp`, `writerKinds`, `personKinds`: shared kind vocabulary and conservative defaults |
| `MemoryLifecycle.swift` | Canonical lifecycle and recall exclusion rules |
| `MemoryManagerAct.swift` | Act evidence presented for memory and promise judgment |
| `MemoryManagerDecision.swift` | Memory judgment action, reviewed target, grounding and decision |
| `MemoryManagerLane.swift` | Parses, grounds and validates after-turn memory judgments |
| `MemoryManagerPromise.swift` | Promise candidates, binding and capture validation |
| `MemoryManagerRequest.swift` | Grounding input and held memory for after-turn judgment |
| `MemoryManagerSettlement.swift` | Promise completion and settlement evidence |
| `MemoryManaging.swift` | Memory judgment port for the after-turn interpreter |
| `MemoryMoments.swift` | `MemoryMoments`: moment-row classification and recall origin |
| `MemoryPatch+DoorUpdate.swift` | Decodes memory door update fields into a canonical patch |
| `MemoryPatch.swift` | Canonical memory mutation fields and metadata merge |
| `MemoryPolicyGate.swift` | `MemoryPolicyGate`: checked saved memory authority |
| `MemoryRecallHit.swift` | Recall result with score, preview and retained fields |
| `MemoryRecallQueryExpansion.swift` | `MemoryRecallQueryExpansion`: persona/user name-aware first-person recall rewrites |
| `MemoryRecallScoring.swift` | `MemoryRecallScoring`: candidate bounds, decay and explicit kinds |
| `MemoryRecord+Stored.swift` | Converts canonical database rows to memory records |
| `MemoryRecord.swift` | Durable memory record and lossless unknown-field codec |
| `MemoryRecordDisclosure.swift` | `MemoryRecordDisclosurePolicy`: record privacy independent of tool admission |
| `MemorySenseProvenance.swift` | `MemorySenseProvenance`, `MemoryStorage.markVersionWrong`: warnings and sense-version metadata |
| `MemoryStatusModels.swift` | MemoryV2 counts, embedding and after-turn recovery (the journal's owed turns) wire models |
| `MemoryStatusProjection.swift` | `MemoryV2NativeStackSnapshot`: memory and embedding health, recent misses |
| `MemoryStorage+Admission.swift` | Transactional memory admission and duplicate folding |
| `MemoryStorage+Attachment.swift` | Checks canonical memory and its indexes on attachment |
| `MemoryStorage+Codecs.swift` | `MemoryStorage`: `validateTemporalEvidence`, `contentHash` |
| `MemoryStorage+Comparison.swift` | `MemoryStorage`: comparison keys, scope, epochs and polarity |
| `MemoryStorage+Corrections.swift` | `MemoryStorage`, `correctionMoments`: idempotent canonical correction occurrences; session-and-time read |
| `MemoryStorage+Curation.swift` | Paged memory curation, filtering and status counts |
| `MemoryStorage+EmbeddingEpoch.swift` | `MemoryStorage`: atomic corpus activation and per-item failures |
| `MemoryStorage+Integrity.swift` | `MemoryStorage`, `requireSemanticIntegrity`, `spotlightSnapshot`, `createConsistentBackup` |
| `MemoryStorage+Migrations.swift` | `MemoryStorage.migrator`; registered GRDB schema migrations |
| `MemoryStorage+OwedVectors.swift` | Queries missing vectors and settles late landings and refusals |
| `MemoryStorage+Projections.swift` | `MemoryStorage`, `userPromptCore`: committed page regions, bounded Today moments, ordered derived hooks and user prompt core |
| `MemoryStorage+Proposals.swift` | `MemoryStorage`: `repairSupersededTombstones`, `stagePendingProposal` |
| `MemoryStorage+Recall.swift` | `MemoryStorage`, `invalidateRecallCache`, `rankedRecall`, `recall` |
| `MemoryStorage+Retention.swift` | Active-memory bound, eviction order and persisted archival |
| `MemoryStorage+Tombstones.swift` | `MemoryStorage`: exact/semantic suppression and owed vectors |
| `MemoryStorage.swift` | Memory database pool, canonical row mutation and projection state |
| `MemoryStorageError.swift` | Errors from canonical memory storage and projection |
| `MemoryTextClip.swift` | `MemoryTextClip`: shared sentence/word-safe display clipping and bounded memory text presentation |
| `MemoryV2+KindBackfill.swift` | Approved canonical category writes; the approval is the one matter the user sees and its owner draws its face |
| `MemoryV2Contracts.swift` | `MemoryCommitArguments`, `MemoryProposalEvidence`, `MemoryPatchContract` |
| `MemoryV2Defaults.swift` | Canonical default persona for durable memory |
| `MemoryV2Error.swift` | Memory operation and candidate errors and typed refusal |
| `MockEmbeddingProvider.swift` | Explicit deterministic mock embeddings and unit normalization |
| `MockSpotlightIndexClient.swift` | Isolated Spotlight backend |
| `OnDeviceClassification.swift` | `OnDeviceClassification`: exact category prompt and reply parsing |
| `ProposalRecord+Stored.swift` | Converts stored proposal rows into proposal records |
| `SpotlightIndexClient.swift` | Spotlight index port and item contract |
| `StoredMemory.swift` | Canonical stored memory row with temporal and vector evidence |
| `StoredProposal.swift` | Stored memory proposal and resolution evidence |
| `SwiftNativeKnowledgeGraphIndexer+CanonicalRebuild.swift` | `SwiftNativeKnowledgeGraphIndexer`, `rebuildMemoryDerivedGraphFromCanonicalStore`, `reconcileMemoryIndexFingerprints` |
| `SwiftNativeKnowledgeGraphIndexer+ContextRelations.swift` | Bounded typed entity relations with disclosure and provenance evidence |
| `SwiftNativeKnowledgeGraphIndexer+EntityExtraction.swift` | `SwiftNativeKnowledgeGraphIndexer`: `extractCorpus`, `taggedNameIsCredible` |
| `SwiftNativeKnowledgeGraphIndexer+GC.swift` | Explicit/approved orphan collection retaining source provenance and the primary-user role hub |
| `SwiftNativeKnowledgeGraphIndexer+GrowthDistillation.swift` | Independent REM/GROWTH provenance through the canonical graph store |
| `SwiftNativeKnowledgeGraphIndexer+PrimaryUserIndexing.swift` | `SwiftNativeKnowledgeGraphIndexer`, `profileNames`, `primaryUserName`, `consolidatePrimaryUserEntities`, `removeUnreferencedPrimaryUserRole` |
| `SwiftNativeKnowledgeGraphIndexer+RelatedEntities.swift` | Bounded one-hop entity reads for already-disclosed memory IDs |
| `SwiftNativeKnowledgeGraphIndexer+StudioRelationAudit.swift` | Checked Studio relation audit and reconciliation evidence |
| `SwiftNativeKnowledgeGraphIndexer+StudioRelations.swift` | Studio journal relation publication with its own provenance |
| `SwiftNativeKnowledgeGraphIndexer.swift` | Indexes canonical memory facts and reconciles their graph projection |
| `SwiftNativeKnowledgeGraphReader.swift` | `SwiftNativeKnowledgeGraphReader`: bounded checked canonical reads |
| `SwiftNativeMemoryIndexer.swift` | Serializes Spotlight projection and rebuilds on generation or indexing-policy mismatch |
| `SwiftNativeMemoryV2+AdaptivePromoter.swift` | Recovers the canonical memory promoter for a data root |
| `SwiftNativeMemoryV2+EmbeddingRuntime.swift` | Memory-owned backend convergence and action-index updates |
| `SwiftNativeMemoryV2+Proposals.swift` | `SwiftNativeMemoryV2`: `propose`, `acceptProposal`, `supersedingAcceptance` |
| `SwiftNativeMemoryV2+Recall.swift` | `SwiftNativeMemoryV2`, `recordRecallHits`, `recall`, `readMemoryRecord`: paged recall and delivered-hit credit |
| `SwiftNativeMemoryV2+SharedInstance.swift` | Shared and explicit-root memory ownership, projections and canonical reads |
| `SwiftNativeMemoryV2+Wiring.swift` | `SwiftNativeMemoryV2`: `duplicateProvenancePatch`, `store`, `isRejected` |
| `SwiftNativeMemoryV2.swift` | Canonical memory actor for store, recall, proposals, projections and embedding convergence |
| `SwiftNativeMemoryV2Recaller.swift` | Disclosure-aware recall projection and delivered-hit credit |
| `SystemSpotlightIndexClient.swift` | System Spotlight writes, removals and expiry projection |
| `UserMDGenerator.swift` | `UserMDGenerator`, `MemoryKindStamp.personKinds`, `UserMDAutogenMarkers.promptByteCap` |
| `WordPieceTokenizer.swift` | `WordPieceTokenizer`: bge BERT vocabulary tokenization, greedy subwords and encoded token IDs |
<!-- END GENERATED BLUEPRINT -->

#### Onboarding

Directory: `Modules/NativeAgentCore/Sources/MindCore/Onboarding/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/MindCore/Onboarding/ -->
| File | Owns |
|---|---|
| `OnboardingValues.swift` | Onboarding payload, result and recovery verdict vocabulary |
| `SwiftNativeOnboardingClient+Completion.swift` | intent verifies persona bytes before the sentinel |
| `SwiftNativeOnboardingClient+Identity.swift` | Checked identity and shared manifest/byte writer; profile and USER publication use their domain owners |
| `SwiftNativeOnboardingClient+ProfileRepair.swift` | Missing-only profile repair under completion and profile locks; completed persona bytes stay intact |
| `SwiftNativeOnboardingClient+Reset.swift` | Durable reset intent, exact-byte backups and recovery; backups precede completion evidence removal |
| `SwiftNativeOnboardingClient.swift` | Onboarding client roots, start verdict and ability catalog |
<!-- END GENERATED BLUEPRINT -->

### BodyRuntime

#### AgentConversations

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AgentConversations/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AgentConversations/ -->
| File | Owns |
|---|---|
| `AgentA2ACard.swift` | `AgentPeerDiscovery`, `authenticatedInterface`, `a2aCheck`, `listTasks`, `resolve` |
| `AgentACPApproval.swift` | `AgentACPApproval` enum; `connect`, `request`, `job` |
| `AgentBridgeRuntime.swift` | `AgentBridgeRuntime` |
| `AgentConnectionProbe.swift` | Bounded connection challenge and observed return evidence. |
| `AgentContactHealth.swift` | `not_reached`, `repair`, `agent.verify`; Reply health requires exchange evidence. |
| `AgentContactIdentity+PeerStore.swift` | Peer identity and handles projected from the checked contact store. |
| `AgentConversationApproval.swift` | Approved contact replay through the initiating exchange and ordinary gates. |
| `AgentConversationDelivery.swift` | Delivery states require retained evidence. |
| `AgentConversationExchange+Lifecycle.swift` | `AgentConversationExchange`: `started`, `absorb`, `validate` |
| `AgentConversationHistoryView.swift` | `AgentConversationHistoryView` enum; `adding` |
| `AgentConversationLive.swift` | `AgentConversationLive`, `projection` |
| `AgentConversationRouting.swift` | `AgentConversationRouting` enum; `route`, `wrap` |
| `AgentConversationRunning.swift` | Process-local contact sends, reply watches and settlement handoff. |
| `AgentConversationSession+ApprovalReplay.swift` | Exact approved exchange lookup and replay with retained turn steering. |
| `AgentConversationSession+Followups.swift` | Queued sends retain their initiating turn and birth steering stamp. |
| `AgentConversationSession+Presentation.swift` | Canonical receipt interpretation and retained-history reads through AgentConversationView |
| `AgentConversationSession+Send.swift` | Admit and dispatch contact sends on the initiating turn and transport. |
| `AgentConversationSession+Settlement.swift` | Retained contact send outcomes, inline wait and authored reply settlement. |
| `AgentConversationSession+Waiting.swift` | Checked waits and restart reads settle sends from retained handles or their restart cause. |
| `AgentConversationSession.swift` | Contact action dispatch and admitting the requested conversation operation. |
| `AgentConversationStore+Persistence.swift` | Conversation persistence passes each new send's steering to its experience birth |
| `AgentConversationStore+Release.swift` | Stamped message births and positive owner evidence settle retained sends |
| `AgentConversationStore+Replies.swift` | Locked retained reply writes, inline wait delivery and settlement. |
| `AgentConversationStore.swift` | Retained conversation identity, send evidence and stamped send/queue admission |
| `AgentConversationView+MessageFacts.swift` | Read exact contact exchange and queue evidence without advancing either. |
| `AgentConversationView.swift` | Retained send evidence, live progress, queues and conversation presentation. |
| `AgentConversationWatches.swift` | Begin and end process-local desktop reply watches. |
| `AgentDiscoverySession.swift` | `AgentDiscoveryCandidate`, `AgentDiscoverySession`, `app.installed` |
| `AgentHostConfigWriter+Environment.swift` | Host environment-file creation, ownership checks and removal. |
| `AgentHostConfigWriter+Goose.swift` | `AgentHostConfigWriter`: `writeGooseEntry`, `removeGooseEntry` |
| `AgentHostConfigWriter+Messaging.swift` | Messaging-permission grants and removal through checked host config splices. |
| `AgentHostConfigWriter.swift` | Checked host file edits, staged replacement and owned backup transactions. |
| `AgentHostConnection.swift` | `AgentHostConnection`, `builderWorkspaceRoot`, `isNamedConnect`, `verifySetup` |
| `AgentHostDirectory.swift` | `AgentHostDirectory`, `bridgeDiscoveryDirectory`, `peerDescriptorDirectory`, `installation.evidence`, `executables`, `discoveryWords`, `searchPaths`, `messagingPermissionsPath`, `messagingPermissionSyntax` |
| `AgentJob.swift` | Saved job commission, permissions, place and work outcome. |
| `AgentJobFlights.swift` | Live job tasks and runner cancellation ownership. |
| `AgentJobProvenance.swift` | Job artifact provenance and its registration contract. |
| `AgentJobService.swift` | Job store and transport runner selection. |
| `AgentJobStore.swift` | Locked and checked job persistence, report storage and retention. |
| `AgentJobWorktree.swift` | A repo job's own worktree: the cut, its diff captured as the agent's deliverable, the agent's apply and discard |
| `AgentJobs+Request.swift` | Checked job place, request envelope and completion requirements. |
| `AgentJobs+Settlement.swift` | Consume runner events, verify deliverables and settle the recorded job. |
| `AgentJobs.swift` | Commission, read and stop durable contact jobs. |
| `AgentLinkTransport.swift` | Conversation transport callbacks retain task handles before forwarding live progress. |
| `AgentMessageFiles.swift` | Admit outgoing files before sending. |
| `AgentPeerContact.swift` | Saved contact identity, routes, Trust switches and connection evidence. |
| `AgentPeerContactState.swift` | Contact connection state and its user-facing meaning. |
| `AgentPeerCredentials.swift` | Checked peer credential lookup, readiness and dedicated credential binding. |
| `AgentPeerDiscovery.swift` | `AgentPeerDiscovery`, `probe`, `Launch`, `agentProgramLaunch` |
| `AgentPeerPolicy.swift` | `AgentPeerPolicy`, `peerFailure`, `peerAuthorizeInterface` |
| `AgentPeerStore+ConnectionEvidence.swift` | Connection challenge, round-trip proof, availability and evidence repair writes. |
| `AgentPeerStore+Relinks.swift` | Ordered contact identity relinking and retired conversation links. |
| `AgentPeerStore.swift` | Checked contact persistence, saved route edits and Table or Trust switches. |
| `AgentPeerStoreError.swift` | Checked contact-store failures and repair instructions. |
| `AgentRecipeStore+Schema.swift` | Writes require the exact Codable recipe shape. |
| `AgentRecipeStore.swift` | `AgentRecipeStore`, `Resources/agent-hosts.json`, `Resources/grok-routine.json`, `AgentHostDirectory.rows`, `AgentHostRow.A2A`, `recipe(for:)`, `load`, `recipe`, `launch`, `read`, `write`, `learn`; dry-run mode belongs to the explicit conversation operation |
| `AgentRoundTripProof.swift` | Round-trip route identity, versions and credential evidence. |
| `AgentTableRead.swift` | A contact's observed Desk and Table reads or mutations. |
| `BuilderWorktreeAllocator.swift` | `BuilderWorktreeAllocator`, `resolve`, `discard`: one worktree per job |
| `ChatGPTDotIPCTransport.swift` | `ChatGPTDotIPCTransport`, `listen`, `reconnect`, `stop`, `readiness` |
| `ContactReturns.swift` | Returned contact happening publication and retained evidence locators. |
| `GrokBotRoute.swift` | Grok send route and retained waiter handoff with cancellation and uncertain-send settlement. |
| `GrokRequestStore.swift` | Durable Grok request admission, reply retention, recovery and pruning. |
| `HeldSend.swift` | `HeldSend`, `HeldSends`: one append-only record per held send (agents/held/<send>.jsonl); only its answer or the agent's withdrawal ends it |
| `HelperContact.swift` |  |
| `JSONEntrySplice.swift` |  |
| `JobDoorA2A.swift` | `A2AJobDoor`: a job as an A2A task, followed until it ends; its returned artifacts are written into the job's folder |
| `JobDoorACP.swift` | `ACPJobDoor`: a job as one ACP session in the job's folder, `session/request_permission` answered against the envelope |
| `JobDoorArtifacts.swift` | Changed-file discovery and inventory for a job deliverable. |
| `JobDoorBroker.swift` | Job permission request classification and envelope or approval resolution. |
| `JobDoorClaude.swift` | `ClaudeCodeJobDoor`: stream-json jobs and brokered stdio permission replies |
| `JobDoorCodex.swift` | `CodexJobDoor`, `JobRPC`: a job through `codex app-server` over stdio, one thread in the job's folder |
| `JobDoorLive.swift` | Live registry and release of active job runs. |
| `JobDoorOut.swift` | Job event publication, terminal output and permission failures. |
| `JobDoorRun.swift` | In-flight job work, cancellation and outstanding permission asks. |
| `JobDoors.swift` | Shared job process launch, stop, terminal settlement and recipe checks. |
| `JobPermissionRequest.swift` | Job permission request identity, title and subject. |
| `JobRunner.swift` | Job runner contract with start inputs, events, deliverables, outcomes and refusal. |
| `MacOperationContext+AgentDriver.swift` | Driver binding and explicit Mac context for agent operations. |
| `MessageFacts.swift` | Project acceptance, reach and read evidence for an exact message. |
| `PeerTrust.swift` | `PeerTrust` |
| `RefusingJobRunner.swift` | Default job runner that refuses before an external process starts. |
| `TOMLEntrySplice.swift` | `TOMLEntrySplice` enum; byte-preserving TOML table splicing and ownership fields |
| `Turn+Agents.swift` | `Turn` parts agent conversations own: the user's own send and a user-approved host act |
| `UserInitiatedSend.swift` | Exact user-requested contact send matching and one-shot consumption. |
<!-- END GENERATED BLUEPRINT -->

#### AgentWorkspace

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AgentWorkspace/ -->
| File | Owns |
|---|---|
| `AgentContactIdentity.swift` | Read checked peer identities and exact display names |
| `AgentConversationExchange.swift` | Retain a contact exchange and its delivery evidence |
| `AgentConversationNotice.swift` | Carry a contact notice into its continuation |
| `AgentConversationQueued.swift` | Retain a queued contact send and its delivery holds |
| `AgentConversationRecord.swift` | Retain conversation and send evidence |
| `AgentConversationStop.swift` | Retain the state and time of a stopped contact send |
| `AgentDiscoveryOffer.swift` | Retain and update checked peer discovery offers |
| `AgentLocalHealth.swift` | Keep exact local contact-health evidence and checked updates |
| `AgentMemo.swift` | `AgentMemo`: checked retained reads, invalidations and turn pins |
| `AgentNamed.swift` | Bind room-scoped actions and look up current workspace names |
| `AgentOpened.swift` | Application-launch attribution; observers close at work end or shutdown; apps still running are a body happening |
| `AgentReadBadges.swift` | Retain per-root read badges and publish invalidation |
| `AgentRoomCache.swift` | Session-scoped room bindings with bounded lasting item names and current-draw verbs |
| `AgentScreen+BuildRooms.swift` | Render source and file rooms and bind their actions |
| `AgentScreen+CommsRooms.swift` | Render communication rooms and bind reads and actions |
| `AgentScreen+ContactRooms.swift` | Render contact and helper rooms and conversation tails |
| `AgentScreen+ConversationDoorLines.swift` | Read indexed transcript doors and group exact exchanges |
| `AgentScreen+DeskRooms.swift` | Render Desk items and notes and bind their actions |
| `AgentScreen+Home.swift` | Render Home and acknowledge the readings it shows |
| `AgentScreen+Jobs.swift` | Read and render owner job progress |
| `AgentScreen+LifeRooms.swift` | Render Life rooms and bind their named actions |
| `AgentScreen+MacRoom.swift` | Read and render the Mac body room |
| `AgentScreen+Names.swift` | Persist durable workspace slugs and stable numbering |
| `AgentScreen+People.swift` | Read contact and helper state and render their delivery failures |
| `AgentScreen+Queue.swift` | Gather queue evidence and bind named workspace actions |
| `AgentScreen+RecentLife.swift` | Read recent thoughts, acts and owed events from the experience record |
| `AgentScreen+Rooms.swift` | Route named rooms and resolve their bound actions |
| `AgentScreen+Senses.swift` | Read sensory coverage and recent evidence |
| `AgentScreen+Text.swift` | Shape shared room text and failure evidence |
| `AgentScreen+TextRooms.swift` | Render generic room text and bind stable named actions |
| `AgentScreen+Today.swift` | Read and render today's conversations: doors, lines each way and a read for each |
| `AgentScreen+WebRooms.swift` | Render browser rooms and bind tab actions |
| `AgentScreen+WorldChanges.swift` | Mark, compare and acknowledge seen world evidence |
| `AgentScreen+WorldGlance.swift` | Render the current world glance without acknowledging it |
| `AgentScreen+WorldRead.swift` | Read checked retained world projections and freshness |
| `AgentScreen.swift` | Resolve workspace targets to pages and bound actions |
| `AgentScreenPreview.swift` | Bind the workspace preview invocation and compose its glance and room text |
| `AgentScreenRooms+Agents.swift` | `AgentScreen`, `agentsTarget`, `delegationsRoom`: exact owner liveness; crews are the agent's lines |
| `AgentScreenRooms+Core.swift` | `AgentScreen`: `familyRoom`, `coreAction`, `coreProjection` |
| `AgentWorkSession.swift` | Select and project the agent's work conversations |
| `AgentWorkspace+MailBinding.swift` | Resolve bound Mail arguments from workspace references |
| `AgentWorkspace+ReadReferences.swift` | Resolve workspace evidence references |
| `AgentWorkspace.swift` | `AgentWorkspace`, `dispatch`: Home and named items through gated owner calls |
| `AgentWorkspaceActionReadback.swift` | `AgentWorkspaceActionReadback`: surviving item effects and exact-owner readback without replay |
| `AgentWorkspaceActivity.swift` | Owner work, calendar, reminder and reply reads; existing app actions and paging |
| `AgentWorkspaceApps.swift` | `AgentWorkspaceApps`: file/Mac/browser projections, app action discovery, and bounded workspace text fields |
| `AgentWorkspaceArrivalMonitor.swift` | Observe exact source invalidations for workspace arrivals |
| `AgentWorkspaceArrivals.swift` | Project owned arrival candidates and item addresses |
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
| `AgentWorld.swift` | Hold retained world evidence, freshness and source failures |
| `BodyQueue.swift` | `BodyQueue`, `BodyFinding`, `file`, `resolve`: stable finding identities |
| `CarriedHabits.swift` | `CarriedHabits`: bounded trials; daily offers never bind |
| `ChatWorkspaceBinding.swift` | Bind workspace reads to the originating turn |
| `ChromePageMirror.swift` | Retain mirrored Chrome tabs and resolve exact page rows |
| `ContactReplyReads.swift` | Retain checked acknowledgments of contact replies |
| `ContactThread+Projection.swift` | Project exact contact transcripts and dispatch typed contact entries |
| `DelegationFileCache.swift` | Cache checked delegation reads by source identity |
| `DelegationReadout.swift` | retain source availability and distinct delivery/execution times |
| `DelegationStatusProjector.swift` | Project retained delegation status from its sources |
| `FamiliarLines.swift` | `FamiliarLines`, `mind/familiar.bin`: first encounters alone prime recall |
| `HomeFace+Rows.swift` | Home's sections as keyed facts with the stem's verdict codes; approvals and the night's trials as the user's levers |
| `HomeFace.swift` | Home packet for `native-home`: named owner facts, thoughts, owed, attention and gaps |
| `HumanConversationIndex.swift` | bounded human index; unavailable source/revision never invents provenance |
| `HumanConversationRead.swift` | Project checked user conversation evidence |
| `IntentionClock.swift` | `IntentionClock`: a MY QUEUE rhythm's occurrences from its own anchors, grace and end |
| `MacRoomBody.swift` | Turn-free body readings for Home and the Mac room, and the window observed by a Mac verb |
| `MacScreenPreviewBus.swift` | Shared masked screen previews, capture geometry and bounded read text; source replacement clears stale content. |
| `MyQueueReady.swift` | Project checked queue due times, readiness and moment lines |
| `NativeAgentEngine+ContactEntries.swift` | Bind contact writes to the engine and data root |
| `SurfaceLayoutLive.swift` | Observe and publish live layout snapshots through LatestRead |
| `SurfaceLayoutStore.swift` | Read, check and write versioned surface layout snapshots |
| `ToolSignature.swift` | `call`, `doorArgs`: checked argument shapes |
| `TrialLevers.swift` | `TrialLevers`: the night's trials as the user's levers, one producer for every page that draws them (Home, Today) |
| `Turn+Workspace.swift` | `Turn` part the workspace owns: the turn's screen-preview sink |
| `UntrustedText.swift` | Neutralize action-like markup in room text |
| `WorkContextQuery.swift` | `WorkContextQuery` struct; `matchedTerms`, `score` |
| `WorkspaceFaces.swift` | Publish and invalidate workspace faces under their held host |
| `WorkspaceMacCall.swift` | Refuse workspace reads of the agent's own app and supply the receipt |
| `WorkspaceOperation.swift` | Native owner ports, held reading context and glance delivery stamps |
| `WorkspacePage+Projection.swift` | Project an owner result into a workspace page |
| `WorkspaceReadout.swift` | `workspace-readout.js`: bound owner facts, named actions and app discovery |
<!-- END GENERATED BLUEPRINT -->

#### Agents

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Agents/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Agents/ -->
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
| `AgentConversationContinuation+BotResults.swift` | Completed helper runs, their conversation deliveries and own-page settlement. |
| `AgentConversationContinuation.swift` | Queued send resumption, delayed contact replies and retained reply delivery. |
| `AgentConversationRecord+PeerHealth.swift` | Peer-health projection from recorded exchange and receipt evidence. |
| `AgentPeerReplayClaimStore.swift` | `AgentPeerReplayClaimStore` |
| `ChatGPTDotConversation.swift` | `ChatGPTDotConversation`, `refresh`, `conversation`, `TurnAdmission` |
| `ClaudeBridgeMessageRuntime.swift` | Claude bridge reply waits and settlement through accepted turn exit. |
| `ClaudeBridgeRuntime+Debug.swift` | Authenticated organism debug routes using the listener's existing request claim and response latch |
| `ClaudeBridgeRuntime+Operations.swift` | Bridge endpoint admission and actual-exit settlement preserve turn steering on repair births |
| `ClaudeBridgeRuntime.swift` | Retain accepted work until exit; connections own passive reads. |
| `ClaudeBridgeStateProjection.swift` | Bridge state; recent notes read ForPerson's in-memory inbox and retain read failures |
| `DesktopAgentConversationRoute.swift` | Desktop courier turn admission, constrained dispatch and retained send settlement. |
| `DesktopChatRoute+ThreadMemory.swift` | Opening-message identity retained per desktop contact and thread. |
| `DesktopChatRoute+Window.swift` | Active AX window, thread, composer, input and reply observation. |
| `DesktopChatRoute.swift` | Desktop send and read admission with exact-return certainty and settlement. |
| `DesktopComposer.swift` | The compiled desktop routes' shared step failure and exact composer read. |
| `DesktopConversationTools.swift` | Verified desktop courier tool dispatch and send evidence. |
| `DesktopLane.swift` | Desktop ticket ownership, user priority and safe keyboard handover. |
| `DesktopRouteObservation.swift` | Sendable observation owns locked wake state; AX and workspace events wake cancellable desktop waits. |
| `GrokBotConnection.swift` | `Resources/abilities/grok-bot-setup.js`, `Parts.call`; Uncertain setup never authorizes resend. |
| `GrokInboundReply.swift` | `TurnAdmission.admittedRun`, `settle`; Claim and retain handovers through actual exit. |
| `HumanConversationReplyService.swift` | `HumanConversationReplies.reply` |
| `NativeAgentA2AWire+Parts.swift` | A2A content validation; file byte ceiling comes from Shared's `ChatAttachmentTypeResolver` |
| `NativeAgentA2AWire+Push.swift` | `AgentContactCallback`, `AgentContactPushConfig` |
| `NativeAgentA2AWire+REST.swift` | `AgentContactA2AEndpoint.handleREST` |
| `NativeAgentA2AWire.swift` | A2A HTTP bindings use contact task workers; turns execute through shared chat |
| `NativeAgentMCPWire.swift` | MCP negotiation, parsing, caller-supplied request identity and reply projection |
| `OwnLineDoor.swift` | `OwnLineDoor`: agent.job self runs a turn of the agent's in its own work conversation, admitted like any turn |
| `ReplyCompletionLedger+Delivery.swift` | Retained reply delivery reconciliation, artifact acceptance and terminal receipts. |
| `ReplyCompletionLedger+Locations.swift` | Completion receipt locations for Claude, contact and human replies. |
| `ReplyCompletionLedger.swift` | Digest claims, cached replies, uncertain outcomes, recovery and terminal receipt retention. |
| `TurnRequest+AgentContacts.swift` | Run an admitted contact turn through chat with the held turn identity. |
<!-- END GENERATED BLUEPRINT -->

#### AppToolRuntime

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AppToolRuntime/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AppToolRuntime/ -->
| File | Owns |
|---|---|
| `AdmittingDoor.swift` | Invocation key for the admitting DoorPipeline |
| `AppAction+Preview.swift` | Action-owned preview eligibility |
| `AppAction.swift` | Action declarations, folded gates, argument policy and effect receipts |
| `AppActionEnvironment.swift` | App effects and program-host binding for an admitted call |
| `AppActionExecution.swift` | Bound effects, execution context and notes |
| `AppActions+AbilityGroup.swift` | Ability action declarations |
| `AppActions+AgentGroup.swift` | Agent action declarations |
| `AppActions+AgentPageVerbs.swift` | Owner page commands for Desk, memory, Graph, identity and helpers |
| `AppActions+BotGroup.swift` | Bot action declarations |
| `AppActions+BrowserGroup.swift` | Browser action declarations |
| `AppActions+ChatGroup.swift` | Chat action declarations |
| `AppActions+ChatHistoryGroup.swift` | ChatHistory action declarations |
| `AppActions+ComesToMind.swift` | The ask's nearest reads among the agent's own parts, ranked as find ranks, for the turn's context |
| `AppActions+Contracts.swift` | Argument shapes, dependency flags and canonical live contracts |
| `AppActions+Declarations.swift` | Seed actions, owner schemas, fixed input and hot-action vocabulary |
| `AppActions+DeskGroup.swift` | Desk action declarations |
| `AppActions+Discovery.swift` | Guides, schema constraints, examples and scalar-list discovery |
| `AppActions+FilesGroup.swift` | Files action declarations |
| `AppActions+HomeGroup.swift` | Home action declarations |
| `AppActions+KeptParts.swift` | Bounded kept-part glance and retained run evidence |
| `AppActions+MacGroup.swift` | Mac action declarations |
| `AppActions+MemoryGroup.swift` | Memory action declarations |
| `AppActions+MindGroup.swift` | Register app actions for the mind group |
| `AppActions+PersonalAppsGroup.swift` | PersonalApps action declarations |
| `AppActions+PersonalityGroup.swift` | Personality action declarations |
| `AppActions+ProvidersConnectorsCapabilitiesVerbs.swift` | The verbs the rows of Providers, Connectors (Telegram, iPhone, agents) and Capabilities call that no other verb runs; each is a `connections` host verb running the code its row ran |
| `AppActions+QueueGroup.swift` | Queue action declarations |
| `AppActions+Ranking.swift` | Exact ids/pages precede checked semantic matches; item gaps stay local |
| `AppActions+SenseVerbs.swift` | Sense actions and their offered declarations |
| `AppActions+SettingsGroup.swift` | Settings action declarations |
| `AppActions+StudioGroup.swift` | Studio action declarations |
| `AppActions+TraceGroup.swift` | Trace action declarations |
| `AppActions+TrustSettingsVerbs.swift` | The verbs Trust's and Settings' rows call beyond `setting.set` and the existing backup, history and grant verbs: the Mac's own buttons, each the user's lever where it needs the user at the Mac |
| `AppActions.swift` | One native/authored/guidance/sense inventory and policy bindings |
| `AppDoorRoute.swift` | Held routing state for an admitted app call |
| `AppScriptRunner.swift` | Gated JavaScript host and live argument contracts |
| `AppToolExecutor+ActionAdmission.swift` | Action resolution, binding, ownership and preview |
| `AppToolExecutor+ActionArguments.swift` | Shared argument binding and normalization |
| `AppToolExecutor+ActionReceipts.swift` | Execute admitted calls and settle receipts with owner observations |
| `AppToolExecutor+AppDoor.swift` | Resolve mounted visible input and route admitted calls, deeds, actions and undo replay |
| `AppToolExecutor+BatchApproval.swift` | Group eligible calls on one card |
| `AppToolExecutor+BatchValues.swift` | Returned-value binding, checks and closing words |
| `AppToolExecutor+Browser.swift` | Browser calls and transient preview |
| `AppToolExecutor+BrowserReads.swift` | Fresh and sense-backed page reads |
| `AppToolExecutor+BrowserSetup.swift` | Chrome status and platform runner |
| `AppToolExecutor+CardVerbs.swift` | `AppToolExecutor.personDecided`, the one admission of the user's own act in the inbox and card handlers |
| `AppToolExecutor+ChromeControl.swift` | Checked Chrome control and motor receipts |
| `AppToolExecutor+ChromeFields.swift` | `AppToolExecutor`, `resolveChromeTarget`, `chromeFields`, `runChromeFieldsCall`; observed-field batches |
| `AppToolExecutor+ComposerActions.swift` | Read and act on a held composer |
| `AppToolExecutor+DoorBatch.swift` | Apply step-by-step admission, ordered effects, Stop and settlement |
| `AppToolExecutor+DoorPages.swift` | Resolve the current sidebar page, page and item lookup, access and versions |
| `AppToolExecutor+DoorReading.swift` | Direct home engine entry, page/item/find reads and call-fit census |
| `AppToolExecutor+DoorScript.swift` | Enter the gated script runner |
| `AppToolExecutor+DoorUndo.swift` | Undo admission and replay |
| `AppToolExecutor+FoldedActions.swift` | Folded execution and preflight |
| `AppToolExecutor+HealthReads.swift` | Doctor and Telegram results |
| `AppToolExecutor+HomeArrive.swift` | One world happening from the admitted caller |
| `AppToolExecutor+InteractionCards.swift` | Card admission, actions and grant settlement |
| `AppToolExecutor+InteractionReceipts.swift` | Shared interaction failures and results |
| `AppToolExecutor+Make.swift` | `AppToolExecutor`; Studio versions, intake and workspace-fenced reply images |
| `AppToolExecutor+MemoryActions.swift` | Memory owner and checked rewrite actions |
| `AppToolExecutor+MyQueue.swift` | `runMyQueue`; Exact-id intentions, schedules, habits and closure receipts |
| `AppToolExecutor+Notifications.swift` | Notification and chat post effects and receipts |
| `AppToolExecutor+PagePresentation.swift` | Present held pages and their read evidence |
| `AppToolExecutor+PartRun.swift` | Part admission, previews, stopped-run checkpoints from the private journal, Desk reservations and settlement |
| `AppToolExecutor+Photos.swift` | `AppToolExecutor`, `runPhotosRead`; Read-only PhotoKit metadata and permission remedies |
| `AppToolExecutor+QuietMind.swift` | Owner previews precede bootstrap and effect callbacks |
| `AppToolExecutor+QuietSelfAdmin.swift` | `AppToolExecutor`, `performMacSelfAppRoute`, `behind`, `quietPosture`, `freshQuietPosture`; posture |
| `AppToolExecutor+RecordRead.swift` | Checked experience and trace reads |
| `AppToolExecutor+RepairRelease.swift` | Explicit release of owed repairs and turn reconciliation |
| `AppToolExecutor+ScriptHost.swift` | Bind an app turn to the script host |
| `AppToolExecutor+SenseMake.swift` | `AppToolExecutor`; Author captured material under owner-off authority |
| `AppToolExecutor+Senses.swift` | Gated corner reads and in-turn acts |
| `AppToolExecutor+ToolSchemas.swift` | `AppToolExecutor`, `appToolSchemas`, `modelSchemas`; the agent's hand, drawn again only when it can change |
| `AppToolExecutor+UpkeepTarget.swift` | Read and check the target for app upkeep |
| `AppToolExecutor.swift` | Composition, presentation binding and platform entry |
| `AppToolPresentationBinding.swift` | A turn’s attached host and presentation |
| `BrowserToolPlatformPort.swift` | Platform browser operations |
| `ChatToolInvocation+AppExecution.swift` | Held execution and interaction wait |
| `ChatToolPlatformPort.swift` | Platform chat adapters |
| `ChromePageText.swift` | `ChromePageText`, `VisiblePageText`, `project`, `rows`, `next`, `contentVersion`; shared text, rows and versions |
| `DoorBoundCall.swift` | Held evidence from app action binding through settlement |
| `DoorNotesSnapshot.swift` | Script-owned inbox snapshot and nested batch versions, handed through `AppActionExecution` |
| `DoorPageAccess.swift` | Declare page read access |
| `ExistingCornerReadOperation.swift` | Held corner-read context |
| `ExistingCornersReaders.swift` | Resolve source addresses and check read evidence |
| `ExistingCornersSourceProvider+NativeReads.swift` | Gated corner reads and observations |
| `MemoryRootArguments.swift` | Declared arguments shared by memory-root actions |
| `MobileTrustAction+PresetAction.swift` | trust preset action receipts |
| `MobileTrustAction+PresetPolicy.swift` | Plan the policy changes for a mobile Trust preset |
| `MoodTintPreference.swift` | Persisted mood tint preference |
| `NativeActionRoutes.swift` | `NativeActionRoutes`, `runNativeAction`, `swiftNativeActionRecords`; canonical native receipts |
| `NativeAgentNotificationDefaults+ToolInput.swift` | `NativeAgentNotificationDefaults`: `parseInput` |
| `NativeChromeNews.swift` | Chrome watch lifecycle and sense news |
| `NativeSkillRegistryActions.swift` | user-facing enable through `Parts`; `enableSkill` |
| `PartFaces+AuthoredPageDescriptions.swift` | Declared authored pages for discovery |
| `PartThoughtTools.swift` | Part thought shares the originating ToolHost and gate chain; retains uncertain effects |
| `PhoneSensesGuide.swift` | Pairing guide reads canonical phone evidence and per-organ setup |
| `QuietArgumentRefusal.swift` | Typed argument refusal from an app-owned operation |
| `QuietBackupRestoreFailure.swift` | Typed backup restore failure and effect evidence |
| `QuietChatSessionCommandPort.swift` | Mounted chat-session command interface |
| `QuietChatSessionCommands.swift` | Resolve and execute mounted chat-session commands |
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
| `QuietSettings+Authority.swift` | Decision checks, direction rules and value decoding |
| `QuietSettings+AuthorityRows.swift` | Trust, posture and Mac control settings |
| `QuietSettings+BotSchedules.swift` | Bot cadence rows; mutation rereads canonical definitions |
| `QuietSettings+Models.swift` | Group model/account/effort transactions retain inheritance |
| `QuietSettings+Navigation.swift` | Settings navigation labels from the canonical registry with off-main discovery |
| `QuietSettings+Personality.swift` | Profile-owned name and checked-Trust dream controls |
| `QuietSettings+PlatformRows.swift` | Platform, cognition and research settings |
| `QuietSettings+RowBuilders.swift` | Checked setting constructors and write operations |
| `QuietSettings.swift` | Ordered catalog assembly and lookup |
| `QuietSettingsHost.swift` | Mounted Settings interface for checked reads and writes |
| `QuietSettingsHostProvider.swift` | Resolve the mounted Settings host |
| `QuietToolHost.swift` | UI-backed app actions |
| `QuietToolPresentationPort.swift` | Page presentation interface |
| `QuietTrustPresetOutcome.swift` | Receipt for applying a Trust preset |
| `QuietWriteDetail.swift` | Owned readback detail after a Settings write |
| `ShotgunPreference.swift` | Persisted Shotgun preference |
| `SimpleViewMode+Preferences.swift` | Stored key and app settings for simple view mode |
| `SwiftToolDispatcher+AppEnvironment.swift` | Dispatcher binding to app-owned effects |
| `TrustPolicyPresetPlan.swift` | Changes and evidence from a checked Trust preset plan |
<!-- END GENERATED BLUEPRINT -->

#### ApprovalTransactions

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ApprovalTransactions/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ApprovalTransactions/ -->
| File | Owns |
|---|---|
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
| `ApprovalTransactionEffects.swift` | Host effect port for approval execution and approved replay. |
| `DeskClickApprovalFiler.swift` | Package-scoped local-click approval filing under `ApprovalTransactions` |
| `ICloudChatFileAccessPolicy+ApprovalJSON.swift` | Core JSON projection of the phone chat file-access ceiling. |
| `InboxActionVocabulary+ApprovalDecisions.swift` | Approval decisions within the signed Inbox action vocabulary. |
| `InboxCardActions.swift` | Inbox actions change the matter's reading; putting away an open ask first declines through its resolver |
| `InlineCardModel.swift` | Inline card state, choices and control values. |
| `InlineCards.swift` | Inline card projection from canonical state, controls and outcomes. |
| `InlineInteractionCoordinator+ChatLifecycle.swift` | `InlineInteractionCoordinator`; Verify control effects. |
| `InlineInteractionCoordinator+Continuation.swift` | Claim before replay; settle after Stop. |
| `InlineInteractionCoordinator+MissingProvider.swift` | `InlineInteractionCoordinator.raiseMissingChatProvider`; Text-only resume. |
| `InlineInteractionCoordinator+Persistence.swift` | Checked same-row persistence and originating envelopes |
| `InlineInteractionCoordinator+Replay.swift` | Resume approved turns and replay the admitted tool call |
| `InlineInteractionCoordinator+Verification.swift` | Canonical owners alone confirm completion. |
| `InlineInteractionCoordinator.swift` | Transcript CAS owns answers; asks are matters born with origin doors and verified answers settle decide |
| `InlineInteractionDelivery.swift` | Transcript-owned asks file one matter with origin doors; inbox pointers read ForPerson |
| `InlineInteractionPlatformPort.swift` | `InlineInteractionPlatformPort`; Platform effects, resolver authority. |
| `MacChatTurnApproval.swift` | canonical turn approval projection, card visibility and inline authority state |
| `MemoryApprovalTransactions.swift` | `MemoryApprovalTransactions` enum; `applyResolvedKindBackfill`, `stageKindBackfillIfNeeded` |
| `NativeAgentChatApprovalFiler.swift` | File chat approval requests and retain exact peer attribution. |
| `REMLessonOrigin.swift` | `REMLessonOrigin`; Idempotent origins preserve source disclosure. |
| `TelegramApprovalFiler.swift` | Telegram prompt transactions, buttons, answers and delivery receipts. |
| `TelegramInboxDoor.swift` | Inbox port for Telegram approval prompt receipt and delivery. |
| `Turn+Approvals.swift` | `ApprovalResolutionProvenance.resolvingTurn`: tap envelopes; message records recreate no user authority |
<!-- END GENERATED BLUEPRINT -->

#### AttentionRouting

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/AttentionRouting/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/AttentionRouting/ -->
| File | Owns |
|---|---|
| `AttentionDelivery.swift` | Define attention delivery intent |
| `AttentionDeliveryPorts.swift` | Host ports classify delivery; phone receipts never imply acceptance |
| `AttentionOrigin.swift` | Carry the source attribution for an attention delivery |
| `AttentionOutcome.swift` | Carry the observed transport result of attention delivery |
| `AttentionRouter+HeldDelivery.swift` | Release ForPerson's owed deliveries; retain failed observation results |
| `AttentionRouter+Policy.swift` | The user's door rules: paired phone, originating thread, Mac while the user is there; quiet hours |
| `AttentionRouter+RequestedResults.swift` | Result and bot-condition matters; transcript acknowledgement follows every door's acceptance |
| `AttentionRouter.swift` | Reserve retained attention deliveries, route them and settle their outcomes |
| `AttentionSurface.swift` | Define eligible attention delivery surfaces |
| `MindStream+Night.swift` | Night and rest admission, cognition settlement and handoff. |
| `MindStream+Returns.swift` | Conversational returns, retained completion delivery and owed evidence. |
| `MindStream+Thought.swift` | Thought admission, reading, execution and settled experience. |
| `MindStream.swift` | Attention-stream admission, held work, lifecycle and close settlement. |
| `NativeAgentNotificationActions.swift` | Handle notification responses and copy callback values |
| `NativeAgentNotificationPostResult.swift` | `NativeAgentNotificationPostResult`: confirmed native delivery fields |
| `NativeAgentNotificationRoute.swift` | Define notification route and Desk handle keys |
| `NativeAgentNotifications+MemoryReview.swift` | Post memory review notifications through the native notification owner |
| `NativeAgentNotifications.swift` | Post Mac notifications and settle callbacks, authorization and shutdown |
| `NativeAgentScheduledProactiveScan.swift` | Checked source opportunities; ProactiveScanArguments owns admission and execution |
<!-- END GENERATED BLUEPRINT -->

#### BackgroundWork

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/BackgroundWork/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/BackgroundWork/ -->
| File | Owns |
|---|---|
| `AssistanceCardContent.swift` | Assistance content supplied to background work |
| `BackgroundWorkLease.swift` | `BackgroundWorkLease` actor; persisted window claims and release of the holder’s newest unused claim |
| `BackgroundWorkNotificationPort.swift` | Attention notification dependency for background work |
| `BackupTrigger.swift` | Backup trigger wire values |
| `BodyNotice.swift` | Publish and resolve one ordered body-notice episode |
| `BodyReport.swift` | Fatal-signal/process-exit logging into the lives record `BodyReport` reads |
| `ChatSurfaceBackgroundWork.swift` | `ChatSurfaceBackgroundWork`, `makeTelegramChatHandler`, `fileSystemPermissionNotice`; chat delivery |
| `DataRootDiskHygiene.swift` | Measure disk use and classify storage residue |
| `DataRootDiskHygieneCheck.swift` | Reserve the daily disk reading and deliver its notice |
| `DelegationBackgroundWork.swift` | Settle delegation outcomes and file or resolve notices |
| `DelegationBackgroundWorkPort.swift` | Delegation delivery and reconciliation effects |
| `DelegationDeferralState.swift` | Retain retry and notice-check deadlines |
| `DelegationOutcome.swift` | Owner-proven terminal outcomes; durable cursor progress requires card settlement |
| `DelegationOutcomeCard.swift` | One stable delegated-job inbox card and grounded resident wake text |
| `DelegationOutcomeCursor.swift` | Exact durable handled identities and receipt versions; advances only after corresponding card settlement |
| `DelegationOutcomeEventRunner.swift` | Reconcile delegation outcomes from events and deadlines |
| `DelegationOutcomeLoop.swift` | One delegation reconciliation/settlement runner; dry runs advance without a card or delegation settlement |
| `DeskNotifyRunner.swift` | Desk matters and nags; ForPerson changes arm the quiet-window end deadline, which releases owed doors |
| `DiskHygieneReport.swift` | Measured disk use, offenders and per-owner read failures |
| `DoctorAutoRunLoop.swift` | Run the due Doctor measurement and persist its snapshot |
| `DoctorLoopHealth.swift` | `DoctorLoopHealth`, `LoopHealthVerdict`; Health and schedule rules |
| `DoctorLoopRecovery.swift` | `DoctorLoopRecovery` enum; `checks`, `repair` over core loop-manager state |
| `DreamBackgroundWork+Surprises.swift` | Read and render settled dream surprise evidence |
| `DreamBackgroundWork.swift` | Dream and REM settlement; care and growth approvals tell their one ForPerson face |
| `DreamSurprises.swift` | Project counted surprise evidence for the dream |
| `HorizonViolation.swift` | Name and retain missed horizon prediction evidence |
| `LoopRestartOutcome.swift` | Reported outcome of a maintenance loop restart |
| `MaintenanceBackgroundWork+Doctor.swift` | Register Doctor and publish or resolve its notice episodes |
| `MaintenanceBackgroundWork+LoopRestart.swift` | Reload maintenance loops and resolve restart failures |
| `MaintenanceBackgroundWork+OffDiskBackup.swift` | Register protected off-disk backups |
| `MaintenanceBackgroundWork.swift` | Compose maintenance and settle guarded reclamation |
| `MaintenanceBackgroundWorkPort.swift` | Maintenance, storage and backup effects |
| `ModuleLogging.swift` | `nativeLog`: module-local `ModuleLog` category for BackgroundWork diagnostics |
| `OffDiskBackupRunner.swift` | Read backup deadlines and copy to protected off-disk storage |
| `SurpriseReading.swift` | Read bounded settled traces, outcomes and owner evidence |
| `UnattendedWork.swift` | `UnattendedWork.allowed`: the one admission for work the agent does while nobody is watching |
<!-- END GENERATED BLUEPRINT -->

#### ChatSessionWork

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ChatSessionWork/`

Start with `SessionHistoryMessages` for replay admission and
`SessionHistoryTail` for the retained window. The
[conversation context contract](conversation-context-history.md) owns the
input budget and history fitting.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ChatSessionWork/ -->
| File | Owns |
|---|---|
| `ChatSecretRedactor.swift` | `ChatSecretRedactor` typealias |
| `ChatSessionDirective.swift` | `ChatSessionDirective.recordURL`. |
| `ChatSessionIndexReconciler.swift` | `ChatSessionIndexReconciler` actor; `reconcile` selects repairs and commits through ChatSessionIndexFile |
| `ChatTranscriptDidChange.swift` | Typed transcript invalidation notification |
| `ChatTranscriptEvidenceRendering.swift` | Persisted receipt evidence for history; a script's calls read as metadata, never raw results |
| `ChatTranscriptToolMessageKind.swift` | `ChatTranscriptToolMessageKind` enum; `pendingApprovalID`, `pendingApprovalReason` |
| `ChatTurnCompleted.swift` | Typed terminal-turn notification |
| `ContextBudgetPolicy.swift` | Resolve model-window budgets for replay, recall and context packets |
| `ContextWindowPolicy.swift` | Context-window readout from the powering model's verified default. |
| `HistoryChatMessage.swift` | Retained row identity and immutable rendering memo |
| `OutcomeDimensionStateAudit.swift` | Audit outcome evidence and dimension distributions |
| `OutcomeDimensionStatePopulationReader.swift` | Read bounded transcript and reaction-evidence populations |
| `OutcomeFeedbackStore.swift` | `OutcomeFeedbackStore`, `recordConversationContinuation`, `reactionEvidenceKeys`. |
| `OutcomeTraceIdentity.swift` | `OutcomeTraceIdentity` enum; `normalized` |
| `PriorChatSession.swift` | Participant-bound previous conversation lookup for transcript recall. |
| `ResponseOutcomeObservationV2.swift` | Versioned outcome evidence and tool and motor references |
| `SentTurnContext.swift` | Persist the exact sent context on the matching transcript row |
| `SessionContextMeasurement.swift` | Measure context input and compare saved receipts |
| `SessionContextRequest.swift` | Request sizing and replay inputs; current public evidence stays separate from live private context |
| `SessionHistoryMessages.swift` | `admission`, `project`. |
| `SessionHistoryPromptRenderer.swift` | `renderDetailed`, `recallQuery`; `Renderable.replay(words:)`, the one form every replayed row takes. |
| `SessionHistoryReader.swift` | Checked full, tail, sampled and replay transcript reads with coverage and damage receipts |
| `SessionHistoryTail.swift` | Stateless whole-turn checkpoints from the admitted replay and its row sizes. |
| `SessionMessageProvenance.swift` | Preserve session-message identity, location and provenance |
| `TranscriptSearch.swift` | `TranscriptSearchDocument`, `TranscriptSearch` |
<!-- END GENERATED BLUEPRINT -->

#### ChatToolRuntime

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ChatToolRuntime/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ChatToolRuntime/ -->
| File | Owns |
|---|---|
| `ActionCatalog.swift` | Checked executor names, descriptors and schemas |
| `ActionContext.swift` | Admitted action context and dispatch ports |
| `ActionDescriptor.swift` | Bind checked argument shapes, descriptions and executors |
| `ActionRuntime.swift` | Dispatcher dependencies and root-bound memory |
| `AgentCancelArgs.swift` | Declared arguments for `AgentCancelArgs` |
| `AgentCommsActions.swift` | Register contact and agent communication actions |
| `AgentConnectArgs.swift` | Declared arguments for `AgentConnectArgs` |
| `AgentContactsArgs.swift` | Declared arguments for `AgentContactsArgs` |
| `AgentIntrospectArgs.swift` | Declared arguments for `AgentIntrospectArgs` |
| `AgentMessageArgs.swift` | Declared arguments for `AgentMessageArgs` |
| `AgentReadArgs.swift` | Declared arguments for `AgentReadArgs` |
| `AnswerRoom.swift` | Turn answer budget and its turn part |
| `AppDoorReentry.swift` | Gated app re-entry port |
| `AppRelaunch.swift` | Wait for exit before relaunch; bound stalled settlement and quit. |
| `ApprovedChatToolReplay+Matching.swift` | Match approved replay to the admitted call |
| `ArtifactContext.swift` | Score and project historical artifact evidence |
| `ArtifactFindArgs.swift` | Declared arguments for `ArtifactFindArgs` |
| `BashArgs.swift` | Declared arguments for `BashArgs` |
| `BodyDecidedRow.swift` | Present a decision and its count |
| `BodyDecisionRollups.swift` | File rolling decisions and give settled rollups a new identity |
| `BotActions.swift` | Register standing helper and shelf actions |
| `BotAskArgs.swift` | Declared arguments for `BotAskArgs` |
| `BotBudgetFields.swift` | Declared arguments for `BotBudgetFields` |
| `BotCadenceFields.swift` | Declared arguments for `BotCadenceFields` |
| `BotChatContract.swift` | Follow Chat unless pinned; reject conflicting settings. |
| `BotCreateArgs.swift` | Declared arguments for `BotCreateArgs` |
| `BotCronFields.swift` | Declared arguments for `BotCronFields` |
| `BotDeleteArgs.swift` | Declared arguments for `BotDeleteArgs` |
| `BotEventFields.swift` | Declared arguments for `BotEventFields` |
| `BotIntervalFields.swift` | Declared arguments for `BotIntervalFields` |
| `BotListArgs.swift` | Declared arguments for `BotListArgs` |
| `BotPauseArgs.swift` | Declared arguments for `BotPauseArgs` |
| `BotRunConversation.swift` | Helper conversation admission preserves the initiating turn's birth steering |
| `BotRunOnceArgs.swift` | Declared arguments for `BotRunOnceArgs` |
| `BotSettingsFields.swift` | Declared arguments for `BotSettingsFields` |
| `BotUpdateArgs.swift` | Declared arguments for `BotUpdateArgs` |
| `BoundDoorAction.swift` | Bound action evidence held on an invocation |
| `BrowserActions.swift` | Register maps, web search and page reading actions |
| `CanonicalToolNameDispatcher.swift` | Canonical tool names and their folded app action IDs |
| `ChatActions+Turn.swift` | Register turn reads, interaction and image actions |
| `ChatActions.swift` | Register workspace and chat history actions |
| `ChatHistoryIndex+Day.swift` | Tally daily speech and routes by conversation from the existing history index |
| `ChatHistoryIndex.swift` | Content hashes deduplicate reads; SQLite owns cold rows and receipts. |
| `ChatHistorySearchRow.swift` | Persisted transcript row indexed for history search |
| `ChatHistorySessionMetadata.swift` | Shared session metadata value |
| `ChatMacIntegrationToolBridge.swift` | Bind Mac integrations to the originating turn |
| `ChatToolDispatchTracer.swift` | `ChatToolDispatchTracer`, `isPreview`: Preserve redacted failure evidence. |
| `ChatToolInvocation+ToolParts.swift` | Typed invocation values for dispatcher, program and observation calls |
| `ChatToolJSONRedaction.swift` | `ChatToolJSONRedaction`, `redactedResultJSON`: Redact before preview bounds. |
| `ChatToolOutcome.swift` | `ChatToolOutcome`: Share exact classification; preserve effect and repair evidence. |
| `ChatToolSessionInjection.swift` | `ChatToolSessionInjection`: Caller input cannot verify identity. |
| `CodexFinalReply.swift` | Read the final-message file as reply evidence |
| `CodexImageGenerationHelp.swift` | `CodexImageGenerationHelp` enum |
| `CodexImageGenerationInvocation.swift` | Codex image runner arguments and output paths |
| `CodexImageGenerationProcessResult.swift` | Codex process outcome and reply evidence |
| `CodexImageGenerationRequest+Controls.swift` | Normalize supported Codex image controls |
| `CodexImageGenerationRequest.swift` | Codex image-generation request and inputs |
| `CodexImageGenerationResult.swift` | Generated image files and Codex reply evidence |
| `CodexImageRaster.swift` | Raster validation and type detection |
| `CodexImageReference.swift` | Validated image reference for a Codex request |
| `CommitMemoryArgs.swift` | Declared arguments for `CommitMemoryArgs` |
| `ContextExpandArgs.swift` | Address an exact context item |
| `ContextExpandRoute.swift` | Route exact context expansion under its held call |
| `ContextLookupArgs.swift` | Declared arguments for `ContextLookupArgs` |
| `ConversationReader.swift` | Choose the human or agent conversation reader |
| `DelegationStatusArgs.swift` | Declared arguments for `DelegationStatusArgs` |
| `DeskActions+Desk.swift` | Register Desk work and board actions |
| `DeskActions.swift` | Register delegation status actions |
| `DeskAddItemArgs.swift` | Declared arguments for `DeskAddItemArgs` |
| `DeskAddRefArgs.swift` | Declared arguments for `DeskAddRefArgs` |
| `DeskBlockedOnArgs.swift` | Declared arguments for `DeskBlockedOnArgs` |
| `DeskCloseArgs.swift` | Declared arguments for `DeskCloseArgs` |
| `DeskDeferArgs.swift` | Declared arguments for `DeskDeferArgs` |
| `DeskNagControlArgs.swift` | Declared arguments for `DeskNagControlArgs` |
| `DeskNoteArgs.swift` | Declared arguments for `DeskNoteArgs` |
| `DeskProgressFields.swift` | Declared arguments for `DeskProgressFields` |
| `DeskReadArgs.swift` | Declared arguments for `DeskReadArgs` |
| `DeskReadOffset.swift` | Declared arguments for `DeskReadOffset` |
| `DeskSetCadenceArgs.swift` | Declared arguments for `DeskSetCadenceArgs` |
| `DeskSetNotifyArgs.swift` | Declared arguments for `DeskSetNotifyArgs` |
| `DeskSetStatusArgs.swift` | Declared arguments for `DeskSetStatusArgs` |
| `DeskUpdateItemArgs.swift` | Declared arguments for `DeskUpdateItemArgs` |
| `DeskWaitArgs.swift` | Declared arguments for `DeskWaitArgs` |
| `DeskWorkLogArgs.swift` | Declared arguments for `DeskWorkLogArgs` |
| `DoorActionArguments.swift` | Registered action argument shapes and their identity |
| `DoorAdmissionError.swift` | Argument admission failure evidence |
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
| `DreamDiaryReadArgs.swift` | Declared arguments for `DreamDiaryReadArgs` |
| `DrivenAgentLaunch.swift` | Argument shape for launching a driven agent |
| `EmptyPersonalIntegrationArgs.swift` | Empty connector argument shape |
| `FileActions+FileContracts.swift` | Declared file read, metadata and mutation forms |
| `ForgetMemoryArgs.swift` | Declared arguments for `ForgetMemoryArgs` |
| `FourVerbPixelAttachment.swift` | Crop before deduplication; bounded JPEGs retain capture provenance |
| `GetPersonaDocArgs.swift` | Declared arguments for `GetPersonaDocArgs` |
| `GitArgs.swift` | Declared arguments for `GitArgs` |
| `HumanConversationReader.swift` | Checked human transcript reads and opened views |
| `HumanConversationSnapshot.swift` | Transcript extent and delivery provenance |
| `ImageGenerateArgs.swift` | Declared arguments for `ImageGenerateArgs` |
| `ImageGenerationAdmission.swift` | Image-generation policy admission and prompt bounds |
| `ImageGenerationOutputFormat.swift` | Resolve image output formats |
| `ImageGenerationToolError.swift` | Typed image generation failures |
| `InlineInteractionModelOverride.swift` | `InlineInteractionModelOverride` enum; `binding` |
| `InlineInteractionNeed.swift` | `InlineInteractionNeed` enum; `blocksTurn`, `envelope` |
| `InlineInteractionRegistry.swift` | Checked inline interaction descriptors for connector, provider, permission and capability owners |
| `InnerStateArgs.swift` | Declared arguments for `InnerStateArgs` |
| `InnerStateProviding.swift` | Injected read port for inner-state evidence |
| `MacActions+Act.swift` | One admitted Mac act and compound steps |
| `MacActions+Builder.swift` | File, Git, shell, SwiftPM, install, restart and remote nodes |
| `MacActions+Controls.swift` | Clipboard, menus and Mac navigation |
| `MacActions+Perception.swift` | Screen capture, Mac reads, wait and activity |
| `MacActions+System.swift` | Location, volume and system information |
| `MacActions.swift` | Assemble Mac descriptors in their declared order |
| `MacCallScene.swift` | Invocation key for a held Mac scene |
| `MacNoArgs.swift` | Empty arguments for location and remote node listing |
| `MacWireArgs.swift` | Shared dispatch adapters for checked Mac arguments |
| `MailAttachmentRead.swift` | `MailAttachmentRead`: one local Mail attachment's bytes for mail.save_attachment |
| `MapsRouteArgs.swift` | Declared arguments for `MapsRouteArgs` |
| `MapsSearchArgs.swift` | Declared arguments for `MapsSearchArgs` |
| `MemoryActions+Memory.swift` | Register recall, commit, graph and proposal actions |
| `MemoryActions.swift` | Register inner-state actions |
| `MemoryCuration.swift` | Checked memory curation and its outcomes |
| `MemoryProposalReviewArgs.swift` | Declared arguments for `MemoryProposalReviewArgs` |
| `MemoryProposalsPendingArgs.swift` | Declared arguments for `MemoryProposalsPendingArgs` |
| `NonEmptyFields.swift` | A nonempty list of declared fields |
| `OpenAIImageGenerationRequest.swift` | OpenAI image-generation request options |
| `OpenAIImageGenerationResult.swift` | OpenAI image bytes and revised prompt |
| `PeerConversationArgs.swift` | Common message and read arguments |
| `PeerDataTaintDispatcher.swift` | Classify and preserve peer provenance |
| `PersonaAppendSectionArgs.swift` | Declared arguments for `PersonaAppendSectionArgs` |
| `PersonaReadArgs.swift` | Declared arguments for `PersonaReadArgs` |
| `PersonaWriteArgs.swift` | Declared arguments for `PersonaWriteArgs` |
| `PersonalAppActions+Calendar.swift` | Calendar schemas and dispatch bindings |
| `PersonalAppActions+Contacts.swift` | Contacts schemas and dispatch bindings |
| `PersonalAppActions+Mail.swift` | Mail attachment schema and dispatch binding |
| `PersonalAppActions+Notifications.swift` | Mac and phone notification schemas and bindings |
| `PersonalAppActions+Reminders.swift` | Reminders schemas and dispatch bindings |
| `PersonalAppActions+Spotlight.swift` | Spotlight schema and dispatch binding |
| `PersonalAppActions.swift` | Assemble personal app descriptors in their declared order |
| `PersonalIntegrationArgs.swift` | Common connector argument contract |
| `ProviderToolResultPage.swift` | Redact, retain and project provider results |
| `ProviderToolResultRecoveryStore+Paging.swift` | Checked paging, search, selection and continuation |
| `ProviderToolResultRecoveryStore.swift` | Retained provider results, cache ownership and experience detail horizon |
| `QuietAdminActions.swift` | Register persona and introspection actions |
| `ReadChatMessageArgs.swift` | Declared arguments for `ReadChatMessageArgs` |
| `ReadPageArgs.swift` | Declared arguments for `ReadPageArgs` |
| `RecallMemoryArgs.swift` | Declared arguments for `RecallMemoryArgs` |
| `RecentTraceSummaryArgs.swift` | Declared arguments for `RecentTraceSummaryArgs` |
| `RemoteNodeExecuteArgs.swift` | Declared remote-node execution arguments |
| `RequestInteractionArgs.swift` | Declared arguments for `RequestInteractionArgs` |
| `ScheduleActions.swift` | Register scheduler actions and their private input shapes |
| `ScratchpadReadArgs.swift` | Declared arguments for `ScratchpadReadArgs` |
| `SearchChatHistoryArgs.swift` | Declared arguments for `SearchChatHistoryArgs` |
| `SearchKGArgs.swift` | Declared arguments for `SearchKGArgs` |
| `SecurityOriginContext+Turn.swift` | `SecurityOriginContext.currentTurn`: ingress-bound origin proof |
| `ShelfEntryArgs.swift` | Declared arguments for `ShelfEntryArgs` |
| `ShelfReadArgs.swift` | Declared arguments for `ShelfReadArgs` |
| `ShellArgs.swift` | Declared arguments for `ShellArgs` |
| `ShellCommandArgs.swift` | Declared arguments for `ShellCommandArgs` |
| `StandingBotArgs.swift` | Common argument contract for standing helper actions |
| `StandingBotCall.swift` | Typed helper operation |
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
| `SwiftBuildArgs.swift` | Declared arguments for `SwiftBuildArgs` |
| `SwiftCodexImageGenerationClient.swift` | Isolate Codex image execution and retain produced images through Stop |
| `SwiftOpenAIImageGenerationClient.swift` | Admit declared OpenAI image routes and report per-item failures |
| `SwiftPackageArgs.swift` | Common SwiftPM command argument contract |
| `SwiftTestArgs.swift` | Declared arguments for `SwiftTestArgs` |
| `SwiftToolDispatcher+ActionDispatch.swift` | Normalized execution, results and part-write receipts |
| `SwiftToolDispatcher+ActionValidation.swift` | Write-free action validation |
| `SwiftToolDispatcher+ActivityQuery.swift` | `SwiftToolDispatcher`: Bound reads by capture and origin gates. |
| `SwiftToolDispatcher+AgentBridge.swift` | Execute driven-agent launches through admitted routes |
| `SwiftToolDispatcher+AgentContacts.swift` | Contact discovery, projection and configuration |
| `SwiftToolDispatcher+AgentReach.swift` | `performReach`: `programReach`, a part program's shell access check and launch plan |
| `SwiftToolDispatcher+Approval.swift` | Resolve checked tool admission and approval |
| `SwiftToolDispatcher+ArgumentCoercion.swift` | `SwiftToolDispatcher`: Boolean flag coercion |
| `SwiftToolDispatcher+ArtifactContext.swift` | Assemble an artifact search reply |
| `SwiftToolDispatcher+BotAsk.swift` | Held helper conversation and progress |
| `SwiftToolDispatcher+BotContracts.swift` | Preview, candidate admission and cadence |
| `SwiftToolDispatcher+BotShelf.swift` | Read and export retained helper work |
| `SwiftToolDispatcher+BuilderAudit.swift` | Redacted builder audits and bounded retention |
| `SwiftToolDispatcher+BuilderInstaller.swift` | Installer launch, helper lifetime and settlement |
| `SwiftToolDispatcher+BuilderPatchExecution.swift` | Patch admission and native execution through the dispatcher |
| `SwiftToolDispatcher+BuilderPatchGrammar.swift` | Patch grammar, path authority and range-less application |
| `SwiftToolDispatcher+BuilderProcess.swift` | Checked workspace and required SwiftPM shim admission before process launch; environment (the user's login PATH, as their terminal finds programs) and confinement |
| `SwiftToolDispatcher+BuilderTools.swift` | Shell, Git and SwiftPM entry points. Builder launch and installer settlement live in `SwiftToolDispatcher+BuilderProcess.swift` and `SwiftToolDispatcher+BuilderInstaller.swift`. |
| `SwiftToolDispatcher+ChatGPTDot.swift` | `SwiftToolDispatcher`: `chatGPTDotReadiness`, `chatGPTDotMessage` |
| `SwiftToolDispatcher+ChatHistoryMessage.swift` | Keep selected-transcript gaps explicit. |
| `SwiftToolDispatcher+ChatHistoryMetadata.swift` | Session metadata and receipt coverage |
| `SwiftToolDispatcher+ChatHistoryProjection.swift` | Project persisted messages and explicit receipts |
| `SwiftToolDispatcher+ChatHistoryReadout.swift` | Page transcript hits with trust and coverage |
| `SwiftToolDispatcher+ChatHistorySearch.swift` | Select, scan and rank transcripts |
| `SwiftToolDispatcher+ContactACP.swift` | Checked ACP sends retain sessions before prompting; session reads replay without a prompt. |
| `SwiftToolDispatcher+ContactCancellation.swift` | Contact transport cancellation and unknown outcomes |
| `SwiftToolDispatcher+ContactCommand.swift` | Launch, reply collection and delivery evidence for host commands |
| `SwiftToolDispatcher+ContactConnection.swift` | Read one checked peer snapshot; preserve committed setup evidence. |
| `SwiftToolDispatcher+ContactLocalChat.swift` | A host's local chat server: its loaded model answers the conversation's history, streamed live. |
| `SwiftToolDispatcher+ContactPresentation.swift` | Retained contact and conversation history projection |
| `SwiftToolDispatcher+ContextExpand.swift` | Execute a checked context expansion route |
| `SwiftToolDispatcher+ContextTrace.swift` | `SwiftToolDispatcher`: `impl_context_lookup`, `impl_scratchpad_read`, bounded anchored `impl_recent_trace_summary` pages; receipts span conversations by default, rank non-read actions first and scan complete retained since windows; `trace.usage` and `trace.model_calls` share this route and `TurnTraceRecentReader` for recorded sums, purpose counts and retention coverage; event reads stay in the calling conversation unless scope:all, every conversation and the background life; explicit session filters and bound turn refs |
| `SwiftToolDispatcher+DelegationStatus.swift` | `SwiftToolDispatcher` `impl_delegation_status` |
| `SwiftToolDispatcher+DeskMutations.swift` | `SwiftToolDispatcher`; raw mutation admission; checked waits and close |
| `SwiftToolDispatcher+DeskNotifications.swift` | `SwiftToolDispatcher`; stable scopes, mute windows, nag settlement |
| `SwiftToolDispatcher+DeskRead.swift` | Canonical Desk paging |
| `SwiftToolDispatcher+DesktopPixels.swift` | `SwiftToolDispatcher`, `desktopPixelsRequested`, `desktopPixels`; masked capture; settled saves |
| `SwiftToolDispatcher+DreamDiary.swift` | `SwiftToolDispatcher`: `impl_dream_diary_read`, `dreamDiaryEntryJSON`, `dreamDiaryStorageFields` |
| `SwiftToolDispatcher+FileAdmission.swift` | `SwiftToolDispatcher`; file admission; call-scoped connectors |
| `SwiftToolDispatcher+FileMutations.swift` | Checked writes, copies, moves and Trash |
| `SwiftToolDispatcher+FileReads.swift` | Admitted file and metadata results and preview |
| `SwiftToolDispatcher+HostRoutes.swift` | Grok, host-contact and desktop routes |
| `SwiftToolDispatcher+ImageGeneration.swift` | Work-owned image generation and per-file settlement |
| `SwiftToolDispatcher+InlineInteraction.swift` | `SwiftToolDispatcher`: `impl_request_interaction`, `requestedInteraction` with its permission and secret card stages |
| `SwiftToolDispatcher+InnerState.swift` | Read and project inner-state evidence, including retained axis:word history |
| `SwiftToolDispatcher+KnowledgeGraph.swift` | `SwiftToolDispatcher`, `impl_search_kg`, `kgSeenDate`; partial search preserves causes |
| `SwiftToolDispatcher+MacControlNeed.swift` | `SwiftToolDispatcher`: `macControlCategoryNeedEnvelope`, `builderFullMacRequired`, `fileOpsNeedEnvelope` |
| `SwiftToolDispatcher+MacIntegration.swift` | `SwiftToolDispatcher`; declared integration admission; checked routes and maps |
| `SwiftToolDispatcher+MacVerbs.swift` | Execute the four admitted Mac verbs |
| `SwiftToolDispatcher+MemoryCommit.swift` | Commit, correction, agreement and trace evidence |
| `SwiftToolDispatcher+MemoryCuration.swift` | Execute admitted memory curation |
| `SwiftToolDispatcher+MemoryProposalReview.swift` | `SwiftToolDispatcher`: `impl_memory_proposals_pending`, `impl_memory_proposal_review` |
| `SwiftToolDispatcher+MemoryRecall.swift` | Eligibility, recall projection and paging |
| `SwiftToolDispatcher+PeerExchange.swift` | A2A and NativeAgent exchange, delivery evidence and settlement |
| `SwiftToolDispatcher+PeerRouting.swift` | Message and read admission and transport selection |
| `SwiftToolDispatcher+Persona.swift` | `SwiftToolDispatcher`; persona writes; build and route owners |
| `SwiftToolDispatcher+RemoteNodes.swift` | Discover nodes and execute admitted remote-node requests |
| `SwiftToolDispatcher+ResultPage.swift` | Exact result-read action and receipt recovery |
| `SwiftToolDispatcher+SenseAdmin.swift` | `SwiftToolDispatcher`: sense corner resolution and authorized raw material adapters |
| `SwiftToolDispatcher+StandingBots.swift` | Operation dispatch and helper definitions |
| `SwiftToolDispatcher+Studio.swift` | `SwiftToolDispatcher`; durable journal; derived failures |
| `SwiftToolDispatcher+StudioCanon.swift` | `SwiftToolDispatcher`, `impl_studio_canon`, `impl_studio_canon_resolve`; live-turn resolution |
| `SwiftToolDispatcher+SubprocessWork.swift` | `SubprocessWork`, `settle`; one process owner; output/audit settlement |
| `SwiftToolDispatcher+TableChange.swift` | Checked board edits and placement |
| `SwiftToolDispatcher+TableRead.swift` | Table and piece reads with live facts |
| `SwiftToolDispatcher+ToolCatalog.swift` | Built-in inventory, visibility and order |
| `SwiftToolDispatcher+ToolManifest.swift` | Manifest projection from the catalog and Trust |
| `SwiftToolDispatcher+WorkContext.swift` | `SwiftToolDispatcher`: `impl_work_context`, `workContextDeskItem`, `boundedWorkContextValue` |
| `SwiftToolDispatcher+WorkspaceDesk.swift` | `SwiftToolDispatcher`, `workspaceDesk`; lossless canonical paging |
| `SwiftToolDispatcher.swift` | Dispatcher construction, checked registry and schemas. Bundled seeds set the class, irreversibility and app switch floors for revisions. |
| `SwiftToolDispatcherFourVerbLiveScene.swift` | Hold bounded visual motion and occlusion |
| `SwiftToolDispatcherFourVerbPerceptionSource.swift` | `SwiftToolDispatcherFourVerbPerceptionSource`; masked capture; visual recognition; live preview |
| `TimeNowArgs.swift` | Declared arguments for `TimeNowArgs` |
| `ToolArguments.swift` | Admit and normalize tool arguments against their declared schemas |
| `ToolCausalBoundary.swift` | `ToolCausalBoundary` enum; `hasCanonicalMotorOwner`, `motorReference` |
| `ToolDispatchClient+Approval.swift` | Forward approval decisions through the dispatch client |
| `ToolDispatchClient+Invocation.swift` | Dispatch with an explicit invocation |
| `ToolResultPageArgs.swift` | Declared arguments for `ToolResultPageArgs` |
| `ToolResultSections.swift` | Structured result sections, head and tail previews, and search. Oversized locations point to raw recovery. |
| `Turn+ChatTools.swift` | `Turn` holds approved model override, image-generation admission and Make evidence |
| `TurnBodyAccess.swift` | Session and peer gates shared by turn reach and explicit body expansion |
| `VisionLiveSceneSnapshot.swift` | Dispatcher-local visual continuity snapshot |
| `WebSearchArgs.swift` | Declared arguments for `WebSearchArgs` |
| `WorkContextArgs.swift` | Declared arguments for `WorkContextArgs` |
<!-- END GENERATED BLUEPRINT -->

#### ChatTurnRuntime

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/ -->
| File | Owns |
|---|---|
| `AfterReply.swift` | Release and settle private work after a saved reply or abandonment |
| `AgentMade.swift` | `AgentMade`: what the agent's own creates made and no removal has taken away, so removing one is undoing its own act |
| `ApprovalActionText.swift` | `ApprovalActionText`: approval action/reason presentation; original arguments remain execution authority |
| `ApprovalInboxInjectionApprovalVerifier.swift` | Verify exact injection approval against the inbox |
| `AttentionNotebook.swift` | Read the attention notebook and merge changes under lock |
| `AutonomyGate.swift` | Resolve Trust and file approval requests |
| `BodyFelt.swift` | `BodyFelt`: the one body line a turn carries for deviations the agent's turns have not been told and told faults a real pass cleared, and its said-memory |
| `ChatAttachmentTypeResolver.swift` | `ChatAttachmentTypeResolver`; Bounded off-main attachment admission |
| `ChatGeneratedImageArtifacts.swift` | `ChatGeneratedImageArtifacts`; Receipt-backed reply images |
| `ChatLiveTap.swift` | DeviceSync's live relay for its root's turn deltas and saved answers |
| `ChatOrchestration+CurrentTurnFacts.swift` | Parallel facts; the last clean thought and body lead every turn's inner stream, then a revision the user made of the agent's words (`UserEye`) on the user's own turn |
| `ChatOrchestration+ToolLoop.swift` | Prepare offered-call dispatch, queue stopped runs and settle replies and waits |
| `ChatOrchestrationClient+Factories.swift` | `makeChatOrchestrationClient`; `makeGatedToolDispatchClient`; Shared canonical gated construction |
| `ChatOrchestrationClient+StreamFacade.swift` | `SwiftNativeChatOrchestrationClient`,`chatStreamExecution`,`ChatStreamExecution` |
| `ChatOrchestrationClient+ToolReceipts.swift` | `ToolReceipt`, `ToolProgress`; `SwiftNativeChatOrchestrationClient.persistToolReceipt` |
| `ChatOrchestrationClient+Types.swift` | Chat response, orchestration errors, sink aliases and enqueue receipt |
| `ChatSessionWork.swift` | `ChatSessionWork`; `SwiftNativeChatOrchestrationClient`; Bind the composed request tail fitting to its turn |
| `ChatStreamAccumulator.swift` | Coalesce stream deltas and publish final output |
| `ChatStreamErrorText.swift` | `ChatStreamErrorText` enum; `normalize` |
| `ChatTranscriptLineCountCache.swift` | `ChatTranscriptLineCountCache`; Revision-validated counts under transcript lock |
| `ChatTurnFailure.swift` | `ChatTurnFailure`; Retry from exact dispatch/effect evidence |
| `ChatTurnSteering.swift` | Open turns and waiting arrivals; joined-message evidence prevents guessed approval attribution |
| `ChatUpdateNote.swift` | Version note selection and launch transaction with supplied bundle resource/version inputs |
| `ChatWrittenFileArtifacts.swift` | `ChatWrittenFileArtifacts`: whole-file receipt selection and canonical recovery references |
| `CodexCompletionTranscriptEvidence.swift` | Read exact completion, attachment and saved-input evidence |
| `ContextFedRecord.swift` | Publish fed-context evidence in order by data root and session |
| `ContextStageTrace.swift` | Bounded context timings, counts and recall outcomes |
| `ConversationPrefixSeeding.swift` | Thought, body, capsule, private choice, then the world; private words stay out of sent evidence |
| `DelegatedCampaignGuidance.swift` | `DelegatedCampaignGuidance`; Delegated campaign guidance; Trust retains authority |
| `DocumentExcerpt.swift` | `DocumentExcerpt.selected`; Bounded query-scored passages; absence stays explicit |
| `DoorPipeline+Approval.swift` | Call settlement, approval filing and replay resolution |
| `DoorPipeline+CanonicalDispatch.swift` | Route normalized calls through the originating door |
| `DoorPipeline+Execution.swift` | Execution of the admitted effect and its outcome |
| `DoorPipeline+Judgment.swift` | Trust judgments, replay identity and the owner of a decision |
| `DoorPipeline+PeerTaint.swift` | Apply peer provenance at dispatch |
| `DoorPipeline.swift` | File ceiling, Trust, exact replay and approval settlement for each call |
| `FirstConversationPersonaProgression.swift` | `FirstConversationPersonaProgression`; One-shot session/title progression |
| `FirstRunWelcomeTransaction.swift` | Claimed public welcome; checked receipt settlement |
| `GlobalHotkeyVoiceTurn.swift` | `GlobalHotkeyVoiceTurn`; Once-only push-to-talk through Mac send |
| `HeardSpeaker.swift` | Hold the heard speaker on the turn |
| `InlineInteractionSignatureWitness.swift` | MAC-bound immutable continuation witness; persisted claims grant no signing authority |
| `LazyContextBox.swift` | A turn shares one prompt preparation between its part's reaches and its first model request |
| `MacChatPersistedTurnLifecycle.swift` | Encode durable lifecycle state and restore proved terminal evidence |
| `MacChatRetrySnapshot.swift` | `MacChatRetrySnapshot` struct; `capture`, `stillMatchesLocal` |
| `MacChatSessionTransactions.swift` | `LatestRead`; `write`; Transactional selection and rename |
| `MacChatTurnActivity.swift` | Classify native chat movement and unstarted results at its activity boundary |
| `MacChatTurnLifecycleReducer.swift` | Reduce checked lifecycle facts into native presentation state |
| `MacChatTurnLifecycleRestartRepair.swift` | Reconcile persisted lifecycle state with exact transcript proof |
| `MacChatTurnLifecycleState.swift` | Hold payload-free lifecycle state and accepted evidence |
| `MacChatTurnLifecycleStore.swift` | `MacChatTurnLifecycleStore`; Exact-turn durable lifecycle |
| `MacChatTurnPresentationPort+Admission.swift` | Accept native chat turns and publish start evidence |
| `MacChatTurnPresentationPort+LifecycleIntake.swift` | Accept and apply native presentation evidence |
| `MacChatTurnPresentationPort+Retry.swift` | Retry a native chat turn with its retained evidence |
| `MacChatTurnPresentationPort.swift` | `MacChatTurnPresentationPort` protocol; `chatHasConversationRows`, `captureMacWorkContinuation` |
| `MacChatTurnRuntime+Commands.swift` | Bind native chat turn commands to the runtime |
| `MacChatTurnRuntime.swift` | Canonical Mac admission, lifecycle and preview state |
| `MacChatTurnStreamSettlement.swift` | Joined Mac/helper stream settlement |
| `MacChatTurnTranscriptProofReader.swift` | Read bounded exact terminal proof from a transcript |
| `MindMemoryJudgment+DigestEvidence.swift` | Redact, shape and budget the bounded judgment evidence packet |
| `MindMemoryJudgment+Interpretation.swift` | Interpret one moment and validate its returned judgment |
| `MindMemoryJudgment+Promises.swift` | Group promises against checked open Desk items |
| `MindMemoryJudgment+Recall.swift` | Score paged recall relevance and cache the checked judgments |
| `MindMemoryJudgment.swift` | Resolve judgment routes, invoke the provider and map failures |
| `ModelRound.swift` | Adapt provider movement to the model round kernel's stream |
| `ModelRoundKernel.swift` | Shared request fitting, stream consumption and incremental prose release for resident and helper turns |
| `NoEffectsTurnHost.swift` | Effect-free host profile shared by turn program calls |
| `OtherDoorTurns.swift` | Watch and settle other-session activity |
| `ParallelToolDispatch.swift` | `ParallelToolDispatch`; `isParallelSafe` |
| `PersistedToolReceipt.swift` | `PersistedToolReceipt.project`; `SwiftNativeTurnEngine.landedEffect` |
| `PersonParkedCalls.swift` | `PersonParkedCalls`: the cards a call the user decided waits on, so the call resumes as the user's when the user answers |
| `ProactiveAssistantSpeech.swift` | `speakProactively`; Locked deduplicated speech and destination reconciliation |
| `ProducedChatTurn.swift` | Result and delivery evidence held for settlement |
| `ProviderToolNameMap.swift` | `ProviderToolNameMap`: stable provider-safe tool aliases with reverse mapping to canonical dispatch names |
| `ResponseOutcomeObservationV2+Turn.swift` | `ResponseOutcomeObservationV2`: `make` |
| `SessionContextRequestBuilder.swift` | Fit the already-read replay at transcript-anchored half-budget checkpoints. |
| `SessionTurnDelivery.swift` | Session-owned live delivery and exact-run repair debt |
| `StandingBotContinuity.swift` | Helper-owned ingress and exact session ownership |
| `StandingBotSession.swift` | Helper admission, instructions, replay, tool receipts and reply settlement |
| `StructuredChatExecution.swift` | Pair a chat response with its typed execution outcome |
| `SwiftNativeChatOrchestrationClient+AttachmentPersistence.swift` | Persist attachment bytes and apply exact speech corrections |
| `SwiftNativeChatOrchestrationClient+Attachments.swift` | Trust-gated images and bounded document excerpts; audio stays attached |
| `SwiftNativeChatOrchestrationClient+CognitiveProjection.swift` | Prepare, deliver and commit the turn's cognitive projection |
| `SwiftNativeChatOrchestrationClient+Continuation.swift` | Recover saved replies and reconstruct checked continuation input |
| `SwiftNativeChatOrchestrationClient+EphemeralToolTurn.swift` | Part and ephemeral turns stamp heard and answer births through success and failure |
| `SwiftNativeChatOrchestrationClient+HumanConversationReply.swift` | `SwiftNativeChatOrchestrationClient`; `appendHumanConversationReply` |
| `SwiftNativeChatOrchestrationClient+InteractionTranscript.swift` | `SwiftNativeChatOrchestrationClient`; Locked card deduplication and redacted receipts |
| `SwiftNativeChatOrchestrationClient+LivedObservations.swift` | `SwiftNativeChatOrchestrationClient`; Explicit provenance and bounded cognitive events |
| `SwiftNativeChatOrchestrationClient+OfferedTools.swift` | Filter offered tool schemas in canonical order |
| `SwiftNativeChatOrchestrationClient+RuntimeHelpers.swift` | Hash recalled-memory identities for response context comparison |
| `SwiftNativeChatOrchestrationClient+SessionIndex.swift` | Publish session titles, counts and transcript generations |
| `SwiftNativeChatOrchestrationClient+SpeakerEvidence.swift` | Read verified speakers, joined asks and exact quoted requests |
| `SwiftNativeChatOrchestrationClient+StandingBotModel.swift` | Helper rounds consume the shared model stream and keep the helper's condition, budget and waiting state |
| `SwiftNativeChatOrchestrationClient+StructuredChat.swift` | Execute and settle the structured chat transaction |
| `SwiftNativeChatOrchestrationClient+ToolDispatching.swift` | `SwiftNativeChatOrchestrationClient`: `makeTracedGatedDispatcher` |
| `SwiftNativeChatOrchestrationClient+TranscriptAppend.swift` | Compose transcript rows, stamp provenance, commit under lock and publish |
| `SwiftNativeChatOrchestrationClient+TranscriptFailures.swift` | Record visible transcript failures and find completed runs |
| `SwiftNativeChatOrchestrationClient+TranscriptIngress.swift` | Save contact sends and user arrivals, then reconcile ambiguous writes |
| `SwiftNativeChatOrchestrationClient+TurnExecution.swift` | Execute turns through admitted routes with resolved budget and provenance |
| `SwiftNativeChatOrchestrationClient+TurnSettlement.swift` | One joined settlement stamps answer births, including silence, and preserves terminal evidence |
| `SwiftNativeChatOrchestrationClient.swift` | Construct the chat client, bind admitted provider and model, and enter chat |
| `SwiftNativeTurnEngine+AfterReply.swift` | Retain private work until the reply releases or abandons it |
| `SwiftNativeTurnEngine+AfterTurn.swift` | `SwiftNativeTurnEngine`; Owed recording before retained interpretation |
| `SwiftNativeTurnEngine+CameToMind.swift` | `SwiftNativeTurnEngine.cameToMind(after:turn:held:sessionId:surface:)`: non-preview lines first met (`FamiliarLines`) form a moment; the recorder's dispatch predicate excludes previews before familiarity and recall; memories and standing corrections share two slots a round and four a turn when live Trust permits recall at delivery, traced as `mind.came_to_mind` |
| `SwiftNativeTurnEngine+ContextAttention.swift` | Read attention evidence and admit recall for the context build |
| `SwiftNativeTurnEngine+ContextPacket.swift` | Assemble context flow, persona, tool catalog and reach |
| `SwiftNativeTurnEngine+ContextPreparation.swift` | Order context gathering and close its final summary |
| `SwiftNativeTurnEngine+ContextRecall.swift` | Read query embeddings, user memory core and recalled memories |
| `SwiftNativeTurnEngine+ContextSnapshot.swift` | Trace opening-request measurements and render bounded context snapshots |
| `SwiftNativeTurnEngine+Continuation.swift` | Admit, resume and settle a retained turn continuation |
| `SwiftNativeTurnEngine+DeterminedReads.swift` | Follow exact determined reads and record repeated receipts |
| `SwiftNativeTurnEngine+DispatchBookkeeping.swift` | Joined dispatch bookkeeping on success, failure and Stop |
| `SwiftNativeTurnEngine+DispatchRound.swift` | Prepare, claim, group and collect an offered-call round |
| `SwiftNativeTurnEngine+DispatchSettlement.swift` | Retain execution, write checkpoints and settle even on Stop |
| `SwiftNativeTurnEngine+EpisodicContext.swift` | Turn-bound continuity for the user; recent acts from records and receipts, private choices from scratch |
| `SwiftNativeTurnEngine+Intentions.swift` | `SwiftNativeTurnEngine`; Bounded live intentions from their owner |
| `SwiftNativeTurnEngine+SessionHistory.swift` | Assemble checked transcript history, bounded replay and its trace evidence |
| `SwiftNativeTurnEngine+StemEffects.swift` | `SwiftNativeTurnEngine`: `drive` (the stem's loop: runs the agent's turn part's effects, hands it each event with each result's declared effect (and, for a round's one deed whose call asked for `then_say`, its standing words as `say`), logs at every host-call boundary; the agent's own `app` calls run once as their own dispatch round through the same door and gates, and a turn may act or end before any model call; the turn returns at `reply.end` and `after`, and nothing of the agent's runs after it); after each tool round the familiarity nerve meets the turn's landed hand-work action ids (or one call repeated 3+ rounds) through `FamiliarLines` (`practice: `), and on a later meeting puts `practice` on the round's last result once a turn, traced as `practice.keep`; a `provider_failure` event carries the failure's work state and whether repair is owed |
| `SwiftNativeTurnEngine+StemModelRound.swift` | Open, stream, recover and settle a model round with bounded observation |
| `SwiftNativeTurnEngine+StemOpening.swift` | `SwiftNativeTurnEngine`: `openPart`, `openStem`, `replayRestart`, `commitDelivery` (the stem's opening: delivers the message's facts (text, door, who, verified id, trust, steering, posture), or resumes a checkpointed log and replays its saved receipts) |
| `SwiftNativeTurnEngine+StreamingToolLoop.swift` | `SwiftNativeTurnEngine`: `executeContinuationTurnBody` (the stem's loop: opens the agent's turn part and its `TurnStem` (`SwiftNativeTurnEngine+StemOpening.swift`), drives the stem (`SwiftNativeTurnEngine+StemEffects.swift`, `SwiftNativeTurnEngine+StemModelRound.swift`) and settles the part's run); the familiarity nerve's `practiceRoute` and `practiceSignal`; `joinedProse`; `took` is the after-turn line, and each part called records its rounds |
| `SwiftNativeTurnEngine+TurnReach.swift` | `SwiftNativeTurnEngine`; Frozen packet rendering, withheld-context notice and exact delivery credit |
| `SwiftNativeTurnEngine.swift` | SwiftNativeTurnEngine actor dependencies and retained task lifetimes |
| `TextMarkerCodec.swift` | `TextMarkerCodec` struct; `calls`, `throughLastMarker` |
| `ToolCallCodec.swift` | `ToolCallCodec`; Offered wire grammar; dispatch stays with the loop |
| `ToolLoopSupport.swift` | `ToolLoopTraceObservation`: retained loop evidence |
| `Turn+DispatchCancellation.swift` | Hold the dispatch cancellation flag on its turn |
| `Turn+Runtime.swift` | `Turn` holds runtime state; `ChatTurnWork` holds operation dependencies and LLMCall refinement |
| `TurnAdmission+AdmittedRun.swift` | Stop registration and session admission of an already accepted turn. |
| `TurnAdmission.swift` | Order per-session turns and release or hand off their waiting arrivals |
| `TurnArrival.swift` | Carry a door's words, attachments and row disposition |
| `TurnCallWriting+Streaming.swift` | Project a streaming tool call into its displayed name and input |
| `TurnCheckpointWriter.swift` | Serialize continuation checkpoint writes and advance retained receipts |
| `TurnContext.swift` | Prepared turn input, reach and agent-now cursor |
| `TurnDispatchClosure.swift` | `TurnDispatchClosure.withTurn`: dispatch coverage closes after the turn's deferred work or abandonment, through Stop-safe settlement |
| `TurnEngineError+ProviderFailure.swift` | Expose typed provider-failure evidence from turn errors |
| `TurnEngineError.swift` | Typed turn failures and their recovery evidence |
| `TurnEngineResult.swift` | Completed output, dispatch evidence and counters |
| `TurnLifecycleFirstOutputGate.swift` | Claim first output once |
| `TurnLifecycleTelemetry.swift` | Emit payload-free lifecycle milestones and elapsed time |
| `TurnObservation.swift` | `TurnObservation` enum; `text`, `apply`, shared trace emission in `record` |
| `TurnProgram.swift` | Hold the installed turn program, step, replay and repair it within its bounds |
| `TurnQuietHoursWindow.swift` | Read local quiet hours with checked input |
| `TurnRequest.swift` | Build the held turn with explicit ingress facts |
| `TurnRoundEvents.swift` | Order provider movement and readable arrivals in one stream |
| `TurnSettle.swift` | `TurnSettle` enum; `recordDispatch`, `requestedResultIntent`, `takeStreamSuffix`, `transcriptRow` |
| `TurnStem.swift` | `TurnStem`: one turn's living state, which the stem's stages read and write from the opening to the settlement: its inputs and part, and its mutable state grouped by owner (`Wire`, what goes to the model, with `seeded`/`reseed`; `Owed`, deliveries owed once the model reads them; `Voice`, the agent's words as they stream and are kept, with `retainProse`; `Tally`, the turn's measure); the user's turn is measured as it goes (model rounds, its own calls' tokens, minutes, the longest stretch of one round's calls repeated for `took`) |
| `TurnStreamEvent.swift` | Carry transient stream events and terminal turn results |
| `TurnToolResultPointers.swift` | Replace only overflowing tool-result bodies with pointers to their exact retained bytes. |
| `TurnWeigh.swift` | Invoke checked CPU weighing and read its shipped seed |
| `UserEye.swift` | `UserEye`: the agent's attunement to the user's eye: a revision the user made of the agent's words, held for its next turn in that conversation as one line in its inner stream, stamped on provider acceptance |
| `UserTurnStamp.swift` | Verified-user turn stamps with checked locked writes |
| `VoiceInputCapture.swift` | Consent-driven capture with terminal quality and audio attachments |
<!-- END GENERATED BLUEPRINT -->

#### Cognition

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Cognition/ -->
| File | Owns |
|---|---|
| `Attended.swift` | Carry the evidence admitted into a thought |
| `AttentionState.swift` | Retain attention batches, crossings and returns |
| `AttentionStream.swift` | Deliver cognitive thoughts, returns and rest through the attention stream |
| `AutonomousPursuitProposer.swift` | `AutonomousPursuitProposer`. |
| `CapsulePreviewInfo.swift` | Identify the cognitive capsule preview's source |
| `CaringReceiptLog.swift` | Read and amend checked caring receipts |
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
| `NativeCognitionRuntime+AssociationRejection.swift` | Reject exact memory associations after authority checks |
| `NativeCognitionRuntime+Attention.swift` | Admit committed attention, serialize weighing, ignite thoughts and settle sleep |
| `NativeCognitionRuntime+BodyContinuity.swift` | Restore and persist checked organism continuity |
| `NativeCognitionRuntime+BodyEvidence.swift` | Read checked device, provider, memory, dream and approval evidence |
| `NativeCognitionRuntime+CarriedDelivery.swift` | Run habits, deliver fixed words and reconcile their settlements |
| `NativeCognitionRuntime+ConversationGap.swift` | Find conversation-gap candidates and check provenance |
| `NativeCognitionRuntime+Deadlines.swift` | Register and fire coalesced cognition deadlines |
| `NativeCognitionRuntime+DreamThemes.swift` | Read cached dream themes and extract bounded themes |
| `NativeCognitionRuntime+Events.swift` | Admit cognitive events and record intake failures |
| `NativeCognitionRuntime+Expectations.swift` | Refresh the organism's expectation horizon |
| `NativeCognitionRuntime+Lifecycle.swift` | Bootstrap the mind, close admission and settle final saves |
| `NativeCognitionRuntime+LivedMoments.swift` | Journal owed moments, readmit them and repair checked reads |
| `NativeCognitionRuntime+MomentFolding.swift` | Serialize mind and body folds and replay unfinished shares |
| `NativeCognitionRuntime+Notify.swift` | `NativeCognitionRuntime.innerStateReading`. |
| `NativeCognitionRuntime+Organism.swift` | Admit organism signals and affect updates |
| `NativeCognitionRuntime+Preferences.swift` | `NativeCognitionRuntime` preferences, checked configuration refresh and onboarding transitions |
| `NativeCognitionRuntime+ProviderEvidence.swift` | Read checked provider-path evidence for the body |
| `NativeCognitionRuntime+ProviderLifecycle.swift` | Observe provider call lifecycle events |
| `NativeCognitionRuntime+ProviderVitals.swift` | Read persisted provider vitals and admit somatic transitions |
| `NativeCognitionRuntime+Pursuit.swift` | Observe and retain checked Desk context |
| `NativeCognitionRuntime+QueueCausalRelease.swift` | Release exact causal and news waits |
| `NativeCognitionRuntime+QueueMoments.swift` | Admit, post and schedule queue occurrences |
| `NativeCognitionRuntime+Readouts.swift` | Read checked cognitive observatory and Doctor evidence |
| `NativeCognitionRuntime+Reflection.swift` | Retain reflection work and settle its receipts |
| `NativeCognitionRuntime+Replay.swift` | Integrate retained replay evidence into cognition |
| `NativeCognitionRuntime+Rhythm.swift` | Track verified-user rhythm and sense when night is due |
| `NativeCognitionRuntime+RunNow.swift` | `MindClockVerb`, `MindClockResult`. |
| `NativeCognitionRuntime+SourceWakes.swift` | Source observations and checked care-movement consumption |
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
| `ResidentAttention.swift` | Hold the resident attention projection and its checked updates |
| `SignedPeerEvidence.swift` | Carry signed peer contact evidence and clamp receipt time |
| `SignedPeerEvidenceStore.swift` | Read and write checked root-scoped signed peer evidence |
| `StudioWanderLane.swift` | The hour's installation, material and Desk projection of its ordinary thought |
<!-- END GENERATED BLUEPRINT -->

#### Connectors

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/Connectors/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/Connectors/ -->
| File | Owns |
|---|---|
| `ConnectorActionPlatform.swift` | `ConnectorActionPlatform` protocol; `spotlight`, `postMessage`, `macAssistantStatusClient` |
| `ConnectorActions.swift` | `ConnectorActions`: shared admission; CodexHandoff identity; redacted native reads; journal gaps |
| `ConnectorHealthDecay.swift` | Connector proof freshness and receipt-backed health decay. |
| `ConnectorOAuthRegistry+EntryRead.swift` | Connector registry entry reads under the persistence lock |
| `ConnectorOAuthRegistry.swift` | Registry owner: `mutateConnectorRegistryEntry` |
| `ConnectorProofLedger.swift` | Checked writes and reads of connector proof receipts. |
| `ConnectorRegistryActions.swift` | Workspace registry reads and writes; disconnect intent precedes credential removal |
| `LocalPIMConnectorActions+Authorization.swift` | EventKit read/write grants, permission prompts and wizard status |
| `LocalPIMConnectorActions+Calendar.swift` | EventKit calendar and free-busy reads, title-only projection and exact date bounds. |
| `LocalPIMConnectorActions+CalendarMutations.swift` | Checked EventKit calendar creation, modification and deletion. |
| `LocalPIMConnectorActions+Reminders.swift` | Reminder CRUD; exact IDs; unknown saves and unavailable callbacks stay explicit |
| `LocalPIMConnectorActions.swift` | Shared EventKit grants, checked query flags and Calendar/Reminders refusals |
| `LocalPIMStore.swift` | `LocalPIMStore`: main-actor mutations, queue-confined reads and nonisolated callbacks |
| `NativeOAuthFlow+Connectors.swift` | `NativeOAuthFlow`: `saveInlineConnector`, a connector card's token save (Slack, Telegram) |
| `NativeOAuthFlow+Slack.swift` | `saveSlackToken` verifies via `SlackWebAPI`; SlackCredentials owns revision-checked publication |
<!-- END GENERATED BLUEPRINT -->

#### ContextFlow

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ContextFlow/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ContextFlow/ -->
| File | Owns |
|---|---|
| `ContextCompiledProjectionProvider+Verification.swift` | Verify prepared atoms against canonical sources and surfaces |
| `ContextFlowInvalidationRelay.swift` | Relay invalidations to the attached ContextFlow runtime |
| `DerivedPersonaPinInvalidationSink.swift` | Invalidate derived pins when persona sources change |
| `DispatchContextMemoryPressureObserver.swift` | `DispatchContextMemoryPressureObserver`: cancellable shared memory-pressure subscription; ContextFlow retains policy |
| `KnowledgeGraphContext.swift` | `KnowledgeGraphContext`: bounded selectable graph atoms; canonical verification |
| `MemoryContext.swift` | `MemoryContext`: canonical records, immutable untrusted-source entities and hashes |
| `NativeContextFlowConfiguration.swift` | `NativeContextFlowConfiguration`: checked modes; absent defaults; invalid unavailable |
| `NativeContextFlowRuntime+QueryEmbedding.swift` | `NativeContextFlowRuntime`: actor-owned joined embeddings and epoch-checked cache |
| `NativeContextFlowRuntime.swift` | `NativeContextFlowRuntime`: checked admission, joined lifecycle, health events, drain and provenance |
| `NativeContextMemoryProvenance.swift` | `NativeContextMemoryProvenance.attach`: advisory lookup on the exact lease |
| `NativeContextProjectionText.swift` | Normalize projection text, dates and trigger tokens |
| `PersonaContextFlowProvider.swift` | `PersonaContextFlowProvider`: persona mirrors and file watches with provenance |
| `REMPinRebuildCoalescer.swift` | Coalesce REM pin rebuild requests |
| `ResidentWorkContext.swift` | `ResidentWorkContext`, `ResidentWorkDecisionNeed`: provenance without work authority |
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

Phone transcript reads use the plain projection reader, never the Mac's saved-row
publication. Snapshot encoding, payload/wire hashing, revision wrapping and file
inspection run off main; main holds lifecycle/publication state and takes finished
values. Snapshot payload clocks describe the state's last change, never a repeated read.
The writer canonicalizes sorted-key JSON and compares its payload digest with the
last committed digest before adding its revision envelope. Equal digests skip file
reads; the armed file observer owns wire-integrity reconciliation and invalidates
damaged files' digests before repair. There is no per-filename clock filter.
Unchanged state preserves the file and sends no digest; unchanged
digest metadata is not rewritten. Integrity repair and explicit republication
retain their owned demand. Cognition events compare the phone-visible organism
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
The forwarder checks named Stop after session preparation, before registering
the task that can offer the message to an open turn. The execution claim
checks Stop again under the admission row's lock.
Accepted CloudKit actions retain their tasks through actual settlement. Accepted
actions keep their captured ledger directory for completion. An action retired
before dispatch restores only its exact written reservation to `received` at
the captured path, leaving changed rows intact.
Accepted phone turns remain registered until their forwarder settles; remote
Stop is the separate explicit cancellation path. Completion markers survive until
their bookkeeping succeeds. The local chat transaction retains the delivery evidence.
The snapshot integrity owner observes exact snapshot files and `snapshot_skips`
before launch reconciliation. The launch pass retries skipped groups. Later passes coalesce behind
the writer and retry skipped groups when their failure map changes.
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

`MobileSnapshotBuilder` encodes snapshots. History pages check the transcript generation before and after the read.
The builder reuses compressed group statuses for equal committed bytes and disk
stamps. The face and chat budget checks share the same exact-byte encoder memo
as publication. Settled overview values, Desk projections and checked routing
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

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/DeviceSync/ -->
| File | Owns |
|---|---|
| `ChatDeliveryReceiptStatus.swift` | Saved outbound receipt vocabulary, including pre-dispatch refusal, and delivery confirmation. |
| `CloudKitAccountProbe.swift` | Opt-in CloudKit account status protected by the entitlement preflight. |
| `DeskNeedsUser.swift` | Desk ask evaluation and observed evidence of questions and answers. |
| `DeviceSync.swift` | Canonical-root phone runtime composition and Desk attention delivery. |
| `DeviceSyncStorage+OwedOutcomes.swift` | Retained phone outcome scan and revision-checked read cache. |
| `DeviceSyncStorage.swift` | Serial phone storage work and retained outcome-read state. |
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
| `LivingAttentionPolicy.swift` | `LivingAttentionPolicy.organismNeedsAttention`; Desk owns attention for work that needs the user. |
| `MacPhoneRequestChannel.swift` | Authenticated phone-request results; sends retain exclusion until completion. |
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
| `MacSyncEngine+SnapshotProjections.swift` | Phone source reads and projections of work, memory, Inspector and runtime state. |
| `MacSyncEngine+Snapshots.swift` | Revision-fenced phone snapshot pass orchestration and shared pass accounting. |
| `MacSyncEngine+Storage.swift` | `MacSyncEngine`, `DeviceSyncStorage`; Checked replay/digest and ledger storage. |
| `MacSyncEngine+Telegram.swift` | `MacSyncEngine`: `telegramSnapshotData` |
| `MacSyncEngine+WorkActivity.swift` | `MacSyncEngine`, `startWorkActivityObservation`, `requestWorkActivityPublication` |
| `MacSyncEngine.swift` | Snapshot/inbox lifecycle state; durable scoped Stop and active phone turns. |
| `MacSyncInboxAction.swift` | Shared `InboxAction` alias and checked remote message/transaction filename identities |
| `MacSyncMobileNotificationRelay.swift` | Sole registration writer; immutable publication intents keyed by the canonical event |
| `MacSyncSnapshotIntegrity.swift` | Checked integrity reconciliation of files in the phone snapshot manifest. |
| `MemoryRecord+PhoneSnapshot.swift` | Phone reading copy initialized from the canonical memory record. |
| `MobileDesk.swift` | Desk rows, current Table drawings and checked phone projection. |
| `MobileDeskReadingCopy.swift` | Reading copies of Desk sections for signed phone publication. |
| `MobileInbox.swift` | Inbox rows projected into the phone snapshot format. |
| `MobileNotificationDeliveryReceipt.swift` | CloudKit alert/result receipts; optional APNs wakes never prove display. |
| `MobileSnapshotBuilder.swift` | Bounded mobile projection encoding and signed Desk Table drawings. |
| `NativeAgentNotificationDefaults.swift` | `NativeAgentNotificationDefaults`; Shared title resolution. |
| `PairedPhoneStore.swift` | Canonical pairing-array mutations; local approval authority excluded from export and sync. |
| `PairingSecret.swift` | `PairingSecret`; Device-only secret, explicit rotation and readback. |
| `SnapshotFileDigest.swift` | Snapshot payload and phone wire digests. |
| `SnapshotFileWriteResult.swift` | Snapshot file outcome with written or unchanged digest. |
| `SwiftNativeAPNSSender+Delivery.swift` | Transport-owned APNs fan-out, per-target receipts and confirmed token retirement. |
| `SwiftNativeAPNSSender+Readiness.swift` | Checked pairing, registration and optional APNs configuration. |
| `SwiftNativeAPNSSender.swift` | One APNs sender actor owns bounded transport, credential state, JWT reuse/expiry, rejection holds and signing |
| `WorkActivityPushRegistration.swift` | Push registration, retained start reservations and pairing fingerprints. |
| `iCloudBridge+ChatAdmission.swift` | One durable ledger for admission, Stop, linked and unlinked signed reply recovery and settlement. |
| `iCloudBridge+Connection.swift` | Checked CloudKit/account setup; push and lifecycle events own drains. |
| `iCloudBridge+DeliveryReceipts.swift` | Signed phone receipts accept their matter's phone obligation at arrival; transport evidence journal |
| `iCloudBridge+Pairing.swift` | Exact-item reconciliation gates signing; account claims and phone connection facts. |
| `iCloudBridge+Publication.swift` | Pairing-bound canonical status/catalog groups, presence and progress. |
| `iCloudBridge+Receiving.swift` | Authenticated phone receipt, retained drains and signed inbound delivery. |
| `iCloudBridge+ReplyDelivery.swift` | Observed acceptance, retained signed recovery and stable control and reply identities. |
| `iCloudBridge+SessionDelivery.swift` | Bound device route; conflated progress joins before terminal recovery. |
| `iCloudBridge.swift` | Canonical chat ledger; push/lifecycle receives never select a timed alternate reader. |
<!-- END GENERATED BLUEPRINT -->

#### DoctorChecks

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/DoctorChecks/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/DoctorChecks/ -->
| File | Owns |
|---|---|
| `AbilityFilesCheck.swift` | Check ability and bundled seed integrity |
| `AutoDoctorConfig.swift` | Retain checked automatic Doctor configuration |
| `ChatMessagesIntegrityCheck.swift` | Check bounded message samples and cache matching file readings |
| `ChatSessionsCheck.swift` | Check the canonical conversation index |
| `CoreMLEmbedderCheck.swift` | Measure installed embedding and repair a refused epoch |
| `DoctorChecks.swift` | Ordered Doctor inventory; StorageCheck-first setup; concurrent readings and scoped repair |
| `DoctorEmbeddingDownloadCheck.swift` | `DoctorEmbeddingDownloadCheck` enum; embedding download health `read`, `repair` |
| `DoctorPlainCopy.swift` | Render Doctor status as plain text |
| `DoctorReadings.swift` | Checked findings and recovery; explicit human_action; CheckResult report/experience projection |
| `DoctorReadout+Config.swift` | Read and validate automatic Doctor configuration |
| `DoctorReadout.swift` | Persist Doctor snapshots and project readings and repairs |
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
| `PersonaEngineCheck.swift` | Check persona compilation, profile and genesis |
| `PromptPrefixHealthCheck.swift` | `PromptPrefixHealthCheck`: measured prefix/cache health from turn and provider evidence |
| `RunLedgerIntegrityCheck.swift` | Check run ledger integrity and retain damage evidence |
| `RuntimeJSONStoresCheck.swift` | Check stored JSON shapes with owner-specific absence handling |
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
| `DreamArchiver.swift` | Archive aged diary entries while holding the dream reservation |
| `DreamCycleContracts.swift` | Dream reports, source ports, effect requests and receipts |
| `DreamCycleRunner+Messages.swift` | `DreamCycleRunner`, `gatherRecentMessagesAcrossSessions`: oldest-first whole exchanges. |
| `DreamCycleRunner+PendingWork.swift` | Reconcile diary publication and deliver retained effects |
| `DreamCycleRunner.swift` | Reserve dream work, gather evidence, publish diary rows and settle effects |
| `DreamEntry.swift` | Encode durable diary entries and retain unknown fields |
| `DreamNight.swift` | `DreamNight`, `DreamDiaryWeeks`. |
| `DreamPart.swift` | Night-owned dream and REM policy calls; redacted evidence and checked returns before run accounting |
| `DreamPayload.swift` | `DreamPayload`, `DreamClaim`, `DreamLesson`. |
| `DreamPendingWork.swift` | Encode durable pending work and advance its journal checkpoints |
| `DreamPersonaContext.swift` | Read checked persona inputs and render shared dream and REM context |
| `DreamProvenance.swift` | `DreamEntryProvenance`, `DreamClaimSection`, `DreamSourceRef`. |
| `DreamREMCycle+Consolidation.swift` | Validate REM support and generate checked proposals |
| `DreamREMCycleError.swift` | Name checked diary and cycle failures |
| `DreamREMGatePolicy.swift` | Decide dream and REM admission from the supplied facts |
| `DreamREMSchedule.swift` | Project dream and REM due times in the local calendar |
| `DreamRunReservation.swift` | `DreamRunReservation` struct; `acquire`, `release` |
| `FileBackedDreamDiary+PendingWork.swift` | Publish and recover checked diary bytes |
| `FileBackedDreamDiary.swift` | Publish and read checked file-backed diary entries |
| `REMConsolidator+GrowthEviction.swift` | `REMConsolidator`: `runGrowthEviction` |
| `REMConsolidator.swift` | `REMConsolidator`, `runWeeklyREM`: weekly claim, verified proposals and settlement |
| `REMGrowthEvictionHistory.swift` | Retain and reconcile exact displaced Growth passages |
| `REMGrowthWriter.swift` | Write approved Growth passages under the owner lock |
| `REMPinsReader.swift` | `REMPinsReader`: checked mtime-cached pin reads; only absence is empty, unavailable bytes throw to the caller; `latest` |
| `REMProposalStore.swift` | Store, deduplicate and compact REM proposals, cards and decisions |
| `REMReport.swift` | Internal REM results and encoded run-report payloads |
| `REMTombstoneStore.swift` | Fingerprint denials and read and write checked REM tombstones |
| `SwiftNativeDreamREMCycle.swift` | Dispatch cycle work and retain dream and REM accounting |
<!-- END GENERATED BLUEPRINT -->

#### EngineRuntime

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/EngineRuntime/`

`NativeAgentEngine` owns composition, startup, bundled seed installation
and shutdown. Its `EngineFaceActs` routes typed Face commands to the
engine's owners.

`DeskFacade` builds and publishes one retained board revision using a shared
snapshot time for sequencing and row projection. It installs the next row
deadline from that revision. The deadline and system clock, time zone and
calendar-day changes trigger a refresh.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/EngineRuntime/ -->
| File | Owns |
|---|---|
| `AgentContactRow.swift` | Shared contact health and per-door grants |
| `AgentVoice.swift` | Agent name grammar and lock-protected live voice shared across presentation surfaces |
| `AppConnectorActionPlatform.swift` | Perform platform effects for connector actions |
| `AppConnectorStatusPlatform.swift` | Read Mac-specific connector status and grants |
| `ApprovalLoadFailurePresentation.swift` | Explain a failed approval read with the retained row count |
| `ApprovalNotificationDelivery.swift` | Approval observation delivers conversation cards; ForPerson owns the inbox reading and owed doors |
| `ApprovalRequest+Recovery.swift` | Project retained approval decisions and recovery routes |
| `ApprovalsFacade.swift` | Publish checked approval reads and compare and settle decisions |
| `AttentionDeliveryPorts+EngineDelivery.swift` | Connect phone and engine attention delivery |
| `BodyChatCommands.swift` | Body-owned Mac admission, selection, commands and turn presentation without a mounted window |
| `BodyField+Rooms.swift` | Room-facing console and application snapshot and the body's four-hour window history |
| `BodyField.swift` | Gated body joints, turn-free room readings, structural wakes and daily front-app and place happenings |
| `BodyNerve.swift` | `BodyNerve`: each beat re-reads the body; a newly felt deviation becomes a somatic signal and a fault owes repair, kept with why it is owed (a failure settles only by a pass) |
| `BotsFace.swift` | Helpers rows and brief document bodies from the helper owner; Run once and Paused call their owners |
| `BrowserRuntimeStatus.swift` | Browser recovery availability |
| `CapabilitiesFace+ActionSections.swift` | Present connector and native actions and checked readiness |
| `CapabilitiesFace+Inventory.swift` | Read senses, grown abilities, chat tools and guidance |
| `CapabilitiesFace+Verbs.swift` | Prepare checked capability row effects |
| `CapabilitiesFace.swift` | Compose owner-backed capability readings for the face |
| `CapabilitiesFaceHost.swift` | Mac effects supplied for capability rows |
| `ChatExport.swift` | Render conversation and message Markdown exports |
| `ChatMessage.swift` | Checked transcript codec and shared chat protocol conformances |
| `ChatMessageMetadata+Tags.swift` | Stored tags for setup, transcript and turn failure |
| `ChatShellConversationRow.swift` | Project conversation titles, previews, sorting and room classification |
| `ChatShellEnvelope.swift` | Project message provenance and bridge routing metadata |
| `ChatShellOpeningLine.swift` | Read and cache revision-keyed opening speech and last turns |
| `ChatStreamingTailBox.swift` | Live streaming tail and its settled content |
| `ChatToolCatalogSnapshot+Status.swift` | Read checked tool availability from a catalog snapshot |
| `ChatTranscriptCache.swift` | `ChatTranscriptCache`; One decoded disk revision shared by transcript readers |
| `ClockFeedState.swift` | Current clock rows or clock-read failure |
| `CodexAccountModelCatalog.swift` | `CodexAccountModelCatalog.modelCatalogItems`: the Codex models a person can select |
| `CognitionViewFacade.swift` | Read and control cognition, diary and context health |
| `ConnectorActionRecord+Statuses.swift` | Check and project connector dispatch status |
| `ConnectorActionRegistry.swift` | Stored connector action registration and dispatch receipts |
| `ConnectorFace+Agents.swift` | Connectors' agent rows: contact doors, their threads and the user's send; Connect, Test and Disconnect ask in a new Mac chat; a read never discovers; each row is a door call, and the agent verbs no other verb runs run here |
| `ConnectorFace+Phone.swift` | Connectors' iPhone rows: iCloud pairing facts, paired devices, notification route, phone senses; Pair, Remove and Rotate are the user's; each row is a door call, and the pairing verbs no other verb runs run here |
| `ConnectorFace+Telegram.swift` | Connectors' Telegram rows: transport health, the user's levers (on, token card, who may reach, mention, model), receipts, blocked and errors; each row is a door call, and the Telegram verbs no other verb runs run here |
| `ConnectorFaceState.swift` | Resolve connector readiness for presentation |
| `ConnectorReadiness+Face.swift` | Read accounts, secrets and workspace rows and route account effects |
| `ConnectorReadiness+LocalIntegrations.swift` | Read local connector proof and readiness |
| `ConnectorReadiness+Mobile.swift` | Credential-free mobile snapshots and checked mutations |
| `ConnectorReadiness.swift` | Connector snapshots, readiness observation and coalesced EventKit invalidation for Calendar and Reminders watches |
| `ConnectorRecord+Face.swift` | Present connector records as readiness, row words and attention |
| `ConnectorRecord.swift` | `ConnectorRecord`, `ConnectorActionRecord` and descriptor readiness projection |
| `ContactAddressBook.swift` | ContactListFacade owns checked address-book doors and their LatestRead publication |
| `ContactConversationReads.swift` | Canonical contact history, helper results and isolated live flights |
| `ContactThreadReadouts.swift` | Root-scoped contact and independent helper watches; checked in-memory publication feeds the Helpers face |
| `ContextReceiptProjection.swift` | `ComposerContextReceiptRow`, `ComposerContextReceipt`, `ComposerContextReceiptState`, `ContextReceipts` |
| `ConversationSearch.swift` | Canonical conversation ranking, saved-result readers and cause-preserving message index |
| `CountsFeedProjection.swift` | `CountsFeedProjection`: off-main counts and availability assembly, comparison and feed publication |
| `CountsStatusProjection.swift` | `CountsStatusProjection`: ordered off-main health, capture, download and toast values, plus phone page invalidation |
| `DeskActionOutcome.swift` | Success and wording for a Desk action |
| `DeskActionResultReader.swift` | Interpret tool receipts for Desk actions |
| `DeskActivityPresentation.swift` | Desk availability, movement and expiry; a job carrying an item is its movement |
| `DeskBoardRead.swift` | Checked Desk snapshot and independent source failures |
| `DeskFacade.swift` | Publish checked Desk board revisions, live updates and waiting counts |
| `DeskFaceActions.swift` | Desk's Mac-only places (editors, palette, clipboard, the item shown) as links its rows open, and the owner code behind desk.refresh, desk.remind and desk.veto |
| `DeskFaceItem.swift` | The selected Desk item or execution's canonical details, dependencies, pursuit, notes and references as Desk packet facts |
| `DeskPagePresentation.swift` | Desk page snapshots, measured activity, parking and next state deadline; stuck-reason and chat-draft words |
| `DeskQuickAction+Presentation.swift` | Pending wording for Desk actions |
| `DeskTaskStart.swift` | Started Desk item and its carrying job |
| `DeskToolDispatchRouter.swift` | Dispatch a user Desk click through gated admission and report its outcome |
| `DiagnosticsPacket.swift` | Diagnostics' packet for `native-diagnostics`: measured verdicts and row keys, each action calling its Doctor verb |
| `DoctorFacade+CapabilityActions.swift` | Verified exports live in Doctor, publishing start and settlement to Capabilities |
| `DoctorFacade+FirstTurnRefresh.swift` | `DoctorFacade`; One launch refresh after durable terminal evidence |
| `DoctorFacade+StatusChecks.swift` | `DoctorFacade`; Native Desk and Activity evidence with authored narration |
| `DoctorProviderPathReading.swift` | Capture route faults before catalog recovery |
| `DreamDiary.swift` | Retain bounded diary results and repair evidence |
| `DreamEntry+Text.swift` | Project dream entry text into plain readout |
| `EngineAgentBridgeCompletionSender.swift` | Deliver bridge completion to local chat, connectors and the phone |
| `EngineBackgroundWorkHost.swift` | Platform effects supplied to resident background work |
| `EngineBackgroundWorkPort+MaintenanceParts.swift` | Effect-free authored maintenance words, deadlines and trigger choices |
| `EngineCapabilityLifecycle.swift` | `CapabilityLifecycleCommands`, `ability_manage`, `Parts`, `CapabilityCommandOutcome` |
| `EngineCarriedHabits.swift` | Join terminal and dispatch evidence off-turn to record carried-work trials from the agent's thoughts |
| `EngineCognitionModels.swift` | `LivingStatusSnapshot` and `DreamReport` completion and status interpretation |
| `EngineComposition.swift` | Root-bound body ports forward typed matters to the attention router |
| `EngineConnectors.swift` | `NativeAgentEngine.withPartDoor`; Checked connector reads and rooted gated execution |
| `EngineDaySense.swift` | Clock-driven day perception with authorized calendar titles, posted once per local day as a world happening |
| `EngineDeskFailure.swift` | `DeskFacade.loadFailure` |
| `EngineDeviceSyncPlatform.swift` | Platform-supplied Mac effects for phone requests |
| `EngineDoctor.swift` | Shared report availability, route health, liveness and checked publication |
| `EngineDoctorRuntime+Cognition.swift` | `EngineDoctorRuntime`; Mounted cognition health and canonical phone authority |
| `EngineDoctorRuntime+HealthReads.swift` | Merge live Doctor checks into reports and bound completed-report reuse for support snapshots |
| `EngineDoctorRuntime+Measurements.swift` | Mounted provider, memory, tool, transport and organ health |
| `EngineDoctorRuntime+Repairs.swift` | Owner repairs with receipts; search stays on its configured endpoint |
| `EngineDoctorRuntime.swift` | Frozen repair admission, cancellation, rechecks and obligations |
| `EngineFaceActs+Capture.swift` | Finite native capture reads and checked Diagnostics run presentations |
| `EngineFaceActs+Cognition.swift` | Copied Observatory commands use the resident mind's checked outcomes and configuration |
| `EngineFaceActs+CredentialReads.swift` | Credential reconciliation reads owners without repeating saves or provider requests |
| `EngineFaceActs+Owners.swift` | Body onboarding and research acts return their owner's checked outcomes |
| `EngineFaceActs+SettingsConnectors.swift` | Connector settings use credential and allowlist owners, then reconcile their live transport |
| `EngineFaceActs+SettingsPrivacy.swift` | Typed credential redaction for body failures and probe replies before either face transport |
| `EngineFaceActs+SettingsProviders.swift` | Provider acts use checked routing transactions, credential owners and committed account readbacks |
| `EngineFaceActs+SettingsTrust.swift` | Trust revision reads and preset acts with locked edit admission and committed policy readback |
| `EngineFaceActs.swift` | Body act dispatch, renderer-call attachment and connection-owned observation lifetimes |
| `EngineFaceCognitionProjection.swift` | Frozen Observatory detail becomes finished controls, sections, body signals and provenance rows |
| `EngineFaceContextProjection.swift` | Connection-held context summary rows; saved disclosure belongs to the document demand |
| `EngineFaceMacControlProjection.swift` | Driver and Trust events publish the canonical Mac-control presentation |
| `EngineFaceMindProjection.swift` | Independently held memory, cognition and event-driven context health presentations |
| `EngineFaceProjection.swift` | Body owner observations assemble finished Shared presentations off main, without consulting face slots |
| `EngineFaceThreadProjection.swift` | Finished contact rooms, helper history and record-bound Stop/resend commands |
| `EngineFaceWorkProjection.swift` | Finished Desk search/details, Make grants and version-bound Sense presentations from body owners |
| `EngineHome.swift` | Home's packet read for `native-home` with the cognition runtime's attention reading; its rows' keys carry their calls |
| `EngineICloudIncomingTurnPort.swift` | Admit and settle incoming CloudKit turns |
| `EngineInbox.swift` | Root-specific ForPerson inbox reading and face-change subscription lifetime |
| `EngineMacIntegration.swift` | `MacIntegrationFacade`, `LatestRead`; Shared checked grants and watch readiness |
| `EnginePageVerbs.swift` | Packet key calls and page-owned verbs through the user's app door |
| `EnginePartWake+Execution.swift` | Admit and run parts and habits, retain receipts and classify outcomes |
| `EnginePartWake.swift` | Watch and index sources, deliver wakes and retain held work |
| `EngineProviderHelpers.swift` | Checked account contracts, inheritance and committed routing publication |
| `EngineProviders.swift` | One checked root-specific settings/catalog owner across surfaces |
| `EngineSleep+Night.swift` | `EngineSleep`: night cursor, decided-trial settlement and durable surprise-window accounting |
| `EngineSleep.swift` | `EngineSleep`: evidence-based trial and candidate readings, measured costs and explicit source gaps |
| `EngineTelegram+Commands.swift` | Checked token/configuration mutations and diagnostic receipts |
| `EngineTelegram.swift` | `TelegramFacade.loadStatus`, `load`, `refresh`; Checked transport and diagnostic reads |
| `EngineTrust.swift` | Checked policy, audit and capability publication through canonical mutation owners |
| `GraphUpkeepOwner.swift` | One owner holds reviewed orphan identities and consumes their Apply token exactly once |
| `HostVerbEffect.swift` | Host action effect prepared by its owner |
| `LivingStatusFileWatch.swift` | Observe durable inputs to the living-status reading |
| `LivingStatusOwner.swift` | Coalesce and publish living-status readings |
| `LivingStatusRefreshCoalescer.swift` | `LivingStatusRefreshCoalescer` struct; `requestRefresh`, `completePass` |
| `MacAssistantParts.swift` | Admit local assistant parts and project native recovery wording |
| `MacChatMessageProvenance.swift` | Fixed provenance labels |
| `MacChatTurnExecution.swift` | `NativeAgentEngine`, `TurnsFacade.runtime`, `MacChatTurnPresentationPort`; Ordered stream settlement |
| `MacChatUnreadSessions.swift` | `MacChatUnreadSessions`; Phone activity remains unread until its chat opens |
| `MacIntegrationDeliveryActions.swift` | Rooted integration execution with native evidence and shared notification delivery |
| `MemoryFacade.swift` | Canonical memory projections; committed column-region observations and checked graph reads through LatestRead |
| `MemoryProposalRecord+Mobile.swift` | Encode memory proposals for the phone |
| `MemorySearchReading.swift` | One memory search's checked reply, independent of later snapshot publication |
| `MindLifetime.swift` | `MindLifetime`: the body's one mind, absent until setup; one serial owner of start, reset and close |
| `MobileToolCatalog+DesktopSnapshot.swift` | Project the credential-free phone tool inventory |
| `NAProviderCatalogProvider+DesktopSnapshot.swift` | Project providers and account readiness for the phone |
| `NamedRow.swift` | Look up exact or named rows and report stale selections |
| `NativeAgentAppChatSurfaceProfile.swift` | Production chat surface defaults and approval filing |
| `NativeAgentEngine+ChatSurfaces.swift` | Slack and Telegram ingress; speech permission episodes use the body attention port |
| `NativeAgentEngine+CognitionFace.swift` | Cognition and memory upkeep packets, held collection reads and canonical user commands |
| `NativeAgentEngine+CollectionPackets.swift` | Dream and graph packets, revision-bound collection demands and canonical selected items |
| `NativeAgentEngine+ConnectorFace.swift` | Assemble the Connectors page and route its verbs |
| `NativeAgentEngine+ContactCommands.swift` | User-initiated sends, original-scope Stop and held-message withdrawal |
| `NativeAgentEngine+Desk.swift` | Admit new user Desk tasks and start their carrying jobs |
| `NativeAgentEngine+DeskFace.swift` | The Desk packet `native-desk` draws: its facts, its rows' keys, Reminders levers, Veto key levers, Needs you's answers |
| `NativeAgentEngine+DeviceSyncHelpers.swift` | `botsShelfRead`, the phone's helpers snapshot and its agent thread: read, or the user's words sent through the door |
| `NativeAgentEngine+DeviceSyncSnapshots.swift` | Publish phone snapshots and route phone face actions |
| `NativeAgentEngine+DiagnosticsLivingStatus.swift` | Attach diagnostics and face observations to living status |
| `NativeAgentEngine+DocumentRead.swift` | Canonical document and structured page reads with held revision-checked phone continuations |
| `NativeAgentEngine+Dreams.swift` | Manual and scheduled dreams share one matter and delivery receipt; previews commit nothing |
| `NativeAgentEngine+InboxFace.swift` | Inbox's one face reads ForPerson's matters, put-away ones as folded history, the agent's own decisions of one kind under one row; each answer is its one door call, the user's tap and the agent's call alike |
| `NativeAgentEngine+IntentChat.swift` | `NativeAgentEngine.replyToIntent`; Capture location before queue admission |
| `NativeAgentEngine+Launch.swift` | Ordered process admission, resident startup and launch reconciliation |
| `NativeAgentEngine+LaunchSeeds.swift` | Install, follow and retire bundled ability seeds |
| `NativeAgentEngine+MemoriesFace.swift` | Owner-backed memory facts, row calls, review levers, search and refresh |
| `NativeAgentEngine+MountedTranscriptRefresh.swift` | Mounted conversations read the store when it publishes; no turn refreshes a view |
| `NativeAgentEngine+NotificationActions.swift` | `NativeAgentEngine.handleNotificationAction`; Authenticated native response admission |
| `NativeAgentEngine+Pages.swift` | The pages registered on `engine.pages`: the agent's pages (the part that draws each and its owner's packet read, levers included), the stem's lever pages (their native read), the agent's own pages, and the one way a tap runs a row's call |
| `NativeAgentEngine+PersonalityMinds.swift` | Personality's levers: Memory and mind (`personality.mind`, a group transaction) and Reset identity (`personality.reset`, the onboarding reset), and the owner code behind both |
| `NativeAgentEngine+Quit.swift` | Close admission and drain turn, producer and resident settlement |
| `NativeAgentEngine+ResidentRefresh.swift` | `NativeAgentEngine`; Defer mind/context reload until admitted turns settle |
| `NativeAgentEngine+ScheduledWork.swift` | Attention's night (as many dreams as the day needs, one matter for them all) and the clock's part schedules, watches, scans and helpers |
| `NativeAgentEngine+SessionDelivery.swift` | Bound-route reply delivery through canonical transcript and transport journals |
| `NativeAgentEngine+SettingsStatus.swift` | Settings runtime evidence and remedies read cognition, Trust, Mac permissions and memory owners |
| `NativeAgentEngine+Tools.swift` | Construct and serve scoped engine app doors |
| `NativeAgentEngine+TrustFace.swift` | Trust's What I may do card, checked policy, Mac grants, peers, receipts, privacy and backup controls |
| `NativeAgentEngine+TrustReadings.swift` | Trust's security, live macOS grants (the reach and per-app Automation), watches and activity readings with source failures; each action its door call |
| `NativeAgentEngine.swift` | Root composition; Chrome refusals tell ForPerson and Activity follows its changes |
| `NativeAgentEnginePorts.swift` | Mac app ports supplied at engine construction |
| `NativeAgentWidgetSnapshot.swift` | Shared widget wire and stale-activity interpretation; compiled directly into the widget extension |
| `OtherRunningChats.swift` | Read concurrent work in other conversation rooms |
| `PanelFreshnessOwner.swift` | `PanelFreshnessOwner`: canonical panel receipts, ordered refresh admission and off-main face publication |
| `PartDoor.swift` | Hold scoped execution through the admitted app door |
| `PersonaFacade.swift` | Checked profile and document publication with independent save/read outcomes |
| `PersonalityFace.swift` | Personality's packet for `native-personality` and its page levers (minds, reset) |
| `PresentationFaces.swift` | Root-scoped authored copy from frozen inputs; each copy key posts its finished snapshot to the face feed |
| `PresentationValues.swift` | Shared health and capability presentation values and display-string truncation |
| `ProviderChoices.swift` | Provider catalogs and shared descriptor, auth and reasoning conversion |
| `ProviderFaceProjection.swift` | Ordered off-main provider settings and conversation control projection |
| `ProvidersFacade+Adoption.swift` | Transactional Chat adoption preserving intentional overrides and pending edits |
| `ProvidersFacade+Probe.swift` | `ProvidersFacade`, `clearProvider`; Native probes and matched credential verification |
| `ProvidersFace.swift` | Checked provider pages and native group, sign-in and CLI-consent acts |
| `PursuitVeto.swift` | Settle user vetoes through the Desk store |
| `RuntimeReadError.swift` | `RuntimeReadError`: unreadable feed detail shared by checked runtime readers |
| `RuntimeReadProjection.swift` | Checked activity and observed context usage; unknown measurements stay unavailable |
| `RuntimeReadouts+Configuration.swift` | `RuntimeReadouts.Configuration`; Checked search and routing configuration reads |
| `RuntimeReadouts+Feeds.swift` | Run history, browser status and bounded evidence tails |
| `RuntimeSummaryModels.swift` | `KernelGuardrail`, `AutonomyKernelSummary`; Policy-only summaries |
| `SensesFacade.swift` | `SensesFacade`: the work pane's sense view, current against the senses as last read, refreshed by their owners |
| `SessionFaceProjection.swift` | Publish ordered session-list, navigation and search faces |
| `SettingsFace.swift` | Registry, notification policy and search service rows; every control and action calls its owner |
| `SettingsFeedProjection.swift` | Ordered settings-group admission, off-main projection and equal-value suppression |
| `SettingsInnerLifeStatus.swift` | Settings inner-life runtime status and its provider, model or reapply remedy |
| `SyncFacade.swift` | `SyncFacade`, `LatestRead`; Checked pairing and owed key publication |
| `TelegramEvidence.swift` | Transport health, checked diagnostics and native receipts |
| `TelegramTestResponse.swift` | Telegram reply delivery and result models |
| `TodayConversations.swift` | Read revision-aware Today transcript and contact evidence |
| `TodayDreamDigest.swift` | Read the latest dream title and mood |
| `TodayReadout.swift` | Observe, coalesce and publish Today source changes |
| `TodaySource.swift` | Read distinct Today sources and retain their gaps and destinations |
| `TodayWords.swift` | Today text, count and time formatting |
| `ToolCatalogStatus.swift` | Tool availability and status words |
| `ToolReceipts.swift` | Frozen tool facts, shared status and exact successful persona-write receipts |
| `ToolsFacade+CapabilityActions.swift` | Mac actions and browser previews use canonical routes and publish their cached state |
| `ToolsFacade.swift` | Read and publish tool catalogs, authored tools and action receipts |
| `TranscriptAttachmentPreview+Path.swift` | Read preview metadata from saved attachment paths |
| `TranscriptAttachmentPreviews.swift` | Prepare and cache attachment thumbnails |
| `TranscriptReadout+Attachments.swift` | Attach prepared previews to transcript groups and cards |
| `TranscriptReadout.swift` | Transcript/card structures, page-bounded inline mounts and structural message grouping |
| `TranscriptRowFace+Mac.swift` | Mac and phone transcript row faces; unreadable tool input names its cause. |
| `TranscriptsFacade+Reading.swift` | TranscriptsFacade canonical file/index reads, retention and one-revision card/attachment preparation |
| `TranscriptsFacade+SessionMutations.swift` | Canonical session creation, archive and generation-checked clearing |
| `TranscriptsFacade.swift` | Root-scoped transcript extents, press, live rows and session publication scheduling |
| `TrustFaceGuardrails.swift` | Policy-derived guardrail rows and the lock rows read from `PermissionLaw` and levers for Trust’s shared face |
| `TurnCardReadout.swift` | `TurnCardReadout`; Off-main lifecycle and canonical approval projection |
| `TurnContinuationRuntime.swift` | Resume interrupted turns, return Desk waits and settle replies |
| `TurnFaceProjection.swift` | `TurnFaceProjection`: off-main finished turn faces, ordered from canonical owners and deduplicated before posting |
| `TurnsFacade+ScreenPreview.swift` | `TurnsFacade.receiveScreenPreview`: off-main encoded masked preview, scoped to its exact active turn |
| `TurnsFacade.swift` | Operational turn/Stop facade, off-main face publication and independent read-only panes |
| `UserFacingError+EngineRoute.swift` | Plain failure remedies and full-width POSIX error interpretation |
| `WakeResetThrottle.swift` | Throttle URLSession resets and reconcile the engine on wake |
| `WorkOverviewRead+Today.swift` | Select Today approvals, Desk counts and conversations |
| `WorkOverviewRead.swift` | `WorkOverviewRead`, `project`, `row`, `text`; items needing the user's attention and the agent's jobs at work |
| `WorkStatusPublication.swift` | Coalesced board publication for attention and widget; unknown identity withholds its name |
<!-- END GENERATED BLUEPRINT -->

#### SchedulerExecution

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/SchedulerExecution/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/SchedulerExecution/ -->
| File | Owns |
|---|---|
| `ClockWork+Cycles.swift` | The dream and REM cards' wording and today's diary entries |
| `ClockWork+ScheduledReads.swift` | Read watch deltas and scheduled scan news |
| `ClockWork.swift` | Settle dream and REM cycles and deliver their matters |
<!-- END GENERATED BLUEPRINT -->

#### SlackBot

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/SlackBot/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/SlackBot/ -->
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

#### StandingBots

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/StandingBots/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/StandingBots/ -->
| File | Owns |
|---|---|
| `BotArtifact.swift` | Helper run artifact references and metadata. |
| `BotAuditRow.swift` | Helper definition change evidence. |
| `BotDefinition+Cadence.swift` | Standing helper cadence and scheduled job timing. |
| `BotDefinition.swift` | Saved helper definition, job, cadence and budget. |
| `BotDefinitionStore.swift` | Atomic definition/audit persistence, exact session ownership and typed edits |
| `BotEventIntake.swift` | `BotEventIntake` enum; `router`, `slackMessage` |
| `BotEventRouter.swift` | Accepted Slack events routed into eligible standing helper runs. |
| `BotEventStore.swift` | Durable last-events.json evidence and event retention. |
| `BotEventTrigger.swift` | Slack helper triggers, incoming event identity and matching. |
| `BotHeadline.swift` | `BotHeadline` enum; `make`, `clipped` preserve whole-word reply headlines |
| `BotMissedRun.swift` | Evidence of a missed scheduled helper run. |
| `BotRunLimits.swift` | Canonical run and model budget limits. |
| `BotRunQueue.swift` | `BotRunQueue`; `enqueue`, `presence`, `refusal`: commit claim/refusal before removal; daily reservations |
| `BotRunStatus.swift` | Standing helper execution and approval states. |
| `BotRunner.swift` | `BotRunner` actor; `run`, `ask`: shared admission, accounting and typed notification verdicts |
| `BotRunnerScheduler.swift` | `BotRunnerScheduler`: helper cadence declarations, queued runs and durable scheduling failures |
| `BotsShelfRead.swift` | `BotRunnerScheduler.BotSchedule` drives shared shelf, Desk and phone classification |
| `ShelfEntry.swift` | Durable Shelf run evidence, provenance links, spend and results. |
| `ShelfStore+ApprovalReconciliation.swift` | `ShelfStore`: all readers project canonical approval decisions after shelf evidence |
| `ShelfStore+ReadValues.swift` | Shelf read pages, cursors and index rows. |
| `ShelfStore.swift` | `ShelfStore`; `append`, `settleApproval`: indexed history, canonical approvals and exact notification acknowledgement |
| `StandingBotSchedule.swift` | `StandingBotSchedule` enum; `parse`, `words` |
| `StandingBotsDisk.swift` | `StandingBotsDisk` struct; `validatePath`, `locked` |
| `StandingBotsError.swift` | Standing helper storage and scheduling errors. |
| `Turn+Bots.swift` | `Turn` part standing bots own: the authenticated event a helper run answers |
<!-- END GENERATED BLUEPRINT -->

#### TelegramBot

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/TelegramBot/`

For an explicit Telegram resend, `TelegramAssistantDeliveryDriver` clears
and persists any saved rejection or unknown outcome before checking the
delivery hold.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/TelegramBot/ -->
| File | Owns |
|---|---|
| `SwiftNativeTelegramBot+CommandPolicy.swift` | Parts author menu/help words; native code owns reserved controls, provenance and writes |
| `SwiftNativeTelegramBot+Commands.swift` | Telegram slash commands dispatched into their destination conversation. |
| `SwiftNativeTelegramBot+ModelSelection.swift` | Telegram model menu construction and callback controls. |
| `SwiftNativeTelegramBot+PartPolicy.swift` | Parts draw checked choices; native code owns callback admission and routing writes |
| `SwiftNativeTelegramBot+Restart.swift` | Telegram restart command admission and reply settlement. |
| `SwiftNativeTelegramBot.swift` | Telegram bot client, checked configuration and send lanes. |
| `TelegramAPIFailure.swift` | Telegram API failure evidence and known refusal classification. |
| `TelegramAPIResponse.swift` | Telegram Bot API envelopes, method results and structured response parameters. |
| `TelegramApprovalHandling.swift` | `TelegramApprovalHandling`: a card's button or a slash decision names one action of its matter's Inbox row |
| `TelegramAssistantDeliveryDriver.swift` | `TelegramAssistantDeliveryDriver`, `onDelta`, `finalize`: join before final send |
| `TelegramBot+APIHelpers.swift` | `_tgBuildBotURL`: canonical path-segment and query encoding for Telegram Bot API URLs |
| `TelegramBot+Config.swift` | `voice_max_bytes`, `ownerUserId`, `readConfigurationStatus`: locked grants and revisions |
| `TelegramBot+Settings.swift` | Mobile operation prerequisites delegate saved field validation to `TelegramConfig.validateSavedConfiguration` |
| `TelegramBotError.swift` | Telegram request and transport failure wording. |
| `TelegramCallbackPayload.swift` | Shared Telegram callback envelope identity and command admission. |
| `TelegramChatHandling.swift` | Sender identity stays separate from chat identity; handlers return reply faces |
| `TelegramCommandMenuStatus.swift` | `TelegramCommandMenuStatus`: command-menu synchronization status contract |
| `TelegramCommandRegistry.swift` | Telegram command identity, registry and slash parsing. |
| `TelegramCommandSender.swift` | Checked Telegram command sends to a selected chat or topic. |
| `TelegramDestination.swift` | Telegram chat and forum-topic destination identity. |
| `TelegramInputRichMessage.swift` | Typed rich Telegram input, blocks, table cells and attachments. |
| `TelegramLongPollSession.swift` | Per-session offset and health checkpoint state for Telegram long polling. |
| `TelegramMediaAttachment.swift` | `TelegramMediaDownloader`: bound declared and actual bytes |
| `TelegramMemoryWriterBridge.swift` | Telegram memory-write bridge through the canonical memory owner |
| `TelegramModelMenu.swift` | Telegram model choices, current route and callback selection mapping. |
| `TelegramModelSelectionHandling.swift` | `TelegramModelSelectionCallback`: checked callback identities |
| `TelegramNotificationDelivery.swift` | `TelegramPollLoop.notificationOutcome`: accept only complete chunked sends; failures after accepted parts remain unknown and cannot authorize whole-message replay |
| `TelegramOffsetCursor.swift` | `TelegramOffsetCursor`: monotonic; only missing state bootstraps |
| `TelegramPollBackoff.swift` | `TelegramExponentialBackoff`, `TelegramErrorLog`: bounded locked rotation |
| `TelegramPollLoop+Approvals.swift` | `TelegramPollLoop`: an allowlisted sender's card answers go to the card's matter's Inbox row |
| `TelegramPollLoop+Chat.swift` | Telegram chat turn execution, evidence and terminal outcome. |
| `TelegramPollLoop+ChatProgress.swift` | `TelegramPollLoop`, `makeTurnProgressCard`, `makeAssistantDelivery`, `makeProgressSink` |
| `TelegramPollLoop+Commands.swift` | Verified Telegram slash admission and checked command dispatch. |
| `TelegramPollLoop+Media.swift` | `TelegramPollLoop`: `chatAttachment`, `caption`, `unsupportedAttachmentKind` |
| `TelegramPollLoop+ModelCommands.swift` | Verified model menu commands, callback admission and model selection. |
| `TelegramPollLoop+Retry.swift` | Explicit Telegram retry of retained delivery and exact saved answers. |
| `TelegramPollLoop+SessionDelivery.swift` | Resolve bound destinations and join previews before journal recovery |
| `TelegramPollLoop+StateReceipts.swift` | `TelegramPollLoop`: sole checked state.json reader and mutation owner (`readState`, `mutateState`) for polling and status consumers; only missing state is empty, and unreadable/non-object state fails with a dedicated telegram/state.json error and is never overwritten; bot ingress validates its current identity without global-storage migration; `inferDataRoot`, `writeStatePatch`, `botTokenFingerprint`, `discoverSenders`; bounded setup pages persist in the canonical inbox before the bot cursor advances |
| `TelegramPollLoop+Status.swift` | Telegram command status and bounded turn previews. |
| `TelegramPollLoop+Transport.swift` | Checked Bot API calls; one send per admission; server-prescribed pacing and per-chat serialization |
| `TelegramPollLoop+TurnControls.swift` | `TelegramPollLoop`: `handleTurnControlCallback`, `refreshLiveTurnCard`, `requestLiveTurnStop` |
| `TelegramPollLoop+Updates.swift` | `TelegramPollLoop`: one claimed update's stages from durable claim to settlement: `processUpdate` (claim, offset, processing, completion), `routeUpdate` (card buttons, then the message), `readIncomingMessage` (sender, mention and attachment admission), `routeCommand`, `startChatTurn` (pinned session, Stop, tracked turn) |
| `TelegramPollLoop+Voice.swift` | `TelegramPollLoop`: `recordVoiceTranscription`, `voiceTranscriptionNotice`, `voiceAttachment` |
| `TelegramPollLoop.swift` | Durable admission; complete media preparation; admitted generation never replays from missing output; `tickOutcome` reconciles and processes durable claims before polling and processing new updates |
| `TelegramProgressFace.swift` | Per-card epoch and LatestRead cache over redacted facts; parts author progress words |
| `TelegramProviderRoutingBridge.swift` | Checked provider routing and account catalog for Telegram model selection. |
| `TelegramReplyContext.swift` | Quoted Telegram message identity and preview text. |
| `TelegramReplyPromptRenderer.swift` | Prompt rendering for quoted Telegram replies. |
| `TelegramRestartBridge.swift` | Authorized Telegram restart and deferred termination after reply attempt. |
| `TelegramRichMessageRenderer.swift` | Render Telegram rich messages for destination delivery. |
| `TelegramSessionStore.swift` | `TelegramSessionStore`: locked mint/adoption; shared anchor selects the user's DM |
| `TelegramStatus.swift` | Telegram connection and voice health, with extensible status coding. |
| `TelegramTestResult.swift` | Telegram setup send result and destination decoding. |
| `TelegramTurnCardLedger.swift` | Durable Telegram turn-card state and unchanged-write detection. |
| `TelegramTurnCardRestartRepairer.swift` | Telegram turn-card restart recovery and repair-flight ownership. |
| `TelegramTurnControls.swift` | `TelegramTurnControlCallback`: active-turn control markup and callback decoding retaining forum-topic identity |
| `TelegramTurnPresentation.swift` | `TelegramTurnPresentationPhase`: canonical lifecycle semantics |
| `TelegramTurnProgressCardDriver.swift` | `TelegramTurnProgressCardDriver`: persist terminal identity before release |
| `TelegramTurns.swift` | `TelegramTurns`: retain ownership through receipt and ingress settlement |
| `TelegramUpdate+Wire.swift` | Telegram message, update and poll decoding with exact numeric identity. |
| `TelegramUpdateClaim.swift` | Durable Telegram claim state, reply evidence and exact wire decoding. |
| `TelegramUpdateInbox+Pruning.swift` | Bounded pruning of terminal claims with revision and index checks. |
| `TelegramUpdateInbox.swift` | Checked Telegram update admission, mutation and indexed claim storage. |
| `TelegramVoiceTranscription.swift` | On-device Speech for admitted media files and Telegram voice notes, with system audio conversion for Telegram |
<!-- END GENERATED BLUEPRINT -->

#### ToolExecution

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/ToolExecution/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/ToolExecution/ -->
| File | Owns |
|---|---|
| `OwnedProgramExecution+MacOperation.swift` | Mac operation context from the held execution |
| `PartError.swift` | Part failures and staging evidence |
| `PartFileReads+ByteReaders.swift` | MIME and name reads under the text budget |
| `PartFileReads+SQLite.swift` | Bounded query over a live WAL read or a private snapshot |
| `PartFileReads.swift` | Enforce declared file reach and report file-read failures |
| `PartMIMERead.swift` | `PartMIMERead`: pure saved-message reader behind `files.mime` and the native attachment save |
| `Parts+BundledSeed.swift` | Parts bundled seed admission from the shipped current part contract; whether a kept version is that part |
| `Parts+CallValidation.swift` | static call-fit against current declarations |
| `Parts+Execution.swift` | pinned calls and pure faces; exact run admission |
| `Parts+HTTPWire.swift` | HTTP request and bounded response wire conversion for the existing resource broker |
| `Parts+Keeping.swift` | sealed keep decisions and owner-off authority |
| `Parts+Parameters.swift` | Declared input and save schemas |
| `Parts+Provenance.swift` | Author and steering attribution |
| `Parts+Reading.swift` | shared checked inventory and latest-version reads |
| `Parts+Rehearsal.swift` | Intercepted rehearsal and declared face input |
| `Parts+Save.swift` | Inherited reviews, staging and trials |
| `Parts+StoreSupport.swift` | Executable part store access and JSON support |
| `Parts+TurnProgram.swift` | The agent's own turn program, revised by ability.save under trial and the save law, the version it replaces kept as turn.prev.js |
| `Parts+Validation.swift` | Rehearsal and proof outcomes |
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

#### TrustPersistence

Directory: `Modules/NativeAgentCore/Sources/BodyRuntime/TrustPersistence/`

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentCore/Sources/BodyRuntime/TrustPersistence/ -->
| File | Owns |
|---|---|
| `BackupRecord.swift` | Persisted Trust backup catalog metadata. |
| `BackupRestoreResult.swift` | Trust backup installation, restart and inspection results. |
| `JSONDecoder+TrustBackup.swift` | Trust backup timestamp decoding. |
| `ProductionExport+Archive.swift` | Owner-selected copy scopes, coherent SQLite and credential exclusions. |
| `TrustBackupPersistence+Catalog.swift` | Verified restore points, pins and staged dependencies govern retention. |
| `TrustBackupPersistence+OffDisk.swift` | Credential-filtered coherent copies; verify before retention. |
| `TrustBackupPersistence+Restore.swift` | Validate before intent; preserve life and continuity before replacement. |
| `TrustBackupPersistence+SnapshotValidation.swift` | Complete sealed evidence, canonical persona and contained links. |
| `TrustBackupPersistence.swift` | Locked scope capture and read-only SQLite; canonical live persona. |
| `URL+NativeRelativePath.swift` | Component-wise relative URL paths for backup capture and validation. |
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
returns its own result and publishes unless a later-started operation already
published or the reader was cancelled. A committed writer publishes through
`write`, clearing earlier reads' publication rights. Keep caller-owned
publication counters out of this path.

<!-- BEGIN GENERATED BLUEPRINT: Modules/NativeAgentShared/Sources/NativeAgentShared/ Modules/NativeAgentShared/Sources/NativeAgentShared/FaceLink/ -->
| File | Owns |
|---|---|
| `AppDoorNames.swift` | Page and item aliases and authored-page identity |
| `ApprovalRequest.swift` | Mac-owned consent, execution evidence and exact chat provenance |
| `ApprovalsFace.swift` | Finished waiting approval count and read error for the face feed |
| `Base64URL.swift` | `Data.base64URLEncodedString`: unpadded base64url (RFC 4648 §5) for tokens and credentials |
| `BoardDocument.swift` | A board kept as a `.board` Make piece: one JSON document of elements, read, changed and written whole |
| `BoardGeometry.swift` | Shared board frames, hit testing, spatial reading order, containment, anchors and camera transforms |
| `BoardPainter.swift` | Shared SwiftUI painting of a board in board points, using a host palette |
| `BridgeError.swift` | iCloud container and pairing failures |
| `BridgeMessage.swift` | Signed device envelope, exact reply correlation and inner HMAC |
| `ChatAttachmentTypeResolver.swift` | Chat file types and byte limits, speech correction in attachments, and voice-draft joining |
| `ChatComposerModelGroup.swift` | Finished provider/model menu groups and their vendor sections |
| `ChatContentBlock.swift` | Literal code fences and rendered prose blocks |
| `ChatContentCache.swift` | Process-local bounded FIFO storage for parsed chat |
| `ChatLinkPolicy.swift` | Allowed link schemes and stripping untrusted links |
| `ChatMarkdownTable.swift` | `ChatMarkdownTableParser`: pure prose segmentation and alignment/cell parsing of transcript tables |
| `ChatMessageMetadata.swift` | Persisted attachment, attribution and turn metadata |
| `ChatMessageOriginMetadata.swift` | Message provenance and recorded user identity |
| `ChatMessageRecord.swift` | Persisted transcript row, metadata and card references |
| `ChatRichContentParser.swift` | Checked fenced-code and inline Markdown grammar |
| `ChatSession.swift` | Saved chat session identity and thread metadata |
| `ChatSessionNavigation.swift` | Session selection, sidebar order and reading anchors |
| `ChatSlashCommands.swift` | `ChatSlashCommandRegistry`, `ChatSlashCommandRouting`: one immutable command vocabulary and recognition |
| `ChatStreamPacer.swift` | Shared timing, reveal and settlement of streaming paragraphs |
| `ChatThreadKind.swift` | Chat thread classification and surface routing |
| `ChatTranscriptSnapshot.swift` | Published conversation, generation and paging |
| `CloudKitDeviceTransport+Messages.swift` | Signed sends and serialized two-family drains |
| `CloudKitDeviceTransport+PairingStatus.swift` | Account-slot claims, pairing, presence and serialized status delivery |
| `CloudKitDeviceTransport+Pull.swift` | Paginated record pulls with call-local traversal cursors up to the durable server-date watermark |
| `CloudKitDeviceTransport+Retention.swift` | Bounded oldest-page record retention; subsequent sweeps advance through confirmed deletions |
| `CloudKitDeviceTransport+Subscriptions.swift` | Visible alerts, silent chat/results and exact registration proof |
| `CloudKitDeviceTransport.swift` | Checked CloudKit account, push and cursor ownership |
| `Color+Hex.swift` | Fixed and appearance-aware SwiftUI hex colors |
| `ConnectorSetup.swift` | Canonical connector identity, entry routes and Slack allowlist text parsing |
| `ContextFillPresentation.swift` | `ContextFillPresentation`: context usage share of a session's window; missing measurements remain unavailable |
| `ContinuationOnce.swift` | `ContinuationOnce`: first outcome wins; typed Stop/deadline waits preserve writes |
| `ConversationAnchorPin.swift` | Saved transcript anchor and viewport offset |
| `CountStatusValues.swift` | `CountStatusValues`: health, capture, download and notice facts drawn through the counts slot |
| `CountsFace.swift` | `CountsFace`, `CountReading`, `InboxCountsFace`: finished attention, availability and status values for the Mac face |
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
| `DisplayFrame.swift` | `DisplayFrame`: the Mac window's display rhythm (macOS only); the face feed applies what arrived once per frame |
| `Experience.swift` | Canonical experiences with birth steering stamps and obligation lifecycle contracts |
| `FaceActionButtonStyle.swift` | SwiftUI action button appearance and press state |
| `FaceBesideOrBeneath.swift` | Placement of a row title beside or above its inline group |
| `FaceCollectionView.swift` | Session-held collection continuations, nested item reads and adaptive selection |
| `FaceDeliveryReceipt.swift` | Event-settled pipeline delivery with cancellation and owner-close settlement |
| `FaceDocumentView.swift` | Held document reads and the shared read-only TextKit view, selection, Find and Copy |
| `FaceDoor.swift` | Drawn acts, held document reads and navigation shared by native page doors |
| `FaceFeed.swift` | Finished values for faces, replayable connection sinks and remote applied-frame barriers |
| `FaceFormView.swift` | Shared public and protected field drawing, validation and retained form settlement |
| `FaceGroupCells.swift` | Adaptive inline group layout and width-only marker |
| `AgentScreenFace.swift` | Agent screen selection, available rooms and reading state |
| `ArtifactGrant.swift` | Granted artifact bytes or resource reference |
| `AttachmentTransfer.swift` | Transfer identity and attachment payload |
| `CardAnswer.swift` | Exact card revision and submitted fields |
| `CardIdentity.swift` | Card identity and exact revision |
| `ChatChoiceEdit.swift` | Chat provider field being edited |
| `ChatChoiceWrite.swift` | Submitted composer provider choice |
| `ChosenExclusion.swift` | File or folder exclusion returned by the chooser |
| `ChosenFolder.swift` | Folder selection and granted resource |
| `CognitionFace.swift` | Resident cognition controls and readback |
| `CommittedResult.swift` | Committed operation receipt with failure evidence |
| `ComposerAcceptedEdit.swift` | Accepted draft revision and identity |
| `ComposerControlsSnapshot.swift` | Composer control state used for a send |
| `ComposerEditDisposition.swift` | Composer edit acceptance or conflict |
| `ComposerEditRequest.swift` | Draft and compare-and-set identity |
| `ComposerEditResult.swift` | Composer edit disposition and readback |
| `ComposerSnapshot.swift` | Draft text, revision, edit time and attachments |
| `ConnectorCredentialWrite.swift` | Credential input for a connected account |
| `ContactSendRequest.swift` | Contact target and outgoing message |
| `ContactThreadFace.swift` | Contact thread lines, pending flight and commands |
| `ContactsFace.swift` | Contact inventory and reading state |
| `ContextFlowHealthFace.swift` | Context-flow health and its detail |
| `ContextReceiptFace.swift` | Context budget, included layers and read status |
| `ConversationExportRequest.swift` | Conversation identity and export destination |
| `ConversationFace.swift` | Selected conversation, reply target and startup state |
| `DeskCommandRequest.swift` | Desk command and work item identity |
| `DeskDiagnosticsFace.swift` | Desk diagnostic rows and reading state |
| `DeskPaletteFace.swift` | Desk search rows, commands and readback |
| `DocumentRequest.swift` | Session or document subject and requested presentation |
| `DocumentSubject.swift` | Typed identity of a requested document |
| `DriverIdentity.swift` | Identity for pointer or keyboard control |
| `FaceAttachment.swift` | Attachment identity, bytes or granted resource |
| `FaceClient.swift` | `FaceClient`, `FaceActHandler`: the one way a window view acts on the agent over the pipe |
| `FaceContact.swift` | Contact identity, portrait and availability |
| `FaceContactFlight.swift` | Pending contact message and delivery state |
| `FaceContactThreadCommand.swift` | Contact thread action and target |
| `FaceContextFlowHealth.swift` | Context-flow health states |
| `FaceDemand.swift` | Typed on-demand renderer reading |
| `FaceDestination.swift` | Destination identity and target item |
| `FaceEffectDisposition.swift` | Completion or skip of a renderer effect |
| `FaceEffectReceipt.swift` | Scoped renderer-effect settlement |
| `FaceEffects.swift` | Evidence of effects from an attempted action |
| `FaceEnvelope.swift` | Complete typed act/call vocabulary and correlated replies on the body–face pipe |
| `FaceGraphEdge.swift` | Graph edge endpoints, label and weight |
| `FaceGraphEntity.swift` | Graph entity identity, detail, weight and last observation |
| `FaceLink+Pipe.swift` | Ordered binary framing and parent/child pipe I/O |
| `FaceLink.swift` | Typed destinations for chat, pages, cards, dreams and web links |
| `FaceLinkLog.swift` | Body and face link record of the recent past, turned over at 32 MiB; identities and redacted failures, no payloads |
| `FaceMakeVersion.swift` | Make version identity, title and source |
| `FaceNavigationDisposition.swift` | Navigation mount, queue or unavailability |
| `FaceNavigationRequest.swift` | Destination and presentation policy |
| `FacePaletteTarget.swift` | Typed destination for a palette search result |
| `FacePresentationPolicy.swift` | Foreground or quiet presentation policy |
| `FaceReadState.swift` | Waiting, ready and unavailable feed states |
| `FaceRect.swift` | Codable rectangle for renderer geometry |
| `FaceRefreshScope.swift` | Scope for a renderer feed refresh |
| `FaceResolvedAttachment.swift` | Display source and media kind for an attachment |
| `FaceSendOptions.swift` | Chat send presentation and turn options |
| `FaceThreadLine.swift` | Thread line speaker, text and receipt |
| `FaceValueRegistry.swift` | Stable wire names for every Shared face value; unknown or ambiguous names fail decoding |
| `FaceVoicePhase.swift` | Voice operation phases |
| `FollowOutcome.swift` | Ownership result of a pointer follow request |
| `GrokCredentialWrite.swift` | Submitted Grok credential fields |
| `HelperRunsFace.swift` | Helper run results and reading state |
| `HelpersFace.swift` | Helper inventory and reading state |
| `KnowledgeGraphFace.swift` | Graph entities, relations and reading state |
| `LayoutFace.swift` | Checked shell layout and active profile |
| `MacControlFace.swift` | Mac control choices and reading state |
| `MacControlRequest.swift` | Named Mac control and supplied arguments |
| `MakeExportChoice.swift` | Make export destination choice and label |
| `MakeExportDestination.swift` | Typed destination for a Make export |
| `MakeExportRequest.swift` | Make reference, version and export destination |
| `MakePreviewFace.swift` | Selected Make version and preview data |
| `MakeShelfFace.swift` | Make versions and inventory reading state |
| `MemoryDiagnosticsFace.swift` | Memory diagnostic values and reading state |
| `MessageActionFace.swift` | Message action state and failure |
| `MoodFace.swift` | Current haze mood and priority |
| `NavigationReceipt.swift` | Navigation disposition and failure |
| `NotificationResponse.swift` | Notification response identity and selected action |
| `OAuthPresentationRequest.swift` | Authorization URL and presentation identity |
| `OnboardingFace.swift` | Onboarding guidance and available steps |
| `PageActRequest.swift` | Page control, submitted values and operation identity |
| `PageRenderRequest.swift` | Page raster request, dimensions and barrier |
| `PageRenderResult.swift` | Raster and barrier acknowledgment |
| `PaletteFace.swift` | Global search ranks, destinations and readback |
| `PartFace+CardRow.swift` | Card row projection from a published page |
| `PointerPresentation.swift` | Pointer position and current presentation |
| `ProtectedWindow.swift` | Native window identity and bounds |
| `ProtectedWindowsReport.swift` | Renderer-protected window inventory |
| `ProviderConnectionWrite.swift` | Provider connection credential request |
| `ProviderTestReply.swift` | Provider connection test outcome |
| `ProviderTestRequest.swift` | Provider test connection and model selection |
| `RendererInspectorReport.swift` | Inspector state and decoded renderer geometry |
| `ResourceGrant.swift` | Named resource bookmark and access mode |
| `RunFace.swift` | Current run and published operation state |
| `SceneReport.swift` | Renderer scene presence and geometry report |
| `SecureCardFace.swift` | Protected card entry fields and controls projected by the interaction owner without secret values |
| `SendRequest.swift` | Session-bound draft send and its options |
| `SenseViewFace.swift` | Sense inventory, selected reading and commands |
| `TranscriptReaderGeometry.swift` | Reader viewport dimensions and content position |
| `TranscriptReaderRequest.swift` | Transcript reader operation and geometry |
| `TrustPresetRequest.swift` | Requested Trust preset and confirmation |
| `UpdateInteraction.swift` | Requested update interaction |
| `UpdatePresentationEvent.swift` | Update prompt, progress and result payload |
| `UpdatePresentationRequest.swift` | Update operation and presentation event |
| `VisibleReplyReceipt.swift` | Rendered reply identity and visibility |
| `VisibleReplyTarget.swift` | Session and message identity for a visible reply |
| `VoiceFace.swift` | Voice operation, transcript and phase |
| `WireFailure.swift` | Structured face failure and localized detail |
| `WorkDetailFace.swift` | Work item detail, source and available commands |
| `WorkPaneSnapshot.swift` | Work pane page and presentation state |
| `FaceMeterBar.swift` | Visual share-of-whole meter in a row |
| `FacePageSession.swift` | Door-held edits, document demands and subject-owned operations above disposable rows |
| `FaceProtectedForm.swift` | Transient secret fields use named native receivers outside page edits and retained operations |
| `FaceReadPage.swift` | Revision-bound document chunks for the signed phone read door |
| `FaceRowView.swift` | Native row drawing, inline controls and local action settlement |
| `FaceSectionView.swift` | Shared face sections in native lists or door-supplied cards |
| `FaceStyle.swift` | Door-supplied card surface, row density, insets, type and the Reduce Motion animation gate |
| `FaceView.swift` | Shared page renderer, adaptive sections and keyboard row navigation |
| `FaceWordTitle.swift` | Bounded one-line titles and full accessibility labels |
| `Happening.swift` | `Happening` and `Thought`: the one form of every change the agent's attention takes in, and what one thought attended |
| `HazeColor.swift` | Saved haze palette and shade projection |
| `HazeMood.swift` | Room haze opacity and speed by activity |
| `HazeView.swift` | `HazeView`: shared radial haze rig, overlap cap, weight and tempo; native geometry, lifecycle and phone tab clock |
| `ICloudBridgeConstants.swift` | Bundle-owned iCloud identity and shared wire/storage namespaces |
| `ICloudChatFileAccessPolicy.swift` | `ICloudChatFileAccessPolicy.Mode`, `normalized`: invalid modes stay refused |
| `ICloudTransactionRecord.swift` | Durable request and response identity and state |
| `InboxAction.swift` | Shared signed iPhone-to-Mac inbox envelope; Codable wire schema for both transports and platforms |
| `InboxWireModels.swift` | Inbox rows and `InboxActionVocabulary`: signed actions; `view` stays phone-local |
| `InspectorFace.swift` | Inspector membership, redacted cards and pure shared collection/document projection |
| `InspectorModels.swift` | Shared checked content-free Inspector turn summaries and mobile tool catalog rows |
| `JSONByteScanner.swift` | JSON byte spans; callers own validation and duplicate keys |
| `KnowledgeGraphEdgeWireSnapshot.swift` | `KnowledgeGraphEdgeWireSnapshot`: checked edge decoding; platforms own UI identity |
| `LatestRead.swift` | `LatestRead`: owner-isolated reads return their result; publication advances only |
| `MacClipboard.swift` | Main-actor replacement of the Mac pasteboard with plain text |
| `MacControlPolicyWireSnapshot.swift` | `MacControlPolicyWireSnapshot`: policy projection; TrustCenter owns authority |
| `MacControlWorkbenchAction.swift` | Workbench action routes and category-policy availability shared by body and renderer |
| `MacVolumeRequest.swift` | Absolute Mac output volume percentage bounds |
| `MemoriesFaceTarget.swift` | `MemoriesFaceTarget`: the exact places a Memories row leads (graph, upkeep, a memory, a rejected proposal) |
| `MemoryModels.swift` | Memory/proposal values preserve absence and source timestamps |
| `MobileAppSettings.swift` | `MobileAppSetting`: owner-projected settings; unavailable rows retain read failures |
| `MobileConnectorSnapshot.swift` | MobileConnectorSnapshot: credential-free connector state and available phone controls |
| `MobileDeskSnapshot.swift` | `DeskKind`, `DeskStatus`, `WorkOverview`: bounded Desk copies; no decision authority |
| `MobileHelpers.swift` | Revisioned helper edits and reading copies; explicit Fast intent |
| `MobileSnapshotStatus.swift` | `NAMobileSnapshotGroup`, `groups`: live phone snapshot input declarations |
| `MobileTelegramSnapshot.swift` | Credential-free Telegram settings, model and poll-loop readback |
| `MobileTrustAction.swift` | Closed `MobileTrustAction` requests; TrustCenter retains policy authority |
| `MobileVoicePreference.swift` | Read-only Mac voice preference carried by the core mobile snapshot |
| `MobileWorkActivity.swift` | Bounded mobile experience projection, activity DTOs and revisioned experience snapshot |
| `ModuleLog.swift` | Module diagnostic formatting and credential scrubbing |
| `MultimodalAttachment.swift` | Live attachment identity, media and speech |
| `NAChatDirection.swift` | Signed message delivery directions |
| `NAChatMessageCodec.swift` | CloudKit chat record encoding and decoding |
| `NAChatMessageFields.swift` | Shared CloudKit chat field values |
| `NADeviceRole.swift` | Mac and phone sync roles and inbound direction |
| `NADeviceSyncRecordType.swift` | CloudKit device-sync record families |
| `NAMacPresence.swift` | Mac presence renewal and phone contact window |
| `NAPhoneForegroundPresence.swift` | Signed phone activity and verification window |
| `NativeAgentRadius.swift` | Shared control and card corner radii |
| `NativeAgentSpacing.swift` | Shared spacing and page inset dimensions |
| `NativeCollectionPages.swift` | Shared graph collection and item projections from canonical device or body readings |
| `NativePanelPresentation.swift` | macOS shared-folder picker, bookmark grants and cancellable save and confirmation sheets |
| `NativePersonInput.swift` | Shared user-input provenance for body input and renderer hand-back controls |
| `NativeTimestampFormat.swift` | Per-thread wire timestamp formats and Foundation parsers; explicit precision, UTC suffixes and calendar-day zones |
| `NotificationCenter+Synchronous.swift` | Synchronous delivery of typed messages on the posting thread or requested queue |
| `OperationWaitBudget.swift` | Wait ceiling while the producer retains settlement |
| `OrganismLivingStatus.swift` | `OrganismLivingStatusFile`: read-only body status; unavailable stays explicit |
| `PageCatalogPublished.swift` | Notification announcing publication of the page catalog |
| `PageFacePublished.swift` | Notification carrying the published page identity |
| `PanelFreshnessFace.swift` | Shared panel refresh receipts and selected panel reading state |
| `PartFace+Text.swift` | Page prose, committed form values and Table boundary readings |
| `PartFace.swift` | Shared page values, documents, typed forms and installed-phone notes; feed keys and catalog |
| `PartFaceSnapshot+Text.swift` | Snapshot prose and native levers for the agent door and Telegram |
| `PersistedAttachment.swift` | Saved attachment reference and preview |
| `PersonaDocument.swift` | Shared finished personality document used by the editor and agent pages |
| `PersonaModels.swift` | Shared persona values and name validation; PersonaEngine owns identity |
| `PhoneConnection.swift` | `NAPhoneConnection`: pairing/transport/exchange assessment; `NAPhoneStanding`: connected and can-approve |
| `PhoneMacControlAction.swift` | Phone Mac-control routes with native executors; Trust admission stays separate |
| `PhonePlaceEvent.swift` | `PhonePlaceEvent`: authenticated cross-device place observations |
| `PhoneRequest.swift` | `PhoneRequest` and `PhoneRequestResult`: typed signed request/result bodies over the existing device chat lane |
| `PhoneSenseEvent.swift` | Authenticated phone observations and setup evidence; confidence never proves absence |
| `ProviderAuthModePicker.swift` | Canonical advertised authentication choices; a saved mode the account no longer offers selects nothing |
| `ProviderAuthStatus.swift` | `ProviderAuthStatus`: credential-proof display; providers own dispatch eligibility |
| `ProviderCatalogFaceValues.swift` | Shared provider catalog display values |
| `ProviderCatalogStatus.swift` | `NAProviderCatalogStatusCodec`: credential-free metadata over device status |
| `ProviderCatalogWireModels.swift` | Shared provider/model values and group vocabulary; callers own reasoning policy |
| `ProviderRoutingFaceValues.swift` | Checked routing and preference values shared by execution and faces |
| `ProviderSettingsFaceValues.swift` | Finished provider settings, conversation controls and catalog values for the face feed |
| `QuietToolPage.swift` | Shared page definitions and authored-page descriptions |
| `RunDocument.swift` | One saved run's complete read-only document, shared by every door |
| `RunKindVocabulary.swift` | Safe display names for extensible run kinds |
| `RunRecord.swift` | RunRecord: shared Codable run-history fields |
| `RuntimeHealth.swift` | RuntimeHealth: Doctor verdict, independent runtime reachability and report availability |
| `SHA256Hex.swift` | `SHA256Hex`: the full lowercase hexadecimal SHA-256 of bytes or of UTF-8 text |
| `ScopedWaiter.swift` | `ScopedWaiter`: one-shot parking; cancellation and deadlines release only their parker |
| `SecretActionEnvelope.swift` | `SecretActionEnvelope`: shared wire field and decryption for authenticated secret actions |
| `SelectableFaceRowText.swift` | macOS row text selection and copy |
| `SessionContextStatus.swift` | Conversation input-budget use, turn deltas, selected model and context receipt |
| `SessionListFace.swift` | Conversation column rows and reading state |
| `SessionNavigationFace.swift` | Selected session and navigation readback |
| `SessionRowFace.swift` | Conversation list row title, preview and unread state |
| `SessionSearchFace.swift` | Conversation search results and reading state |
| `SettingsFace.swift` | Finished settings groups, preference scalars and permission-dock words at the settings feed key |
| `SharedBoardCanvasView.swift` | Shared board gestures, field edits, spatial accessibility and keyboard navigation |
| `SheetTable.swift` | A table kept as a CSV or TSV file, read and written by the standard quoting rules |
| `ShotgunShortcut.swift` | Shared Shotgun keyboard shortcut cases, storage key and display titles |
| `SidebarItem+Rail.swift` | Ordered rail rows and app items from a surface layout |
| `SidebarItem.swift` | Shell places, destinations, tab homes, door names, labels, symbols, rail rows and ordered page tabs |
| `SimpleViewMode.swift` | Canonical view preference key and offered window modes |
| `SkillBuildRequestPresentation.swift` | `SkillBuildRequestPresentation`: typed outcome of the Face's skill-build draft request |
| `SpeechUtterance.swift` | `SpeechUtterance`: original recognition evidence and compact uncertainty |
| `StableHash.swift` | SHA-256 identity UUIDs over exact UTF-8, full hex over sorted JSONEncoder output, and FNV-1a-64 |
| `StoreReloadDebouncer.swift` | `StoreReloadDebouncer`, `Timer`: one reload in flight until actual exit |
| `StreamingParagraphText.swift` | Visible streaming paragraph words and incomplete markup edges |
| `SurfaceLayout.swift` | Saved layout vocabulary, seed and projection to surfaces |
| `SurfaceLayoutAvailability.swift` | Checked layout readback and shipped content names |
| `SurfaceLayoutFailure.swift` | Layout repair location, detail and action |
| `SystemToast.swift` | `SystemToast`, `SystemToastCenter`: replace-by-ID notices and owned dismissal timers |
| `TextClipping.swift` | Character prefixes with required nonnegative limits or negative limits meaning unlimited |
| `TextNormalization.swift` | Trimmed lowercase, collapsed whitespace and lowercase word keys shared across surfaces |
| `ToolActivityPresentation.swift` | `ToolActivityPresentation`: bounded display copy; execution stays unchanged |
| `ToolEvent.swift` | Tool invocation and result metadata for a transcript |
| `TranscriptAttachmentHosts.swift` | `TranscriptAttachmentHosts`, `TranscriptAttachmentFrame`: one retained hosted view per attachment block, measured at the column width and placed over its paragraph, and the self-measuring root it draws in |
| `TranscriptAttachmentPreview.swift` | Embedded PNG preview for a transcript attachment |
| `TranscriptAttributes.swift` | Codable transcript attributes preserved by the press and TextKit's native bridge |
| `TranscriptBlock+MessageActions.swift` | Structural admission for transcript message actions |
| `TranscriptBuild.swift` | Content-keyed conversation blocks for the press and phone |
| `TranscriptDocument.swift` | The conversation as one document on Mac and iPhone: blocks, attachment references, the block ids both sides derive |
| `TranscriptLayout.swift` | `TranscriptParagraph`, `TranscriptFragment`, `TranscriptFoldFragment`, `TranscriptLayoutDelegate`, `TranscriptAttachment`, `TranscriptShapes`: paragraph kinds and gaps, fragment and bubble geometry, the fold chevron, fold hiding, attachment room and decoration shapes for Mac and phone |
| `TranscriptLiveMarkdown.swift` | Incremental complete markdown blocks, one reparsed open tail and source-to-glyph reveal cuts |
| `TranscriptMarkdown.swift` | A message's markdown as document pieces (paragraphs, lists, headings, quotes, code, tables), stamped as blocks |
| `TranscriptPress.swift` | Actor-owned transcript blocks, rendered paragraphs and acknowledged per-reader edit scripts |
| `TranscriptReaderCore+Copy.swift` | Visible selection and Markdown copy projection |
| `TranscriptReaderCore.swift` | TextKit document edits, place, paced reveal, folds and hosted views |
| `TranscriptReaderReceipt.swift` | Press script and reveal acknowledgments |
| `TranscriptReaderRules.swift` | Platform policy inputs for transcript readers |
| `TranscriptRenderer.swift` | `TranscriptRenderer`, `TranscriptLook`, `TranscriptFoldLink`: one block as one styled paragraph on the press, shared header and provenance heights, and each platform's look |
| `TranscriptRevealMapping.swift` | Parser-position glyph cuts shared by Mac and phone transcript renderers |
| `TranscriptRow.swift` | The row a conversation's face is built from, the same on the Mac and the iPhone, and its groups: tool runs, mirrored cards, replies, quiet gaps, and the reply that hosts a run's cards |
| `TranscriptRowFace.swift` | Mac-owned transcript presentation carried to the phone |
| `TrimmedText.swift` | `trimmedNonEmpty` on `String` and `String?`: whitespace and newlines trimmed, nil when nothing is left |
| `TrustPolicy.swift` | Shared checked policy presentation and its typed surface values |
| `TurnFace.swift` | `TurnFace`, `TurnSessionsFace`, `TurnElsewhereLine`: turn values and quiet cross-conversation movement drawing |
| `TurnSecretRedactor.swift` | `TurnSecretRedactor`: shared credential recognition; callers own size bounds |
| `UserDisplayFormatters.swift` | Shared timestamp, path and compact duration display; timestamp parsing is cached |
| `UserMessageIntentSignals.swift` | `UserMessageIntentSignals`: lexical signals grant no effect authority; the window and the body read one control-phrase match |
| `View+Message.swift` | Synchronous main-actor notification delivery for mounted views |
| `VoiceNoteBubble.swift` | Mac/phone voice-note face; original audio, playback and expandable transcript |
| `VolumeIO.swift` | Serial off-pool filesystem work; issued writes own physical completion |
| `WorkPaneFace.swift` | Shared Work pages: Steps, Screen, version-bound Make controls and owner-resolved preview leaves |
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
| `native-memories.js` | ability `native-memories`: Draw the Memories page from the memory owner's packet: what I keep, what is waiting, what search found, what I let go, and every gap by name. |
| `native-memory-upkeep.js` | ability `native-memory-upkeep`: Draw memory upkeep, its checked diagnostics and each unavailable reading from the memory owner's packet. |
| `native-messages.js` | ability `native-messages`: Read Messages conversations and history from chat.db and send texts through Messages, with the recovery words for each failure reason. |
| `native-morning-brief.js` | ability `native-morning-brief`: Compose the morning brief and propose its inbox card from checked native source packets. |
| `native-notes.js` | ability `native-notes`: Apple Notes: find, read, create, update and delete notes, and make folders, through the app's own scripting, with named read gaps and recovery wording for every refusal. |
| `native-personality.js` | ability `native-personality`: Draw the Personality page from the persona owner's packet: who I am, my persona documents, how I am becoming, and my dreams. |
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

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/ -->
| File | Owns |
|---|---|
| `ActionResponseWaiters.swift` | Signed action-response wait, arrival and settlement |
| `ActivityView.swift` | Phone Activity and Inbox review, signed decisions and navigation |
| `AdvancedPresentation.swift` | Shared mobile presentation and design samples |
| `AdvancedSnapshotRefreshOutcome.swift` | Checked diagnostics snapshot refresh result |
| `AdvancedView.swift` | Agent and Advanced indexes over shared faces, local destinations and native pairing |
| `AgentNameCache.swift` | Pairing-bound lookup and storage of the display name |
| `AliveCards.swift` | Native card surfaces, sections, pairing-row insets and footnotes |
| `AliveConnection.swift` | Shared Mac connection wording, pairing guidance and snapshot freshness |
| `AliveControls.swift` | Status lights, search, glass controls and haze swatches |
| `AlivePage.swift` | Native list page, headers, list environment and scroll-edge fades |
| `AlivePalette.swift` | Phone haze colours, contrast tokens and page metrics |
| `AliveRoom.swift` | Phone room and chat-driven mood presenting the shared `HazeView` |
| `AliveWords.swift` | Count and identifier wording for phone screens |
| `ChatModels.swift` | Chat values, runtime controls and Mac transcript projection onto ChatMessage |
| `ChatPresentation.swift` | Chat controls and picker presentation; model controls read the shared `iCloudSyncEngine.surfaceModels` projection |
| `ChatReplyNotificationKeys.swift` | Sendable pairing and session keys for a reply alert |
| `ChatReplyNotificationPresentation.swift` | Whether the foreground conversation owns a reply alert |
| `ChatStore+ICloudReplies.swift` | Signed delivery evidence before early exits; shared terminal/snapshot settlement preserves partial words |
| `ChatStore+PendingExchanges.swift` | Durable reply observation; unknown delivery retains its exact request and late replies |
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
| `ChatView+Notices.swift` | One condition-bound banner lane for chat, sync and voice notices |
| `ChatView+Thread.swift` | Conversation document, Inbox cards and actions, composer, Latest and shared options sheet |
| `ChatView.swift` | Conversation state, session navigation and anchor reconciliation; composes thread, composer, choices and notices |
| `ComposerUITextView.swift` | UIKit editor width and intrinsic size invalidation |
| `ComposerVoiceMicrophone.swift` | Mic gestures and accessible dictation, voice-note recording, cancel and lock |
| `ContentView.swift` | Phone shell, primary navigation and pending notification destinations |
| `DiagnosticsView.swift` | Mac diagnostics face and phone push, verification, refusal and connection evidence |
| `DictationComposer.swift` | Capped full-width dictation and live waveform; redraw independently of chat |
| `FaceActOutcome+Phone.swift` | Phone action failure with dispatch effect evidence |
| `FaceRouter.swift` | Shell link handling for faced pages |
| `FailingMacRecord.swift` | Durable Mac record refusal and reason |
| `Haptics.swift` | Phone interaction and reply haptics scoped to capture state |
| `ICloudBridgeRejectedMessage.swift` | Rejected message identity and its expected reply |
| `ICloudUnverifiedRecord.swift` | Retained unverified signed transport record |
| `InboxAction+Phone.swift` | Signed phone Inbox action identity and stamping |
| `InboxItemRecord.swift` | Phone Inbox row projection from the shared wire record |
| `InboxStore.swift` | Inbox refresh; the Mac's routed alert is the phone's only inbox alert |
| `KnowledgeGraphView.swift` | Device-local graph pages, held queries and revision-bound collection/item reads |
| `MacActionReceipts.swift` | Mac Tools receipt identities, original retry values and approval reconciliation |
| `MacBridgeClient.swift` | Signed iCloud chat transport, pairing and connection observation |
| `MacSnapshotFreshnessBadge.swift` | Group rebuild failure and phone snapshot freshness display |
| `MacSnapshotRead.swift` | Mac capture revision and decoded payload |
| `MacToolsPresentation.swift` | Mac policy remedies, requested volume and off-main Spotlight result decoding |
| `MacToolsView.swift` | Shared forms and receipt rows over policy-gated signed Mac controls |
| `MobileAgentThreadView.swift` | Shared contact conversation rows and retained message form over the signed Mac owner |
| `MobileAppIntents.swift` | Named-agent Siri/Shortcuts actions, including authenticated foreground talk entry and ordinary Ask replies |
| `MobileAttachmentMenu.swift` | Phone photo, file and paste attachment entry |
| `MobileChatComposerField.swift` | Composer draft field, layout and focus binding |
| `MobileChatDraft.swift` | Observable phone composer draft |
| `MobileComposerTextView.swift` | UIKit text and focus bridging for the SwiftUI composer |
| `MobileDemandFacePage.swift` | On-demand page item and its navigation |
| `MobileDeskBoard.swift` | Table board drawing, note edits and settlement |
| `MobileDocumentPage.swift` | Signed document demand and native reader mounting |
| `MobileFaceDestination.swift` | Typed destination and navigation within the phone page stack |
| `MobileFacePage.swift` | Mounted phone page shell and page stack |
| `MobileFaceRow.swift` | Phone row rendering and link handling |
| `MobileFaceRows.swift` | Remote page rows and leaf rendering |
| `MobileIntentRuntime.swift` | Paired Shortcuts agent validation, chat replies and approval settlement |
| `MobileLocalFaceOwner.swift` | Local phone page and document reading contract |
| `MobileLocalFaceRows.swift` | Read-only rows using the local phone owner |
| `MobileNotificationActions.swift` | Verified notification approvals, replies and navigation |
| `MobileRemoteFaceDoor.swift` | Phone page reading, release and action dispatch |
| `MobileSpeechAnalyzer.swift` | On-device timed recognition, name context and PCM conversion; detector events retain capture |
| `MobileTablePage.swift` | Phone Table page and slice navigation |
| `MobileTableSlice.swift` | Canvas preview of a Table slice |
| `MobileTalkAudio.swift` | Full-duplex voice capture, timed on-device recognition and quiet acknowledgment |
| `MobileTranscriptAttachments.swift` | The phone's hosted attachment views on the Shared hosts: message and Inbox data, box, host, model and what each attachment draws |
| `MobileTranscriptBuilder.swift` | Off-main phone rows and door inputs; Shared press and display feed |
| `MobileTranscriptController.swift` | The phone's glass on the Shared reader core: text view and scroll, press calls, action links, edit menu and copy |
| `MobileTranscriptFragments.swift` | The phone's user bubble (with its provenance line, as on the Mac) and code fragments; the shared delegate picks them |
| `MobileTranscriptStyle.swift` | The phone's transcript look (UIKit tokens at the reader's text size) for the press's Shared renderer, and action links |
| `MobileTranscriptView.swift` | The phone's conversation as one selectable document: the text view, its host handle and actions |
| `NativeAgentAPNSEnvironment.swift` | Development and production APNs environments |
| `NativeAgentAPNSEnvironmentResolver.swift` | APNs environment from the provisioning profile |
| `NativeAgentBridgeNotificationScheduler.swift` | Signed bridge alert admission and local scheduling |
| `NativeAgentDeepLinkSendHook.swift` | One-shot staging and delivery of launch text |
| `NativeAgentDesign.swift` | `NativeAgentAppearance` (the phone's color-scheme control), `AppFont` and `AppMotion` tokens |
| `NativeAgentLaunchArgumentPresentation.swift` | Launch argument decoding for pairing and local alerts |
| `NativeAgentMobileApp.swift` | App scene, service bootstrap and process launch hooks |
| `NativeAgentMobilePushDelegate.swift` | APNs registration and remote transport recovery |
| `NativeAgentMobileTheme.swift` | Phone appearance tokens and card presentation shared with the Share extension |
| `NativeAgentNotificationDelegate.swift` | Foreground notification presentation and response handling |
| `NativeAgentNotificationDelegatePresentation.swift` | Foreground interruption and response routing policy |
| `NativeAgentNotificationEventGate.swift` | Event identity and local alert deduplication |
| `NativeAgentNotificationLaunchIntent.swift` | Durable notification destination and one-shot navigation |
| `NativeAgentPushRecovery.swift` | Background execution, push recovery and settlement |
| `NativeAgentPushTokenSyncCache.swift` | Pairing-scoped push token registration receipt |
| `NativeAgentRemotePushCompletionGate.swift` | Once-only remote push completion and applied data |
| `NetworkPathObserver.swift` | Phone network path reachability and change publication |
| `PairingStore.swift` | Sole phone identity/Keychain transaction owner; checked pairing evidence governs sense/delivery retention |
| `PairingView.swift` | Phone pairing entry, connection status and repair guidance |
| `PhoneBodyReadings.swift` | Wake-only body readings; network and photo callbacks own pending queries |
| `PhoneCamera.swift` | Native camera picker and image selection delivery |
| `PhoneLocalSettings.swift` | Owner-declared local controls; signed requests read current owners and use consent sheets for raises |
| `PhonePlaces.swift` | Opt-in places and pairing-bound outbox; per-observation admission errors and receipt-driven delivery |
| `PhoneRequestSheet.swift` | Consent and input presentation for phone requests |
| `PhoneRequests.swift` | Signed phone request lifecycle, persistence and device effects |
| `PhoneSenses.swift` | Opt-in sense outbox; callback-owned wake readings and pairing-bound durable delivery |
| `PhoneThinkingLight.swift` | Mac-published turn activity indicator and animation |
| `PhoneTurnActivity+Work.swift` | `PhoneTurnActivity`: `setEnabled`, `receive`, `resumeWorkActivities`; shared projected activity |
| `PhoneTurnActivity.swift` | Phone Live Activity lifecycle and Mac work readback |
| `ProviderControlsRefreshOutcome.swift` | Checked provider controls refresh and its feedback |
| `PushReceiptLedger.swift` | On-device APNs delivery receipt recording |
| `RunDetailView.swift` | Saved run detail uses the signed document door and shared TextKit renderer |
| `SettingsSnapshotRefreshOutcome.swift` | Per-field settings snapshot refresh result |
| `SettingsViewFull.swift` | Device settings, appearance and release version; shared refresh/availability; push diagnostics in Status |
| `SkillManifestEntry.swift` | Decoded phone capability inventory entry |
| `SyncError.swift` | Phone syncing, delivery and persistence failures |
| `SystemToastBar.swift` | Phone toast presentation and dismissal |
| `TalkModeController.swift` | Session-bound hands-free talk; detector endpoints, final recognition, speech and explicit End |
| `TalkModeView.swift` | Haze call face, latest words and mute/end; accessible motion/transparency and speaking presence |
| `TrustFilePolicy.swift` | Received file grants and denials |
| `TrustPolicy.swift` | Aggregate phone Trust readback and file access |
| `TrustTrainingPolicy.swift` | Received training consent and activity policy |
| `TurnInspectorView.swift` | Device-local summary faces, bounded continuations and demanded count evidence |
| `VoiceInputController.swift` | Session-bound capture; recognition completion or cancellation settles the draft |
| `VoiceOutputController.swift` | Phone speech playback and interruption |
| `iCloudBridge+CloudKit.swift` | Pairing-bound reads while the phone is open, presence beat and lifecycle-fenced recovery |
| `iCloudBridge+Observers.swift` | Consumer attachment and retained receive wakeup |
| `iCloudBridge+Sending.swift` | Signed send and unresolved delivery tracking |
| `iCloudBridge.swift` | Authenticated receive admission, consumer dispatch and durable settlement |
| `iCloudSyncEngine+Actions.swift` | Signed submissions, verified response settlement and event-held action waits |
| `iCloudSyncEngine+Commands.swift` | Signed phone commands for Mac controls, contact threads, settings and provider selection |
| `iCloudSyncEngine+FaceReads.swift` | Signed document and structured page demands, revision-checked cursors and owner release |
| `iCloudSyncEngine+ProviderSnapshots.swift` | Provider catalog, model group and controls refresh |
| `iCloudSyncEngine+SettingsSnapshots.swift` | Settings and Trust snapshot refresh |
| `iCloudSyncEngine+Setup.swift` | Paired snapshot directories, observers and delivery setup |
| `iCloudSyncEngine+SnapshotReading.swift` | Local CloudKit cache reads, strict document decoding and per-file read health |
| `iCloudSyncEngine+Snapshots.swift` | Revision-checked bundle and per-file snapshot adoption |
| `iCloudSyncEngine+Transactions.swift` | Signed envelope retention, pairing reconciliation, mailbox recovery and completion-held persistence |
| `iCloudSyncEngine+Transcripts.swift` | Version-ordered transcript/history reconciliation; retained fuller text and attachment bytes |
| `iCloudSyncEngine.swift` | Published phone snapshots, pairing lifecycle and delivery clocks |
<!-- END GENERATED BLUEPRINT -->

### Diagnostics

The companion source map above locates `DiagnosticsView`.

<!-- BEGIN GENERATED BLUEPRINT: iOS/NativeAgentMobile/Sources/Diagnostics/ -->
| File | Owns |
|---|---|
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
    {"id": "retired-ios-action-routing", "files": ["iOS/NativeAgentMobile/Sources/iCloudSyncEngine.swift", "iOS/NativeAgentMobile/Sources/iCloudSyncEngine+Actions.swift", "iOS/NativeAgentMobile/Sources/iCloudSyncEngine+Transactions.swift", "iOS/NativeAgentMobile/Sources/iCloudSyncEngine+Setup.swift", "iOS/NativeAgentMobile/Sources/iCloudSyncEngine+Snapshots.swift"], "forbiddenPatterns": ["dispatches to daemon|daemon endpoint"], "caseInsensitive": true, "message": "iOS comments must route to MacSyncEngine and Swift runtime"},
    {"id": "retired-ios-pairing-comment", "files": ["iOS/NativeAgentMobile/Sources/PairingStore.swift"], "forbiddenPatterns": ["<lan-ip>:8765|LAN daemon"], "caseInsensitive": true, "message": "iOS pairing comments must not document retired LAN pairing as current setup"},
    {"id": "retired-ios-kg-comment", "files": ["iOS/NativeAgentMobile/Sources/KnowledgeGraphView.swift"], "forbiddenPatterns": ["Mac daemon|old daemon /v1"], "caseInsensitive": true, "message": "iOS knowledge graph comments must describe iCloud snapshots and retired envelopes accurately"},
    {"id": "retired-ios-onboarding-comment", "files": ["iOS/NativeAgentMobile/Sources/NativeAgentMobileApp.swift"], "forbiddenPatterns": ["/v1/onboarding/start|now-dead daemon|post-wave-20 daemon"], "caseInsensitive": true, "message": "iOS onboarding comments must not point to retired onboarding HTTP routes"},
    {"id": "retired-ios-http-runtime", "files": ["iOS/NativeAgentMobile/Sources/MacBridgeClient.swift"], "forbiddenPatterns": ["daemon HTTP server|Mac daemon returned HTTP"], "caseInsensitive": true, "message": "iOS bridge facade must not describe a live daemon HTTP runtime"},
    {"id": "retired-skill-manifest-runtime", "files": ["docs/skill_manifest_spec.md"], "forbiddenPatterns": ["(?i)\\bdaemon\\b|native_agentd\\.py|daemon's venv Python|Daemon-Side"], "caseInsensitive": true, "message": "skill manifest spec must describe the Swift runtime rather than daemon-owned skills"},
    {"id": "retired-release-migration-instructions", "files": ["docs/release-migration.md"], "forbiddenPatterns": ["127\\.0\\.0\\.1:8765|native_agentd\\.py|Verify daemon started|Bundled Python hash verification"], "caseInsensitive": true, "message": "release migration docs must not prescribe retired daemon/Python runtime checks"},
    {"id": "retired-example-oauth-callback", "files": ["docs/example_manifests/slack.json", "docs/example_manifests/gmail.json", "docs/example_manifests/google_calendar.json", "docs/example_manifests/notion.json"], "forbiddenPatterns": ["127\\.0\\.0\\.1:8765"], "caseInsensitive": true, "message": "example OAuth manifests must use current nativeagent:// callback URIs"},
    {"id": "retired-core-machinery", "roots": ["Modules/NativeAgentCore/Sources"], "forbidden": ["OperationalTransitionShadow", "personal_trace_shadow", "WorkshopTerminalOutcomeInterpreter"]},
    {"id": "retired-adaptive-effort", "files": ["Modules/NativeAgentCore/Sources/MacNerves/ApprovalInbox/SwiftNativeApprovalInbox.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeChatOrchestrationClient.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/StructuredChatExecution.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/ChatOrchestration+ToolLoop.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/ChatOrchestrationClient+Factories.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeChatOrchestrationClient+TranscriptIngress.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeChatOrchestrationClient+TranscriptAppend.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeChatOrchestrationClient+TranscriptFailures.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeChatOrchestrationClient+SessionIndex.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeChatOrchestrationClient+StructuredChat.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/AppToolRuntime/AppActionEnvironment.swift", "Sources/NativeAgentApp/AppModel.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/EngineRuntime/TurnsFacade.swift", "Sources/NativeAgentApp/AppApprovalTransactionEffects.swift", "Modules/NativeAgentCore/Sources/BodyRuntime/ApprovalTransactions/ApprovalExecution.swift"], "forbiddenPatterns": ["adaptiveReasoningEffort"], "caseInsensitive": true},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeChatOrchestrationClient.swift"], "required": ["checkedRouteAdmission"], "forbidden": []},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/BodyRuntime/ChatTurnRuntime/SwiftNativeTurnEngine+ContextPreparation.swift"], "required": ["provider.admissionReused"], "forbidden": []},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/MindCore/CognitiveSubstrate/CognitiveSubstrate+Maintenance.swift"], "required": ["persistMaintenanceTransition"], "forbidden": ["try await persistSnapshot(", "try await persistThoughtSeedFamily(", "try await recordReceiptChecked("]},
    {"id": "resident-mind-convergence", "files": ["Modules/NativeAgentCore/Sources/SenseCore/TurnTrace/TurnTraceBus.swift"], "required": ["_FIFO<TrackedEvent>", "persistLane", "capacity: 4096", "func flush(turnId:"], "forbidden": []},
    {"id": "core-does-not-import-app", "roots": ["Modules/NativeAgentCore/Sources"], "forbiddenImports": ["NativeAgentApp"]}
  ]
}
```
